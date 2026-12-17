#!/usr/bin/env python3
"""Cycle checks and paired timings for native SV and VUL in-order clusters."""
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
BUILD = ROOT / "build/ref/cache"
sys.path.insert(0, str(ROOT / "test/cache"))
from regress import image, validate, require

TIMING = re.compile(r"^TIMING cycles=(\d+) ns=(\d+)$", re.M)


def clean_env():
    return {k: v for k, v in os.environ.items() if not k.startswith(("CLUSTER_", "REF_", "RV_TIMING"))}


def paths(harts):
    return {"vulsimgen": BUILD / f"sim{harts}/test",
            "sv_verilator": BUILD / f"sv{harts}/VInOrderCluster"}


def verify(dump, report, modes, rounds, probe, bench):
    ram = dump.read_bytes()
    validate(ram, report, modes, rounds, probe, report, uncached=False)
    if bench:
        expected = sum(2*i*i for i in range(1, rounds+1, 16))
        for h in range(len(modes)):
            pos = 0x10f08 + h*64
            require(int.from_bytes(ram[pos:pos+8], "little") == expected, f"bad product hart {h}")
    cycles = int(re.search(r"^cycles=(\d+)", report, re.M)[1])
    return cycles, ram


def compare(tmp, exe, env):
    # Stream the trace to keep the 4-hart, paged run bounded in memory.
    pipe = tmp / "trace"
    os.mkfifo(pipe)
    writer = subprocess.Popen([exe["vulsimgen"]], env=dict(env, REF_RECORD=str(pipe),
                              CLUSTER_DUMP=str(tmp/"sim.ram")), stdout=subprocess.PIPE)
    try:
        sv = subprocess.run([exe["sv_verilator"]], env=dict(env, REF_CHECK=str(pipe),
                            CLUSTER_DUMP=str(tmp/"sv.ram")), capture_output=True, timeout=180)
        require(sv.returncode == 0, sv.stderr.decode() + sv.stdout.decode())
        ref, _ = writer.communicate(timeout=10)
        require(writer.returncode == 0 and ref == sv.stdout, f"report mismatch\n{ref!r}\n{sv.stdout!r}")
        require((tmp/"sim.ram").read_bytes() == (tmp/"sv.ram").read_bytes(), "RAM mismatch")
        count = int(re.search(rb"MATCH (\d+) cycles", sv.stderr)[1])
        return ref.decode(), count
    finally:
        if writer.poll() is None:
            writer.kill()
            writer.wait()
        pipe.unlink()


def check(tmp, args, modes, probe=0, bench=False):
    rounds = args.rounds if bench else 32
    binary = image(tmp, args.cross, modes, rounds, probe, benchmark=bench)
    env = dict(clean_env(), CLUSTER_IMAGE=str(binary))
    report, count = compare(tmp, paths(len(modes)), env)
    cycles, _ = verify(tmp/"sv.ram", report, modes, rounds, probe, bench)
    require(cycles == count, "cycle count mismatch")
    print(f"PASS {modes} rounds={rounds} probe={probe} benchmark={bench} cycles={cycles}", flush=True)
    return cycles


def sha(data):
    return hashlib.sha256(data).hexdigest()


def time_pair(tmp, args, modes):
    exe = paths(len(modes))
    binary = image(tmp, args.cross, modes, args.rounds, 0, benchmark=True)
    dump, state = tmp/"ram", tmp/"state"
    env = dict(clean_env(), CLUSTER_IMAGE=str(binary), CLUSTER_DUMP=str(dump),
               REF_FINAL=str(state), RV_TIMING="1")
    reference = None
    times = {name: [] for name in exe}
    for trial in range(args.samples+1):
        for name in (reversed(exe) if trial % 2 else exe):
            dump.unlink(missing_ok=True)
            state.unlink(missing_ok=True)
            log = subprocess.check_output([exe[name]], env=env, text=True, timeout=120)
            ticks, ns = map(int, TIMING.findall(log)[0])
            report = TIMING.sub("", log).strip()
            cycles, ram = verify(dump, report, modes, args.rounds, 0, True)
            require(ticks == cycles and ns > 0, log)
            snapshot = state.read_bytes()
            actual = (report, ram, snapshot)
            if reference is None:
                reference = actual
            require(actual == reference, f"{modes} {name} run {trial} differs in state, RAM or report")
            if trial:
                times[name].append(ns)
    med = {name: statistics.median(values) for name, values in times.items()}
    khz = {name: cycles*1e6/ns for name, ns in med.items()}
    ratio = med["sv_verilator"]/med["vulsimgen"]
    retired = sum(map(int, re.findall(r"retired=(\d+)", report)))
    print(f"{modes:5} {cycles:9} {retired:9} {khz['vulsimgen']:12.2f} {khz['sv_verilator']:12.2f} {ratio:8.3f}x",
          flush=True)
    return dict(cycles=cycles, instret=retired, samples_ns=times, median_ns=med,
                kcycles_s=khz, sim_over_sv=ratio, image_sha256=sha(binary.read_bytes()),
                ram_sha256=sha(ram), state_sha256=sha(snapshot), report=report.splitlines())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["unit", "check", "speed"])
    parser.add_argument("--harts", choices=[2, 4], type=int, action="append")
    parser.add_argument("--cpu", type=int)
    parser.add_argument("--samples", type=int, default=7)
    parser.add_argument("--rounds", type=int, default=1024)
    parser.add_argument("--cross", default="riscv64-unknown-elf-")
    parser.add_argument("--output", type=Path, default=BUILD/"results.json")
    args = parser.parse_args()
    if args.action == "unit":
        with tempfile.TemporaryDirectory(prefix="cache-unit-") as directory:
            exe = {"vulsimgen": BUILD/"unit-sim/test", "sv_verilator": BUILD/"unit-sv/VCoherentCache"}
            report, count = compare(Path(directory), exe, clean_env())
            print(report.strip())
            print(f"PASS cache ports, coherence, atomics and 4096 randomized updates in {count} cycles")
        return
    if not 1 <= args.rounds <= 1024 or args.samples < 1:
        parser.error("expected 1..1024 rounds and at least one sample")
    if args.cpu is not None and args.action == "speed":
        os.sched_setaffinity(0, {args.cpu})
    results = {}
    cycles = []
    if args.action == "speed":
        print("modes    cycles   instret  sim kcyc/s    SV kcyc/s   sim/SV")
    for n in args.harts or (2, 4):
        mixed = "S" + "U"*(n-1)
        with tempfile.TemporaryDirectory(prefix="cluster-ref-") as directory:
            tmp = Path(directory)
            if args.action == "check":
                for mode in ("M"*n, "S"*n, "U"*n, mixed):
                    cycles.append(check(tmp, args, mode))
                for probe in range(1, 5):
                    cycles.append(check(tmp, args, mixed, probe))
                for mode in ("M"*n, mixed):
                    cycles.append(check(tmp, args, mode, bench=True))
            else:
                for mode in ("M"*n, mixed):
                    results[mode] = time_pair(tmp, args, mode)
    if cycles:
        print(f"PASS {len(cycles)} cluster runs, {sum(cycles)} cycles plus reset")
    else:
        args.output.write_text(json.dumps(dict(cpu=args.cpu, rounds=args.rounds,
                                               results=results), indent=2) + "\n")


if __name__ == "__main__":
    main()
