#!/bin/bash
cd ~/fc
SOCK=/tmp/firecracker.socket
KEY=$(ls ~/fc/*.id_rsa | tail -1)
KERNEL="./$(ls vmlinux* | tail -1)"
ROOTFS="./$(ls *.ext4 | tail -1)"
OUT=${OUT:-~/ojbench-a/results/s1/boot_time.csv}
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
