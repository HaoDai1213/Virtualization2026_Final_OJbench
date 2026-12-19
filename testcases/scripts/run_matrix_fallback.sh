#!/bin/bash
set -u

if [ $# -lt 6 ]; then
  echo "用法: $0 <docker|firecracker> <idle|cpu> <REPS> <T0_ITERS> <T1_FILE_ITERS> <OUT_DIR>"
  exit 1
fi

SANDBOX=$1
LOAD=$2
REPS=$3
T0_ITERS=$4
T1_FILE_ITERS=$5
OUT_DIR=$6
START_RUN=${START_RUN:-0}

mkdir -p "$OUT_DIR"

run_case() {
  local TEST=$1
  local SAMPLE_MS=$2
  shift 2
  for r in $(seq "$START_RUN" "$REPS"); do
    echo "[$SANDBOX | $LOAD] $TEST ($*) -> run_id=$r"
    taskset -c 0 ./scripts/run.sh \
      --sandbox "$SANDBOX" \
      --test "$TEST" \
      --load "$LOAD" \
      --run-id "$r" \
      --out "$OUT_DIR" \
      --sample-ms "$SAMPLE_MS" \
      -- "$@"
  done
}

# 1. BASE（空程式基準）
run_case "t0_cpu" 0 0

# 2. T0（純計算）
run_case "t0_cpu" 0 "$T0_ITERS"

# 3. T1（系統呼叫：getpid 與 file）
run_case "t1_syscall" 0 getpid 5000000
run_case "t1_syscall" 0 file "$T1_FILE_ITERS"

# 4. T2（Lazy allocation：僅配置 vs 寫入 64MB）
run_case "t2_lazy" 10 512 0
run_case "t2_lazy" 10 512 64

# 5. T3（記憶體上限與 OOM：100MB 正常 vs 200MB 觸發 MLE）
run_case "t3_fill" 10 100
run_case "t3_fill" 10 200

# 6. T4（Page cache 回收：512MB 讀寫 3 輪）
run_case "t4_pagecache" 2 512 3
