#!/bin/bash
# 在 Host（testcases/ 目錄內，Firecracker 需開機中）：產生 results/env.txt
# 用法：./collect_env.sh <T0_ITERS> <T1_FILE_ITERS>
KEY=$(ls ~/fc/*.id_rsa | tail -1)
FC_SSH="ssh -i $KEY -o StrictHostKeyChecking=no root@172.16.0.2"
mkdir -p results
{
  echo "=== Benchmark Parameters ==="
  echo "T0_ITERS=$1"
  echo "T1_FILE_ITERS=$2"
  echo "=== Host Kernel ==="; uname -r
  echo "=== Docker ==="; docker --version
  docker info 2>/dev/null | grep -E 'Server Version|Cgroup Driver|Cgroup Version'
  echo "=== Firecracker ==="; ~/fc/firecracker --version
  echo "=== Host CPU ==="; lscpu | grep -E 'Model name|CPU\(s\):|Virtualization'; nproc
  cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null || echo "governor: N/A (VM)"
  echo "=== Host Memory & Swap ==="; free -h
  echo "=== Guest Kernel ==="; $FC_SSH "uname -r"
  echo "=== Guest Idle Memory ==="; $FC_SSH "free -m"
} > results/env.txt
