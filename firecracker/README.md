# Firecracker / KVM（組員 C 張皓博）

所有腳本都假設 Firecracker 相關檔案放在 `~/fc/`，Guest IP 固定為 `172.16.0.2`（Host 端 `tap0` 為 `172.16.0.1/30`）。

| 檔案 | 在哪執行 | 說明 |
|---|---|---|
| `get_firecracker.sh` | Host | 下載 Firecracker 執行檔到 `~/fc/`（實驗用 v1.18.0，可設 `FC_VERSION`） |
| `build_rootfs.sh` | Host | 下載官方 CI 的 `vmlinux` 與 Ubuntu rootfs，放入 SSH 金鑰，做成 2GB 的 `ext4` |
| `boot.sh` | Host（終端機 2） | 建 `tap0`，透過 REST API 設定 1 vCPU、256MB、rootfs、網卡後開機。請複製到 `~/fc/boot.sh` |
| `vm_config.json` | — | 與 `boot.sh` 相同設定的 `--config-file` 版本，僅供參考（實驗用的是 `boot.sh` 的 API 方式；檔名需改成自己的 `vmlinux`／`ext4`） |
| `install_tests.sh` | Host | 把 `testcases/build/*` 複製到 Guest 的 `/ojbench/`，並檢查 cgroup v2、磁碟、記憶體 |
| `idle_mem.sh` | Host | S1 前置：開機閒置 30 秒後記錄 VMM RSS 與 Guest `free -m` |
| `boot_time.sh` | Host | S1：冷開機到 SSH 可登入的時間，重複 30 次，輸出到 `~/ojbench-a/results/s1/boot_time.csv`（請先 `ln -s ~/ojbench/testcases ~/ojbench-a`） |
| `collect_env.sh` | Host | 產生 `results/env.txt`（版本、CPU、記憶體、Guest kernel） |

開機方式（兩個終端機）：

```bash
# 終端機 1：Firecracker 整個行程綁 CPU 1，實驗結束前不要關
cd ~/fc && sudo rm -f /tmp/firecracker.socket && sudo taskset -c 1 ./firecracker --api-sock /tmp/firecracker.socket
# 終端機 2
~/fc/boot.sh && sleep 3
```

關機：在 Guest 內執行 `reboot`。

`vmlinux-*`、`*.ext4`、`*.id_rsa` 是大檔或私鑰，已列入 `.gitignore`，不會進 repo。
