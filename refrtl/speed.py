#!/usr/bin/env python3
"""Paired measurements with the same bare-metal images and memory model."""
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

from check import ROOT, SIM, SV, clean_env

sys.path.insert(0, str(ROOT / "test/cache"))
from regress import image, validate

MODELS = {"vulsimgen": SIM, "sv_verilator": SV}
TIMING = re.compile(r"^TIMING cycles=(\d+) ns=(\d+)$", re.M)
CM_TIME = re.compile(r" wall_seconds=(\d+)\.(\d{9}) cycles_per_wall_second=\S+")


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def sample(exe, binary, tmp, rounds):
    dump, state = tmp / "ram", tmp / "final"
    for path in (dump, state):
        path.unlink(missing_ok=True)
    env = dict(clean_env(), OOO_DUMP=str(dump), REF_FINAL=str(state), RV_TIMING="1")
    env["OOO_IMAGE" if rounds else "COREMARK_BIN"] = str(binary)
    report = subprocess.check_output([exe], env=env, text=True, timeout=180)
    ram = dump.read_bytes()
    if len(ram) != 131072:
        raise RuntimeError("Incomplete memory dump")
    if rounds:
        validate(ram, report, "M", rounds, 0, report, uncached=True)
        expected = sum(2*i*i for i in range(1, rounds+1, 16))
        if int.from_bytes(ram[0x10f08:0x10f10], "little") != expected:
            raise RuntimeError("Arithmetic signature mismatch")
        cycles, ns = map(int, TIMING.findall(report)[0])
        report = TIMING.sub("", report).strip()
    else:
        match = CM_TIME.search(report)
        if not match or "magic=0x434f52454d41524b" not in report:
            raise RuntimeError(report)
        ns = int(match[1])*10**9 + int(match[2])
        cycles = int(re.search(r"COREMARK_SIM_RESULT cycles=(\d+)", report)[1])
        report = CM_TIME.sub("", report).strip()
    if ns <= 0 or cycles != int(re.search(r"Inorder cycles=(\d+)", report)[1]):
        raise RuntimeError(report)
    return ns, (cycles, report, ram, state.read_bytes())


def benchmark(name, binary, tmp, samples, rounds=0):
    reference = None
    times = {key: [] for key in MODELS}
    for iteration in range(samples + 1):
        for path in (reversed(MODELS) if iteration % 2 else MODELS):
            ns, actual = sample(MODELS[path], binary, tmp, rounds)
            if reference is None:
                reference = actual
            if actual != reference:
                raise RuntimeError(f"{name} {path} run {iteration} differs in cycles, report, RAM or registers")
            if iteration:
                times[path].append(ns)
    cycles, report, ram, state = reference
    median = {key: statistics.median(values) for key, values in times.items()}
    speed = {key: cycles*1e6/ns for key, ns in median.items()}
    ratio = median["sv_verilator"]/median["vulsimgen"]
    print(f"{name:12} {cycles:9} {speed['vulsimgen']:13.2f} {speed['sv_verilator']:13.2f} {ratio:9.3f}x",
          flush=True)
    return dict(cycles=cycles, instret=int(re.search(r"instret=(\d+)", report)[1]), samples_ns=times,
                median_ns=median, kcycles_s=speed, sim_over_sv=ratio, image_sha256=sha256(binary.read_bytes()),
                ram_sha256=sha256(ram), state_sha256=sha256(state))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cpu", type=int)
    parser.add_argument("--samples", type=int, default=7)
    parser.add_argument("--rounds", type=int, default=1024)
    parser.add_argument("--cross", default="riscv64-unknown-elf-")
    parser.add_argument("--output", type=Path, default=ROOT / "build/ref/results.json")
    args = parser.parse_args()
    if args.samples < 1 or not 1 <= args.rounds <= 1024:
        parser.error("expected positive samples and 1..1024 rounds")
    if args.cpu is not None:
        os.sched_setaffinity(0, {args.cpu})
    print("workload        cycles  sim kcycles/s  SV kcycles/s    sim/SV")
    with tempfile.TemporaryDirectory(prefix="rv-speed-") as directory:
        tmp = Path(directory)
        program = image(tmp, args.cross, "M", args.rounds, 0, benchmark=True)
        mixed = benchmark("mixed", program, tmp, args.samples, args.rounds)
        coremark = benchmark("CoreMark", ROOT / "coremark/build/coremark.bin", tmp, args.samples)
    args.output.write_text(json.dumps(dict(cpu=args.cpu, rounds=args.rounds,
                                           mixed=mixed, coremark=coremark), indent=2) + "\n")


if __name__ == "__main__":
    main()
