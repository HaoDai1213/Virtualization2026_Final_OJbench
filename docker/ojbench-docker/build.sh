#!/usr/bin/env bash
# 編譯 cgwrap 與自測程式，並建置 Docker 映像 ojbench-docker:latest
set -euo pipefail
cd "$(dirname "$0")"
g++ -O2 -static -o image/cgwrap src/cgwrap.cpp
g++ -O2 -static -o bin/demo_bench src/demo_bench.cpp
docker build -t ojbench-docker:latest image
echo
echo "映像建置完成：$(docker images ojbench-docker:latest --format '{{.Repository}}:{{.Tag}} {{.Size}}')"
