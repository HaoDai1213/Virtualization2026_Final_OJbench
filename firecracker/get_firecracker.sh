#!/bin/bash
# 在 Host：下載 Firecracker 執行檔到 ~/fc/（取自官方 getting-started）
# 本實驗使用 Firecracker v1.18.0；要固定版本可設 FC_VERSION=v1.18.0
set -e
mkdir -p ~/fc && cd ~/fc
ARCH="$(uname -m)"
release_url="https://github.com/firecracker-microvm/firecracker/releases"
latest=${FC_VERSION:-$(basename $(curl -fsSLI -o /dev/null -w %{url_effective} ${release_url}/latest))}
curl -L ${release_url}/download/${latest}/firecracker-${latest}-${ARCH}.tgz | tar -xz
mv release-${latest}-${ARCH}/firecracker-${latest}-${ARCH} firecracker
./firecracker --version
