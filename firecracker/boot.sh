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
