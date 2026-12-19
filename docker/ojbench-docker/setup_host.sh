#!/usr/bin/env bash
# 在 Ubuntu 24.04 主機（VM）上準備 Docker 環境：檢查 kernel / cgroup v2、安裝套件、關閉 swap。
# 用法：bash setup_host.sh   （會用到 sudo）
set -euo pipefail

ok()   { echo "  [OK] $*"; }
fail() { echo "  [失敗] $*"; exit 1; }

echo "== 1. 系統檢查 =="
. /etc/os-release
echo "  OS: $PRETTY_NAME"
kver=$(uname -r)
major=${kver%%.*}; rest=${kver#*.}; minor=${rest%%.*}
if (( major > 5 || (major == 5 && minor >= 19) )); then ok "kernel $kver（>= 5.19，有 memory.peak）"
else fail "kernel $kver 太舊，需要 5.19 以上才有 memory.peak"; fi
fs=$(stat -fc %T /sys/fs/cgroup)
[[ "$fs" == "cgroup2fs" ]] && ok "cgroup v2" || fail "/sys/fs/cgroup 是 $fs，不是 cgroup v2"

echo "== 2. 安裝套件（docker.io、g++、stress-ng、python3）=="
sudo apt-get update -y
sudo apt-get install -y docker.io build-essential stress-ng python3
sudo systemctl enable --now docker
sudo usermod -aG docker "$USER"
ok "已把 $USER 加入 docker 群組（要重新登入或執行 newgrp docker 才生效）"

echo "== 3. 關閉 swap =="
sudo swapoff -a
sudo sed -i.bak -E '/\sswap\s/ s/^([^#])/#\1/' /etc/fstab   # 註解掉 fstab 的 swap，重開機也不會再開
if [[ -z "$(swapon --show)" ]]; then ok "swap 已關閉（fstab 備份在 /etc/fstab.bak）"
else fail "swap 仍在：$(swapon --show)"; fi

echo "== 4. 檢查 Docker =="
sudo docker info --format '  CgroupVersion={{.CgroupVersion}}  CgroupDriver={{.CgroupDriver}}  ServerVersion={{.ServerVersion}}'
if sudo docker info 2>&1 | grep -i "warning"; then
  echo "  ↑ 上面有 WARNING，若提到 swap limit，請把訊息貼給組員討論"
else
  ok "docker info 沒有警告"
fi
echo
echo "完成。接著執行：newgrp docker   然後   bash build.sh"
