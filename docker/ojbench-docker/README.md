# B：Docker / cgroups v2 量測工具

用途：在 Docker 容器（`--cpus=1 --memory=128m --memory-swap=128m`，主機關閉 swap）中執行 OJ 測資，
每次執行輸出一列原始 CSV 交給 A 統計。C 可以照本文件自行重跑，不需要問 B。

## 檔案

| 檔案 | 作用 |
|---|---|
| `setup_host.sh` | 檢查 kernel ≥ 5.19、cgroup v2；安裝 docker.io / g++ / stress-ng / python3；關閉 swap |
| `build.sh` | 編譯 `cgwrap` 與自測程式，建置映像 `ojbench-docker:latest` |
| `run_docker.py` | 主執行器：跑 N 次並把結果附加寫入 CSV |
| `smoke_test.sh` | 自我檢查：用自測程式確認限制與指標都正確 |
| `load.sh` | 暫用的 stress-ng CPU 加壓（A 的正式腳本到了之後改用 A 的） |
| `src/cgwrap.cpp` | 容器內的 PID 1，負責執行受測程式並讀 cgroup 指標 |
| `src/demo_bench.cpp` | 暫用的自測程式（cpu / touch / lazy / pagecache） |
| `image/Dockerfile` | `FROM scratch` 的最小映像，只有 cgwrap |

## 操作步驟

```bash
# 0. 把整個資料夾放到 Ubuntu 24.04 VM 裡，例如 ~/ojbench-docker
cd ~/ojbench-docker

# 1. 準備環境（只需做一次）
bash setup_host.sh
newgrp docker          # 讓 docker 群組立即生效（或登出再登入）

# 2. 建置映像
bash build.sh

# 3. 自我檢查
bash smoke_test.sh
```

smoke test 的預期結果：
- `cpu.max=100000/100000`、`memory.max=134217728`
- lazy 200MB：不會 OOM
- touch 64MB：正常結束
- touch 200MB：被 OOM kill（exit 137、oom_kill ≥ 1）
- pagecache 100MB：peak 明顯高於 anon，但不會 OOM

```bash
# 4. 跑正式數據（拿到 A 的測資後）
#    受測程式必須是 g++ -O2 -static 編譯的，因為映像裡沒有任何函式庫
./run_docker.py --test T4 --params "mb=100" --load idle --runs 30 \
    --out results/docker.csv -- ./bin/t4 100

# 5. 加壓組：先開加壓，再用 --load cpu 跑同樣的指令，跑完停掉加壓
bash load.sh cpu 2
./run_docker.py --test T4 --params "mb=100" --load cpu --runs 30 \
    --out results/docker.csv -- ./bin/t4 100
bash load.sh stop

# 6. S1 啟動時間
./run_docker.py --startup --load idle --runs 30 --out results/docker_s1.csv
```

### run_docker.py 參數

| 參數 | 預設 | 說明 |
|---|---|---|
| `--test` | （必填；startup 為 S1） | 測資代號 |
| `--params` | 空 | 參數描述，原樣寫入 CSV |
| `--load` | （必填） | idle / cpu / mem / io，只是標籤，加壓要自己開 |
| `--runs` / `--warmup` | 30 / 1 | 正式次數 / 暖身次數（暖身不寫入） |
| `--cpus` / `--memory` | 1 / 128m | `--memory-swap` 自動設成和 `--memory` 一樣 |
| `--cpuset` | 不綁 | 綁核，例如 `--cpuset 1`（三人要用同一個設定） |
| `--sample-ms` | 10 | 執行中取樣 anon/file 的間隔；0 = 不取樣 |
| `--timeout` | 120 | 單次上限（秒），逾時會 docker kill |

## 量測原理

容器一結束，它的 cgroup 就被刪除，主機端事後讀不到 `memory.peak`。因此 `cgwrap` 在容器內當 PID 1：
fork/exec 受測程式 → `wait4()` 等它結束（同時取得 user/sys time）→ **趁容器還在時**讀 cgroup 檔案
→ 印出一行 `@@CG key=value ...` → 以受測程式的結束碼結束。

- **cgroup 路徑**：容器使用 `--cgroupns=private`，所以容器內的 `/sys/fs/cgroup/` 就是該容器自己的 cgroup。
  主機端對應的是 `/sys/fs/cgroup/system.slice/docker-<容器ID>.scope/`（systemd driver），但只在容器存活期間存在。
- **為什麼要取樣**：程式結束後 anon 記憶體會被釋放，最終值接近 0。所以 cgwrap 每 10ms 讀一次 `memory.stat`，
  記錄執行期間的最大值。`memory.peak` 由 kernel 精確記錄，不受取樣影響。
- 取樣會在同一個 cgroup 中用掉少量 CPU（每次只讀幾個小檔案）。若要量最乾淨的 CPU 時間，可以加 `--sample-ms 0`，
  但這樣 anon/file 就只剩結束時的值。

## CSV 欄位

前 18 欄是 A 定義的共用欄位，後面是 B 額外附上的欄位。**不做平均**，每次執行一列。

| 欄位 | 來源 | 說明 |
|---|---|---|
| sandbox | — | 固定為 `docker` |
| test, params, load, run_id | 命令列參數 | run_id 從 1 開始 |
| wall_ms | cgwrap | 受測程式 fork → 結束的牆鐘時間（CLOCK_MONOTONIC） |
| user_ms, sys_ms | `wait4()` 的 rusage | 受測程式本身的 CPU 時間 |
| host_cpu_ms | `cpu.stat` 的 usage_usec | 整個容器 cgroup 的 CPU 時間（含 cgwrap 取樣的少量開銷） |
| nr_throttled | `cpu.stat` | 被 `cpu.max` 限流的週期數 |
| steal_ms | — | Docker 沒有 steal time，留空 |
| mem_current | `memory.current` | 執行期間取樣到的最大值（bytes） |
| mem_peak | `memory.peak` | kernel 記錄的峰值（bytes），**含 page cache** |
| anon / file | `memory.stat` | 執行期間取樣到的最大 anon / file（page cache）（bytes） |
| oom / oom_kill | `memory.events` | OOM 次數 / OOM kill 次數 |
| exit_code | cgwrap | 被訊號殺掉時為 128+訊號，例如 OOM kill 為 137 |
| throttled_ms, nr_periods | `cpu.stat` | 被限流的總時間、總週期數 |
| cg_user_ms, cg_sys_ms | `cpu.stat` | cgroup 層級的 user / system time |
| mem_current_end, anon_end, file_end | 結束時的值 | 參考用 |
| mem_events_max | `memory.events` 的 max | 碰到 memory.max 上限的次數（觸發回收） |
| maxrss_kb | rusage | 受測程式的 max RSS（KB） |
| signal | cgwrap | 終止訊號，0 = 正常結束 |
| samples, sample_ms | cgwrap | 取樣次數與間隔 |
| docker_total_ms | 主機端 | 整個 `docker run` 指令的耗時（含建立與刪除容器） |
| start_ms | 主機端 + cgwrap | 主機下 `docker run` → 容器內 cgwrap 開始執行的時間（S1 主要看這欄） |
| cpu_max, mem_max | `cpu.max`、`memory.max` | 用來確認限制有生效 |
| timestamp | 主機端 | 執行時間 |
| prog_output | 受測程式 stdout | 最後一行（A 的程式會輸出一行 JSON） |
| error | — | 逾時或沒讀到 cgroup 時的錯誤訊息 |

## 常見問題

- **`permission denied ... docker.sock`**：還沒執行 `newgrp docker`，或還沒重新登入。
- **exit_code 127、prog_output 空白**：受測程式不是 `-static` 編譯，或路徑錯誤。
- **mem_peak 空白**：kernel < 5.19，沒有 `memory.peak`。
- **docker info 出現 swap limit 警告**：`--memory-swap` 可能沒有生效，要先處理好再跑正式數據。
- **CSV 欄位要改**：只需改 `run_docker.py` 開頭的 `COMMON` / `EXTRA` 和 `build_row()`。
