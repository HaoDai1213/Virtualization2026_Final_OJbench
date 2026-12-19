#!/bin/bash
# 在 Host（testcases/ 目錄內，Firecracker 剛開機）：Guest OS 固定成本，閒置 30 秒後記錄
mkdir -p results/s1
KEY=$(ls ~/fc/*.id_rsa | tail -1)
sleep 30
{
  echo "=== Host VMM Memory (Idle 30s) ==="
  grep -E 'VmRSS|VmHWM' /proc/$(pgrep -x firecracker)/status
  echo "=== Guest Kernel ==="
  ssh -i "$KEY" -o StrictHostKeyChecking=no root@172.16.0.2 "uname -r"
  echo "=== Guest OS Memory (Idle 30s) ==="
  ssh -i "$KEY" -o StrictHostKeyChecking=no root@172.16.0.2 "free -m"
} | tee results/s1/idle_mem.txt
