#!/usr/bin/env python3
"""Compare the reset state and every subsequent clock of each regression."""
import argparse
import os
import re
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SIM = ROOT / "build/ref/sim/test"
SV = ROOT / "build/ref/sv/VCore"


def compare(env, tmp):
    trace = tmp / "cycles"
    clean = {k: v for k, v in env.items() if k not in ("RV_TIMING", "REF_RECORD", "REF_CHECK", "REF_FINAL")}
    ref = subprocess.check_output([SIM], env=dict(clean, REF_RECORD=str(trace)))
    ram = Path(clean["OOO_DUMP"]).read_bytes()
    Path(clean["OOO_DUMP"]).unlink()
    actual = subprocess.run([SV], env=dict(clean, REF_CHECK=str(trace)), capture_output=True)
    if actual.returncode or actual.stdout != ref or Path(clean["OOO_DUMP"]).read_bytes() != ram:
        raise RuntimeError(actual.stderr.decode() + "\n" + ref.decode() + "\n" + actual.stdout.decode())
    if not actual.stderr.startswith(b"MATCH "):
        raise RuntimeError("Missing per-cycle comparison")
    return ref, int(actual.stderr.split()[1])


def clean_env():
    return {k: v for k, v in os.environ.items() if not k.startswith(("REF_", "OOO_", "RV_TIMING"))}


def mixed_program(tmp, cross, stalled):
    sys.path.insert(0, str(ROOT / "test/cache"))
    from regress import image, validate
    rounds = 256 if stalled else 1024
    binary = image(tmp, cross, "M", rounds, 0, benchmark=True)
    dump = tmp / "stress.ram"
    env = dict(clean_env(), OOO_IMAGE=str(binary), OOO_DUMP=str(dump))
    if stalled:
        env.update(REF_IF_STALL="1", OOO_SEED="42", OOO_JITTER="5")
    output, ticks = compare(env, tmp)
    validate(dump.read_bytes(), output.decode(), "M", rounds, 0, output.decode(), uncached=True)
    label = "fetch stalls and data retries" if stalled else "mixed benchmark"
    print(f"PASS {label}, {ticks} cycles")
    return ticks


def coremark(tmp):
    # A FIFO bounds memory and disk usage independently of the run length.
    stream = tmp / "coremark.fifo"
    os.mkfifo(stream)
    env = dict(clean_env(), COREMARK_BIN=str(ROOT / "coremark/build/coremark.bin"))
    writer = subprocess.Popen([SIM], env=dict(env, REF_RECORD=str(stream), OOO_DUMP=str(tmp/"sim.ram")),
                              stdout=subprocess.PIPE)
    try:
        sv = subprocess.run([SV], env=dict(env, REF_CHECK=str(stream), OOO_DUMP=str(tmp/"sv.ram")),
                            capture_output=True, timeout=180)
        if sv.returncode:
            raise RuntimeError(sv.stderr.decode())
        report, _ = writer.communicate(timeout=10)
        strip_time = lambda text: re.sub(rb" wall_seconds=.*? instret=", b" instret=", text)
        if (writer.returncode or strip_time(report) != strip_time(sv.stdout)
                or (tmp/"sim.ram").read_bytes() != (tmp/"sv.ram").read_bytes()):
            raise RuntimeError("CoreMark final state mismatch")
        ticks = int(re.search(rb"MATCH (\d+) cycles", sv.stderr)[1])
        print(f"PASS CoreMark, {ticks} cycles")
        return ticks
    finally:
        if writer.poll() is None:
            writer.kill()
            writer.wait()


def main():
    with tempfile.TemporaryDirectory(prefix="rv-ref-") as directory:
        tmp = Path(directory)
        if "REF_COUNTS" in os.environ:
            # Called as the simulator by the existing architectural checks.
            report, count = compare(os.environ, tmp)
            with open(os.environ["REF_COUNTS"], "a") as log:
                print(count, file=log)
            sys.stdout.buffer.write(report)
            return
        parser = argparse.ArgumentParser(description=__doc__)
        parser.add_argument("--cross", default="riscv64-unknown-elf-")
        parser.add_argument("suites", nargs="*", default=["isa", "gc", "priv", "diff", "mixed", "stalls", "coremark"])
        args = parser.parse_args()
        counts = tmp / "counts"
        extra = []
        counts.touch()
        for suite in args.suites:
            if suite in ("mixed", "stalls", "coremark"):
                extra.append(coremark(tmp) if suite == "coremark" else mixed_program(tmp, args.cross, suite == "stalls"))
                continue
            script, arg = ("test/ooo/check.py", "isatest") if suite == "isa" else (
                "test/inorder/regress.py", args.cross)
            command = [sys.executable, script, str(Path(__file__).resolve())]
            command.extend([suite, arg] if suite == "isa" else [arg, suite])
            subprocess.run(command, cwd=ROOT, env=dict(clean_env(), REF_COUNTS=str(counts)), check=True)
        cycles = extra + [int(x) for x in counts.read_text().splitlines()]
        print(f"PASS {len(cycles)} images, {sum(cycles)} cycles plus reset")


if __name__ == "__main__":
    main()
