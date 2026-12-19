#!/usr/bin/env python3
"""從 results/*/results.csv 產生 summary.csv 與 figures/*.png。

用法（repo 根目錄）：python3 results/plot.py
需要：pandas、matplotlib（pip install pandas matplotlib）
只取 run_id 1..30（run_id 0 是暖機），統計量為中位數與 P95。
"""
from pathlib import Path
import pandas as pd
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib import font_manager

HERE = Path(__file__).resolve().parent
FIG = HERE / "figures"
FIG.mkdir(exist_ok=True)

# 中文字型：有哪個用哪個
for name in ["Noto Sans CJK TC", "Microsoft JhengHei", "WenQuanYi Zen Hei", "PingFang TC"]:
    if any(name == f.name for f in font_manager.fontManager.ttflist):
        plt.rcParams["font.family"] = name
        break
plt.rcParams["axes.unicode_minus"] = False

CONDS = [("docker_idle", "Docker 空閒"), ("docker_cpu", "Docker 加壓"),
         ("fc_idle", "FC 空閒"), ("fc_cpu", "FC 加壓")]
COLORS = {"docker_idle": "#4C78A8", "docker_cpu": "#9ECAE9",
          "fc_idle": "#F58518", "fc_cpu": "#FFBF79"}

frames = []
for key, _ in CONDS:
    d = pd.read_csv(HERE / key / "results.csv")
    d = d[d["run_id"] > 0].copy()
    d["cond"] = key
    frames.append(d)
df = pd.concat(frames)
df["case"] = df["test"] + " " + df["params"].astype(str)

# ---- summary.csv ----
metrics = ["cg_usage_ms", "wall_ms", "steal_ms", "host_vcpu_ms", "mem_peak", "anon", "file"]
g = df.groupby(["cond", "case"])
summary = g[metrics].median().add_suffix("_p50").join(g[metrics].quantile(0.95).add_suffix("_p95"))
summary["n"] = g.size()
summary["oom_recorded"] = g["oom_kill"].apply(lambda s: int((s > 0).sum()))
summary["exit137"] = g["exit_code"].apply(lambda s: int((s == 137).sum()))
summary.to_csv(HERE / "summary.csv", float_format="%.3f")


def med(cond, case, col):
    s = df[(df["cond"] == cond) & (df["case"] == case)][col]
    return float(s.median())


def bars(ax, cases, col, labels, scale=1.0):
    w = 0.2
    for i, (key, name) in enumerate(CONDS):
        vals = [med(key, c, col) / scale for c in cases]
        xs = [x + (i - 1.5) * w for x in range(len(cases))]
        b = ax.bar(xs, vals, w, label=name, color=COLORS[key])
        ax.bar_label(b, fmt="%.0f", fontsize=8)
    ax.set_xticks(range(len(cases)), labels)
    ax.spines[["top", "right"]].set_visible(False)


T0 = [c for c in df["case"].unique() if c.startswith("t0_cpu") and c != "t0_cpu 0"][0]

# 圖 1：T0 CPU time 與 steal time
fig, ax = plt.subplots(figsize=(7, 4))
bars(ax, [T0], "cg_usage_ms", ["T0 CPU time"])
for i, (key, _) in enumerate(CONDS):
    ax.text((i - 1.5) * 0.2, 30, f"steal {med(key, T0, 'steal_ms'):.0f}", ha="center", fontsize=8, rotation=90, color="white")
ax.set_ylabel("ms（30 次中位數）")
ax.set_title("圖 1　T0 固定運算量：Host 加壓時 Firecracker CPU time 膨脹")
ax.legend(frameon=False, ncol=4, fontsize=8, loc="lower center", bbox_to_anchor=(0.5, -0.25))
fig.tight_layout(); fig.savefig(FIG / "fig1_t0_cpu_time.png", dpi=200); plt.close(fig)

# 圖 2：T1 syscall vs 小檔 I/O
T1 = ["t1_syscall getpid 5000000", [c for c in df["case"].unique() if c.startswith("t1_syscall file")][0]]
fig, ax = plt.subplots(figsize=(7, 4))
bars(ax, T1, "cg_usage_ms", ["getpid 500 萬次", "小檔讀寫"])
ax.set_ylabel("CPU time ms（中位數）")
ax.set_title("圖 2　T1：syscall 本身不慢，瓶頸在 virtio I/O")
ax.legend(frameon=False, ncol=4, fontsize=8)
fig.tight_layout(); fig.savefig(FIG / "fig2_t1_syscall_io.png", dpi=200); plt.close(fig)

# 圖 3：T4 memory.peak 組成
T4 = [c for c in df["case"].unique() if c.startswith("t4_pagecache")][0]
fig, ax = plt.subplots(figsize=(7, 4))
names = [n for _, n in CONDS]
anon = [med(k, T4, "anon") / 2**20 for k, _ in CONDS]
file = [med(k, T4, "file") / 2**20 for k, _ in CONDS]
ax.barh(names, anon, color="#4C78A8", label="anon（程式本身）")
ax.barh(names, file, left=anon, color="#BAB0AC", label="file（page cache）")
ax.axvline(128, color="#E45756", ls="--", lw=1)
ax.text(129, -0.45, "memory.max 128MB", color="#E45756", fontsize=8)
ax.set_xlabel("MB（記憶體峰值時的組成，中位數）")
ax.set_title("圖 3　T4 大檔讀寫：page cache 把 memory.peak 灌到上限")
ax.legend(frameon=False, fontsize=8, ncol=2, loc="lower center", bbox_to_anchor=(0.5, -0.32))
ax.set_xlim(0, 150)
ax.invert_yaxis(); ax.spines[["top", "right"]].set_visible(False)
fig.tight_layout(); fig.savefig(FIG / "fig3_t4_pagecache.png", dpi=200); plt.close(fig)

# 圖 4：S1 啟動時間
boot = pd.read_csv(HERE / "s1" / "boot_time.csv")["boot_ms"]
docker_base = df[(df["cond"] == "docker_idle") & (df["case"] == "t0_cpu 0")]["host_wall_ms"]
fig, ax = plt.subplots(figsize=(6, 3.2))
b = ax.barh(["Docker（空程式 docker run）", "Firecracker 冷開機到 SSH"],
            [docker_base.median(), boot.median()], color=["#4C78A8", "#F58518"])
ax.bar_label(b, fmt="%.0f ms", fontsize=9)
ax.set_xlim(0, boot.median() * 1.2)
ax.set_xlabel("ms（30 次中位數）")
ax.set_title("圖 4　S1 啟動成本")
ax.spines[["top", "right"]].set_visible(False)
fig.tight_layout(); fig.savefig(FIG / "fig4_s1_startup.png", dpi=200); plt.close(fig)

print("wrote", HERE / "summary.csv", "and", sorted(p.name for p in FIG.glob("*.png")))
