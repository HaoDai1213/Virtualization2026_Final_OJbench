# 正式實驗用的 Docker 沙盒映像 oj-test
# 建置（在 repo 根目錄，先 make 好 testcases/build/）：
#   docker build -f docker/Dockerfile -t oj-test testcases
# /work 在容器的 overlay 可寫層（磁碟）上，不可掛 tmpfs，T4 才量得到 page cache。
FROM scratch
COPY build/ /ojbench/
WORKDIR /work
