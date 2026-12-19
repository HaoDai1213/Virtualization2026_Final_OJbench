# Container 與 MicroVM 之資源控管與計量邊界：以 Online Judge 沙盒為例

**From cgroups to KVM: Exploring Resource Control Boundaries and Accounting Accuracy in Lightweight Virtualization**

虛擬化技術與應用 期末專題（Team 20，報告日期 2026 年 12 月 15 日）

組員：113062116 張皓博、113062123 李亭翰、113062124 王長立

在相同的題目限制（1 vCPU、128MB、關閉 swap）下，比較 Docker（cgroups v2）與 Firecracker（KVM MicroVM）兩種 OJ 沙盒：

- **RQ1 計時準確度**：大量 syscall 或 Host 加壓時，量到的 CPU time 和實際工作量差多少？會不會誤判 TLE？
- **RQ2 記憶體計量**：lazy allocation 與 page cache 會不會讓讀數偏離實際用量，誤判 MLE？
- **RQ3 邊界成本**：MicroVM 要多付多少固定記憶體與啟動時間？

## Repo 結構

```
testcases/      組員 A 王長立：T0–T4 測資（C++）、ojrun（沙盒內的量測包裝器）、Makefile、run.sh、run_matrix.sh、
                run_matrix_fallback.sh（正式數據實際使用的矩陣腳本）、stress.sh
docker/         組員 B 李亭翰：正式實驗用的 Dockerfile（oj-test）；ojbench-docker/ 為 B 早期的量測工具（未用於正式數據）
firecracker/    組員 C 張皓博：Firecracker 下載、rootfs 建置、boot.sh、VM 設定、S1 開機時間與環境紀錄腳本
stress/         Host 干擾說明（stress.sh 實體在 testcases/scripts/）
results/        2026-12-13 正式數據（ojbench_results_1213）、plot.py、summary.csv、figures/
slides/         期末簡報定稿 PDF
docs/           統一評測操作手冊（完整重跑步驟與注意事項）
```

## 實驗環境

| 層級 | 規格 |
|---|---|
| 實體機 | Windows 10 筆電，Intel i5-11300H（4C/8T）、24GB RAM |
| Host | VMware 內的 Ubuntu 24.04 VM：**2 vCPU、8GB RAM、關閉 swap**、cgroup v2，Host kernel 7.0.0；開啟 VT-x/EPT 巢狀虛擬化 |
| Docker | 29.1.3，`--cpus=1 --cpuset-cpus=1 --memory=128m --memory-swap=128m --network none`，映像 `FROM scratch` |
| Firecracker | v1.18.0，MicroVM **1 vCPU、256MB**，Guest kernel 6.18；題目的 128MB 限制在 Guest 內用 cgroup v2 套上 |
| 綁核 | 沙盒（容器或整個 Firecracker 行程）綁 CPU 1，驅動腳本綁 CPU 0 |
| Host 負載 | 空閒 vs. `stress-ng --cpu 2`（兩顆 vCPU 都佔滿） |

Docker 與 Firecracker 跑在同一台 Host VM 上，但**不同時執行**。

## 測資

| 代號 | 測資 | 參數 | 觀察目標 |
|---|---|---|---|
| BASE | `t0_cpu 0` | 空程式 | 量測本身的固定開銷；Docker 啟動時間 |
| T0 | `t0_cpu` | 594,078,228 次（約 1 秒） | 固定工作量下 CPU time 的偏差 |
| T1 | `t1_syscall` | `getpid 5000000`／`file 15000` | syscall 與小檔 I/O 的計時膨脹 |
| T2 | `t2_lazy` | 宣告 512MB，寫入 0／64MB | lazy allocation 是否被計入 |
| T3 | `t3_fill` | 逐頁寫入 100／200MB | 超過 128MB 時是否穩定判 MLE |
| T4 | `t4_pagecache` | 512MB 大檔讀寫 3 輪 | page cache 是否灌高記憶體讀數 |
| S1 | 冷開機 | 30 次 | 每筆提交的啟動延遲 |

每組條件（沙盒 × 測資 × 負載）跑 31 次：`run_id=0` 暖機，`1..30` 為正式數據，報中位數與 P95。

## 主要結論

以下整理自期末簡報總結頁（[`slides/`](slides/)）。數字皆為 30 次中位數，完整數據見 [`results/summary.csv`](results/summary.csv)，圖由 `results/plot.py` 產生。

| 研究問題 | 實驗 | Docker（cgroups v2） | Firecracker（MicroVM） |
|---|---|---|---|
| RQ1 計時 | T0 純運算校準（1 秒純計算，測 Host 加壓干擾） | **不會誤判 TLE**：CPU time 986 → 1017 ms，僅 +3% | **加壓會誤判 TLE**：CPU time 1000 → 1223 ms（+22%），steal 730 ms；最大 1381 ms，TLE 1.2 秒時會誤判。需綁核或用 steal time 校正 |
| RQ1 計時 | T1 系統呼叫與小檔（getpid 500 萬次、4KB 小檔讀寫） | **不會誤判 TLE**：看 CPU time，勿看 wall time（加壓時小檔 wall time 0.9 → 6.1 秒） | getpid 反而較快（349 vs 507 ms，不需 VM exit），但加壓仍會膨脹；**小檔會誤判**：經 virtio 慢約 2.1 倍（1789 vs 852 ms），需放寬時限 |
| RQ2 記憶體 | T2 延遲配置（宣告 512MB 但不寫入） | **不會誤判 MLE**：未寫入不計入用量 | **不會誤判 MLE**：同左 |
| RQ2 記憶體 | T3 寫滿 200MB（撞破 128MB 上限） | **不會漏判 MLE**：60 次皆 exit 137，但 10%（6/60）漏記 OOM 事件，需併看 exit code | **不會漏判 MLE**：OOM 事件 60/60 完整記錄 |
| RQ2 記憶體 | T4 大檔快取干擾（程式用 1MB，反覆讀寫 512MB 檔） | **不會誤判 MLE**：只要看 anon，勿看 memory.peak（peak 被 page cache 灌到 128MB） | **不會誤判 MLE**：同左 |
| RQ3 邊際成本 | S1 啟動與固定成本 | **成本極低**：啟動約 0.16 秒，無額外 OS 記憶體 | **時間與空間代價高**：冷開機約 3.46 秒；VMM RSS 閒置約 98MB（Guest OS 約 39MB），跑過測資後升至約 256MB 且不釋放 |

![T0 CPU time](results/figures/fig1_t0_cpu_time.png)
![T4 page cache](results/figures/fig3_t4_pagecache.png)

**為了安全性改用 MicroVM 的取捨**：MicroVM 用硬體虛擬化換到較小的攻擊面與較完整的 OOM 紀錄，但代價是 Host 加壓時 CPU time 會被 steal time 灌高、I/O 密集題目變慢，以及每台 VM 的啟動時間與固定記憶體。判題規則在兩種沙盒都應該是：TLE 看 CPU time，MLE 看 anon 用量加上 OOM 事件與 exit code，不要用 wall time 或 memory.peak。

**研究限制與未來工作**：Firecracker 為巢狀虛擬化（VMware 內跑 KVM），可能放大 steal time 與 I/O 差距；只做 CPU 加壓，記憶體與 I/O 加壓未測；snapshot restore、Jailer 與 I/O rate limiter 未比較。未來可在原生 Linux 實體機重測、量測 snapshot restore 啟動時間、設計以 steal time 校正 CPU time 的判題規則，並依三種 MLE 判定規則計算誤判率。

## 重跑步驟

完整說明與每一步的驗證方式見 [`docs/unified_manual.md`](docs/unified_manual.md)（手冊中的 `~/ojbench-a` 對應本 repo 的 `testcases/`）。全部跑完約 1–2 小時以上。

腳本與實驗當時 VM 裡的版本相同，部分路徑寫死為 `~/ojbench-a`（例如 `boot_time.sh` 輸出到 `~/ojbench-a/results/s1/`），所以 clone 後請先建一個連結：`ln -s ~/ojbench/testcases ~/ojbench-a`。

**0. 環境準備（只需一次）**：Windows 關閉 Hyper-V 與記憶體完整性，VMware 勾選「Virtualize Intel VT-x/EPT」，建 Ubuntu 24.04 VM（2 vCPU、8GB），然後：

```bash
sudo apt install -y build-essential docker.io stress-ng jq curl wget squashfs-tools e2fsprogs python3-pandas python3-matplotlib
sudo usermod -aG kvm,docker $USER          # 之後登出再登入
sudo swapoff -a && sudo sed -i '/ swap / s/^/#/' /etc/fstab
git clone <本 repo> ~/ojbench && cd ~/ojbench
./firecracker/get_firecracker.sh
./firecracker/build_rootfs.sh
cp firecracker/boot.sh ~/fc/boot.sh
```

**1. 編譯測資並建 Docker 映像**

```bash
cd ~/ojbench/testcases && make -B && make check
cd ~/ojbench && docker build -f docker/Dockerfile -t oj-test testcases
```

**2. 校準參數**（兩種沙盒必須用同一組數字；本次為 `T0_ITERS=594078228`、`T1_FILE_ITERS=15000`）

```bash
cd ~/ojbench/testcases
taskset -c 1 ./build/t0_cpu 100000000        # T0_ITERS = 100000000 × 1000 / wall_ms
mkdir -p /tmp/t1 && (cd /tmp/t1 && taskset -c 1 ~/ojbench/testcases/build/t1_syscall file 50000)
```

**3. Firecracker（空閒 → 加壓，VM 開一次跑完）**

```bash
# 終端機 1
cd ~/fc && sudo rm -f /tmp/firecracker.socket && sudo taskset -c 1 ./firecracker --api-sock /tmp/firecracker.socket
# 終端機 2
~/fc/boot.sh && sleep 3
cd ~/ojbench && ./firecracker/install_tests.sh
cd testcases
export FC_SSH="ssh -i $(ls ~/fc/*.id_rsa | tail -1) -o StrictHostKeyChecking=no root@172.16.0.2"
./scripts/run_matrix_fallback.sh firecracker idle 30 594078228 15000 results/fc_idle
STRESS_CPUS=0,1 STRESS_WORKERS=2 STRESS_TIMEOUT=0 ./scripts/stress.sh start cpu
./scripts/run_matrix_fallback.sh firecracker cpu 30 594078228 15000 results/fc_cpu
./scripts/stress.sh stop
../firecracker/collect_env.sh 594078228 15000     # 需 VM 開機中
# 在 Guest 執行 reboot 關機
```

**4. Docker（Firecracker 必須已關閉）**

```bash
cd ~/ojbench/testcases
pgrep -x firecracker && echo "請先關閉 Firecracker" || \
./scripts/run_matrix_fallback.sh docker idle 30 594078228 15000 results/docker_idle
STRESS_CPUS=0,1 STRESS_WORKERS=2 STRESS_TIMEOUT=0 ./scripts/stress.sh start cpu
./scripts/run_matrix_fallback.sh docker cpu 30 594078228 15000 results/docker_cpu
./scripts/stress.sh stop
```

**5. S1 啟動成本**

```bash
# 先照第 3 步開機，再執行：
cd ~/ojbench/testcases && ../firecracker/idle_mem.sh      # 完成後在 Guest reboot
cp ../firecracker/boot_time.sh ~/fc/ && cd ~/fc && sudo -v && taskset -c 0 ./boot_time.sh
```

Docker 的啟動時間直接取 `docker_idle` 中 BASE（`t0_cpu 0`）的 `host_wall_ms`。

**6. 畫圖**

```bash
cd ~/ojbench && cp -r testcases/results/* results/ && python3 results/plot.py
```

每份 `results.csv` 應為 280 行（標題 + 9 組 × 31 次），`boot_time.csv` 為 31 行。

## 數據說明

- `results/<沙盒>_<負載>/results.csv`：每次執行一列，欄位定義見 [`testcases/README.md`](testcases/README.md)。`-1` 或空白代表該沙盒量不到這個指標（例如 Docker 沒有 `host_vcpu_ms`）。CSV 第一欄標題為 `80`、內容空白，是輸出格式的殘留，讀取時可忽略。
- `prog.jsonl`：測資自己印出的 JSON；`raw.log`：ojrun 原始輸出。
- 已知狀況：Docker T3-200MB 有 6 次缺 OOM 事件紀錄（exit 137 仍可判 MLE）；Docker 加壓時 T1 file 變異大（2.8–10 秒）。

## 分工

| 組員 | 負責 |
|---|---|
| A　王長立（113062124） | 隔離架構對照（Namespaces + seccomp vs. KVM）、T0–T4 測資與 ojrun／run.sh、stress-ng 腳本、統一圖表、總結 |
| B　李亭翰（113062123） | Docker／cgroups v2：`cpu.max`／`memory.max` 設定、`cpu.stat`／`memory.current` 等計量、page cache 誤判 MLE 分析 |
| C　張皓博（113062116） | Firecracker／KVM：vmlinux + rootfs、REST API 開機、Guest 內與 Host 端（VMM 行程）雙端量測、steal time、S1 開機時間與 Guest 固定成本；並在同一台 Host 重跑 Docker 正式數據 |

## 參考資料

- Firecracker getting started（`firecracker/get_firecracker.sh`、`build_rootfs.sh`、`boot.sh` 依此改寫）：https://github.com/firecracker-microvm/firecracker/blob/main/docs/getting-started.md
- Linux kernel, Control Group v2（`cpu.max`、`memory.max`、`cpu.stat`、`memory.stat`、`memory.events` 等介面定義）：https://docs.kernel.org/admin-guide/cgroup-v2.html
