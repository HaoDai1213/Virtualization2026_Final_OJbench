#!/bin/bash
# 在 Host，~/fc 目錄內：下載 Guest kernel（vmlinux）與官方 CI 的 Ubuntu rootfs，
# 放入 SSH 金鑰後做成 ext4 映像，並擴容到 2GB（T4 會在 /work 寫 512MB 檔案）。
# 產物 vmlinux-*、*.ext4、*.id_rsa 都是大檔或金鑰，已列入 .gitignore，不進 repo。
set -e
cd ~/fc
ARCH="$(uname -m)"
S3="https://s3.amazonaws.com/spec.ccfc.min"
CI_ARTIFACTS_PREFIX=$(curl -fsSL "$S3?list-type=2&prefix=firecracker-ci/&delimiter=/" \
    | grep -oP "(?<=<Prefix>)firecracker-ci/[0-9]{8}-[^/]+/(?=</Prefix>)" | sort | tail -1)
latest_kernel_key=$(curl -fsSL "$S3?list-type=2&prefix=${CI_ARTIFACTS_PREFIX}${ARCH}/vmlinux-" \
    | grep -oP "(?<=<Key>)(${CI_ARTIFACTS_PREFIX}${ARCH}/vmlinux-[0-9]+\.[0-9]+\.[0-9]{1,3})(?=</Key>)" | sort -V | tail -1)
wget "$S3/${latest_kernel_key}"
latest_ubuntu_key=$(curl -fsSL "$S3?list-type=2&prefix=${CI_ARTIFACTS_PREFIX}${ARCH}/ubuntu-" \
    | grep -oP "(?<=<Key>)(${CI_ARTIFACTS_PREFIX}${ARCH}/ubuntu-[0-9]+\.[0-9]+\.squashfs)(?=</Key>)" | sort -V | tail -1)
ubuntu_version=$(basename $latest_ubuntu_key .squashfs | grep -oE '[0-9]+\.[0-9]+')
wget -O ubuntu-$ubuntu_version.squashfs.upstream "$S3/$latest_ubuntu_key"

# 加入 SSH 金鑰，做成 ext4 映像
unsquashfs ubuntu-$ubuntu_version.squashfs.upstream
ssh-keygen -f id_rsa -N ""
cp -v id_rsa.pub squashfs-root/root/.ssh/authorized_keys
mv -v id_rsa ./ubuntu-$ubuntu_version.id_rsa
sudo chown -R root:root squashfs-root
truncate -s 1G ubuntu-$ubuntu_version.ext4
sudo mkfs.ext4 -d squashfs-root -F ubuntu-$ubuntu_version.ext4
sudo rm -rf squashfs-root

# 擴容到 2GB（Firecracker 必須是關機狀態）
ROOTFS=ubuntu-$ubuntu_version.ext4
sudo truncate -s 2G "$ROOTFS"
sudo e2fsck -fy "$ROOTFS"
sudo resize2fs "$ROOTFS"
ls -lh vmlinux-* *.ext4 *.id_rsa
