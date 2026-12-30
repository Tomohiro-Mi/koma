#!/usr/bin/env python3
"""Koma の Release 版を反復計測する。比較対象がある場合は交互に測定。

python3 scripts/benchmark-studio.py --baseline /path/to/koma-1.4 > runs.csv
--baseline のビルドと共通テストの追加は一時コピーで行い、比較対象は編集しない。
"""
import argparse
import csv
import os
from pathlib import Path
import re
import shutil
import statistics
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
NAME = "Tests/KomaRenderTests/StudioBenchmarks.swift"
CHECKS = {"open-300": 57600, "structure-300": 57600, "video-instructions-300": 4792,
          "volume-300": 16, "duration-x1000": 57600000}


def invoke(source, build, action, *args):
    proc = subprocess.run(["swift", action, "-c", "release", "-Xswiftc", "-enable-testing",
                           "--scratch-path", build, *args], cwd=source,
                          env={**os.environ, "KOMA_BENCH": "1"}, text=True,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=1800)
    if proc.returncode:
        raise RuntimeError(proc.stdout[-4000:])
    return proc.stdout


def measure(directory, baseline, rounds):
    targets = {"new": (ROOT, os.environ.get("KOMA_BUILD_DIR", str(Path.home() / "Library/Caches/koma-build")) + "-release")}
    if baseline:
        copy = directory / "baseline"
        copy.mkdir()
        shutil.copy2(baseline / "Package.swift", copy)
        for name in ["Sources", "Tests"]:
            shutil.copytree(baseline / name, copy / name)
        common = (ROOT / NAME).read_text().split("extension StudioBenchmarks {")[0]
        (copy / NAME).write_text(common)
        targets["old"] = (copy, directory / "build-1")
    for version, (source, build) in targets.items():
        print("Build", version, file=sys.stderr, flush=True)
        invoke(source, build, "build", "--build-tests")
    for i in range(1, rounds + 1):
        for version in (reversed(targets) if i % 2 else targets):
            print("Edit", i, version, file=sys.stderr, flush=True)
            log = invoke(*targets[version], "test", "--skip-build", "--filter", "StudioBenchmarks.editing")
            (directory / f"edit-{version}-{i}.log").write_text(log)
    for i in range(1, rounds + 1):
        print("Preview", i, file=sys.stderr, flush=True)
        log = invoke(*targets["new"], "test", "--skip-build", "--filter", "StudioBenchmarks.previewThroughput")
        (directory / f"proxy-{i}.log").write_text(log)


def summarize(directory, versions, rounds):
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow(["test", "condition", "round", "milliseconds", "checksum"])
    results = {}

    def emit(test, version, idx, value, checksum=""):
        writer.writerow([test, version, idx, value, checksum])
        results.setdefault((test, version), []).append(float(value))

    for i in range(1, rounds+1):
        for version in versions:
            raw = (directory / f"edit-{version}-{i}.log").read_text()
            data = re.findall(r"Koma: BENCH (\S+) median_ms ([\d.]+) checksum (\d+)", raw)
            if len(data) != len(CHECKS) or {name: int(c) for name, _, c in data} != CHECKS:
                raise ValueError(f"Unexpected results in run {i} ({version})")
            for name, value, checksum in data:
                emit(name, version, i, value, checksum)
        raw = (directory / f"proxy-{i}.log").read_text()
        found = re.search(r"preview-60/4K-to-720 median_ms ([\d.]+) proxy_ms ([\d.]+) create_ms ([\d.]+)", raw)
        if not found:
            raise ValueError(f"Missing preview results in run {i}")
        for label, value in zip(["original", "proxy", "create"], found.groups()):
            emit("preview-60", label, i, value)
    for (test, version), values in results.items():
        print(f"{test} {version} median {statistics.median(values):.3f} ms "
              f"[{min(values):.3f}, {max(values):.3f}]", file=sys.stderr)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, help="Koma 1.4 のソースルート")
    parser.add_argument("--rounds", type=int, default=7)
    args = parser.parse_args()
    if args.rounds <= 0:
        parser.error("--rounds must be positive")
    with tempfile.TemporaryDirectory(prefix="koma-bench-") as folder:
        directory = Path(folder)
        measure(directory, args.baseline, args.rounds)
        summarize(directory, ["old", "new"] if args.baseline else ["new"], args.rounds)


if __name__ == "__main__":
    main()
