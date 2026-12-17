#!/usr/bin/env python3
"""Time identical workloads, comparing every timed model run against its paired result."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import statistics
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "test/cache"))
from regress import image, validate, require

CONFIGS = ("inorder", "ooo", "inorder-2", "ooo-2")
TIMING = re.compile(r"^TIMING cycles=(\d+) ns=(\d+)$", re.M)


def measure(exe, binary, modes, rounds, tmp):
    single = modes == "M"
    prefix = "OOO_" if single else "CLUSTER_"
    env = {k: v for k, v in os.environ.items() if not k.startswith(("OOO_", "CLUSTER_"))}
    dump = tmp / "dump.bin"
    dump.unlink(missing_ok=True)
    env.update({prefix + "IMAGE": str(binary), prefix + "DUMP": str(dump), "RV_TIMING": "1"})
    result = subprocess.run([exe], env=env, capture_output=True, text=True, timeout=300)
    log = result.stdout
    info = f"{exe}\n{log}{result.stderr}"
    require(result.returncode == 0 and dump.exists(), info)
    ram = dump.read_bytes()
    validate(ram, log, modes, rounds, 0, info, uncached=single)
    expected = sum(2 * n * n for n in range(1, rounds + 1, 16))
    for hart in range(len(modes)):
        pos = 0x10f08 + hart * 64
        require(int.from_bytes(ram[pos:pos+8], "little") == expected, "multiply signature\n" + info)
    matches = TIMING.findall(log)
    require(len(matches) == 1, info)
    cycles, ns = map(int, matches[0])
    require(ns > 0 and cycles > 0, info)
    # The cluster harness reports a zero-based final cycle index, and
    # advances extra clocks for inspect() outside the measured interval.
    report = TIMING.sub("", log).strip()
    count = re.search(r"\bcycles=(\d+)", report)
    require(count and cycles == int(count[1]) + (not single), info)
    return cycles, ns, ram, report


def benchmark(config, args, tmp):
    single = "-" not in config
    modes = "M" if single else "MM"
    binary = image(tmp, args.cross, modes, args.rounds, 0, benchmark=True)
    reference = None
    other = "baseline" if args.baseline_dir else "rtl"
    paths = ("sim", other)
    times = {path: [] for path in paths}
    for trial in range(args.samples + 1):
        # First pair warms each executable and checks its signature. Alternate
        # ordering to avoid consistently giving one path the first run.
        for path in (paths if trial % 2 == 0 else paths[::-1]):
            if path == "baseline":
                exe = args.baseline_dir / config / "sim/test"
            else:
                exe = args.bench_dir / config / path / "test"
            cycles, ns, ram, report = measure(exe, binary, modes, args.rounds, tmp)
            if reference is None:
                reference = cycles, ram, report
            expected, data, summary = reference
            require(cycles == expected, f"{config}/{path} cycles {cycles} != {expected}")
            if ram != data:
                i = next(i for i in range(len(ram)) if ram[i] != data[i])
                raise RuntimeError(f"{config}/{path} RAM[{i:#x}] {ram[i]:#x} != {data[i]:#x}")
            require(report == summary, f"{config}/{path} state mismatch\n{report}\n{summary}")
            if trial:
                times[path].append(ns)
    median = {path: statistics.median(values) for path, values in times.items()}
    khz = {path: cycles * 1e6 / value for path, value in median.items()}
    ratio = median[other] / median["sim"]
    print(f"{config:12} {cycles:8} {khz['sim']:13.2f} {khz[other]:13.2f} {ratio:9.2f}x", flush=True)
    result = dict(cycles=cycles, samples_ns=times, median_ns=median, kcycles_s=khz,
                  image_sha256=hashlib.sha256(binary.read_bytes()).hexdigest(),
                  ram_sha256=hashlib.sha256(ram).hexdigest(), report=report.splitlines())
    result["sim_over_" + other] = ratio
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cross", default="riscv64-unknown-elf-")
    parser.add_argument("--cpu", type=int, help="pin both paths to this logical CPU (Linux)")
    parser.add_argument("--samples", type=int, default=5)
    parser.add_argument("--rounds", type=int, default=256)
    parser.add_argument("--config", choices=CONFIGS, action="append")
    parser.add_argument("--bench-dir", type=Path, default=ROOT / "build/bench")
    parser.add_argument("--baseline-dir", type=Path,
                        help="compare with an earlier simgen build in DIR instead of RTL")
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    if args.samples < 1 or not 1 <= args.rounds <= 1024:
        parser.error("expected positive samples and 1..1024 rounds")
    if args.cpu is not None:
        os.sched_setaffinity(0, {args.cpu})
    results = {}
    if args.baseline_dir:
        if args.baseline_dir.resolve() == args.bench_dir.resolve():
            parser.error("baseline and current build directories must be different")
        print("target         cycles   sim kcyc/s   base kcyc/s   sim/base", flush=True)
    else:
        print("target         cycles   sim kcyc/s    RTL kcyc/s    sim/RTL", flush=True)
    for config in args.config or CONFIGS:
        with tempfile.TemporaryDirectory(prefix="rvbench-") as directory:
            results[config] = benchmark(config, args, Path(directory))
    output = args.output or args.bench_dir / ("comparison.json" if args.baseline_dir else "results.json")
    summary = dict(cpu=args.cpu, rounds=args.rounds, results=results)
    output.write_text(json.dumps(summary, indent=2) + "\n")


if __name__ == "__main__":
    main()
