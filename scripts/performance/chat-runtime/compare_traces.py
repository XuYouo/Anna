#!/usr/bin/env python3
"""Compare two isolated Flutter sources using identical synthetic inputs."""
import argparse
from datetime import date
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tempfile


sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from chat_snapshots import ROOT, freeze_sources, stage_imports


TESTS = ROOT / "ui/test"
FLUTTER = os.environ.get("FLUTTER_BIN") or "flutter"
TRACE = "chat_trace_benchmark.dart"
DISK = "desktop_history_io_benchmark.dart"
BATCH = "chat_tool_batch_benchmark.dart"


def stage_cases(ui):
    cases = ui / "test/benchmarks"
    cases.mkdir(parents=True)
    (ui / "test/chat").mkdir()
    shutil.copyfile(TESTS / "chat/trace_fixture.dart", ui / "test/chat/trace_fixture.dart")
    shutil.copyfile(TESTS / "benchmarks" / DISK, cases / DISK)
    trace = (TESTS / "benchmarks" / TRACE).read_text()
    # The pre-split widget required a no-op callback. Keep its fixture and
    # measurement loop identical, without adding old APIs to production.
    if "chat/timeline/chat_message_list" in stage_imports(ui, trace):
        trace = trace.replace(
            "body: ChatMessageList(",
            "body: ChatMessageList(onBeforeTaskExecute: () async {},",
        )
    (cases / TRACE).write_text(trace)


def measure(ui, name, expected, *options):
    print(f"{ui.parent.name} / {name}", file=sys.stderr, flush=True)
    run = subprocess.run(
        [FLUTTER, "test", "--no-pub", "-r", "expanded", *options, f"test/benchmarks/{name}"],
        cwd=ui, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
    )
    samples = {}
    for line in run.stdout.splitlines():
        if "TRACE_BENCH " in line:
            row = json.loads(line.split("TRACE_BENCH ", 1)[1])
            key = row.pop("case")
            if key in samples:
                raise SystemExit(f"Duplicate measurement for {key}")
            samples[key] = row
    if run.returncode or samples.keys() != expected:
        raise SystemExit(run.stdout)
    return samples


def compare(output, args):
    manifest = freeze_sources(output, args.baseline)
    variants = {"baseline": output / "baseline/ui", "refactored": output / "after/ui"}
    for ui in variants.values():
        stage_cases(ui)
    sdk = json.loads(subprocess.check_output([FLUTTER, "--version", "--machine"], text=True))
    report = {
        "date": date.today().isoformat(),
        "baselineCommit": manifest["baselineCommit"],
        "environment": {
            "os": platform.platform(),
            "flutter": sdk["frameworkVersion"],
            "dart": sdk["dartSdkVersion"],
            "mode": "flutter test, debug, synthetic data",
        },
        "trace": {name: [] for name in variants},
        "disk": {name: [] for name in variants},
    }
    for _ in range(args.runs):
        for name, ui in variants.items():
            report["trace"][name].append(measure(ui, TRACE, {"restore", "insert", "macOS", "android"}))
            report["disk"][name].append(measure(ui, DISK, {"write", "read"}))
    ui = variants["refactored"]
    shutil.copyfile(TESTS / "benchmarks" / BATCH, ui / "test/benchmarks" / BATCH)
    large = measure(ui, TRACE, {"restore", "insert", "macOS", "android"}, "--dart-define=PAIRS=500")
    stress = {k: large[k] for k in ("macOS", "android")}
    stress.update(measure(ui, BATCH, {"batch-macOS", "batch-android"}, "--dart-define=CALLS=8000"))
    report["stress"] = stress
    return report


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", default="HEAD")
    parser.add_argument("--runs", type=int, default=3)
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("--runs must be positive")
    (ROOT / "build").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="trace-compare-", dir=ROOT / "build") as temp:
        print(json.dumps(compare(Path(temp), args), indent=2))
