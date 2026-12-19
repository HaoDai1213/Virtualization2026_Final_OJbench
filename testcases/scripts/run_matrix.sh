#!/usr/bin/env bash
# run_matrix.sh — 自動跑完「沙盒 × 測資 × Host 負載 × 重複次數」。
# 每組第 0 次是暖機（run_id=0，分析時另外列出、不算進統計），之後 1..REPS。
#
# 用法（在 Host 上，需 root 才能跑 bare）：
#   SANDBOXES="docker firecracker" LOADS="idle cpu" REPS=30 T0_ITERS=<校準值> scripts/run_matrix.sh
#
# 環境變數：
#   SANDBOXES="docker"         可含 docker firecracker bare
#   LOADS="idle cpu"           idle | cpu | vm | io
#   REPS=30
#   CASES_FILTER=              只跑「測資名 參數」符合此 regex 的組合，例如 't0|t4'
#   OUT=results/<時間戳>
#   T0_ITERS=800000000         調到裸機約 1 秒：先跑 build/t0_cpu 100000000，看 JSON 的 wall_ms 再等比例換算
#   T1_GETPID_ITERS=5000000  T1_FILE_ITERS=50000
#   EXTRA_T3="64 120 140"      「有時間才做」的 T3 MB 數（預設不跑）
#   以及 run.sh 的所有環境變數（PIN_CPU、FC_SSH ...）
#
# 測資清單（CSV 的 test + params 欄）：
#   t0_cpu 0            BASE：空程式，用來扣掉 SSH／容器啟動等固定開銷
#   t0_cpu $T0_ITERS    T0
#   t1_syscall getpid 5000000 / file 50000
#   t2_lazy 512 0 / 512 64
#   t3_fill 100 / 200
#   t4_pagecache 512 3
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SANDBOXES="${SANDBOXES:-docker}"
LOADS="${LOADS:-idle cpu}"
REPS="${REPS:-30}"
OUT="${OUT:-$ROOT/results/$(date +%Y%m%d_%H%M%S)}"
T0_ITERS="${T0_ITERS:-800000000}"
T1_GETPID_ITERS="${T1_GETPID_ITERS:-5000000}"
T1_FILE_ITERS="${T1_FILE_ITERS:-50000}"

# 測資|位置參數
CASES=(
  "t0_cpu|0"
  "t0_cpu|$T0_ITERS"
  "t1_syscall|getpid $T1_GETPID_ITERS"
  "t1_syscall|file $T1_FILE_ITERS"
  "t2_lazy|512 0"
  "t2_lazy|512 64"
  "t3_fill|100"
  "t3_fill|200"
  "t4_pagecache|512 3"
)
for mb in ${EXTRA_T3:-}; do CASES+=("t3_fill|$mb"); done

mkdir -p "$OUT"
cleanup() { "$ROOT/scripts/stress.sh" stop >/dev/null 2>&1 || true; }
trap cleanup EXIT INT TERM

# 實驗環境紀錄，畫圖時的註腳會用到
{
  echo "date=$(date -Is)"
  echo "kernel=$(uname -r)"
  echo "cpu_model=$(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2- | xargs)"
  echo "nproc=$(nproc)"
  echo "mem_total_kb=$(awk '/MemTotal/ {print $2}' /proc/meminfo)"
  echo "hypervisor=$(grep -q hypervisor /proc/cpuinfo && echo yes || echo no)"
  echo "swap=$(swapon --show --noheadings | wc -l)"
  echo "governor=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null || echo n/a)"
  echo "sandboxes=$SANDBOXES loads=$LOADS reps=$REPS t0_iters=$T0_ITERS pin_cpu=${PIN_CPU:-1} stress_cpus=${STRESS_CPUS:-any}"
} > "$OUT/env.txt"
cat "$OUT/env.txt"

if [[ "$(swapon --show --noheadings | wc -l)" -ne 0 ]]; then
  echo "WARNING: Host swap is on (sudo swapoff -a)" >&2
fi

for load in $LOADS; do
  if [[ "$load" != idle ]]; then "$ROOT/scripts/stress.sh" start "$load"; fi
  for c in "${CASES[@]}"; do
    test="${c%%|*}"; args="${c#*|}"
    if [[ -n "${CASES_FILTER:-}" && ! "$test $args" =~ $CASES_FILTER ]]; then continue; fi
    for sb in $SANDBOXES; do
      for ((i = 0; i <= REPS; i++)); do
        # shellcheck disable=SC2086
        "$ROOT/scripts/run.sh" --sandbox "$sb" --test "$test" --load "$load" --run-id "$i" --out "$OUT" -- $args \
          || echo "run failed: $sb $test $args $load #$i" >&2
      done
    done
  done
  if [[ "$load" != idle ]]; then "$ROOT/scripts/stress.sh" stop; fi
done

echo "done -> $OUT/results.csv"
