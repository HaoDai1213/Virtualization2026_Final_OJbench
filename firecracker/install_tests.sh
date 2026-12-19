#!/bin/bash
# 在 Host：Firecracker 開機後，把 testcases/build/ 的 6 支靜態執行檔放進 Guest 的 /ojbench/
# 用法：./install_tests.sh [testcases/build 路徑]
set -e
BUILD=${1:-$(dirname "$0")/../testcases/build}
KEY=$(ls ~/fc/*.id_rsa | tail -1)
SSH="ssh -i $KEY -o StrictHostKeyChecking=no root@172.16.0.2"
$SSH "mkdir -p /ojbench /work"
scp -i "$KEY" -o StrictHostKeyChecking=no "$BUILD"/* root@172.16.0.2:/ojbench/
$SSH "chmod +x /ojbench/*; stat -fc %T /sys/fs/cgroup; uname -r; df -h /work; free -m"
