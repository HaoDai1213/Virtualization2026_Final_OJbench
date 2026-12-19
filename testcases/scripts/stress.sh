#!/usr/bin/env bash
# stress.sh — Host 干擾腳本（stress-ng）。在 Host（Ubuntu VM）上執行，不是在沙盒內。
#
# 用法：
#   scripts/stress.sh start cpu|vm|io     背景啟動干擾，PID 記在 $STRESS_PIDFILE
#   scripts/stress.sh stop                停止
#   scripts/stress.sh status
#
# 對應文件中的指令：
#   cpu : stress-ng --cpu 2 --timeout ...              （Host 有 2 vCPU，開 2 個 worker 佔滿兩核）
#   vm  : stress-ng --vm 2 --vm-bytes 50% --timeout ...
#   io  : stress-ng --hdd 2 --timeout ...
#
# 環境變數：
#   STRESS_WORKERS=2         worker 數（預設 = nproc）
#   STRESS_CPUS=             用 taskset 綁定的核心清單，例如 "0"（不與受測端同核）或 "1"（刻意同核，最壞情況）
#                            不設 = 不綁定（文件預設：兩核都被佔滿）。報告中要寫明用了哪一種。
#   STRESS_TIMEOUT=0         stress-ng 的 --timeout；0 = 不限時，由 stop（或 run_matrix.sh 結束時）停止
#   STRESS_TMP=/var/tmp      io 模式的暫存目錄
#   STRESS_PIDFILE=/tmp/ojbench_stress.pid
set -euo pipefail

PIDFILE="${STRESS_PIDFILE:-/tmp/ojbench_stress.pid}"
WORKERS="${STRESS_WORKERS:-$(nproc)}"
TIMEOUT="${STRESS_TIMEOUT:-0}"

start() {
  local kind="$1" args=()
  command -v stress-ng >/dev/null || { echo "stress-ng not installed (sudo apt install stress-ng)" >&2; exit 1; }
  [[ -f "$PIDFILE" ]] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null && { echo "already running: $(cat "$PIDFILE")" >&2; exit 1; }
  case "$kind" in
    cpu) args=(--cpu "$WORKERS") ;;
    vm)  args=(--vm "$WORKERS" --vm-bytes 50%) ;;
    io)  args=(--hdd "$WORKERS" --temp-path "${STRESS_TMP:-/var/tmp}") ;;
    *) echo "unknown load kind: $kind (cpu|vm|io)" >&2; exit 2 ;;
  esac
  local pre=()
  [[ -n "${STRESS_CPUS:-}" ]] && pre=(taskset -c "$STRESS_CPUS")
  # setsid：讓 stress-ng 與它的 worker 自成一個 process group，stop 時整組結束
  setsid "${pre[@]}" stress-ng "${args[@]}" --timeout "$TIMEOUT" --metrics-brief > /tmp/ojbench_stress.log 2>&1 &
  echo $! > "$PIDFILE"
  sleep "${STRESS_WARMUP:-3}"   # 等負載穩定
  echo "stress-ng $kind started (pid $(cat "$PIDFILE"), workers=$WORKERS, cpus=${STRESS_CPUS:-any})"
}

stop() {
  [[ -f "$PIDFILE" ]] || { echo "not running"; return 0; }
  local pid; pid="$(cat "$PIDFILE")"
  kill -TERM -- "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null || true
  for _ in $(seq 50); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
  kill -KILL -- "-$pid" 2>/dev/null || true
  rm -f "$PIDFILE"
  echo "stress-ng stopped"
}

case "${1:-}" in
  start) start "${2:?need cpu|vm|io}" ;;
  stop) stop ;;
  status) [[ -f "$PIDFILE" ]] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null && echo "running $(cat "$PIDFILE")" || echo "not running" ;;
  *) sed -n '2,8p' "$0" >&2; exit 2 ;;
esac
