# 統一評測操作手冊：在 Ubuntu VM 執行 Docker 與 Firecracker 實驗

本手冊整合組員 A 的統一評測工具（`ojrun`、`scripts/run.sh`、`scripts/stress.sh`），在同一台 Ubuntu 24.04 Host VM 上分別執行 Docker 與 Firecracker 兩種沙盒的正式實驗，產出欄位完全對齊的原始 CSV 與 JSONL 數據。

## 執行前請先確認的 3 個不確定事項

開始跑正式數據前，以下三點需要依實測決定或確認執行方式（手冊中已預留對應參數，不會寫死）：

1. **`T0` 校準次數（`T0_ITERS`）**：需先在 Host 執行 `build/t0_cpu 100000000`，依實際印出的 `wall_ms` 換算成約 `1000 ms` 的次數後再填入。

2. **`T1 file` 模式的執行次數**：預設為 `t1_syscall file 50000`。因巢狀虛擬化下磁碟 I/O 較慢，需先試跑一次；若單次超過數秒導致總時間過長，請下調次數並確保 **Docker 與 Firecracker 使用完全相同的數值**。

3. **矩陣執行腳本選擇（統一使用 `run_matrix_fallback.sh`）**：組員 A 雖已交付新版 `scripts/run_matrix.sh`，但**正式數據請一律使用本手冊階段六的 `run_matrix_fallback.sh`，不要改用 `run_matrix.sh`**。原因有三：(1) `run_matrix.sh` 會讓 Docker 與 Firecracker 交錯執行，違反同一時間只開一種沙盒的隔離原則；(2) 該腳本未對 `T4` 設定 `2ms` 取樣間隔；(3) 其輸出目錄結構與本手冊的檢查及打包腳本無法直接對接。

## 前置條件：基礎環境建置與啟動腳本

### 只需做一次的基礎建置

若尚未建立 Host VM 與 Firecracker 基礎檔案，請先依 [C 端操作手冊：Windows + VMware 上跑 Firecracker](https://claude.ai/artifact/LVhbKYVBUVkFxJYxmPuQXW) 完成以下四個步驟：

* **步驟 1**：在 Windows 10 關閉 Hyper-V 與記憶體完整性，並在 VMware 虛擬機設定勾選「Virtualize Intel VT-x/EPT」。

* **步驟 2**：在 Host 安裝必要套件（`build-essential`、`docker.io`、`stress-ng`、`e2fsprogs` 等）並永久關閉 Swap（**注意：本實驗定案的 Host VM 規格為 2 vCPU、8GB RAM，並非舊版手冊提到的 4 核**）。

* **步驟 3-1**：下載 `firecracker` 執行檔至 `~/fc/`。

* **步驟 3-2**：下載 Guest kernel（`vmlinux-*`）與 rootfs（`*.squashfs`），產生 SSH 金鑰並打包為初始 `*.ext4` 映像檔。

> **舊腳本淘汰提醒**：C 端手冊中的 **4-2（`guest_run.sh`）、5-1（`host_run.sh`）、5-2、5-3** 已經全部被組員 A 的統一評測工具取代，**請不要再執行**。之前用這些舊腳本跑出來的數據格式與計量邊界不同，不能併入正式數據。

### 每次開啟 Firecracker 都會用到的開機腳本

請在 Host 建立 `~/fc/boot.sh`（包含每次開機自動重建 `tap0` 虛擬網卡的設定）：

```bash
#!/bin/bash
# 在 Host：~/fc/boot.sh
cd ~/fc
SOCK=/tmp/firecracker.socket
KERNEL="./$(ls vmlinux* | tail -1)"
ROOTFS="./$(ls *.ext4 | tail -1)"

# 網路：只建立 Host 與 Guest 之間的 tap0，用來 SSH
sudo ip link del tap0 2>/dev/null || true
sudo ip tuntap add dev tap0 mode tap user "$(id -u)" group "$(id -g)"
sudo ip addr add 172.16.0.1/30 dev tap0
sudo ip link set dev tap0 up

api() { sudo curl -s -X PUT --unix-socket $SOCK --data "$2" "http://localhost/$1"; }
api logger '{"log_path":"./firecracker.log","level":"Info"}'
api machine-config '{"vcpu_count":1,"mem_size_mib":256}'
api boot-source "{\"kernel_image_path\":\"$KERNEL\",\"boot_args\":\"console=ttyS0 reboot=k panic=1\"}"
api drives/rootfs "{\"drive_id\":\"rootfs\",\"path_on_host\":\"$ROOTFS\",\"is_root_device\":true,\"is_read_only\":false}"
api network-interfaces/net1 '{"iface_id":"net1","guest_mac":"06:00:AC:10:00:02","host_dev_name":"tap0"}'
sleep 0.015
api actions '{"action_type":"InstanceStart"}'
```

```bash
# 在 Host：賦予開機腳本執行權限
chmod +x ~/fc/boot.sh
```

> **綁核啟動提醒**：之後每次需要開啟 Firecracker 時，**終端機 1** 必須使用綁定 `CPU 1` 的指令啟動（`sudo rm -f /tmp/firecracker.socket && sudo taskset -c 1 ./firecracker --api-sock /tmp/firecracker.socket`），再於**終端機 2** 執行 `./boot.sh`。

## 階段一：環境確認與前置準備

### 1-1 Windows 10 主機設定

確認已完成以下環境條件：

1. 筆電接上電源，Windows 電源模式設為 **「最佳效能」**。

2. 關閉瀏覽器影片、Discord 語音／直播與其他背景程式，避免 Windows 排程搶佔 VMware 的 vCPU。

### 1-2 Host（Ubuntu 24.04 VM）狀態檢查與路徑變數設定

確認 Host 符合 2 vCPU、8GB RAM、無 Swap 與 cgroup v2 條件，並設定 Firecracker 映像與金鑰變數（避免寫死版本號）：

```bash
# 在 Host
nproc                           # 必須為 2
free -h                         # Swap 那一列必須全為 0
stat -fc %T /sys/fs/cgroup     # 必須印出 cgroup2fs
uname -r                        # 必須為 5.19 以上（Ubuntu 24.04 為 6.8+）
ls -l /dev/kvm                  # 必須存在且可讀寫
docker info 2>&1 | grep -iE 'cgroup|warning'  # 必須為 Cgroup Version: 2 且無 WARNING

# 設定 Firecracker 檔案路徑變數（依實際下載的版本自動抓取）
ROOTFS=$(ls ~/fc/*.ext4 | tail -1)
KEY=$(ls ~/fc/*.id_rsa | tail -1)
echo "ROOTFS=$ROOTFS | KEY=$KEY"
```

> **重要原則**：跑 Docker 時 Firecracker 必須完全關閉（用 `pgrep -x firecracker` 確認無行程）；跑 Firecracker 時 `dockerd` 背景服務開著沒關係，但不能有任何容器正在執行（用 `docker ps` 確認無執行中容器）。

## 階段二：編譯組員 A 的工具與測資

> **新版交付替換提醒**：拿到組員 A 的新版壓縮檔（`A.zip`）後，請將其內容**整個替換**進 `~/ojbench-a`（覆蓋舊檔）。因為檔案經過 Windows 傳輸會帶有 `CRLF` 換行符號，**務必先執行下方的 `sed` 轉換換行，再重新執行 `make -B && make check` 編譯**，確保編入已修正 `wait4` 問題的新版 `ojrun`。

```bash
# 在 Host
cd ~/ojbench-a
find . -type f \( -name '*.sh' -o -name '*.py' -o -name '*.cpp' -o -name '*.hpp' -o -name '*.c' -o -name '*.h' -o -name 'Makefile' \) \
    -exec sed -i 's/\r$//' {} +
chmod +x build/* scripts/*.sh
make -B && make check
```

* **驗證方式**：`make check` 全部通過，且 `file build/*` 顯示 `t0_cpu`、`t1_syscall`、`t2_lazy`、`t3_fill`、`t4_pagecache`、`ojrun` 均為 `statically linked`。

## 階段三：建置 Docker 沙盒（`oj-test`）

> **更新提醒**：每次重新編譯 `~/ojbench-a/build/` 後，**必須重新執行本階段的 `docker build` 重新建置 `oj-test` 映像**，否則容器內執行的仍會是舊版 `ojrun`。

依照定案規格，Docker 映像名稱固定為 `oj-test`，工作目錄 `/work` 直接建立在容器的 overlay 可寫層（磁碟）上，不可掛載 `tmpfs`：

```bash
# 在 Host
cd ~/ojbench-a
cat << 'EOF' > Dockerfile
FROM scratch
COPY build/ /ojbench/
WORKDIR /work
EOF

docker build -t oj-test .
docker images | grep oj-test
```

執行一次單體煙霧確認，驗證 `ojrun` 在容器內可正常讀取 cgroup v2：

```bash
# 在 Host
docker run --rm --cpus=1 --cpuset-cpus=1 --memory=128m --memory-swap=128m --network none \
    oj-test /ojbench/ojrun --cgroup self --sample-ms 0 -- /ojbench/t0_cpu 0
```

* **驗證方式**：印出 `OJRUN_PROG` 與 `OJRUN` 兩行結果，且無任何權限或找不到檔案的錯誤。

## 階段四：擴容並設定 Firecracker 沙盒

### 4-1 擴大 Guest rootfs 至 2GB（必須在 Firecracker 關機時執行）

T4 會在 `/work` 寫入 512MB 檔案，原本 1GB 的 `ext4` 映像空間不足，需先擴容至 `2G`（若先前已擴容至 2GB 可跳過此步）：

```bash
# 在 Host（執行前確認 Firecracker 已完全關閉）
pgrep -x firecracker && echo "錯誤：請先關閉 Firecracker！" || echo "OK：Firecracker 已關閉"
cd ~/fc
ROOTFS=$(ls ~/fc/*.ext4 | tail -1)
cp "$ROOTFS" "${ROOTFS}.bak"
sudo truncate -s 2G "$ROOTFS"
sudo e2fsck -f "$ROOTFS"
sudo resize2fs "$ROOTFS"
```

### 4-2 啟動 Firecracker（綁定 CPU 1）並放入執行檔

依綁核規範，Firecracker 整個行程必須綁定在 **`CPU 1`**（其建立的 vCPU 與 VMM 執行緒會自動繼承），且**正式實驗（階段七）時開機一次跑完全部**。

> **更新提醒**：每次重新編譯 `~/ojbench-a/build/` 後，**必須重新執行下方的 `scp` 指令將新版執行檔複製到 Guest 的 `/ojbench/`**，否則 Guest 內執行的仍會是舊版 `ojrun`。

```bash
# 在 Host（終端機 1：啟動 Firecracker 並綁定 CPU 1，實驗結束前保持開啟）
cd ~/fc
sudo rm -f /tmp/firecracker.socket
sudo taskset -c 1 ./firecracker --api-sock /tmp/firecracker.socket
```

另開一個終端機執行開機腳本，並將 A 的 6 支靜態執行檔複製到 Guest 的 `/ojbench/`：

```bash
# 在 Host（終端機 2）
cd ~/fc && ./boot.sh
sleep 3
KEY=$(ls ~/fc/*.id_rsa | tail -1)
ssh -i "$KEY" -o StrictHostKeyChecking=no root@172.16.0.2 "mkdir -p /ojbench /work"
scp -i "$KEY" -o StrictHostKeyChecking=no ~/ojbench-a/build/* root@172.16.0.2:/ojbench/
ssh -i "$KEY" -o StrictHostKeyChecking=no root@172.16.0.2 "chmod +x /ojbench/*"
```

### 4-3 驗證 Guest 內部環境與閒置記憶體

連入 Guest 確認 cgroup v2、核心版本、磁碟空間與閒置記憶體用量（最上層 cgroup 沒有 `memory.peak`，需建立暫存子 cgroup 檢查）：

```bash
# 在 Guest（透過 ssh -i $(ls ~/fc/*.id_rsa | tail -1) root@172.16.0.2 登入後執行）
whoami                            # 必須為 root
stat -fc %T /sys/fs/cgroup        # 必須印出 cgroup2fs
uname -r                          # 必須為 5.19 以上
echo "+memory +cpu" > /sys/fs/cgroup/cgroup.subtree_control 2>/dev/null
mkdir -p /sys/fs/cgroup/t && ls /sys/fs/cgroup/t/memory.peak && rmdir /sys/fs/cgroup/t
df -h /work                       # 確認可用空間大於 1GB
free -m                           # Swap 必須為 0，並記下 Mem 的 used 數值
```

> **記憶體安全警示**：Guest 總記憶體為 256MB，題目 cgroup 上限為 128MB。若上面 `free -m` 看到的閒置 `used` 超過 **120MB**，在執行 `T3 200` 時極可能因總記憶體耗盡而觸發**整台 Guest OOM**（導致 `sshd` 被殺或核心當機），而非僅殺掉受測行程。若發現超過 120MB，需先關閉 Guest 內多餘背景服務再開始實驗。

### 4-4 關閉 Firecracker（準備進入 Docker 試跑）

完成上述檔案植入與檢查後，必須先關閉 Firecracker，才能進行下一階段的 Docker 測試：

```bash
# 在 Guest
reboot
```

```bash
# 在 Host（確認 Firecracker 行程已完全結束）
pgrep -x firecracker && echo "仍在執行，請稍候再檢查" || echo "OK：Firecracker 已關閉"
```

> **重開提醒**：之後每次需要重新啟動 Firecracker 時，都必須重新在**終端機 1** 執行 `sudo rm -f /tmp/firecracker.socket` 與 `sudo taskset -c 1 ./firecracker --api-sock /tmp/firecracker.socket`，再到**終端機 2** 執行 `./boot.sh`。

## 階段五：校準 T0 與 T1 參數

在 Host 上測試 `t0_cpu` 與 `t1_syscall file` 的執行速度，確定兩邊共用的參數值：

```bash
# 在 Host
cd ~/ojbench-a
taskset -c 1 ./build/t0_cpu 100000000
```

* **計算 `T0_ITERS`**：讀取輸出 JSON 中的 `"wall_ms"`，代入公式：

  $$\text{T0\_ITERS} = \text{round}\left(100000000 \times \frac{1000}{\text{wall\_ms}}\right)$$

  （例如若 `wall_ms` 為 `125`，則 `T0_ITERS` 設為 `800000000`）。

接著測試 `t1_syscall file 50000` 的耗時（在 `/tmp` 下建立暫存目錄執行，避免留下測試檔案）：

```bash
# 在 Host
mkdir -p /tmp/t1_cal && cd /tmp/t1_cal
taskset -c 1 ~/ojbench-a/build/t1_syscall file 50000
cd ~/ojbench-a && rm -rf /tmp/t1_cal
```

* **決定 `T1_FILE_ITERS`**：若 `wall_ms` 在 `1500 ms` 以內，維持 `50000`；若超過 `3000 ms` 導致後續 30 次實驗過慢，可等比例下調（例如 `20000`），**Docker 與 Firecracker 必須使用同一個數字**。

## 階段六：建立備案矩陣腳本並執行試跑關卡（`REPS=1`）

### 6-1 建立備案腳本 `scripts/run_matrix_fallback.sh`

此腳本直接呼叫組員 A 的 `scripts/run.sh`（不更動 A 的任何程式碼），透過 `taskset -c 0` 將驅動腳本綁定在 `CPU 0`，並支援自訂起始與結束次數及獨立輸出目錄：

```bash
# 在 Host
cd ~/ojbench-a
cat << 'EOF' > scripts/run_matrix_fallback.sh
#!/bin/bash
set -u

if [ $# -lt 6 ]; then
  echo "用法: $0 <docker|firecracker> <idle|cpu> <REPS> <T0_ITERS> <T1_FILE_ITERS> <OUT_DIR>"
  exit 1
fi

SANDBOX=$1
LOAD=$2
REPS=$3
T0_ITERS=$4
T1_FILE_ITERS=$5
OUT_DIR=$6
START_RUN=${START_RUN:-0}

mkdir -p "$OUT_DIR"

run_case() {
  local TEST=$1
  local SAMPLE_MS=$2
  shift 2
  for r in $(seq "$START_RUN" "$REPS"); do
    echo "[$SANDBOX | $LOAD] $TEST ($*) -> run_id=$r"
    taskset -c 0 ./scripts/run.sh \
      --sandbox "$SANDBOX" \
      --test "$TEST" \
      --load "$LOAD" \
      --run-id "$r" \
      --out "$OUT_DIR" \
      --sample-ms "$SAMPLE_MS" \
      -- "$@"
  done
}

# 1. BASE（空程式基準）
run_case "t0_cpu" 0 0

# 2. T0（純計算）
run_case "t0_cpu" 0 "$T0_ITERS"

# 3. T1（系統呼叫：getpid 與 file）
run_case "t1_syscall" 0 getpid 5000000
run_case "t1_syscall" 0 file "$T1_FILE_ITERS"

# 4. T2（Lazy allocation：僅配置 vs 寫入 64MB）
run_case "t2_lazy" 10 512 0
run_case "t2_lazy" 10 512 64

# 5. T3（記憶體上限與 OOM：100MB 正常 vs 200MB 觸發 MLE）
run_case "t3_fill" 10 100
run_case "t3_fill" 10 200

# 6. T4（Page cache 回收：512MB 讀寫 3 輪）
run_case "t4_pagecache" 2 512 3
EOF

chmod +x scripts/run_matrix_fallback.sh
```

### 6-2 試跑關卡（`REPS=1`）、耗時實測與驗收檢查

正式跑 30 次前，先以 `START_RUN=1 REPS=1` 對兩種沙盒各跑 1 次完整案例，並加上 `time` 記錄整組試跑所花的時間（用來推算正式實驗總時間）：

```bash
# 在 Host（1. 先測 Docker，確認 Firecracker 已關閉）
cd ~/ojbench-a
pgrep -x firecracker && echo "請先關閉 Firecracker！" || \
time START_RUN=1 ./scripts/run_matrix_fallback.sh docker idle 1 <T0_ITERS> <T1_FILE_ITERS> results/dry_docker
```

確認 Docker 試跑結束後，依階段 4-2 與 4-4 的提醒啟動 Firecracker（終端機 1 執行 `sudo rm -f /tmp/firecracker.socket && sudo taskset -c 1 ./firecracker --api-sock /tmp/firecracker.socket`，終端機 2 執行 `./boot.sh`），再執行 Firecracker 試跑：

```bash
# 在 Host（2. 再測 Firecracker，需先在終端機 1 啟動 Firecracker 並開機）
cd ~/ojbench-a
KEY=$(ls ~/fc/*.id_rsa | tail -1)
export FC_SSH="ssh -i $KEY -o StrictHostKeyChecking=no root@172.16.0.2"
time START_RUN=1 ./scripts/run_matrix_fallback.sh firecracker idle 1 <T0_ITERS> <T1_FILE_ITERS> results/dry_fc
```

**執行以下自動化檢查腳本，確認所有驗收條件全數通過（同時印出 T4 的 `host_wall_ms` 供時間估算）：**

```bash
# 在 Host
python3 - << 'EOF'
import csv, re

for name, path in [("Docker", "results/dry_docker"), ("Firecracker", "results/dry_fc")]:
    print(f"=== 檢查 {name} ({path}) ===")
    with open(f"{path}/results.csv") as f:
        rows = list(csv.DictReader(f))
    print(f"總筆數: {len(rows)} {'[OK]' if len(rows) == 9 else '[異常] 預期剛好 9 筆'}")
    for r in rows:
        key = f"{r['test']}({r['params']})"
        if r['mem_max'] != "134217728":
            print(f"  [異常] {key} mem_max={r['mem_max']} != 134217728")
        if r['test'] == 't3_fill' and r['params'] == '200':
            print(f"  [T3 200] exit_code={r['exit_code']} (預期 137), oom_kill={r['oom_kill']} (預期 >=1)")
        if r['test'] == 't4_pagecache':
            print(f"  [T4] exit_code={r['exit_code']} (預期 0), oom_kill={r['oom_kill']} (預期 0), mem_peak={r['mem_peak']}, host_wall_ms={r['host_wall_ms']}")

    with open(f"{path}/raw.log") as f:
        text = f.read()
    blocks = re.split(r'(?=^=== )', text, flags=re.M)
    blocks = [b for b in blocks if b.strip()]
    for b in blocks:
        header = b.splitlines()[0]
        m_prog = re.search(r'^OJRUN_PROG\s+(\{.*\})', b, flags=re.M)
        m_oj = re.search(r'^OJRUN\s+.*?wall_ms=([0-9.]+)', b, flags=re.M)
        if not m_oj:
            print(f"  {header} -> 沒有 OJRUN 行")
            continue
        if not m_prog:
            print(f"  {header} -> OJRUN_PROG 為 null（略過時間差比對）")
            continue
        p_wall = float(re.search(r'"wall_ms":([0-9.]+)', m_prog.group(1)).group(1))
        o_wall = float(m_oj.group(1))
        diff = round(o_wall - p_wall, 2)
        flag = " [警告 >= 20ms]" if diff >= 20.0 else ""
        print(f"  {header} -> diff={diff} ms{flag}")
EOF
```

* **空白與 `-1` 正常值說明**：`results.csv` 中空白或 `-1` 代表該沙盒架構無法量測該指標，屬於正常現象：

  * **Docker 模式**：`host_vcpu_ms`、`vmm_rss_before_kb`、`vmm_rss_kb`、`vmm_hwm_kb` 均為**空白**（此四欄僅適用於 Firecracker VMM 行程）；非 T3 測資的 `progress_mb` 為 **`-1`**。

  * **Firecracker 模式**：所有 cgroup 與 VMM 欄位皆有數值；僅非 T3 測資（或 T3 未印出進度前）的 `progress_mb` 為 **`-1`**。

### 6-3 以試跑實測推算正式實驗所需時間

正式實驗每組需跑 31 次（`run_id=0..30`），且包含 `idle` 與 `cpu` 兩種負載（單種沙盒共 558 次、兩種沙盒合計 1,116 次）：

1. **主要耗時來源**：

   * Docker 每次 `docker run` 容器建立與銷毀本身約需 `0.5～1 秒`，558 次光容器生命週期開銷即需 `5～9 分鐘`。

   * `T4`（`t4_pagecache 512 3`）每次執行需在虛擬磁碟寫入約 `2GB`、讀取 `1.5GB`，在 VMware 巢狀磁碟上單次約需 `5～15 秒`，每組 31 次約需 `3～8 分鐘`。

2. **時間推算公式**：
   $$\text{單種沙盒單種負載耗時} \approx \text{6-2 試跑（REPS=1）總時間} \times 31$$
   （`cpu` 加壓負載因搶核競爭，通常會比 `idle` 再多出約 `1.3～1.8 倍` 時間）。

3. **總時間參考範圍與排程提醒**：兩種沙盒加上 `idle`／`cpu` 兩種負載，全部跑完約需 **1～2 小時以上**。**交付期限為 12/13 結束前**，請務必為 `T4` 與加壓組預留充足的執行時間。

## 階段七：正式執行 30 次完整矩陣（`idle` 與 `cpu` 加壓）

確認試跑完全通過後，依序執行 **Firecracker（空閒 → CPU 加壓）** 與 **Docker（空閒 → CPU 加壓）**（若目前 Firecracker 剛跑完試跑仍開著，直接先跑 Firecracker 可省去一次重開機；確認關閉後再跑 Docker）。每組均會自動先跑 `run_id=0` 暖機，再跑 `run_id=1..30` 正式數據（每種負載共 $9 \times 31 = 279$ 筆，每種沙盒共 $558$ 筆）。

### 7-1 執行 Firecracker 正式實驗（VM 開啟一次跑完全部）

1. 確認**終端機 1** 的 Firecracker（綁定 `CPU 1`）已啟動，且**終端機 2** 已執行 `./boot.sh` 完成開機，同時確認 `docker ps` 無任何容器在執行。

2. 在終端機 2 依序執行 `idle` 與 `cpu` 兩組矩陣（**中途不要關閉或重啟 Firecracker**）：

```bash
# 在 Host（終端機 2：1. Firecracker 空閒負載 idle）
cd ~/ojbench-a
KEY=$(ls ~/fc/*.id_rsa | tail -1)
export FC_SSH="ssh -i $KEY -o StrictHostKeyChecking=no root@172.16.0.2"
./scripts/run_matrix_fallback.sh firecracker idle 30 <T0_ITERS> <T1_FILE_ITERS> results/fc_idle
```

```bash
# 在 Host（終端機 2：2. Firecracker CPU 加壓負載 cpu）
cd ~/ojbench-a
KEY=$(ls ~/fc/*.id_rsa | tail -1)
export FC_SSH="ssh -i $KEY -o StrictHostKeyChecking=no root@172.16.0.2"
# 新版 stress.sh 預設 STRESS_TIMEOUT=0 且內建等待 3 秒，不需額外 sleep
STRESS_CPUS=0,1 STRESS_WORKERS=2 STRESS_TIMEOUT=0 ./scripts/stress.sh start cpu
./scripts/run_matrix_fallback.sh firecracker cpu 30 <T0_ITERS> <T1_FILE_ITERS> results/fc_cpu
./scripts/stress.sh stop
```

> **加壓檢查**：執行 `cpu` 組期間，請另開一個終端機執行 `top` 並按下數字鍵 **`1`**，確認 `Cpu0` 與 `Cpu1` 的使用率皆接近 **100%**。

### 7-2 執行 Docker 正式實驗（必須先關閉 Firecracker）

開始 Docker 實驗前，先在 Guest 執行 `reboot` 關閉 Firecracker，並在 Host 確認行程已結束：

```bash
# 在 Guest
reboot
```

```bash
# 在 Host（1. Docker 空閒負載 idle）
cd ~/ojbench-a
pgrep -x firecracker && echo "請先關閉 Firecracker！" || \
./scripts/run_matrix_fallback.sh docker idle 30 <T0_ITERS> <T1_FILE_ITERS> results/docker_idle
```

```bash
# 在 Host（2. Docker CPU 加壓負載 cpu）
cd ~/ojbench-a
STRESS_CPUS=0,1 STRESS_WORKERS=2 STRESS_TIMEOUT=0 ./scripts/stress.sh start cpu
./scripts/run_matrix_fallback.sh docker cpu 30 <T0_ITERS> <T1_FILE_ITERS> results/docker_cpu
./scripts/stress.sh stop
```

## 階段八：S1 啟動時間與 Guest OS 固定成本

本階段量測 MicroVM 的固定記憶體成本與冷開機時間，所有輸出統一存放在 `results/s1/` 目錄中。

### 8-1 Guest OS 固定成本（開機後閒置 30 秒）

1. 在**終端機 1** 啟動 Firecracker（`sudo rm -f /tmp/firecracker.socket && sudo taskset -c 1 ./firecracker --api-sock /tmp/firecracker.socket`），並在**終端機 2** 執行 `./boot.sh` 開機。

2. 等待開機完成後靜置 30 秒，同時記錄 Host 端 VMM 行程記憶體、Guest 端 OS 記憶體與 Guest 核心版本：

```bash
# 在 Host（終端機 2）
mkdir -p ~/ojbench-a/results/s1
KEY=$(ls ~/fc/*.id_rsa | tail -1)
sleep 30
{
  echo "=== Host VMM Memory (Idle 30s) ==="
  grep -E 'VmRSS|VmHWM' /proc/$(pgrep -x firecracker)/status
  echo "=== Guest Kernel ==="
  ssh -i "$KEY" -o StrictHostKeyChecking=no root@172.16.0.2 "uname -r"
  echo "=== Guest OS Memory (Idle 30s) ==="
  ssh -i "$KEY" -o StrictHostKeyChecking=no root@172.16.0.2 "free -m"
} | tee ~/ojbench-a/results/s1/idle_mem.txt
```

3. 記錄完成後，關閉 Firecracker 準備進行冷開機測速：

```bash
# 在 Guest
reboot
```

### 8-2 Firecracker 冷開機時間（S1，重複 30 次）

確保背景已無正在執行的 Firecracker 行程後，建立並執行 `~/fc/boot_time.sh`。每輪測得 SSH 連線時間後，會透過 `reboot` 正常關機並等待行程完全結束才進入下一輪（避免強制 `pkill -9` 導致每次開機修復 `ext4` 日誌而拖慢時間）：

```bash
# 在 Host
pgrep -x firecracker && echo "請先關閉 Firecracker！" || echo "OK：準備執行冷開機測速"
mkdir -p ~/ojbench-a/results/s1
cd ~/fc
cat << 'EOF' > ~/fc/boot_time.sh
#!/bin/bash
cd ~/fc
SOCK=/tmp/firecracker.socket
KEY=$(ls ~/fc/*.id_rsa | tail -1)
KERNEL="./$(ls vmlinux* | tail -1)"
ROOTFS="./$(ls *.ext4 | tail -1)"
OUT=~/ojbench-a/results/s1/boot_time.csv
echo "run,boot_ms" > "$OUT"

sudo ip link del tap0 2>/dev/null || true
sudo ip tuntap add dev tap0 mode tap user "$(id -u)" group "$(id -g)"
sudo ip addr add 172.16.0.1/30 dev tap0
sudo ip link set dev tap0 up

api() { sudo curl -s -X PUT --unix-socket $SOCK --data "$2" "http://localhost/$1" >/dev/null; }

for i in $(seq 1 30); do
  sudo pkill -9 -x firecracker 2>/dev/null || true
  sudo rm -f $SOCK
  T0=$(date +%s%N)
  sudo taskset -c 1 ./firecracker --api-sock $SOCK >/dev/null 2>&1 &
  while [ ! -S $SOCK ]; do sleep 0.005; done
  api machine-config '{"vcpu_count":1,"mem_size_mib":256}'
  api boot-source "{\"kernel_image_path\":\"$KERNEL\",\"boot_args\":\"console=ttyS0 reboot=k panic=1\"}"
  api drives/rootfs "{\"drive_id\":\"rootfs\",\"path_on_host\":\"$ROOTFS\",\"is_root_device\":true,\"is_read_only\":false}"
  api network-interfaces/net1 '{"iface_id":"net1","guest_mac":"06:00:AC:10:00:02","host_dev_name":"tap0"}'
  sleep 0.015
  api actions '{"action_type":"InstanceStart"}'
  until ssh -o StrictHostKeyChecking=no -o ConnectTimeout=1 -o BatchMode=yes -i "$KEY" root@172.16.0.2 "true" 2>/dev/null; do sleep 0.01; done
  T1=$(date +%s%N)
  MS=$(( (T1-T0)/1000000 ))
  echo "$i,$MS" >> "$OUT"
  echo "Run $i/30: ${MS} ms"

  # 正常關機並等待 Firecracker 行程完全結束再開始下一輪
  ssh -o StrictHostKeyChecking=no -o ConnectTimeout=1 -o BatchMode=yes -i "$KEY" root@172.16.0.2 "reboot" 2>/dev/null || true
  while pgrep -x firecracker >/dev/null; do sleep 0.02; done
done

sudo rm -f $SOCK
EOF

chmod +x ~/fc/boot_time.sh
sudo -v
taskset -c 0 ./boot_time.sh
```

* **Docker 啟動時間對照說明**：**不要執行**舊手冊中的 `docker run --rm oj-test true`（`oj-test` 基於 `scratch` 映像，內部沒有 `true` 執行檔）。Docker 端的啟動時間直接採用 `results/docker_idle/results.csv` 中 `BASE`（`test=t0_cpu, params=0`）那幾列的 `host_wall_ms`，無需另外重跑。

* **報告起訖點差異註明**：Docker 的 `host_wall_ms` 是從下 `docker run` 到容器執行完畢並刪除；Firecracker 的 `boot_ms` 是從啟動 `firecracker` 到 Guest 的 SSH 可以登入（包含 `sshd` 服務啟動的時間）。

## 階段九：資料驗證、環境記錄與打包交付

### 9-1 檢查 4 份正式 CSV 與 S1 數據的列數

每個矩陣輸出目錄的 `results.csv` 應包含 1 列標題 + 279 列數據（共 **280 行**），`boot_time.csv` 應為 **31 行**：

```bash
# 在 Host
cd ~/ojbench-a
wc -l results/docker_idle/results.csv results/docker_cpu/results.csv \
      results/fc_idle/results.csv results/fc_cpu/results.csv \
      results/s1/boot_time.csv
```

### 9-2 產生 `env.txt`（含實際參數與 Guest 環境）並打包成 `.tgz`

產生 `env.txt` 時會透過 SSH 讀取 Guest 的核心版本與閒置記憶體，請先確認 Firecracker 處於開機狀態（若已關閉，請先依 4-2 啟動並開機）：

```bash
# 在 Host（請將下方 <T0_ITERS> 與 <T1_FILE_ITERS> 替換為階段五實際使用的數值）
cd ~/ojbench-a
KEY=$(ls ~/fc/*.id_rsa | tail -1)
FC_SSH="ssh -i $KEY -o StrictHostKeyChecking=no root@172.16.0.2"

{
  echo "=== Benchmark Parameters ==="
  echo "T0_ITERS=<T0_ITERS>"
  echo "T1_FILE_ITERS=<T1_FILE_ITERS>"
  echo "=== Host Kernel ==="
  uname -r
  echo "=== Docker ==="
  docker --version
  docker info 2>/dev/null | grep -E 'Server Version|Cgroup Driver|Cgroup Version'
  echo "=== Firecracker ==="
  ~/fc/firecracker --version
  echo "=== Host CPU ==="
  lscpu | grep -E 'Model name|CPU\(s\):|Virtualization'
  nproc
  cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null || echo "governor: N/A (VM)"
  echo "=== Host Memory & Swap ==="
  free -h
  echo "=== Guest Kernel ==="
  $FC_SSH "uname -r"
  echo "=== Guest Idle Memory ==="
  $FC_SSH "free -m"
} > results/env.txt

tar czf ~/ojbench_results_$(date +%m%d).tgz \
    results/env.txt results/docker_idle results/docker_cpu results/fc_idle results/fc_cpu results/s1
ls -lh ~/ojbench_results_*.tgz
```

完成打包後，在 Guest 執行 `reboot` 安全關閉 Firecracker，並將 `~/ojbench_results_1213.tgz` 複製回 Windows 10 備份，於 **12/13 結束前**交付給組員 A。

## 附錄 A：常見問題排除表

| 狀況 | 可能原因 | 處理方式 |
| :--- | :--- | :--- |
| 執行腳本出現 `$'\r': command not found` | 檔案經過 Windows 編輯或傳輸，換行符號為 `CRLF` | 重新執行階段二的 `sed -i 's/\r$//'` 指令 |
| `T3 200` 導致整台 Guest 斷線或 `ssh` 無法連線 | Guest 閒置記憶體佔用過高（超過 120MB），總記憶體 256MB 不足以吸收 128MB 限制外的核心開銷 | 重啟 Firecracker，在 Guest 內檢查 `free -m` 並關閉非必要常駐服務後重跑 |
| `T3 200` 的 `exit_code` 不是 `137` 或沒有觸發 OOM | cgroup `memory.max` 未套上，或 Host/Guest 仍有 Swap | 檢查 `results.csv` 的 `mem_max` 是否為 `134217728`，並確認 Host 與 Guest 的 `free -m` Swap 皆為 `0` |
| `T4` 執行失敗或出現 `No space left on device` | Firecracker `*.ext4` 尚未擴容至 2GB，或 `/work` 空間不足 600MB | 關閉 Firecracker 後執行階段 4-1 的 `truncate`、`e2fsck` 與 `resize2fs` 指令 |
| `T4` 發生 OOM（`exit_code=137`） | `/work` 被誤掛載為 `tmpfs`（算入不可回收的 shmem） | 確認 Dockerfile 無 `--tmpfs` 參數，且 Guest 內 `df -T /work` 為 `ext4` |
| `raw.log` 裡 `OJRUN` 與 `OJRUN_PROG` 的 `wall_ms` 差距 `>= 20ms` | 用到舊版 `ojrun`（沒有重新編譯，或沒有重新 `scp` 到 Guest） | 確認已替換新版程式碼並執行 `make -B`，重新 `docker build` 或 `scp` 至 Guest `/ojbench/` 後再跑 |
| `cpu` 加壓組跑到一半負載消失，數據變得跟 `idle` 一樣 | `scripts/stress.sh` 預設 `STRESS_TIMEOUT=3600` 秒時間到自動停止 | 啟動時務必加上 `STRESS_TIMEOUT=0` 與 `STRESS_CPUS=0,1 STRESS_WORKERS=2` |
| Firecracker 執行時 `FC_SSH` 報 `Connection refused` | Firecracker 尚未啟動、尚未執行 `./boot.sh`，或 Host 重開機後 `tap0` 網卡消失 | 確認終端機 1 的 Firecracker 正在執行，並執行 `./boot.sh` 重建 `tap0` 與開機 |

## 附錄 B：報告中必須註明的實驗限制

1. **巢狀虛擬化開銷（Nested Virtualization）**：實驗在 Windows 10 的 VMware Ubuntu VM 中執行，Firecracker 屬於第二層虛擬化，其 KVM `VM-Exit` 與 EPT 分頁錯誤處理延遲會高於原生裸機 Linux；同時 VMware 的 vCPU 仍受外層 Windows 排程器影響，數據會帶有背景排程雜訊。

2. **Docker 的 `mem_peak` 包含容器啟動峰值**：Linux cgroup v2 的 `memory.peak` 從容器 cgroup 建立起即開始累計且無法歸零，因此 Docker 的 `mem_peak` 內含 `runc` 初始化容器的記憶體峰值；報告分析時需並列或對照 `BASE`（`t0_cpu 0`）空程式組的基準值說明。

3. **Firecracker 的 `host_cpu_ms` 包含 SSH 與 Guest Kernel 開銷**：Firecracker 的 `host_cpu_ms` 量測自 Host 端整個 VMM 行程的所有執行緒（包含 Guest Linux kernel 排程與 `sshd` 連線處理），計量範圍比 Docker 僅計算容器 cgroup 更大；分析時以 `BASE`（`t0_cpu 0`）空程式組的中位數扣除固定傳輸與系統開銷。

4. **VMware 環境下 `steal_ms` 的量測限制**：VMware 沒有把 steal time 提供給 Ubuntu VM，所以 Docker 端的 `steal_ms` 多半是 0；Firecracker 端能不能量到 steal，以實測為準。

5. **測試矩陣與取樣參數對齊說明**：矩陣邏輯與 A 的 `run_matrix.sh` 相同，T4 取樣改為 2ms。