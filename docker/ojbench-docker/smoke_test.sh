#!/usr/bin/env bash
# 自我檢查：用 demo_bench 各跑 3 次，確認容器限制正確、cgroup 指標讀得到。
set -euo pipefail
cd "$(dirname "$0")"
OUT=results/smoke.csv
rm -f "$OUT"
R="./run_docker.py --load idle --runs 3 --out $OUT"
$R --test DEMO-cpu   --params "iters=300M" -- ./bin/demo_bench cpu 300
$R --test DEMO-lazy  --params "mb=200"     -- ./bin/demo_bench lazy 200
$R --test DEMO-touch --params "mb=64"      -- ./bin/demo_bench touch 64
$R --test DEMO-touch --params "mb=200"     -- ./bin/demo_bench touch 200
$R --test DEMO-pagecache --params "mb=100" -- ./bin/demo_bench pagecache 100
./run_docker.py --startup --load idle --runs 3 --out results/smoke_s1.csv

python3 - "$OUT" <<'EOF'
import csv, sys
rows = list(csv.DictReader(open(sys.argv[1])))
MB = lambda v: f"{int(v)/2**20:.1f}MB" if v else "-"
print(f"\n{'test':16}{'params':12}{'exit':>5}{'wall_ms':>10}{'user_ms':>9}{'peak':>10}{'anon':>10}{'file':>10}{'oom_kill':>9}")
for r in rows:
    print(f"{r['test']:16}{r['params']:12}{r['exit_code']:>5}{r['wall_ms']:>10}{r['user_ms']:>9}"
          f"{MB(r['mem_peak']):>10}{MB(r['anon']):>10}{MB(r['file']):>10}{r['oom_kill']:>9}")
r0 = rows[0]
print(f"\n限制檢查：cpu.max={r0['cpu_max']}（應為 100000/100000）  memory.max={r0['mem_max']}（應為 134217728）")
print("預期：lazy 不會 OOM；touch 64MB 正常；touch 200MB 被 OOM kill（exit 137、oom_kill>=1）；"
      "pagecache 的 peak 明顯高於 anon 但不會 OOM")
EOF
