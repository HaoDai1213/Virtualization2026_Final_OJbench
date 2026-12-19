#!/usr/bin/env python3
"""B 的 Docker 執行器：每一次 docker run 跑一次受測程式，把 cgroup v2 指標寫成 CSV 的一列。

範例：
  # T4，空閒主機，跑 30 次
  ./run_docker.py --test T4 --params "mb=100" --load idle --runs 30 \
      --out results/docker.csv -- ./bin/t4 100

  # S1 啟動時間（不需要受測程式）
  ./run_docker.py --startup --load idle --runs 30 --out results/docker_s1.csv

只用 Python 標準函式庫。CSV 為附加寫入，每跑完一次就寫一列，中途中斷也不會遺失已跑的資料。
"""
import argparse
import csv
import datetime
import os
import subprocess
import sys
import time

IMAGE = "ojbench-docker:latest"

# A 定義的共用欄位。A 的最終版本若有不同，只需改這兩個清單和 build_row()。
COMMON = ["sandbox", "test", "params", "load", "run_id", "wall_ms", "user_ms", "sys_ms",
          "host_cpu_ms", "nr_throttled", "steal_ms", "mem_current", "mem_peak", "anon", "file",
          "oom", "oom_kill", "exit_code"]
EXTRA = ["throttled_ms", "nr_periods", "cg_user_ms", "cg_sys_ms", "mem_current_end", "anon_end",
         "file_end", "mem_events_max", "maxrss_kb", "signal", "samples", "sample_ms",
         "docker_total_ms", "start_ms", "cpu_max", "mem_max", "timestamp", "prog_output", "error"]


def parse_cg(line):
    kv = {}
    for tok in line[len("@@CG "):].split():
        k, _, v = tok.partition("=")
        kv[k] = v
    return kv


def num(kv, key, scale=1.0, nd=3):
    """取數值並換單位；-1（檔案不存在）或缺值時回傳空字串。"""
    v = kv.get(key)
    if v is None:
        return ""
    try:
        f = float(v)
    except ValueError:
        return v
    if f < 0:
        return ""
    f = f * scale
    return str(int(f)) if scale == 1.0 and f.is_integer() else f"{f:.{nd}f}"


def build_row(a, run_id, kv, total_ms, before_epoch_ms, prog_out, rc, err):
    start_ms = ""
    if "start_epoch_ms" in kv:
        start_ms = f"{float(kv['start_epoch_ms']) - before_epoch_ms:.3f}"
    exit_code = kv.get("exit_code", str(rc))
    oom_kill = num(kv, "ev_oom_kill")
    return {
        "sandbox": "docker",
        "test": a.test,
        "params": a.params,
        "load": a.load,
        "run_id": run_id,
        "wall_ms": num(kv, "wall_ms"),
        "user_ms": num(kv, "user_ms"),
        "sys_ms": num(kv, "sys_ms"),
        "host_cpu_ms": num(kv, "usage_usec", 1e-3),
        "nr_throttled": num(kv, "nr_throttled"),
        "steal_ms": "",  # Docker 共用主機 kernel，沒有 steal time
        "mem_current": num(kv, "mem_current_max"),
        "mem_peak": num(kv, "mem_peak"),
        "anon": num(kv, "anon_max"),
        "file": num(kv, "file_max"),
        "oom": num(kv, "ev_oom"),
        "oom_kill": oom_kill,
        "exit_code": exit_code,
        "throttled_ms": num(kv, "throttled_usec", 1e-3),
        "nr_periods": num(kv, "nr_periods"),
        "cg_user_ms": num(kv, "user_usec", 1e-3),
        "cg_sys_ms": num(kv, "system_usec", 1e-3),
        "mem_current_end": num(kv, "mem_current_end"),
        "anon_end": num(kv, "anon_end"),
        "file_end": num(kv, "file_end"),
        "mem_events_max": num(kv, "ev_max"),
        "maxrss_kb": num(kv, "maxrss_kb"),
        "signal": kv.get("signal", ""),
        "samples": kv.get("samples", ""),
        "sample_ms": kv.get("sample_ms", ""),
        "docker_total_ms": f"{total_ms:.3f}",
        "start_ms": start_ms,
        "cpu_max": kv.get("cpu_max", ""),
        "mem_max": num(kv, "mem_max"),
        "timestamp": datetime.datetime.now().isoformat(timespec="seconds"),
        "prog_output": prog_out,
        "error": err,
    }


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--test", help="測資代號，例如 T0、T4（--startup 時預設 S1）")
    p.add_argument("--params", default="", help="參數描述，原樣寫進 CSV，例如 mb=100")
    p.add_argument("--load", required=True, help="主機負載標籤：idle / cpu / mem / io")
    p.add_argument("--runs", type=int, default=30, help="正式次數，預設 30")
    p.add_argument("--warmup", type=int, default=1, help="暖身次數（不寫入 CSV），預設 1")
    p.add_argument("--out", required=True, help="輸出 CSV（附加寫入）")
    p.add_argument("--startup", action="store_true", help="S1 模式：只量 docker run 啟動時間")
    p.add_argument("--cpus", default="1")
    p.add_argument("--memory", default="128m", help="同時用於 --memory 與 --memory-swap（= 不給 swap）")
    p.add_argument("--cpuset", default="", help="綁核，例如 1；空字串 = 不綁")
    p.add_argument("--sample-ms", type=int, default=10, help="執行中取樣記憶體的間隔；0 = 不取樣")
    p.add_argument("--timeout", type=float, default=120, help="單次執行上限（秒）")
    p.add_argument("--image", default=IMAGE)
    p.add_argument("cmd", nargs=argparse.REMAINDER, help="-- 之後接受測程式路徑與參數")
    a = p.parse_args()

    cmd = a.cmd[1:] if a.cmd[:1] == ["--"] else a.cmd
    if a.startup:
        a.test = a.test or "S1"
        inner, mount = ["/cgwrap", "--noop"], []
    else:
        if not cmd or not a.test:
            p.error("非 --startup 模式需要 --test，以及 -- 之後的受測程式")
        prog = os.path.abspath(cmd[0])
        if not os.path.isfile(prog):
            p.error(f"找不到受測程式：{prog}")
        inner = ["/cgwrap", "/bench/" + os.path.basename(prog)] + cmd[1:]
        mount = ["-v", f"{os.path.dirname(prog)}:/bench:ro"]

    os.makedirs(os.path.dirname(os.path.abspath(a.out)), exist_ok=True)
    new_file = not os.path.exists(a.out) or os.path.getsize(a.out) == 0
    f = open(a.out, "a", newline="")
    w = csv.DictWriter(f, fieldnames=COMMON + EXTRA)
    if new_file:
        w.writeheader()
        f.flush()

    total = a.warmup + a.runs
    for i in range(total):
        warm = i < a.warmup
        run_id = i - a.warmup + 1
        name = f"ojb-{os.getpid()}-{i}"
        docker = ["docker", "run", "--rm", "--name", name, "--cgroupns=private", "--network=none",
                  f"--cpus={a.cpus}", f"--memory={a.memory}", f"--memory-swap={a.memory}",
                  "-e", f"CG_SAMPLE_MS={a.sample_ms}"]
        if a.cpuset:
            docker.append(f"--cpuset-cpus={a.cpuset}")
        docker += mount + [a.image] + inner

        err = ""
        before_epoch = time.time() * 1000
        t0 = time.perf_counter()
        try:
            r = subprocess.run(docker, capture_output=True, text=True, timeout=a.timeout)
            out, stderr, rc = r.stdout, r.stderr, r.returncode
        except subprocess.TimeoutExpired as e:
            subprocess.run(["docker", "kill", name], capture_output=True)
            out = e.stdout.decode() if isinstance(e.stdout, bytes) else (e.stdout or "")
            stderr, rc, err = "", -1, f"timeout>{a.timeout}s"
        total_ms = (time.perf_counter() - t0) * 1000

        lines = out.splitlines()
        cg_lines = [l for l in lines if l.startswith("@@CG ")]
        prog_lines = [l.strip() for l in lines if not l.startswith("@@CG ") and l.strip()]
        kv = parse_cg(cg_lines[-1]) if cg_lines else {}
        if not cg_lines and not err:
            err = "no @@CG line: " + " | ".join(stderr.strip().splitlines()[-3:])
        prog_out = prog_lines[-1] if prog_lines else ""

        tag = "warmup" if warm else f"{run_id}/{a.runs}"
        print(f"[{a.test} {a.params} {a.load}] {tag} exit={kv.get('exit_code', rc)} "
              f"wall={kv.get('wall_ms', '-')}ms peak={kv.get('mem_peak', '-')} "
              f"total={total_ms:.0f}ms {err}", file=sys.stderr)
        if warm:
            continue
        w.writerow(build_row(a, run_id, kv, total_ms, before_epoch, prog_out, rc, err))
        f.flush()
    f.close()


if __name__ == "__main__":
    main()
