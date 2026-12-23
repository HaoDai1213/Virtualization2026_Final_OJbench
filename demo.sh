#!/usr/bin/env bash
# demo.sh — 錄 demo 影片用：跑一次測資，並把 results.csv 的最後一列整理成好讀的結果。
# 量測全部由 testcases/scripts/run.sh 完成，參數與正式實驗相同；本檔只負責呼叫與顯示。
#
# 放在 repo 根目錄（~/ojbench/demo.sh），用法：
#   ./demo.sh docker T0|T3|T4      在 Docker 跑一次
#   ./demo.sh fc     T0|T3|T4      在 Firecracker 跑一次（VM 要先開機）
#   ./demo.sh stress on|off        開／關 Host 加壓（stress-ng 佔滿 2 顆 vCPU）
#   ./demo.sh summary              列出這次 demo 的結果，並和正式 30 次的結果對照
#   ./demo.sh reset                清掉 demo 的紀錄（重錄前用），不會動到正式數據
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$REPO/testcases"
OUT=results/demo
export STRESS_CPUS=0,1 STRESS_WORKERS=2 STRESS_TIMEOUT=0

usage() { sed -n '5,10p' "$REPO/demo.sh"; exit 2; }

show() {
  python3 - "$1" "$OUT/results.csv" "$REPO/results/summary.csv" <<'PY'
import csv, os, sys, unicodedata
mode, path, formal_path = sys.argv[1:4]
TLE_MS = 1200.0                      # T0 標準工作量約 1 秒，demo 的時限設 1.2 秒
MB = 1024 * 1024
G, R, Y, B, N = "\033[1;32m", "\033[1;31m", "\033[1;33m", "\033[1m", "\033[0m"
NAME = {"t0_cpu": "T0 純運算（約 1 秒）", "t3_fill": "T3 寫滿 200MB", "t4_pagecache": "T4 反覆讀寫 512MB 大檔"}

if not os.path.exists(path):
    sys.exit("還沒有 demo 紀錄")
with open(path) as f:
    rows = list(csv.DictReader(f))

num = lambda r, k: float(r.get(k) or -1)
# CSV 第一欄（沙盒名稱）在終端機執行時會空白，所以用其他欄位判斷沙盒
is_fc = lambda r: r["cg_mode"] == "create" or bool(r["vmm_rss_before_kb"])
box = lambda r: "Firecracker" if is_fc(r) else "Docker"
load = lambda r: "加壓" if r["load"] == "cpu" else "空閒"
mb = lambda v: "%.1f MB" % (v / MB)
width = lambda s: sum(2 if unicodedata.east_asian_width(c) in "WF" else 1 for c in s)
pad = lambda s, n: s + " " * max(1, n - width(s))

def verdict(r):
    if r["exit_code"] == "137" or num(r, "oom_kill") > 0:
        return "MLE", R
    if r["exit_code"] != "0":
        return "執行失敗 exit=" + r["exit_code"], R
    if r["test"] == "t0_cpu" and num(r, "cg_usage_ms") > TLE_MS:
        return "TLE", R
    return "通過", G

def last():
    r = rows[-1]
    line = lambda k, v: print("  " + pad(k, 26) + v)
    print()
    print(f"{B}{box(r)}｜{NAME[r['test']]}｜Host {load(r)}{N}")
    print("  " + "-" * 56)
    if r["test"] == "t0_cpu":
        line("CPU time（判 TLE 用）", f"{B}{num(r, 'cg_usage_ms'):.0f} ms{N}   時限 {TLE_MS:.0f} ms")
        line("wall time", f"{num(r, 'wall_ms'):.0f} ms")
        if is_fc(r):
            line("Guest steal time", f"{num(r, 'steal_ms'):.0f} ms")
            line("Host 端 VMM 總 CPU", f"{num(r, 'host_cpu_ms'):.0f} ms")
    else:
        line("cgroup memory.max", mb(num(r, "mem_max")))
        line("memory.peak", mb(num(r, "mem_peak")))
        if r["test"] == "t4_pagecache":
            line("程式用量 anon 峰值", f"{B}{mb(num(r, 'anon'))}{N}")
            line("page cache 峰值", mb(num(r, "file")))
        line("exit code", f"{B}{r['exit_code']}{N}" + ("   137 = 超過上限被終止" if r["exit_code"] == "137" else ""))
        line("OOM kill 紀錄", f"{r['oom_kill']} 次")
    if is_fc(r):
        line("Host 端 VMM RSS", f"{num(r, 'vmm_rss_before_kb')/1024:.0f} -> {num(r, 'vmm_rss_kb')/1024:.0f} MB")
    v, c = verdict(r)
    print("  " + "-" * 56)
    line("判定", f"{c}{v}{N}")
    if r["test"] == "t4_pagecache" and v == "通過" and num(r, "mem_peak") >= num(r, "mem_max"):
        line("若改看 memory.peak", f"{Y}會誤判 MLE{N}")
    print()

def summary():
    with open(formal_path) as f:
        formal = {(x["cond"], x["case"]): x for x in csv.DictReader(f)}
    latest = {}
    for r in rows:
        latest[(is_fc(r), r["test"], r["load"] == "cpu")] = r      # 重跑過的只留最後一次
    head = ["沙盒", "測資", "Host", "指標", "這次", "正式 30 次", "判定"]
    w = [13, 6, 6, 11, 11, 14, 6]
    print("\n" + B + "".join(pad(h, n) for h, n in zip(head, w)) + N)
    print("-" * sum(w))
    for key in sorted(latest, key=lambda k: (k[1], k[2], k[0])):
        r = latest[key]
        f = formal.get((f"{'fc' if is_fc(r) else 'docker'}_{r['load']}", f"{r['test']} {r['params']}"), {})
        if r["test"] == "t0_cpu":
            item, k, fmt = "CPU time", "cg_usage_ms", lambda v: f"{v:.0f} ms"
        else:
            item, k, fmt = "anon", "anon", mb
        v, c = verdict(r)
        if r["test"] == "t3_fill":
            item, now, ref = "exit code", r["exit_code"], f"137 ({f['exit137']}/{f['n']})" if f else "-"
        else:
            now, ref = fmt(num(r, k)), fmt(float(f[k + "_p50"])) if f else "-"
        cells = [box(r), r["test"][:2].upper(), load(r), item, now, ref]
        print("".join(pad(x, n) for x, n in zip(cells, w)) + c + v + N)
    print()

last() if mode == "last" else summary()
PY
}

case "${1:-}" in
  docker|fc)
    case "${2:-}" in
      T0) ARGS=(--test t0_cpu --sample-ms 0);        PARAMS=(594078228) ;;
      T3) ARGS=(--test t3_fill --sample-ms 10);      PARAMS=(200) ;;
      T4) ARGS=(--test t4_pagecache --sample-ms 2);  PARAMS=(512 3) ;;
      *) usage ;;
    esac
    if [[ "$1" == docker ]]; then
      SANDBOX=docker
      if pgrep -x firecracker >/dev/null; then echo "Firecracker 還開著，請先關機再跑 Docker" >&2; exit 1; fi
    else
      SANDBOX=firecracker
      if ! pgrep -x firecracker >/dev/null; then echo "Firecracker 還沒開機" >&2; exit 1; fi
      KEY="$(ls ~/fc/*.id_rsa | tail -1)"
      export FC_SSH="ssh -i $KEY -o StrictHostKeyChecking=no root@172.16.0.2"
    fi
    # 負載標籤依 stress-ng 是否真的在跑決定，不會標錯
    LOAD=idle; [[ "$(./scripts/stress.sh status)" == running* ]] && LOAD=cpu
    ID=1; [[ -f "$OUT/results.csv" ]] && ID="$(wc -l < "$OUT/results.csv")"
    CMD=(./scripts/run.sh --sandbox "$SANDBOX" "${ARGS[@]}" --load "$LOAD" --run-id "$ID" --out "$OUT" -- "${PARAMS[@]}")
    echo "+ ${CMD[*]}"
    taskset -c 0 "${CMD[@]}" >/dev/null
    show last ;;
  stress)
    case "${2:-}" in
      on)  ./scripts/stress.sh start cpu ;;
      off) ./scripts/stress.sh stop ;;
      *) usage ;;
    esac ;;
  summary) show summary ;;
  reset) rm -rf "$OUT"; echo "已清除 demo 紀錄" ;;
  *) usage ;;
esac
