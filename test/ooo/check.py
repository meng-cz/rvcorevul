#!/usr/bin/env python3
"""Run the original JSON checkpoints or assembled RV64GC programs."""
import json
import os
from pathlib import Path
import random
import re
import struct
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
BREAK = struct.pack("<I", 0x00100073)


def require(ok, message):
    if not ok:
        raise RuntimeError(message)


def simulate(sim, tmp, code, data=None, seed=0, **timing):
    image, initial, dump = (tmp / name for name in ("code", "data", "dump"))
    image.write_bytes(code)
    env = dict(os.environ, OOO_IMAGE=str(image), OOO_DUMP=str(dump), OOO_SEED=str(seed))
    for key in ("DATA", "TRACE", "LATENCY", "SLOW_FIRST", "BLOCK_WRITES", "JITTER", "READ_LIMIT",
                "PRIV", "IRQ", "IRQ_BEGIN", "IRQ_END"):
        env.pop("OOO_" + key, None)
    env.update({"OOO_" + key.upper(): str(value) for key, value in timing.items()})
    if data is not None:
        initial.write_bytes(data)
        env["OOO_DATA"] = str(initial)
    run = subprocess.run([sim], env=env, text=True, capture_output=True, timeout=20)
    require(run.returncode == 0, run.stdout + run.stderr)
    trap = tuple(map(int, re.search(r"^TRAP (.*)$", run.stdout, re.M)[1].split()))
    x, f = [[int(v, 16) for v in row.split()] for row in re.findall(r"^REG (.*)$", run.stdout, re.M)]
    stats = {key: int(value) for key, value in re.findall(r"(\w+)=(\d+)", run.stdout)}
    return trap, x, f, stats, dump.read_bytes()


def isa(sim, tmp, folder):
    paths = sorted(Path(folder).glob("*.json"))
    require(paths, f"No tests in {folder}")
    for path in paths:
        test = json.loads(path.read_text())
        code = b"".join(struct.pack("<I", int(x, 0)) for x in test["instructions"])
        data = bytearray(128 * 1024)
        for addr, value in test.get("initial_memory", {}).items():
            data[int(addr, 0)] = int(value, 0)
        # A sentinel is an architectural boundary even with two retirements per cycle.
        trap, x, f, stats, memory = simulate(sim, tmp, code + BREAK, data)
        info = f"{path.stem} trap={trap} {stats}"
        require(trap[:3] == (5, len(code), 0x00100073), info)
        require(stats["instret"] == test["expected_instret"], info)
        for key, regs, prefix in [("expected_registers", x, "x"), ("expected_float_registers", f, "f")]:
            for i in range(32):
                name = f"{prefix}{i}"
                expected = int(test[key][name], 0)
                require(regs[i] == expected, f"{info} {name}={regs[i]:#x}, expected {expected:#x}")
        require(trap[4:] == (int(test["expected_fflags"], 0), int(test["expected_frm"], 0)), info)
        for addr, value in test.get("expected_memory", {}).items():
            data[int(addr, 0)] = int(value, 0)
        if data != memory:
            mismatch = next(i for i, (a, b) in enumerate(zip(data, memory)) if a != b)
            raise RuntimeError(f"{info} memory[{mismatch:#x}]={memory[mismatch]}, expected {data[mismatch]}")
    print(f"OOO RV64IMFD JSON PASS {len(paths)}/{len(paths)}")


def assemble(tmp, cross, text, linux=False):
    source, elf, binary = (tmp / name for name in ("test.S", "test.elf", "test.bin"))
    source.write_text(text)
    address = "0x10000" if linux else "0"
    subprocess.run([cross + "gcc", "-march=rv64gc", "-mabi=lp64d", "-nostdlib", "-static",
                    "-fno-pic", "-no-pie", "-Wl,--no-relax,--build-id=none,-Ttext=" + address,
                    *(["-Wl,-Tdata=0x1c000"] if linux else []), source, "-o", elf], check=True)
    subprocess.run([cross + "objcopy", "-O", "binary", elf, binary], check=True)
    return binary.read_bytes()


def directed(sim, tmp, cross, *, inorder=False):
    cases = {
        "window": {8: 29, 9: 8, 18: 30, 19: 240, 21: 240, 10: 80, 22: 57, 23: 240},
        "compressed": {8: 2, 9: 2, 18: 4, 19: 4096, 10: 4224, 11: 2, 12: 2, 13: 2,
                       14: 0, 15: 13, 20: 4, 21: 4096, 22: 4, 23: 0},
        "speculation": {8: 16, 9: 0, 18: 0, 19: 0, 20: 2, 21: 1, 22: 33},
        "atomic": {8: -7, 9: 0, 18: 1, 19: 0, 20: -7, 21: 0, 22: 0, 23: 1, 24: -7},
    }
    for name, expected in cases.items():
        code = assemble(tmp, cross, (HERE / (name + ".S")).read_text())
        for seed in [0, 12345, 0x98765432]:
            trap, x, f, stats, memory = simulate(sim, tmp, code, seed=seed)
            info = f"{name} seed={seed} trap={trap} {stats}"
            require(trap[0] == 5 and x[0] == 0, info)
            for i, value in expected.items():
                require(x[i] == value % (1 << 64), f"{info} x{i}={x[i]:#x} expected {value}")
            if name == "window":
                counters = ("squashed",) if inorder else ("dual_issue", "dual_retire", "bypasses", "squashed", "stale")
                for k in counters:
                    require(stats[k] > 0, f"missing {k} {info}")
                require(int.from_bytes(memory[1024:1032], "little") == 240, info)
            if name == "speculation":
                require((inorder or stats["stale"] > 0) and trap[4:] == (0, 0) and f[2] == 0x4030000000000000, info)
            if name == "compressed":
                require(trap[2] == 0x9002 and f[0] == 4 and f[10] == 2, info)
            if name == "atomic":
                require(x[25] == stats["instret"] - 2 and 0 < x[26] <= stats["cycles"], info)
                if seed:
                    require(stats["retries"] > 0, info)
        print(f"PASS {name} with 3 memory schedules: {stats}")


def atomic_matrix(sim, tmp, cross):
    # The word operations use the upper half of a doubleword. Check the
    # returned old value, the new value and every untouched byte.
    ops = {
        "swap": lambda a,b: b, "add": lambda a,b: a+b, "xor": lambda a,b: a^b,
        "and": lambda a,b: a&b, "or": lambda a,b: a|b, "min": min, "max": max,
        "minu": min, "maxu": max,
    }
    for suffix, bits, addr in [("w", 32, 1028), ("d", 64, 1024)]:
        for name, fn in ops.items():
            code = assemble(tmp, cross, f"""
                .globl _start
            _start:
                li a0, {addr}
                li a1, -13
                li a2, 24
                s{suffix} a1, 0(a0)
                amo{name}.{suffix}.aqrl a3, a2, (a0)
                ebreak
            """)
            trap, x, _, _, mem = simulate(sim, tmp, code, seed=17)
            actual = int.from_bytes(mem[1024:1032], "little")
            expected = fn((1 << bits)-13 if name.endswith("u") else -13, 24) % (1 << bits)
            require(trap[0] == 5 and x[13] == (1 << 64)-13 and actual == expected << (64-bits),
                    f"amo{name}.{suffix}: {trap} x13={x[13]:#x} data={actual:#x}")
    print("PASS 18 AMO.W/D operations")


def division_matrix(sim, tmp, cross):
    # Keep multiple divisions in flight. Include noncanonical upper bits for W.
    cases = [(0, 0), (-19, 0), (19, -3), (-19, 3), (-19, -3),
             (-(1 << 63), -1), (-(1 << 63), 1), (-1, 1 << 63),
             (0x1234567880000000, -1), (0xabcdef01ffffffff, 1 << 32)]
    text = [".globl _start", "_start:", "li t0, 0x10000"]
    checks = []
    for lhs, rhs in cases:
        text += [f"li t1, {lhs}", f"li t2, {rhs}"]
        for bits in (64, 32):
            for signed in (True, False):
                def operand(x):
                    x %= 1 << bits
                    return x - (1 << bits) if signed and x >> (bits - 1) else x

                a, b = operand(lhs), operand(rhs)
                q = -1
                if b:
                    q = abs(a) // abs(b)
                    if (a < 0) != (b < 0):
                        q = -q
                suffix = ("" if signed else "u") + ("w" if bits == 32 else "")
                text += [f"div{suffix} a0, t1, t2", f"rem{suffix} a1, t1, t2"]
                for reg, op, value in [(0, "div", q), (1, "rem", a - q*b)]:
                    # All RV64 word results, including DIVUW/REMUW, sign extend.
                    value %= 1 << bits
                    if value >> (bits - 1):
                        value -= 1 << bits
                    text.append(f"sd a{reg}, {8*len(checks)}(t0)")
                    checks.append((f"{op}{suffix} {lhs}, {rhs}", value))
    text.append("ebreak")
    code = assemble(tmp, cross, "\n".join(text) + "\n")
    trap, _, _, _, memory = simulate(sim, tmp, code, seed=23)
    require(trap[0] == 5, f"division matrix {trap}")
    for i, (insn, expected) in enumerate(checks):
        actual, = struct.unpack_from("<q", memory, 0x10000 + 8*i)
        require(actual == expected, f"{insn} got {actual}, expected {expected}")
    print(f"PASS {len(checks)} DIV/REM results")


def precise(sim, tmp, cross):
    cases = [(".word 0xffffffff", 1, 0xffffffff), ("ld t0,3(zero)", 3, 3),
             ("sw t0,2(zero)", 4, 2), ("ecall", 6, 0), (".half 0", 1, 0),
             ("csrw cycle,t0", 1, 0xc0029073), ("csrr t0,0x999", 1, 0x999022f3)]
    for insn, cause, value in cases:
        code = assemble(tmp, cross, f"""
            .option norvc
            .globl _start
        _start:
            li t0, 7
            div t1, t0, t0
            {insn}
            li t0, 13
            sd t0, 1024(zero)
            ebreak
        """)
        trap, x, _, stats, mem = simulate(sim, tmp, code)
        require(trap[:2] == (cause, 8) and trap[3] == value and stats["instret"] == 2 and
                x[5:7] == [7, 1] and not any(mem[1024:1032]), f"{insn} {trap} {stats}")
    # Update the immediate of an already fetched instruction and refetch.
    code = assemble(tmp, cross, """
        .option norvc
        .globl _start
    _start:
        li t0, 0x00900513
        sw t0, 16(zero)
        fence.i
        li a0, 1
        ebreak
    """)
    trap, x, _, _, _ = simulate(sim, tmp, code)
    require(trap[0] == 5 and x[10] == 9, f"FENCE.I {trap} a0={x[10]}")
    print("PASS precise faults, ECALL, EBREAK and FENCE.I")


def encodings(sim, tmp, cross):
    # This implementation traps on reserved encodings. Put each in the
    # second lane after a compressed instruction, with a younger store.
    reserved = [
        0x2001,  # C.ADDIW x0
        0x6101,  # C.ADDI16SP with zero immediate
        0x4002, 0x6002, 0x8002,  # C.LWSP/C.LDSP rd=x0, C.JR x0
        0x0200151b, 0x0200551b,  # SLLIW/SRLIW with shamt[5]
        0x0200153b,  # no MULHW
        0x1010352f, 0x1000152f,  # LR.D with rs2 != 0, invalid LR width
        0x00005553, 0x58100553,  # FADD.S rm=5, FSQRT.S rs2 != 0
        0x302000f3, 0x120000f3, 0x00004073,  # malformed SYSTEM
    ]
    for raw in reserved:
        insn = struct.pack("<I" if raw & 3 == 3 else "<H", raw)
        code = struct.pack("<H", 0x451d) + insn + struct.pack("<I", 0x40a03023) + BREAK
        trap, x, _, stats, _ = simulate(sim, tmp, code)
        require(trap[:4] == (1, 2, raw, raw) and x[10] == 7 and stats["instret"] == 1
                and not stats["reads"] and not stats["writes"], (hex(raw), trap, x, stats))

    # HINTs retire. Reserved rd/rs1 fields in FENCE and FENCE.I are
    # ignored. JALR uses the old rs1, clears bit 0 and links to pc+4.
    code = assemble(tmp, cross, """
        .option norvc
        .globl _start
    _start:
        li a0,23
        .half 0x0005
        .half 0x4005
        .word 0x0ff5050f
        .word 0xfff5150f
        jalr a0,0(a0)
        .half 0
        addi a1,a0,1
        ebreak
    """)
    trap, x, _, stats, _ = simulate(sim, tmp, code)
    require(trap[:2] == (5, 26) and x[10:12] == [20, 21] and stats["instret"] == 7,
            (trap, x, stats))
    print(f"PASS {len(reserved)} reserved encodings, HINTs, fence fields and JALR overlap")


def lsu(sim, tmp, cross):
    base = 0x10000
    io = 0x10000000
    initial = [0x0123456789abcdef, 0x8877665544332211, 0x1122334455667788, 17,
               42, 0x8000000000000000, 0xffffffffffffffff, 333]

    def run(body, **timing):
        source = (body.read_text() if isinstance(body, Path) else
                  ".option norvc\n.globl _start\n_start:\n" + body + "\nebreak\n")
        code = assemble(tmp, cross, source)
        image = code.ljust(base, b"\0") + struct.pack("<8Q", *initial)
        trace = tmp / "lsu.trace"
        trap, x, f, stats, memory = simulate(sim, tmp, image, trace=trace, **timing)
        require(trap[:2] == (5, len(code)-4), f"LSU trap {trap} {stats}")
        log = []
        pending = set()
        for line in trace.read_text().splitlines():
            cycle, kind, tag, address = line.split()
            addr = int(address)
            if kind == "R":
                require(tag in pending, f"unexpected response {line}")
                pending.remove(tag)
            else:
                require(addr != io or not pending, f"MMIO passed pending reads: {line}")
                if kind == "L":
                    require(tag not in pending, f"reused ID {line}")
                    pending.add(tag)
            log.append((kind, addr))
        require(not pending, f"pending at stop {pending}")
        return x, f, stats, memory, log

    # More loads than IDs. Delay the oldest and let younger dependents execute.
    loads = "\n".join(f"ld x{8+i},{i*8}(t0)" for i in range(8))
    x, _, stats, _, log = run(f"lui t0,0x10\n{loads}\nadd s2,a3,a5", latency=7, slow_first=45)
    require(x[8:16] == initial and x[18] == initial[5] + initial[7], f"ID routing {x}")
    require(stats["peak"] == 4 and stats["reordered"] >= 4 and stats["reads"] == 8 and
            stats["speculative"] >= 7, f"loads failed to overlap {stats} {log}")

    serial_x, _, serial, _, _ = run(f"lui t0,0x10\n{loads}\nadd s2,a3,a5",
                                   latency=7, slow_first=45, read_limit=1)
    require(serial_x == x and serial["peak"] == 1 and serial["cycles"] > stats["cycles"],
            f"no memory-level parallelism {serial} {stats}")
    print(f"PASS independent loads: 1 ID {serial['cycles']} cycles, 4 IDs {stats['cycles']} cycles")

    body = HERE / "lsu.S"
    for seed in (0, 67, 1984):
        x, _, stats, memory, log = run(body, seed=seed, block_writes=18)
        require(x[8:10]+x[18:22] == [initial[1], 0x77ff0021, 0xffff77ff55667788,
                                    0xffff77ff, 0x77, 0x77], f"forwarding {x} {stats}")
        require(stats["full"] and stats["blocked"] and stats["merged"] and stats["forwarded"]
                and stats["writes"] == stats["buffered"] == 6, f"missing LSU path {stats}")
        require(log[0] == ("L", base+8) and log[-3:] == [("S", base), ("L", base), ("R", 0)]
                and struct.unpack_from("<Q", memory, base)[0] == 0x77, f"ordering {log}")

    # A committed store survives the flush. Its wrong-path successors must
    # neither overwrite RAM nor touch the device. The old read returns late.
    x, _, stats, memory, log = run("""
        lui t0,0x10
        lui t1,0x10000
        li t2,7
        sd t2,32(t0)
        div t3,t2,t2
        bnez t3,1f
        ld s0,0(t0)
        sd zero,32(t0)
        ld s1,0(t1)
        sd t2,0(t1)
    1:
        ld s0,8(t0)
        .rept 64
        addi s1,s1,1
        .endr
        ld s2,32(t0)
    """, slow_first=38, block_writes=25)
    require(stats["discarded"] == 1 and stats["reordered"] and stats["io"] == 0 and
            stats["writes"] == 1 and x[8:10] == [initial[1], 64] and x[18] == 7 and
            struct.unpack_from("<Q", memory, base+32)[0] == 7, f"redirect {stats} {log}")

    x, f, stats, memory, log = run("""
        lui t0,0x10
        lui t1,0x10000
        li t2,42
        sd t2,8(t0)
        fence rw,rw
        ld s0,0(t0)
        sd t2,0(t1)
        ld s1,0(t1)
        amoadd.d.aqrl s2,t2,(t0)
        ld s3,0(t0)
        sw t2,20(t0)
        flw f0,20(t0)
    """, seed=121, latency=7, block_writes=11)
    require(log[:10] == [("S", base+8), ("L", base), ("R", 0), ("S", io), ("L", io),
                         ("R", 0), ("L", base), ("R", 0), ("S", base), ("L", base)],
            f"fence, device or atomic interleaving {log}")
    require(x[8:10]+x[18:20] == [initial[0],42,initial[0],initial[0]+42] and
            f[0] == 0xffffffff0000002a, f"ordered data {x} {f[0]:#x}")
    # The store is already retired but its bytes are still buffered when
    # the younger fault reaches the head. The trap must see the drained RAM.
    code = assemble(tmp, cross, """
        .option norvc
        .globl _start
    _start:
        lui t0,0x10
        li t1,123
        sd t1,0(t0)
        ld t2,3(t0)
        sd zero,0(t0)
    """)
    trap, _, _, stats, memory = simulate(sim, tmp, code, block_writes=19)
    require(trap[:2] == (3, 12) and trap[3] == base+3 and stats["instret"] == 3 and
            stats["reads"] == 0 and stats["writes"] == 1 and
            struct.unpack_from("<Q", memory, base)[0] == 123, f"precise drain {trap} {stats}")
    print("PASS LSU outstanding IDs, wraparound, forwarding, redirect, drain, MMIO and AMO")


def random_memory(sim, tmp, cross):
    # Keep a sequential byte-level oracle. Save every load in a disjoint
    # signature region so a wrong value cannot hide behind a later overwrite.
    for seed in range(8):
        rng = random.Random(0x15a0 + seed)
        data = bytearray(rng.randbytes(128))
        code = [".globl _start", "_start:", "lui t0,0x10", "lui t1,0x11", "li t3,1"]
        initial = bytes(data)
        signature = bytearray()
        for i in range(224):
            width = rng.choice((1, 2, 4, 8))
            suffix = {1: "b", 2: "h", 4: "w", 8: "d"}[width]
            addr = rng.randrange((32 if i%5 else 128)//width)*width
            if i%29 == 0:
                code += ["div t4,t3,t3", "bnez t4,1f", "sd zero,0(t0)", "ld t2,24(t0)", "1:"]
            if i%47 == 0:
                code.append("fence rw,rw")
            if rng.getrandbits(1):
                v = rng.randrange(1 << 64)
                code.append(f"li t2,{v}")
                if i%3 == 0:
                    code.append("divu t2,t2,t3")
                code.append(f"s{suffix} t2,{addr}(t0)")
                data[addr:addr+width] = v.to_bytes(8, "little")[:width]
            else:
                signed = width == 8 or bool(rng.getrandbits(1))
                op = "l" + suffix + ("" if signed else "u")
                code += [f"{op} t2,{addr}(t0)", f"sd t2,{len(signature)}(t1)"]
                value = int.from_bytes(data[addr:addr+width], "little", signed=signed)
                signature += struct.pack("<Q", value % (1 << 64))
        code += [".option norvc", "ebreak"]
        binary = assemble(tmp, cross, "\n".join(code) + "\n")
        image = binary.ljust(0x10000, b"\0") + initial
        trap, _, _, stats, mem = simulate(sim, tmp, image, seed=seed+1, latency=3, jitter=27)
        require(trap[:2] == (5, len(binary)-4) and mem[0x10000:0x10080] == data and
                mem[0x11000:0x11000+len(signature)] == signature, f"memory seed={seed} {trap} {stats}")
    print("PASS LSU byte-level differential: 8 programs, 1792 memory operations")


def memory_suite(sim, tmp, cross):
    lsu(sim, tmp, cross)
    random_memory(sim, tmp, cross)


def branches(sim, tmp, cross):
    code = assemble(tmp, cross, (HERE / "branches.S").read_text())
    trap, x, _, s, _ = simulate(sim, tmp, code)
    require(trap[0] == 5 and trap[2] == 0x9002 and x[10:12] == [193, 0], (trap, x, s))
    # Four returns per iteration, one from guard, two on the coroutine path.
    require(s["returns"] == s["ras_used"] == 4 * 96 + 3 and s["ras_misses"] == 0, s)
    require(s["indirect"] == s["returns"] + 96 and s["indirect_misses"] == 1, s)
    require(s["conditional"] == 97 and s["predictions"] == 9 * 96 + 6, s)
    require(s["recoveries"] == s["misses"] + 2, s)  # FENCE.I and EBREAK
    print("PASS compressed calls, nested x1/x5 returns, wrong-path recovery and coroutine switch")

    # A single two-bit counter cannot learn this alternating branch. Verify
    # the sum as well as the predictor, so skipping an iteration cannot pass.
    code = assemble(tmp, cross, """
        .text
        .globl _start
    _start:
        li a0, 1024
        li a1, 0
    loop:
        andi a2, a0, 1
        beqz a2, skip
        add a1, a1, a0
    skip:
        addi a0, a0, -1
        bnez a0, loop
        ebreak
    """)
    trap, x, _, s, _ = simulate(sim, tmp, code)
    require(trap[0] == 5 and x[10:12] == [0, 512**2], (trap, x, s))
    require(s["conditional"] == s["predictions"] == 2048 and s["direction_misses"] < 32, s)
    require(s["allocations"] > 0 and s["tagged_hits"] > 400, s)
    print(f"PASS alternating direction, {s['direction_misses']}/2048 misses")

    # Repeated pseudo-random patterns contain equal short histories with
    # different continuations. The load also keeps predictions outstanding.
    rng = random.Random(0xB00)
    data = bytes(rng.getrandbits(1) for _ in range(192)) * 16
    expected = sum(i for i, bit in enumerate(data) if bit)
    code = assemble(tmp, cross, f"""
        .text
        .globl _start
    _start:
        li a0, 0
        li a1, 0
        li a2, {len(data)}
    loop:
        lbu a3, 0(a0)
        beqz a3, skip
        add a1, a1, a0
    skip:
        addi a0, a0, 1
        bne a0, a2, loop
        ebreak
    """)
    for seed in (0, 275):
        trap, x, _, s, memory = simulate(sim, tmp, code, data, seed=seed)
        require(trap[0] == 5 and x[10:12] == [len(data), expected], (trap, x, s))
        require(memory[:len(data)] == data and s["conditional"] == len(data) * 2, s)
        require(s["longest"] > 0 and s["alternate"] > 0 and s["allocations"] > 0, s)
        require(s["misses"] == s["direction_misses"] == s["recoveries"] - 1, s)
        print(f"PASS branch history seed={seed}, longest={s['longest']}, "
              f"alternate={s['alternate']}, misses={s['misses']}")


def gc(sim, tmp, cross):
    branches(sim, tmp, cross)
    directed(sim, tmp, cross)
    atomic_matrix(sim, tmp, cross)
    division_matrix(sim, tmp, cross)
    precise(sim, tmp, cross)
    encodings(sim, tmp, cross)
    memory_suite(sim, tmp, cross)


def differential(sim, tmp, cross):
    """Same linked bytes. QEMU writes a signature, our core traps at that ECALL."""
    integer = ("add sub addw subw xor or and slt sltu sll srl sra sllw srlw sraw "
               "mul mulw mulh mulhu mulhsu div divu divw divuw rem remu remw remuw").split()
    # The ELF entry point is above Linux's low mapping guard. Start the bare
    # machine with LUI t6,0x10 / JALR zero,t6 and no dependency on Linux state.
    boot = struct.pack("<II", 0x00010fb7, 0x000f8067).ljust(0x10000, b"\x00")
    for seed in range(12):
        rng = random.Random(0x0a00 + seed)
        text = [".text", ".globl _start", "_start:", "lui x5, 0x1c"]
        for r in range(8, 24):
            text.append(f"li x{r}, {rng.randrange(-2**63, 2**63)}")
        text += ["li x8, -1", "li x9, 0", "li x10, 0x8000000000000000",
                 "div x11, x10, x8", "rem x12, x10, x9"]
        for i in range(512):
            a, b, c = [rng.randrange(8, 24) for _ in range(3)]
            op = rng.choice(integer)
            if i % 11 == 0:
                text += [f"bge x{b}, x{c}, 1f", f"addi x{a}, x{a}, 13", "1:"]
            if i % 17 == 0:
                text += [f"fcvt.d.l f0, x{b}", f"fcvt.d.l f1, x{c}",
                         "fmadd.d f2, f0, f1, f0", f"fmv.x.d x{a}, f2"]
            elif i % 7 == 0:
                text += [f"ld x{a}, {rng.randrange(i%256+1)*8}(x5)"]
            else:
                text += [f"{op} x{a}, x{b}, x{c}"]
            # Store all intermediate answers, including those overwritten later.
            text.append(f"sd x{a}, {8*(i%256)}(x5)")
            if i == 255:
                text += ["lui x6, 1", "srli x6, x6, 1", "add x5, x5, x6"]
        text += ["lui a1, 0x1c", "li a0, 1", "li a2, 4096", "li a7, 64", "ecall",
                 "li a0, 0", "li a7, 93", "ecall", ".data", ".zero 4096"]
        binary = assemble(tmp, cross, "\n".join(text) + "\n", linux=True)
        oracle = subprocess.check_output(["qemu-riscv64", tmp / "test.elf"], timeout=10)
        trap, x, _, _, memory = simulate(sim, tmp, boot + binary, seed=seed + 1)
        require(trap[0] == 6 and x[17] == 64 and len(oracle) == 4096, f"seed={seed} {trap}")
        actual = memory[0x1c000:0x1d000]
        for i in range(0, len(oracle), 8):
            require(oracle[i:i+8] == actual[i:i+8],
                    f"seed={seed} result[{i//8}] sim={actual[i:i+8].hex()} qemu={oracle[i:i+8].hex()}")
    print("PASS QEMU differential: 12 programs, 6144 signature words")


if __name__ == "__main__":
    _, simulator, suite, arg = sys.argv
    with tempfile.TemporaryDirectory(prefix="rv64ooo-") as directory:
        {"isa": isa, "gc": gc, "lsu": memory_suite, "bpu": branches, "diff": differential}[suite](simulator, Path(directory), arg)
