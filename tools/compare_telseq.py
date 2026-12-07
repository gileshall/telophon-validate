#!/usr/bin/env python3
"""Compare telophon against stock TelSeq on a validation set.

Inputs:
  --stock DIR      <sample_id>.r100.tsv and <sample_id>.r150.tsv from
                   `telseq -m -k 7 -r 100|150` (one merged row each).
  --targeted DIR   telophon shard tables from a targeted scan.
  --full DIR       telophon shard tables from a `--full` scan of the same
                   samples.
  --metadata TSV   sample_id plus center, pipeline_version and any other
                   grouping columns.

Checks:
  1. Emulation: the full scan's `length_stock` and `length_stock_r150` must
     equal stock TelSeq -r 100 and -r 150 to the 6 significant digits TelSeq
     prints.
  2. Concordance of the targeted estimate with stock TelSeq at -r 100 and
     -r 150, overall and per center and pipeline version.
"""

import argparse
import glob
import os
import sys

import numpy as np
import pandas as pd
import pyarrow as pa
import pyarrow.compute as pc
import pyarrow.parquet as pq

GROUPS = ["center", "pipeline_version"]


def read_stock(path):
    with open(path) as fh:
        lines = [l.rstrip("\n") for l in fh if l.strip()]
    hdr = [i for i, l in enumerate(lines) if l.split("\t")[0] == "ReadGroup"]
    if len(hdr) != 1:
        raise SystemExit(f"{path}: expected one TelSeq header line starting with ReadGroup, got:\n" + "\n".join(lines[:5]))
    cols = lines[hdr[0]].split("\t")
    rows = [l.split("\t") for l in lines[hdr[0] + 1:]]
    if len(rows) != 1 or len(rows[0]) != len(cols):
        raise SystemExit(f"{path}: expected one merged row (telseq -m) with {len(cols)} fields, got {len(rows)} rows")
    r = dict(zip(cols, rows[0]))
    for c in ["Total", "LENGTH_ESTIMATE"]:
        if c not in r:
            raise SystemExit(f"{path}: no {c} column in {cols}")
    return float(r["LENGTH_ESTIMATE"]), int(r["Total"])


def stock_table(d):
    rows = {}
    for f in sorted(glob.glob(os.path.join(d, "*.r100.tsv"))):
        sid = os.path.basename(f)[: -len(".r100.tsv")]
        f150 = os.path.join(d, f"{sid}.r150.tsv")
        if not os.path.exists(f150):
            raise SystemExit(f"{f150} missing")
        l100, t100 = read_stock(f)
        l150, t150 = read_stock(f150)
        if t100 != t150:
            raise SystemExit(f"{sid}: TelSeq Total differs between -r 100 ({t100}) and -r 150 ({t150})")
        rows[sid] = {"stock_r100": l100, "stock_r150": l150, "stock_total": t100}
    if not rows:
        raise SystemExit(f"no <sample_id>.r100.tsv files in {d}")
    return pd.DataFrame.from_dict(rows, orient="index")


def pooled_estimates(d, k):
    files = sorted(glob.glob(os.path.join(d, "*.estimates.parquet")))
    if not files:
        raise SystemExit(f"no estimates tables in {d}")
    parts = []
    for f in files:
        t = pq.read_table(f)
        parts.append(t.filter(pc.and_(pc.equal(t["read_group"], "*"), pc.equal(t["k"], k))))
    est = pa.concat_tables([p for p in parts if p.num_rows] or parts[:1], promote_options="permissive").to_pandas()
    if est.empty:
        raise SystemExit(f"no pooled estimates at k={k} in {d}")
    return est


def sig6(x):
    return float(f"{x:.6g}")


def concordance(x, y):
    """Agreement of y with x on the log scale."""
    from scipy import stats

    m = np.isfinite(x) & np.isfinite(y) & (x > 0) & (y > 0)
    lx, ly = np.log(x[m]), np.log(y[m])
    n = int(m.sum())
    if n < 3:
        return {"n": n}
    slope, intercept = np.polyfit(lx, ly, 1)
    cov = np.cov(lx, ly)[0, 1]
    ccc = 2 * cov / (lx.var(ddof=1) + ly.var(ddof=1) + (lx.mean() - ly.mean()) ** 2)
    ratio = y[m] / x[m]
    return {
        "n": n,
        "pearson_log": stats.pearsonr(lx, ly)[0],
        "spearman": stats.spearmanr(x[m], y[m])[0],
        "lin_ccc_log": ccc,
        "slope_log": slope,
        "median_ratio": float(np.median(ratio)),
        "ratio_iqr": float(np.subtract(*np.percentile(ratio, [75, 25]))),
    }


def fmt(d):
    cols = list(d.columns)
    out = "| " + " | ".join(cols) + " |\n|" + "---|" * len(cols) + "\n"
    for _, r in d.iterrows():
        out += "| " + " | ".join(f"{v:.4g}" if isinstance(v, (float, np.floating)) else str(v) for v in r) + " |\n"
    return out


def plots(df, ref, out):
    import matplotlib

    matplotlib.use("Agg")
    import matplotlib.pyplot as plt

    files = []
    color = next((g for g in GROUPS if g in df and df[g].notna().any()), None)
    groups = sorted(df[color].fillna("NA").astype(str).unique()) if color else ["all"]
    fig, axes = plt.subplots(1, 2, figsize=(12, 5))
    for g in groups:
        m = (df[color].fillna("NA").astype(str) == g) if color else np.ones(len(df), bool)
        x, y = df.loc[m, ref], df.loc[m, "length_targeted"]
        axes[0].scatter(x, y, s=6, label=g)
        mean = np.log(x * y) / 2
        axes[1].scatter(np.exp(mean), np.log(y / x), s=6, label=g)
    lim = [0, np.nanmax(df[[ref, "length_targeted"]].values) * 1.05]
    axes[0].plot(lim, lim, "k--", lw=0.8)
    axes[0].set_xlabel(f"stock TelSeq {ref[-4:]} (kb)")
    axes[0].set_ylabel("telophon targeted (kb)")
    axes[1].axhline(0, color="k", lw=0.8)
    axes[1].set_xlabel("geometric mean (kb)")
    axes[1].set_ylabel("log(targeted / stock)")
    axes[0].legend(markerscale=3, fontsize=7)
    fig.tight_layout()
    fn = f"validation_{ref}.png"
    fig.savefig(os.path.join(out, fn), dpi=120)
    plt.close(fig)
    files.append(fn)
    return files


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--stock", required=True)
    ap.add_argument("--targeted", required=True)
    ap.add_argument("--full", required=True)
    ap.add_argument("--metadata")
    ap.add_argument("--filter", default="primary", choices=["all", "primary"])
    ap.add_argument("--out", required=True)
    args = ap.parse_args()
    os.makedirs(args.out, exist_ok=True)

    stock = stock_table(args.stock)
    tgt = pooled_estimates(args.targeted, 7)
    full = pooled_estimates(args.full, 7)
    t_main = tgt[tgt["filter"] == args.filter].set_index("sample_id")
    t_all = tgt[tgt["filter"] == "all"].set_index("sample_id")
    f_all = full[full["filter"] == "all"].set_index("sample_id")
    if f_all[["length_stock", "length_stock_r150"]].isna().any().any():
        raise SystemExit("full-scan estimates lack length_stock; was the scan run with --full?")
    df = stock.join(t_main["length_targeted"], how="outer")
    df["length_targeted_all"] = t_all["length_targeted"]
    for v in ["length_band_adjusted", "length_repeat_bases"]:
        df[v] = t_main[v]
    df["full_length_stock"] = f_all["length_stock"]
    df["full_length_stock_r150"] = f_all["length_stock_r150"]
    df["full_length_targeted"] = f_all["length_targeted"].reindex(df.index)
    missing = df[df[["stock_r100", "stock_r150", "length_targeted", "full_length_stock", "full_length_stock_r150"]]
                 .isna().any(axis=1)]
    if len(missing):
        raise SystemExit(f"{len(missing)} samples lack a stock, targeted or full result, e.g. {missing.index[0]}:\n"
                         f"{missing.head()}")
    if args.metadata:
        meta = pd.read_csv(args.metadata, sep="\t", dtype={"sample_id": str}).set_index("sample_id")
        df = df.join(meta, how="left")
    df.index.name = "sample_id"
    df.reset_index().to_csv(os.path.join(args.out, "validation_table.tsv"), sep="\t", index=False)

    # 1. Emulation exactness.
    emulation = {}
    for r, col in [(100, "full_length_stock"), (150, "full_length_stock_r150")]:
        exact = df[col].map(sig6) == df[f"stock_r{r}"]
        emulation[r] = (col, exact, (df[col] / df[f"stock_r{r}"] - 1).abs())

    # 2. Concordance.
    conc = []
    for ref in ["stock_r150", "stock_r100"]:
        for est in ["length_targeted", "length_targeted_all", "length_band_adjusted", "length_repeat_bases"]:
            c = concordance(df[ref].values, df[est].values)
            conc.append({"estimate": est, "stock": ref, **c})
    conc = pd.DataFrame(conc)
    by_group = []
    for g in [g for g in GROUPS if g in df]:
        for val, sub in df.groupby(df[g].fillna("NA").astype(str)):
            c = concordance(sub["stock_r150"].values, sub["length_targeted"].values)
            by_group.append({"group": g, "value": val, **c})
    by_group = pd.DataFrame(by_group)
    het = []
    from scipy import stats

    for g in [g for g in GROUPS if g in df]:
        lr = np.log(df["length_targeted"] / df["stock_r150"])
        samples = [v.values for _, v in lr.groupby(df[g].fillna("NA").astype(str)) if len(v) >= 3]
        if len(samples) >= 2:
            h, p = stats.kruskal(*samples)
            het.append({"group": g, "levels": len(samples), "kruskal_h": h, "p": p})
    het = pd.DataFrame(het)
    figs = plots(df, "stock_r150", args.out) + plots(df, "stock_r100", args.out)

    lines = [
        "# telophon vs stock TelSeq",
        "",
        f"Samples: {len(df)}. Targeted estimate: k = 7, filter `{args.filter}`, pooled read groups.",
        "",
        "## 1. Stock emulation (full scan vs telseq -m)",
        "",
    ]
    for r, (col, exact, rel) in emulation.items():
        lines += [f"-r {r}: equal at 6 significant digits: {int(exact.sum())} / {len(df)}. "
                  f"Max relative difference: {rel.max():.3g}.", ""]
        if not exact.all():
            bad = df.loc[~exact, [f"stock_r{r}", col]].head(20)
            lines += ["Mismatches:", "", fmt(bad.reset_index()), ""]
    lines += [
        "## 2. Concordance with stock TelSeq (log scale)",
        "",
        fmt(conc),
        "",
        "### By group (targeted vs stock -r 150)",
        "",
        fmt(by_group) if len(by_group) else "_no metadata groups_\n",
        "",
        "### Heterogeneity of log(targeted / stock -r 150) across groups",
        "",
        fmt(het) if len(het) else "_fewer than two groups with 3+ samples_\n",
        "",
        "## Figures",
        "",
    ] + [f"![{f}]({f})" for f in figs]
    with open(os.path.join(args.out, "VALIDATION.md"), "w") as fh:
        fh.write("\n".join(lines) + "\n")
    print(f"wrote {args.out}", file=sys.stderr)


if __name__ == "__main__":
    main()
