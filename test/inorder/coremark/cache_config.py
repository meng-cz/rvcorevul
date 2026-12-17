#!/usr/bin/env python3
"""Stage a VUL testbench with cache parameters or compare CoreMark runs."""

import subprocess
import sys
from pathlib import Path


DEFAULTS = {
    "L1I_SETS": 32,
    "L1D_SETS": 16,
    "L2_SETS": 64,
    "L1_L2_BEAT_BYTES": 16,
    "L2_MEM_BEAT_BYTES": 16,
    "L1_LOOKUP_CYCLES": 1,
    "L2_LOOKUP_CYCLES": 4,
    "REQUEST_CYCLES": 1,
    "REFILL_CYCLES": 1,
    "MEM_ACCESS_CYCLES": 20,
}


def stage(source, destination, assignments):
    config = DEFAULTS.copy()
    for assignment in assignments:
        name, sep, raw_value = assignment.partition("=")
        if not sep or name not in config:
            raise ValueError(f"unknown cache setting {assignment!r}")
        value = int(raw_value)
        if value <= 0:
            raise ValueError(f"{name} must be positive")
        if name.endswith("_SETS") and value & (value - 1):
            raise ValueError(f"{name} must be a power of two")
        if name.endswith("_BEAT_BYTES") and value not in (8, 16, 32, 64):
            raise ValueError(f"{name} must be 8, 16, 32 or 64")
        if name.endswith("_CYCLES") and value > 0xffffffff:
            raise ValueError(f"{name} exceeds the cycle counter range")
        config[name] = value

    text = Path(source).read_text()
    parameters = "\n".join(f"PARAMETER({name}, {value});" for name, value in config.items())
    text = text.replace("GLOBAL() {", parameters + "\n\nGLOBAL() {", 1)
    output = Path(destination)
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(text)
    print("CACHE_CONFIG " + " ".join(f"{name}={value}" for name, value in config.items()), flush=True)


def parse_record(line):
    return dict(field.split("=", 1) for field in line.split()[1:])


def sweep(make, include_static=False):
    cases = [
        ("uncached", None),
        ("default", {}),
        ("small", {"L1I_SETS": 4, "L1D_SETS": 4, "L2_SETS": 16}),
        ("narrow", {"L1_L2_BEAT_BYTES": 8, "L2_MEM_BEAT_BYTES": 8}),
        ("slow_mem", {"MEM_ACCESS_CYCLES": 40}),
    ]
    if include_static:
        cases.insert(1, ("static", None))
    results = {}
    for name, overrides in cases:
        if overrides is None:
            top = "CoreStatic" if name == "static" else "CoreDynamic"
            args = ["test-coremark", f"COREMARK_TOP=src/inorder/{top}.vul"]
        else:
            config = DEFAULTS.copy()
            config.update(overrides)
            args = ["test-coremark-cache"] + [f"{key}={val}" for key, val in config.items()]
        print(f"Running CoreMark case {name}", flush=True)
        completed = subprocess.run([make, "--no-print-directory", *args], text=True,
                                   stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        print(completed.stdout, end="", flush=True)
        if completed.returncode:
            raise SystemExit(completed.returncode)

        records = completed.stdout.splitlines()
        result = next((parse_record(line) for line in records if line.startswith("COREMARK_SIM_RESULT ")), None)
        if result is None:
            raise ValueError(f"{name} did not report CoreMark completion")
        metrics = {row["level"]: row for row in
                   (parse_record(line) for line in records if line.startswith("CACHE_STATS "))}
        memory = next((parse_record(line) for line in records if line.startswith("CACHE_MEM ")), {})
        results[name] = (result, metrics, memory)
        reference = results["uncached"][0]
        if result["instret"] != reference["instret"] or result["magic"] != reference["magic"]:
            raise ValueError(f"{name} did not match the uncached architectural completion")

    if include_static:
        static = results["static"][0]
        dynamic = results["uncached"][0]
        if int(static["btb_hits"]) or int(dynamic["btb_hits"]) == 0:
            raise ValueError("unexpected BTB activity for static or dynamic prediction")
        if int(static["branch_mispredictions"]) <= int(dynamic["branch_mispredictions"]):
            raise ValueError("dynamic prediction did not reduce CoreMark mispredictions")

    default = results["default"]
    small = results["small"]
    narrow = results["narrow"]
    slow = results["slow_mem"]
    if int(small[1]["L1I"]["misses"]) + int(small[1]["L1D"]["misses"]) <= (
        int(default[1]["L1I"]["misses"]) + int(default[1]["L1D"]["misses"])
    ):
        raise ValueError("the small cache did not increase combined L1 misses")
    if int(narrow[2]["read_beats"]) <= int(default[2]["read_beats"]):
        raise ValueError("the narrow link did not increase memory read beats")
    for name, result in (("narrow", narrow), ("slow_mem", slow)):
        if int(result[0]["cycles"]) <= int(default[0]["cycles"]):
            raise ValueError(f"{name} did not increase simulated cycles")

    print("\nCoreMark comparison")
    print("case            cycles    instret        CPI    mispred   L1I misses   L1D misses   L2 misses   mem read beats")
    for name, (result, metrics, memory) in results.items():
        misses = [metrics.get(level, {}).get("misses", "-") for level in ("L1I", "L1D", "L2")]
        print(f"{name:10} {result['cycles']:>10} {result['instret']:>10} "
              f"{result['cpi']:>10} {result['branch_mispredictions']:>10} "
              f"{misses[0]:>12} {misses[1]:>12} {misses[2]:>11} {memory.get('read_beats', '-'):>16}")


if __name__ == "__main__":
    try:
        mode, *args = sys.argv[1:]
        if mode == "stage":
            stage(args[0], args[1], args[2:])
        elif mode in ("sweep", "perf") and len(args) == 1:
            sweep(args[0], include_static=mode == "perf")
        else:
            raise ValueError("expected stage SOURCE DESTINATION [NAME=VALUE ...] or {sweep,perf} MAKE")
    except (ValueError, IndexError, KeyError) as error:
        raise SystemExit(f"Cache CoreMark: {error}") from error
