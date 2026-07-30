#!/usr/bin/env python3
"""go test -bench の生ログと benchstat の csv を1枚の CSV にまとめる。

usage: tocsv.py off.txt on.txt benchstat.csv > malloc_sweep.csv

  - off.txt / on.txt … 各ラウンドの ns/op をすべて含む生ログ
  - benchstat.csv    … 統計的な判定（vs base と p値）の出典

生ログ側からは中央値・平均・最小・変動係数(CV)を出す。
中央値と min を併記しているのは、ノイズは常に「遅い側」に乗るため、
min が最も素の性能に近く、中央値との差がノイズの量を示すから。
"""
import csv
import re
import statistics
import sys

# このツールチェイン（CL 665835）でサイズ特化が効く上限。
# runtime/malloc.go の heapBitsInSpan(size) == size <= gc.MinSizeForMallocHeader
SPECIALIZED_MAX = 512

BENCH_LINE = re.compile(
    r"^Benchmark(\S+?)-\d+\s+\d+\s+([\d.]+) ns/op(?:\s+(\d+) B/op)?(?:\s+(\d+) allocs/op)?"
)
NAME = re.compile(r"^Malloc/scan=(\w+)/size=(\d+)$")


def parse_raw(path):
    """{name: {"ns": [...], "bytes": int, "allocs": int}}"""
    out = {}
    with open(path) as f:
        for line in f:
            m = BENCH_LINE.match(line)
            if not m:
                continue
            name, ns, nbytes, allocs = m.groups()
            rec = out.setdefault(name, {"ns": [], "bytes": "", "allocs": ""})
            rec["ns"].append(float(ns))
            if nbytes:
                rec["bytes"] = int(nbytes)
            if allocs:
                rec["allocs"] = int(allocs)
    return out


def parse_benchstat(path):
    """{name: (vs_base, p)} — sec/op セクションのみを拾う"""
    out = {}
    unit = None
    try:
        f = open(path)
    except OSError:
        return out
    with f:
        for row in csv.reader(f):
            if not row:
                continue
            if row[0] == "" and len(row) > 1:
                unit = row[1] if row[1] else None  # ヘッダ行。ここで単位が切り替わる
                continue
            if unit != "sec/op" or len(row) < 7:
                continue
            name = re.sub(r"-\d+$", "", row[0])
            out[name] = (row[5], row[6])
    return out


def cv(xs):
    """変動係数 (%) — 標本のばらつきの大きさ。小さいほど安定した計測。"""
    if len(xs) < 2:
        return ""
    mean = statistics.fmean(xs)
    if mean == 0:
        return ""
    return round(statistics.stdev(xs) / mean * 100, 2)


def main():
    off_path, on_path, bs_path = sys.argv[1], sys.argv[2], sys.argv[3]
    off, on = parse_raw(off_path), parse_raw(on_path)
    bs = parse_benchstat(bs_path)

    rows = []
    for name in off:
        if name not in on:
            continue
        m = NAME.match(name)
        if not m:
            continue
        scan, size = m.group(1), int(m.group(2))
        o, n = off[name], on[name]
        o_med, n_med = statistics.median(o["ns"]), statistics.median(n["ns"])
        o_min, n_min = min(o["ns"]), min(n["ns"])
        vs, p = bs.get(name, ("", ""))
        rows.append(
            {
                "scan": scan,
                "size_bytes": size,
                "specialized": "yes" if size <= SPECIALIZED_MAX else "no",
                "bytes_per_op": o["bytes"],
                "allocs_per_op": o["allocs"],
                "n": min(len(o["ns"]), len(n["ns"])),
                "off_ns_median": round(o_med, 3),
                "on_ns_median": round(n_med, 3),
                "delta_pct_median": round((n_med - o_med) / o_med * 100, 2),
                "off_ns_min": round(o_min, 3),
                "on_ns_min": round(n_min, 3),
                "delta_pct_min": round((n_min - o_min) / o_min * 100, 2),
                "off_ns_mean": round(statistics.fmean(o["ns"]), 3),
                "on_ns_mean": round(statistics.fmean(n["ns"]), 3),
                "off_cv_pct": cv(o["ns"]),
                "on_cv_pct": cv(n["ns"]),
                "benchstat_vs_base": vs,
                "benchstat_p": p,
            }
        )

    rows.sort(key=lambda r: (r["scan"], r["size_bytes"]))
    w = csv.DictWriter(sys.stdout, fieldnames=list(rows[0].keys()))
    w.writeheader()
    w.writerows(rows)


if __name__ == "__main__":
    main()
