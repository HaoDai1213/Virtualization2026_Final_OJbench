#!/usr/bin/env bash
# run.sh — 共用 runner：啟動沙盒、執行一次測資、把所有數值寫成一行 CSV。
#
# 用法：
#   scripts/run.sh --sandbox docker|firecracker|bare --test <測資> --load <負載標籤> --run-id <N> \
#                  [--out DIR] [--sample-ms N] [--timeout-ms N] -- [測資參數...]
#
# 例：
#   scripts/run.sh --sandbox docker --test t0_cpu --load idle --run-id 1 -- 800000000
#
# 輸出（都在 --out，預設 results/）：
#   results.csv   外部量到的數值（cgroup、Host 端 VMM），一次執行一行；欄位見 README「CSV 欄位」
#   prog.jsonl    測資自己量到的數值（程式輸出的 JSON），與 CSV 分開存
#   raw.log       ojrun 的完整輸出與測資的 stderr，除錯用
#
# 環境變數：
#   通用        PIN_CPU=1                 受測端綁定的 Host 核心（docker --cpuset-cpus / bare taskset）
#               MEM_LIMIT=128             題目記憶體上限（MB）
#   docker      OJ_IMAGE=oj-test          測試 image（B 提供；需含 /ojbench/<測資與 ojrun> 與可寫的 /work，/work 不可是 tmpfs）
#               DOCKER_EXTRA=             額外的 docker run 參數
#   firecracker FC_SSH="ssh ... root@172.16.0.2"   進入 Guest 的指令（必填）
#               FC_PID=                   Firecracker 行程 PID（預設 pgrep -o firecracker）
#               GUEST_CPU_MAX="100000 100000"
#   bare        BARE_WORK=/var/tmp/ojbench-work    工作目錄（需在磁碟上，不要用 tmpfs）
#               需要 root（要在 /sys/fs/cgroup 建 cgroup）
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

SANDBOX="" TEST="" LOAD="idle" RUN_ID="" OUT="${OUT:-$ROOT/results}" SAMPLE_MS="" TIMEOUT_MS="${TIMEOUT_MS:-120000}"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --sandbox) SANDBOX="$2"; shift 2 ;;
    --test) TEST="$2"; shift 2 ;;
    --load) LOAD="$2"; shift 2 ;;
    --run-id) RUN_ID="$2"; shift 2 ;;
    --out) OUT="$2"; shift 2 ;;
    --sample-ms) SAMPLE_MS="$2"; shift 2 ;;
    --timeout-ms) TIMEOUT_MS="$2"; shift 2 ;;
    --) shift; break ;;
    *) echo "run.sh: unknown option $1" >&2; exit 2 ;;
  esac
done
TEST_ARGS=("$@")
[[ -n "$SANDBOX" && -n "$TEST" && -n "$RUN_ID" ]] || { sed -n '2,12p' "$0" >&2; exit 2; }

PIN_CPU="${PIN_CPU:-1}"
MEM_LIMIT="${MEM_LIMIT:-128}"

# CPU 類測資預設不取樣（self 模式下取樣器的 CPU 會算進容器），記憶體類每 10ms 取樣
if [[ -z "$SAMPLE_MS" ]]; then
  case "$TEST" in t0_cpu|t1_syscall) SAMPLE_MS=0 ;; *) SAMPLE_MS=10 ;; esac
fi

# params：參數原樣記錄（不含路徑替換），逗號換成分號以免破壞 CSV
PARAMS="${TEST_ARGS[*]:-}"
PARAMS="${PARAMS//,/;}"

mkdir -p "$OUT"
CSV="$OUT/results.csv"
JSONL="$OUT/prog.jsonl"
RAW="$OUT/raw.log"

COLUMNS=(sandbox test params load run_id wall_ms user_ms sys_ms host_cpu_ms nr_throttled steal_ms
         mem_current mem_peak anon file oom oom_kill exit_code
         host_wall_ms cg_usage_ms ru_user_ms ru_sys_ms ru_maxrss_kb throttled_ms nr_periods
         host_vcpu_ms vmm_rss_before_kb vmm_rss_kb vmm_hwm_kb cpu_busy_ms
         anon_end file_end file_dirty_end shmem_peak s_cur_peak mem_max mem_max_events
         term_signal timeout progress_mb n_samples sample_ms cg_mode pin_cpu timestamp)

now_us() { local t="${EPOCHREALTIME/./}"; echo "$t"; }   # bash ≥ 5

# Firecracker：VMM 所有執行緒、以及 vCPU 執行緒的累計 CPU 時間（ns）
fc_cpu_ns() {
  local pid="$1" all=0 vcpu=0 t ns comm f hz
  hz="$(getconf CLK_TCK)"
  for t in /proc/"$pid"/task/*; do
    if [[ -r "$t/schedstat" ]]; then
      read -r ns _ < "$t/schedstat"
    else
      read -r -a f < "$t/stat"                       # 欄位 14、15 = utime、stime（tick）
      ns=$(( (f[13] + f[14]) * 1000000000 / hz ))
    fi
    comm="$(< "$t/comm")"
    all=$(( all + ns ))
    [[ "$comm" == fc_vcpu* ]] && vcpu=$(( vcpu + ns ))
  done
  echo "$all $vcpu"
}
proc_status_kb() { awk -v k="$2:" '$1==k {print $2}' /proc/"$1"/status 2>/dev/null || echo -1; }

declare -A M=()
OJRUN_COMMON=(--sample-ms "$SAMPLE_MS" --timeout-ms "$TIMEOUT_MS")
HOST_CPU0=""; FCPID=""

case "$SANDBOX" in
  docker)
    CMD=(docker run --rm --network none --cgroupns private
         --cpus=1 --cpuset-cpus="$PIN_CPU"
         --memory="${MEM_LIMIT}m" --memory-swap="${MEM_LIMIT}m"
         ${DOCKER_EXTRA:-} "${OJ_IMAGE:-oj-test}"
         /ojbench/ojrun --cgroup self --workdir /work "${OJRUN_COMMON[@]}" -- "/ojbench/$TEST" "${TEST_ARGS[@]}")
    ;;
  firecracker)
    [[ -n "${FC_SSH:-}" ]] || { echo "run.sh: FC_SSH is required for firecracker" >&2; exit 2; }
    FCPID="${FC_PID:-$(pgrep -o -x firecracker || true)}"
    [[ -n "$FCPID" && -d /proc/$FCPID ]] || { echo "run.sh: firecracker process not found (set FC_PID)" >&2; exit 2; }
    REMOTE=(/ojbench/ojrun --cgroup create --cg-root /sys/fs/cgroup/ojbench --mem-max "${MEM_LIMIT}M"
            --cpu-max "${GUEST_CPU_MAX:-100000 100000}" --workdir /work "${OJRUN_COMMON[@]}"
            -- "/ojbench/$TEST" "${TEST_ARGS[@]}")
    REMOTE_STR="$(printf '%q ' "${REMOTE[@]}")"
    # shellcheck disable=SC2206
    CMD=($FC_SSH "$REMOTE_STR")
    read -r HOST_CPU0 HOST_VCPU0 < <(fc_cpu_ns "$FCPID")
    M[vmm_rss_before_kb]="$(proc_status_kb "$FCPID" VmRSS)"
    ;;
  bare)
    BARE_WORK="${BARE_WORK:-/var/tmp/ojbench-work}"
    mkdir -p "$BARE_WORK"
    CMD=(taskset -c "$PIN_CPU" "$ROOT/build/ojrun" --cgroup create --cg-root /sys/fs/cgroup/ojbench
         --mem-max "${MEM_LIMIT}M" --cpu-max "100000 100000" --workdir "$BARE_WORK" "${OJRUN_COMMON[@]}"
         -- "$ROOT/build/$TEST" "${TEST_ARGS[@]}")
    ;;
  *) echo "run.sh: unknown sandbox $SANDBOX" >&2; exit 2 ;;
esac

TMP="$(mktemp)"; trap 'rm -f "$TMP"' EXIT
T0="$(now_us)"
set +e
"${CMD[@]}" > "$TMP" 2>> "$RAW.stderr"
RC=$?
set -e
T1="$(now_us)"

{
  echo "=== $(date -Is) sandbox=$SANDBOX test=$TEST params=[$PARAMS] load=$LOAD run_id=$RUN_ID rc=$RC"
  cat "$TMP"
} >> "$RAW"

OJLINE="$(grep '^OJRUN ' "$TMP" | tail -n1 || true)"
PROGLINE="$(grep '^OJRUN_PROG ' "$TMP" | tail -n1 | cut -d' ' -f2- || true)"
if [[ -z "$OJLINE" ]]; then
  echo "run.sh: no OJRUN line (rc=$RC); see $RAW and $RAW.stderr" >&2
  M[exit_code]="$RC"
fi
for kv in ${OJLINE#OJRUN }; do M["${kv%%=*}"]="${kv#*=}"; done

M[sandbox]="$SANDBOX"; M[test]="$TEST"; M[params]="\"$PARAMS\""; M[load]="$LOAD"; M[run_id]="$RUN_ID"
M[host_wall_ms]="$(awk -v a="$T0" -v b="$T1" 'BEGIN{printf "%.3f", (b-a)/1000}')"
M[sample_ms]="$SAMPLE_MS"; M[pin_cpu]="$PIN_CPU"; M[timestamp]="$(date +%s)"

# 對應到文件中定義的主要欄位
pick() { local v="${M[$1]:-}"; [[ -z "$v" || "$v" == "-1" || "$v" == "-1.000" ]] && v="${M[$2]:-}"; echo "$v"; }
M[user_ms]="$(pick cg_user_ms ru_user_ms)"
M[sys_ms]="$(pick cg_sys_ms ru_sys_ms)"
M[anon]="${M[s_anon_peak]:-}"
M[file]="${M[s_file_peak]:-}"
M[shmem_peak]="${M[s_shmem_peak]:-}"

if [[ "$SANDBOX" == firecracker ]]; then
  if [[ -d /proc/$FCPID ]]; then
    read -r HOST_CPU1 HOST_VCPU1 < <(fc_cpu_ns "$FCPID")
    M[host_cpu_ms]="$(awk -v a="$HOST_CPU0" -v b="$HOST_CPU1" 'BEGIN{printf "%.3f", (b-a)/1e6}')"
    M[host_vcpu_ms]="$(awk -v a="$HOST_VCPU0" -v b="$HOST_VCPU1" 'BEGIN{printf "%.3f", (b-a)/1e6}')"
    M[vmm_rss_kb]="$(proc_status_kb "$FCPID" VmRSS)"
    M[vmm_hwm_kb]="$(proc_status_kb "$FCPID" VmHWM)"
  fi
else
  M[host_cpu_ms]="${M[cg_usage_ms]:-}"   # 共用 kernel：Host 端看到的就是 cgroup 用量
fi

if [[ ! -s "$CSV" ]]; then (IFS=,; echo "${COLUMNS[*]}") > "$CSV"; fi
ROW=()
for c in "${COLUMNS[@]}"; do ROW+=("${M[$c]:-}"); done
(IFS=,; echo "${ROW[*]}") >> "$CSV"

printf '{"sandbox":"%s","test":"%s","params":"%s","load":"%s","run_id":%s,"prog":%s}\n' \
  "$SANDBOX" "$TEST" "$PARAMS" "$LOAD" "$RUN_ID" "${PROGLINE:-null}" >> "$JSONL"

printf '%-11s %-13s %-28s %-5s #%-3s wall=%sms cpu=%s+%sms host_cpu=%sms peak=%s anon=%s exit=%s\n' \
  "$SANDBOX" "$TEST" "$PARAMS" "$LOAD" "$RUN_ID" "${M[wall_ms]:-?}" "${M[user_ms]:-?}" "${M[sys_ms]:-?}" \
  "${M[host_cpu_ms]:-?}" "${M[mem_peak]:-?}" "${M[anon]:-?}" "${M[exit_code]:-?}"
