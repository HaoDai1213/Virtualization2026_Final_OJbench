# Host 干擾（stress-ng）

`stress.sh` 是組員 A 寫的干擾腳本，實體檔案放在 `testcases/scripts/stress.sh`（A 的 `run_matrix.sh` 用相對路徑呼叫它），這裡是指過去的連結。

正式實驗只做 CPU 加壓，兩顆 Host vCPU 都佔滿：

```bash
cd testcases
STRESS_CPUS=0,1 STRESS_WORKERS=2 STRESS_TIMEOUT=0 ./scripts/stress.sh start cpu   # 等同 stress-ng --cpu 2 --taskset 0,1
# ……跑 run_matrix_fallback.sh ……
./scripts/stress.sh stop
```

加壓期間可另開終端機執行 `top` 再按 `1`，確認 Cpu0 與 Cpu1 都接近 100%。
記憶體與 I/O 加壓（`stress.sh start mem|io`）腳本有支援，但本次沒有量測。
