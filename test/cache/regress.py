#!/usr/bin/env python3
"""Run identical RV64GC binaries on either cluster simulator or Verilator."""
import argparse
import os
from pathlib import Path
import re
import struct
import subprocess
import tempfile


def require(condition, detail):
    if not condition:
        raise RuntimeError(detail)


def image(tmp, cross, modes, rounds, probe, *, benchmark=False):
    elf, binary = tmp / "program.elf", tmp / "program.bin"
    level = 2 if len(set(modes)) > 1 else {"M": 3, "S": 1, "U": 0}[modes[0]]
    subprocess.run([cross+"gcc", "-march=rv64gc", "-mabi=lp64d", "-nostdlib", "-static",
                    "-fno-pic", "-no-pie", "-Wl,--no-relax,--build-id=none,-Ttext=0",
                    *(["-DBENCH"] if benchmark else []),
                    *([f"-DPROBE={probe}"] if probe else []),
                    f"-DCLIENTS={len(modes)}", f"-DLEVEL={level}", f"-DROUNDS={rounds}",
                    Path(__file__).with_name("cluster.S"), "-o", elf], check=True)
    subprocess.run([cross+"objcopy", "-O", "binary", elf, binary], check=True)
    code = binary.read_bytes()
    require(len(code) < 0x4000, "program overlaps data")
    ram = bytearray(128 * 1024)
    ram[:len(code)] = code
    for h, mode in enumerate(modes):
        if mode == "M":
            continue
        root = 0x12000 + h * 0x3000
        def put(addr, pa, flags):
            struct.pack_into("<Q", ram, addr, (pa >> 2) | flags)
        put(root, root+4096, 1)
        put(root+4096, root+8192, 1)
        # S boot page plus RX code, RWX patch, RW data and device pages.
        # Purposely leave the other hart's data VA unmapped.
        user = 16 if mode == "U" else 0
        for vpn, pa, perm in [(0, 0, 0x4b), (2, 0x2000, 0x4b | user),
                              (3, 0x3000, 0xcf | user),
                              (16 if not h else 24, 0x10000, (0x43 if probe == 4 else 0xc7) | user),
                              (25, 0x10000000, 0xc7 | user)]:
            put(root + 8192 + vpn*8, pa, perm)
    binary.write_bytes(ram)
    return binary


def run(sim, tmp, cross, modes, rounds, probe=0):
    program = image(tmp, cross, modes, rounds, probe)
    dump = tmp / "ram.bin"
    dump.unlink(missing_ok=True)
    result = subprocess.run([sim], env=dict(os.environ, CLUSTER_IMAGE=str(program),
                            CLUSTER_DUMP=str(dump)), capture_output=True, text=True, timeout=90)
    info = f"{sim} {modes}\n{result.stdout}{result.stderr}"
    ram = dump.read_bytes() if dump.exists() else b""
    require(result.returncode == 0, info)
    validate(ram, result.stdout, modes, rounds, probe, info)
    if not probe:
        print(f"PASS {sim} {modes} shared totals={len(modes)*rounds} {result.stdout.splitlines()[-1]}", flush=True)
    return ram


def validate(ram, stdout, modes, rounds, probe, info, *, uncached=False):
    def word(off):
        return struct.unpack_from("<Q", ram, 0x10000 + off)[0]
    require(len(ram) == 128 * 1024, "missing or incomplete RAM dump\n" + info)
    clients = len(modes)
    total = clients * rounds
    observed = re.findall(r"hart=(\d+) mode=(\d+) satp=([0-9a-f]+).*?mcause=([0-9a-f]+)", stdout)
    if uncached:
        require(modes == "M" and not probe and re.search(r"^TRAP 5 ", stdout, re.M), info)
    else:
        require(len(observed) == clients, info)
    if probe:
        cause = {1: 5, 2: 7, 3: 7, 4: 15}[probe]
        for h, mode in enumerate(modes):
            addr = 0x10000000 if mode == "M" else 0x19000
            if probe == 4:
                addr = 0x18000 if h else 0x10000
            sig = 0xe00 + 64*h
            got = [word(sig+i) for i in (0, 8, 16)]
            require(got == [0x400 | cause, addr, 0x2000], f"probe={probe} got={got}\n{info}")
        require("io=0 " in stdout and word(0) == 0, info)
        return
    for h, mode in enumerate(modes):
        sig = 0xe00 + 64*h
        want = {"M": 3, "S": 1, "U": 0}[mode]
        satp = 0 if mode == "M" else (8 << 60) | (0x12 + h*3)
        if not uncached:
            require(observed[h] == (str(h), str(want), f"{satp:x}", "0"), info)
        for off, expected, label in [
                (sig, 0x600d+h, "completion"), (sig+24, 0x12345678, "message passing"),
                (sig+32, 42, "remote code patch"), (sig+40, 0xffffffff40000000, "FLW boxing"),
                (sig+48, 2**64-1, "word sign extension"),
                (sig+256, 0xfffffff9fffffff9, "AMOMAXU.W high lane"),
                (192+h*8, rounds, "false sharing"), (2240+h*8, rounds*3, "set conflict")]:
            require(word(off) == expected, f"{label} hart {h}: got {word(off):#x}, want {expected:#x}\n{info}")
    require([word(i) for i in (0, 8, 16, 24)] == [total, total, 0, total], "lost update\n"+info)
    require(sum(word(0xe08+64*h) for h in range(clients)) == total*(total-1)//2, "tickets\n"+info)
    if uncached:
        require("io=2 " in stdout, info)
        return
    stats = {k: int(v) for k, v in re.findall(r"(\w+)=(\d+)", stdout.splitlines()[-1])}
    require(stats["io"] == 2 and stats["sc"] == total + clients and
            all(stats[k] for k in ("I", "D", "miss", "evict", "amo", "inv")), info)
    retries = sum(word(0xe10+64*h) for h in range(clients))
    require(word(128) == 0 and stats["fail"] == retries + int(clients == 2), "SC\n"+info)
    if clients == 2:
        require((word(0xe38), word(0xe78)) in ((1, 1), (1, 0), (0, 1)), "SB + fences\n"+info)
    if clients > 1:
        for trial in range(16):
            base = 0x300 + 64*trial
            pair = (word(base+16), word(base+24))
            context = f"trial={trial} results={pair}\n{info}"
            require((word(base), word(base+8)) == (1, 1), "missing writes "+context)
            if clients == 2:
                require(pair in ((1, 2), (2, 1), (2, 2)), "SB + fences "+context)
                require((word(base+32), word(base+40)) in ((1, 1), (1, 2), (2, 1)), "LB + data "+context)
                require(word(base+56) == 16-trial, "MP release/acquire "+context)
            else:
                # A reader encodes (first,second) as 1 + 2*first + second.
                require(all(1 <= v <= 4 for v in pair) and pair != (3, 3), "IRIW + fences "+context)
        require(stats["contended"] and stats["L2"], info)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("sim")
    parser.add_argument("cross")
    parser.add_argument("harts", type=int, choices=[1, 2, 4])
    parser.add_argument("--rounds", type=int, default=32)
    parser.add_argument("--compare", metavar="SIM", help="run a second model and compare all RAM bytes")
    args = parser.parse_args()
    if not 1 <= args.rounds <= 1024:
        parser.error("--rounds must be between 1 and 1024")
    with tempfile.TemporaryDirectory(prefix="rv-cluster-") as directory:
        cases = [mode * args.harts for mode in "MSU"]
        if args.harts > 1:
            cases.append("S" + "U" * (args.harts - 1))
        tests = [(modes, 0) for modes in cases] + [(cases[-1], p) for p in range(1, 5)]
        for modes, probe in tests:
            params = (Path(directory), args.cross, modes, args.rounds, probe)
            ram = run(args.sim, *params)
            if args.compare:
                other = run(args.compare, *params)
                if ram != other:
                    i = next(i for i in range(len(ram)) if ram[i] != other[i])
                    raise RuntimeError(f"{modes} probe={probe} RAM[{i:#x}]: {ram[i]:#x} != {other[i]:#x}")
        if args.compare:
            print(f"PASS {len(tests)} matching RAM dumps for {args.sim} and {args.compare}")
        print(f"PASS {args.sim} device LR/SC/AMO faults and read-only PTE, virtual mtval, no device access")
