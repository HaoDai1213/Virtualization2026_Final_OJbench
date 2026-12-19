# A 交付：測資、runner 與干擾腳本

這份交付包含三樣東西：

- T0–T4 的靜態二進位檔
- 共用 runner（含 CSV 欄位定義）
- stress-ng 干擾腳本

B 和 C 拿同一份二進位檔與腳本，在同一台 Host 上跑。

```
build/      已編好的靜態二進位檔：t0_cpu t1_syscall t2_lazy t3_fill t4_pagecache ojrun
src/        原始碼：T0–T4 測資 + ojrun（沙盒內的執行包裝器）
scripts/    run.sh（跑一次）、run_matrix.sh（跑完整矩陣）、stress.sh（Host 干擾）
Makefile    在 Linux 上重新編譯：make → build/
```

## 1. 二進位檔與編譯

`build/` 裡已經有編好的二進位檔，可以直接用。從 Windows 複製過來的檔案會失去執行權限，請先在 Linux 上執行 `chmod +x build/* scripts/*.sh`。要從原始碼重新編譯的話，在 Linux 上執行（需 g++ 與 glibc 靜態函式庫，Ubuntu：`sudo apt install build-essential`）：

```bash
make && make check     # check 確認全部都是靜態連結
```

交付物路徑約定（兩種沙盒都一樣）：

| 路徑 | 內容 |
|---|---|
| `/ojbench/` | `t0_cpu t1_syscall t2_lazy t3_fill t4_pagecache ojrun` |
| `/work/` | 測資的工作目錄（T1 file 模式、T4 會在這裡寫檔）。**必須在磁碟上，不可以是 tmpfs**，至少留 600MB 空間 |

- **B（Docker image）**：image 名稱用 `oj-test`（run.sh 的 `OJ_IMAGE` 預設值）。全部是靜態檔，可以直接用 `FROM scratch`：

  ```dockerfile
  FROM scratch
  COPY build/ /ojbench/
  WORKDIR /work
  ```

  把上面存成 A 資料夾內的 `Dockerfile`，再執行 `make && docker build -t oj-test .`。`FROM scratch` 裡沒有 shell，所以不能用 `RUN mkdir`；`WORKDIR` 會自動建立 `/work`，它在容器的可寫層（overlay）上，不是 tmpfs。
- **C（Firecracker rootfs）**：
  1. 把 `build/` 裡的 6 個檔複製到 rootfs 的 `/ojbench/`，並在 rootfs 建立 `/work/`。
  2. 確認 rootfs 有 600MB 以上空間，不夠的話先 `truncate -s 2G rootfs.ext4 && resize2fs rootfs.ext4`。
  3. Guest 內要以 root 執行（要建 cgroup），且 Guest 不開 swap。

## 2. 測資（T0–T4）

- 參數都是位置參數，不給就用預設值。
- 程式結束前在 **stdout 印一行 JSON**，例如：
  `{"test":"t0_cpu","iters":800000000,"wall_ms":...,"user_ms":...,"sys_ms":...,"maxrss_kb":...}`
- T1 的 file 模式與 T4 會在**目前目錄**寫檔；ojrun 會先切到 `/work`。

| 代號 | 指令 | 參數（預設值） | 做什麼 |
|---|---|---|---|
| T0 | `t0_cpu [次數]` | 800000000 | 純計算迴圈，不做 syscall |
| T1 | `t1_syscall getpid [次數]` | 5000000 | 迴圈呼叫 `syscall(SYS_getpid)` |
| T1 | `t1_syscall file [次數]` | 50000 | 反覆 open / write 4KB / close |
| T2 | `t2_lazy [宣告MB] [寫入MB]` | 512 0 | mmap 一大塊，只寫入前 k MB，停 200ms |
| T3 | `t3_fill [MB]` | 100 | 逐頁寫入 N MB，每 8MB 在 stderr 印 `progress_mb=N`，停 200ms |
| T4 | `t4_pagecache [檔案MB] [輪數]` | 512 3 | 建立大檔，每輪讀一次、寫一次；只用 1MB 緩衝區 |

- **T0 的次數**：先在裸機跑 `build/t0_cpu 100000000`，用 JSON 的 `wall_ms` 等比例換算到約 1 秒，再設成 `T0_ITERS`。
- **T3 超過上限時**：程式會被 OOM kill（結束碼 137），**不會印 JSON**；ojrun 會記錄 `exit_code` 與最後的 `progress_mb`。

## 3. ojrun：在沙盒內讀 cgroup

`ojrun` 在沙盒「內部」執行測資，並在程式結束後、沙盒結束前讀 cgroup。這樣做有兩個好處：

- Docker 容器結束後 cgroup 會被刪除，在容器內讀可以避開這個問題。
- 兩種沙盒讀的是同一組檔案，欄位定義完全一致。

```
ojrun [--cgroup self|create|none] [--cg-root /sys/fs/cgroup/ojbench] [--mem-max 128M]
      [--cpu-max "100000 100000"] [--sample-ms 10] [--timeout-ms 0] [--workdir DIR]
      [--trace FILE] [--keep-cgroup] -- <測資> [參數...]
```

- `--cgroup self`（Docker 用）：讀自己所在的 cgroup。容器的 cgroupns 下，就是容器本身的 `/sys/fs/cgroup`。
- `--cgroup create`（Firecracker Guest 用）：每次執行建立 `/sys/fs/cgroup/ojbench/run_*`，設定 `memory.max=128M`、`memory.swap.max=0` 和 `cpu.max`，結束後刪除。
- `--sample-ms`：每 N ms 讀一次 `memory.current` 和 `memory.stat`，得到 anon、file 的**峰值**。
  - kernel 只提供 `memory.peak`，不提供 anon 的峰值，所以只能靠取樣。
  - CPU 類測資（T0、T1）預設不取樣，因為在 self 模式下，取樣器的 CPU 會算進容器。
- `--trace FILE`：把每次取樣寫成 CSV，畫記憶體時間序列用。
- 輸出兩行：
  - `OJRUN_PROG <測資的 JSON 或 null>`
  - `OJRUN k=v ...`

runner 會把這兩行拆開存檔。

## 4. runner

### 跑一次：`scripts/run.sh`

```bash
scripts/run.sh --sandbox docker|firecracker|bare --test t4_pagecache --load idle --run-id 1 \
               [--out results/] [--sample-ms N] [--timeout-ms 120000] -- 512 3
```

| 沙盒 | 執行方式 | Host 端另外量 |
|---|---|---|
| `docker` | `docker run --rm --cpus=1 --cpuset-cpus=$PIN_CPU --memory=128m --memory-swap=128m --network none $OJ_IMAGE /ojbench/ojrun --cgroup self ...` | host_wall_ms（含容器啟動） |
| `firecracker` | `$FC_SSH /ojbench/ojrun --cgroup create ...`（VM 要先開好，**開一次跑完全部**） | VMM 各執行緒的 CPU time（`/proc/<pid>/task/*/schedstat`）、VmRSS、VmHWM |
| `bare` | `taskset -c $PIN_CPU build/ojrun --cgroup create ...`（需 root），作為裸機對照 | — |

環境變數：

| 變數 | 預設 | 說明 |
|---|---|---|
| `PIN_CPU` | `1` | 受測端綁定的 Host 核心 |
| `MEM_LIMIT` | `128` | 題目記憶體上限（MB） |
| `OJ_IMAGE` | `oj-test` | B 的 image 名稱 |
| `DOCKER_EXTRA` | | 額外的 docker run 參數 |
| `FC_SSH` | （必填） | 例如 `ssh -i ubuntu.id_rsa -o StrictHostKeyChecking=no root@172.16.0.2` |
| `FC_PID` | `pgrep -o -x firecracker` | Firecracker 行程 PID |
| `GUEST_CPU_MAX` | `100000 100000` | Guest 內 cgroup 的 cpu.max |
| `BARE_WORK` | `/var/tmp/ojbench-work` | bare 模式的工作目錄 |

輸出到 `--out` 目錄，兩種數值分開存：

| 檔案 | 內容 |
|---|---|
| `results.csv` | 外部量到的數值，每次執行一行 |
| `prog.jsonl` | 測資自己的 JSON，外面包一層 `{sandbox,test,params,load,run_id,prog}`；用這 5 個欄位和 CSV 對應 |
| `raw.log`、`raw.log.stderr` | 完整原始輸出，除錯用 |

### 跑完整矩陣：`scripts/run_matrix.sh`

```bash
SANDBOXES="docker firecracker" LOADS="idle cpu" REPS=30 T0_ITERS=<校準值> \
FC_SSH="ssh ... root@172.16.0.2" scripts/run_matrix.sh
```

- 預設的測資清單（CSV 的 `test` + `params`）：

  | 代號 | 指令 |
  |---|---|
  | BASE | `t0_cpu 0`（空程式，用來扣掉 SSH／容器啟動等固定開銷） |
  | T0 | `t0_cpu $T0_ITERS` |
  | T1 | `t1_syscall getpid 5000000`、`t1_syscall file 50000` |
  | T2 | `t2_lazy 512 0`、`t2_lazy 512 64` |
  | T3 | `t3_fill 100`、`t3_fill 200` |
  | T4 | `t4_pagecache 512 3` |

  `EXTRA_T3="64 120 140"` 可以多跑幾組 T3。
- 每組先跑 `run_id=0` 當暖機，再跑 1..30。
- 非 idle 的負載會自動呼叫 stress.sh 啟停；腳本結束或中斷時也會停掉 stress-ng。
- Host 環境（kernel、CPU、是否在 VM 內、swap、governor）記在 `env.txt`。
- 只想跑部分測資時，用 `CASES_FILTER='t0|t4'`。

## 5. CSV 欄位定義（`results.csv`）

前 18 欄是文件中約定的欄位，其餘是補充欄位。

- **單位**：時間為 ms；記憶體為 bytes（`_kb` 結尾的欄位除外）。
- **量不到的值**：`-1` 或空白表示該沙盒量不到。
- **Δ**：表示「執行後減執行前」的差值。

| 欄位 | 定義 | Docker 來源 | Firecracker 來源 |
|---|---|---|---|
| sandbox | docker / firecracker / bare | | |
| test | t0_cpu … t4_pagecache | | |
| params | 測資參數原字串（逗號換成分號） | | |
| load | idle / cpu / vm / io | | |
| run_id | 0 = 暖機，1..REPS = 正式 | | |
| wall_ms | 沙盒內 ojrun 量到的 fork→結束時間 | 容器內 CLOCK_MONOTONIC | Guest 內 CLOCK_MONOTONIC |
| user_ms | cgroup `cpu.stat user_usec` Δ（讀不到時改用 getrusage） | 容器 cgroup | Guest cgroup |
| sys_ms | cgroup `cpu.stat system_usec` Δ | 同上 | 同上 |
| host_cpu_ms | Host 端實際花的 CPU 時間 | = cg_usage_ms（共用 kernel） | VMM 所有執行緒 CPU time Δ |
| nr_throttled | `cpu.stat nr_throttled` Δ | 容器 cgroup | Guest cgroup |
| steal_ms | `/proc/stat` steal Δ（只算受測端可用的 CPU） | Host VM 自己的 steal（巢狀環境下有意義） | Guest steal |
| mem_current | 結束時的 `memory.current` | | |
| mem_peak | `memory.peak` | 整個容器生命週期 | 這次的 Guest cgroup |
| anon | 取樣得到的 `memory.stat anon` 峰值 | | |
| file | 取樣得到的 `memory.stat file` 峰值（page cache） | | |
| oom | `memory.events oom` Δ | | |
| oom_kill | `memory.events oom_kill` Δ | | |
| exit_code | 結束碼；被訊號殺掉時 = 128 + 訊號（OOM kill = 137） | | |
| host_wall_ms | Host 端從下指令到返回的時間（含 docker run / ssh 開銷） | | |
| cg_usage_ms | `cpu.stat usage_usec` Δ | | |
| ru_user_ms, ru_sys_ms, ru_maxrss_kb | ojrun 對子程式 wait4 得到的 rusage | | |
| throttled_ms, nr_periods | `cpu.stat throttled_usec`、`nr_periods` Δ | | |
| host_vcpu_ms | 只算 `fc_vcpu*` 執行緒的 CPU time Δ | — | Host 端 |
| vmm_rss_before_kb, vmm_rss_kb, vmm_hwm_kb | 執行前後 VMM 的 VmRSS，以及 VmHWM | — | Host 端 |
| cpu_busy_ms | `/proc/stat` 非閒置時間 Δ（受測端可用的 CPU） | | |
| anon_end, file_end, file_dirty_end | 結束時的 memory.stat | | |
| shmem_peak, s_cur_peak | 取樣得到的 shmem、memory.current 峰值 | | |
| mem_max | cgroup 的 memory.max（確認限制真的有套上） | | |
| mem_max_events | `memory.events max` Δ（撞到上限、觸發回收的次數） | | |
| term_signal, timeout | 終止訊號；是否被 `--timeout-ms` 殺掉 | | |
| progress_mb | T3 最後回報的進度（被 OOM kill 前寫到哪裡） | | |
| n_samples, sample_ms | 取樣次數與間隔 | | |
| cg_mode, pin_cpu, timestamp | ojrun 模式、綁定核心、Unix 時間 | | |

兩點提醒：

- 文件中的 `anon` 與 `file` 指的是**峰值**。程式結束後 anon 已經釋放，結束時的值放在 `anon_end` 與 `file_end`。
- 取樣間隔是 10ms，所以 T3 被 OOM kill 前的最後一段可能沒取到，anon 峰值會略低於 128MB。判 MLE 時要一併看 `oom_kill` 或 `exit_code`。

## 6. Host 干擾：`scripts/stress.sh`

```bash
scripts/stress.sh start cpu     # stress-ng --cpu 2   （worker 數 = STRESS_WORKERS，預設 nproc）
scripts/stress.sh start vm      # stress-ng --vm 2 --vm-bytes 50%
scripts/stress.sh start io      # stress-ng --hdd 2
scripts/stress.sh stop
```

- `STRESS_CPUS`：用 taskset 綁定干擾的核心。
  - 設成 `0`：不與受測端（PIN_CPU=1）同核。
  - 設成 `1`：刻意同核，作為最壞情況。
  - 不設：兩核都佔滿（文件預設）。
  - **報告中要寫明用了哪一種。**
- `STRESS_TIMEOUT`：預設 `0`（不限時），由 `stop` 或 run_matrix.sh 結束時停止。
- stress-ng 一律在 Host（Ubuntu VM）上執行，不在沙盒內。

## 7. 狀態

- T0–T4 是簡化版，隊友已實際編譯並跑過。
- ojrun 已修正：子程式關閉管線後到可以 wait 之前，原本會多睡最多 50ms（或 sample-ms），現在改成直接阻塞等待（逾時仍由 SIGALRM 處理）。修正後在單核、30 次 `t0_cpu 20000000` 下，OJRUN 的 wall_ms 減掉測資的 wall_ms 都在 0.3–0.5ms。
- Firecracker 路徑（SSH 進 Guest、在 Host 端量 VMM 的 CPU time）也還沒在真的 Firecracker 上跑過。
- 第一次跑時，請先用 `REPS=1` 確認輸出正常。
