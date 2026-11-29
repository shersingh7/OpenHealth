#!/usr/bin/env python3
"""Benchmark actual file encoders on macOS. No HealthKit, network, or real health data."""
import argparse
import filecmp
import json
from pathlib import Path
import statistics
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
FORMATS = ("JSON", "CSV", "GPX")


def build(root, exe):
    sources = sorted((root / "Core").rglob("*.swift"))
    subprocess.run(["swiftc", "-O", "-whole-module-optimization", "-parse-as-library", *sources,
                    ROOT / "Benchmarks/ExportBench.swift", "-o", exe], check=True)


def compare(fmt, a, b):
    if fmt == "JSON":
        with a.open() as f, b.open() as g:
            same = json.load(f) == json.load(g)
    else:
        same = filecmp.cmp(a, b, shallow=False)
    if not same:
        raise ValueError(f"{fmt}: outputs differ")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, help="original checkout or source snapshot to compare")
    parser.add_argument("--repetitions", type=int, default=5)
    args = parser.parse_args()
    if args.repetitions < 1:
        parser.error("--repetitions must be positive")
    roots = {"before": args.baseline.resolve()} if args.baseline else {}
    roots["current"] = ROOT
    with tempfile.TemporaryDirectory(prefix="openhealth-bench-") as tmp:
        d = Path(tmp)
        for name, root in roots.items():
            build(root, d / name)
        for fmt in FORMATS:
            rows = {name: [] for name in roots}
            for i in range(args.repetitions):
                for name in (list(roots) if i % 2 == 0 else list(reversed(roots))):
                    out = d / f"{name}.{fmt.lower()}"
                    out.unlink(missing_ok=True)  # each run is a fresh artifact, not a replacement
                    record = subprocess.check_output([d / name, fmt, out], text=True).split()
                    if len(record) != 5 or record[0] != fmt:
                        raise ValueError(f"unexpected benchmark record: {record!r}")
                    rows[name].append(tuple(map(int, record[1:])))
                if args.baseline:
                    compare(fmt, d / f"before.{fmt.lower()}", d / f"current.{fmt.lower()}")
            for name, values in rows.items():
                items, ns, rss, size = zip(*values)
                print(f"{name:7} {fmt}: items={items[0]} runs={len(values)} "
                      f"median_ms={statistics.median(ns)/1e6:.2f} "
                      f"median_peak_MiB={statistics.median(rss)/2**20:.2f} bytes={size[0]}", flush=True)
        if args.baseline:
            print("All outputs matched (JSON values; CSV and GPX bytes).")


if __name__ == "__main__":
    main()
