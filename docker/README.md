# Docker / cgroups v2（組員 B 李亭翰）

| 檔案 | 說明 |
|---|---|
| `Dockerfile` | **正式實驗用**的沙盒映像 `oj-test`：`FROM scratch`，只放 `testcases/build/` 的 6 支靜態執行檔，工作目錄 `/work` 在 overlay 可寫層（磁碟）上，不可掛 tmpfs，T4 才量得到 page cache |
| `ojbench-docker/` | B 最早寫的 Docker 量測工具（`cgwrap` + `run_docker.py`）。全組後來統一改用 A 的 `ojrun`／`run.sh`，這份**沒有用在正式數據**，保留作為 B 的工作紀錄與 cgroup 介面說明 |

正式實驗的容器參數（由 `testcases/scripts/run.sh` 帶入）：

```
docker run --rm --cpus=1 --cpuset-cpus=1 --memory=128m --memory-swap=128m --network none oj-test \
    /ojbench/ojrun --cgroup self --workdir /work ... -- /ojbench/<測資> <參數>
```

建置：

```bash
cd testcases && make -B && make check && cd ..
docker build -f docker/Dockerfile -t oj-test testcases
```
