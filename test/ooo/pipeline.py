#!/usr/bin/env python3
"""Exercise dependencies, exceptional operands and flushes at full-core level."""
import argparse
from pathlib import Path
import random
import struct
import subprocess
import tempfile

from check import assemble, require, simulate

MASK = (1 << 64) - 1
BOOT = struct.pack("<II", 0x00010fb7, 0x000f8067).ljust(0x10000, b"\0")


def signature(sim, tmp, cross, text, data, size, seed, **timing):
    # Same ELF payload and data for QEMU linux-user and the bare-metal core.
    # The latter stops just before the write syscall.
    program = f"""
        .globl _start
        .text
    _start:
        li t3, 0x1c000
        li t4, 0x1e000
        {text}
        li a0,1
        li a1,0x1e000
        li a2,{size}
        li a7,64
        ecall
        li a0,0
        li a7,93
        ecall
        .data
        {data}
        .org 8192
        .fill {size},1,0xa5
    """
    image = assemble(tmp, cross, program, linux=True)
    expected = subprocess.check_output(["qemu-riscv64", tmp / "test.elf"], timeout=10)
    trap, x, _, stats, mem = simulate(sim, tmp, BOOT + image, seed=seed, **timing)
    require(trap[0] == 6 and x[17] == 64 and x[10:13] == [1, 0x1e000, size], (trap, x, stats))
    got = mem[0x1e000:0x1e000 + size]
    require(len(expected) == len(got) == size, (size, len(expected), len(got)))
    return expected, got, stats


def float_cases(rng):
    for fmt, frac, bias, sign, box in [("d", 52, 1023, 1 << 63, 0),
                                       ("s", 23, 127, 1 << 31, MASK ^ 0xffffffff)]:
        normal = 1 << frac
        one = bias << frac
        inf = sign - normal
        edge = [0, 1, 2, 3, 7, normal // 2, normal - 1, normal, normal + 1,
                one - 1, one, one + 1, inf - 1, inf, inf + 1, inf + normal // 2]
        def sample():
            bits = rng.choice(edge) if rng.randrange(4) else rng.randrange(sign)
            return bits | (sign if rng.randrange(2) else 0)
        for rounding in ("rne", "rtz", "rdn", "rup", "rmm"):
            for op, a, b, c in [
                ("fdiv", normal, 1, 0), ("fdiv", 1, normal - 1, 0),
                ("fdiv", 3, 7, 0), ("fsqrt", 2, 0, 0),
                ("fsqrt", 7, 0, 0), ("fmadd", 0, inf - 1, 1),
                ("fmsub", inf - 1, sign, normal - 1),
                ("fmul", normal, one - 1, 0), ("fdiv", normal, one + 1, 0),
                ("fmadd", normal, one - 1, 1),
            ]:
                yield f"{op}.{fmt}", rounding, box | a, box | b, box | c
            for _ in range(4):
                for op in ["fadd", "fsub", "fmul", "fdiv", "fsqrt", "fmadd", "fmsub",
                           "fnmsub", "fnmadd", "fcvt.w", "fcvt.wu", "fcvt.l", "fcvt.lu"]:
                    yield f"{op}.{fmt}", rounding, box | sample(), box | sample(), box | sample()
        for op in ["fmin", "fmax", "feq", "flt", "fle", "fsgnj", "fsgnjn", "fsgnjx", "fclass"]:
            for _ in range(10):
                yield f"{op}.{fmt}", "", box | sample(), box | sample(), 0
    # Immediately below the single-precision normal threshold, step
    # through the quarter-ULP and halfway boundaries with both signs.
    for rm in ("rne", "rtz", "rdn", "rup", "rmm"):
        for sign in (0, 1 << 63):
            for delta in (1, (1 << 28)-1, 1 << 28, (1 << 28)+1, 1 << 29,
                          (1 << 29)+1, (1 << 30)-1, 1 << 30):
                yield "fcvt.s.d", rm, sign | (0x3810000000000000 - delta), 0, 0
    # Bad NaN boxes are canonical NaNs for arithmetic but raw for FMV.X.W.
    for op in ("fclass.s", "fsgnj.s", "fmv.x.w", "fmin.s", "feq.s"):
        yield op, "", 0xdeadbeef80000001, 0xffffffff3f800000, 0


def floating(sim, tmp, cross, repeats=1):
    mismatches = []
    checked = 0
    for repeat in range(repeats):
        cases = list(float_cases(random.Random(0x63cc + repeat)))
        for start in range(0, len(cases), 160):
            block = cases[start:start+160]
            text, data = [], []
            for op, rm, a, b, c in block:
                unary = op.startswith(("fsqrt", "fcvt", "fclass", "fmv"))
                fused = op.startswith(("fmadd", "fmsub", "fnm"))
                integer = op.startswith(("fcvt.w", "fcvt.l", "feq", "flt", "fle", "fclass", "fmv"))
                args = ("a3" if integer else "f4") + ",f1"
                if not unary:
                    args += ",f2"
                if fused:
                    args += ",f3"
                if rm:
                    args += "," + rm
                data.append(f".quad {a},{b},{c}")
                text += ["fld f1,0(t3)", "fld f2,8(t3)", "fld f3,16(t3)", f"{op} {args}",
                         "csrrw a4,fflags,zero", "sd a3,0(t4)" if integer else "fsd f4,0(t4)",
                         "sd a4,8(t4)", "addi t3,t3,24", "addi t4,t4,16"]
            ref, got, _ = signature(sim, tmp, cross, "\n".join(text), "\n".join(data),
                                    len(block)*16, start+repeat+1)
            for i, (want, actual) in enumerate(zip(struct.iter_unpack("<QQ", ref),
                                                     struct.iter_unpack("<QQ", got))):
                if want != actual:
                    op, rm, *inputs = block[i]
                    mismatches.append(f"batch={repeat} case={start+i} {op} {rm} {list(map(hex, inputs))} expected "
                                      f"{want[0]:#x}/{want[1]:#x}, got {actual[0]:#x}/{actual[1]:#x}")
                checked += 1
    require(not mismatches, f"{len(mismatches)}/{checked} FP mismatches\n" + "\n".join(mismatches[:30]))
    print(f"PASS {checked} floating results and fflags vs QEMU")


def floating_state(sim, tmp, cross):
    """Check that frm and accrued flags follow retirement across renames."""
    text = ["csrw fcsr,zero", "fmv.d.x f0,zero", "li a0,1", "fcvt.d.w f1,a0",
            "li a1,3", "fcvt.d.w f2,a1", "li a2,-16777217", "li a3,0x7fefffffffffffff",
            "fmv.d.x f3,a3", "li a4,1", "fmv.d.x f4,a4"]
    for mode in (4, 1, 3, 2, 0):
        text += [
            f"csrrwi a5,frm,{mode}", "sd a5,0(t4)",
            "fdiv.d f5,f1,f2,dyn", "fsd f5,8(t4)", "frcsr t0", "sd t0,16(t4)",
            # Overwrite the same register through different precisions.
            "fcvt.s.l f5,a2,dyn", "fsd f5,24(t4)", "fcvt.d.s f5,f5", "fsd f5,32(t4)",
            "fcvt.s.l f5,a2,rne", "fsd f5,40(t4)",
            # Accumulate DZ, NV, OF and UF without clearing the previous NX.
            "fdiv.d f6,f1,f0", "frflags t0", "sd t0,48(t4)",
            "fdiv.d f6,f0,f0", "frflags t0", "sd t0,56(t4)",
            "fmul.d f6,f3,f2", "frflags t0", "sd t0,64(t4)",
            "fdiv.d f6,f4,f2", "frcsr t0", "sd t0,72(t4)",
            "csrrci t0,fflags,9", "sd t0,80(t4)", "frcsr t0", "sd t0,88(t4)",
            "csrrw t0,fflags,zero", "sd t0,96(t4)", "frcsr t0", "sd t0,104(t4)",
            "addi t4,t4,112",
        ]
    ref, got, _ = signature(sim, tmp, cross, "\n".join(text), "", 5*112, 0x12345)
    for i, (want, actual) in enumerate(zip(struct.iter_unpack("<Q", ref), struct.iter_unpack("<Q", got))):
        require(want == actual, f"fcsr word={i} expected={want} actual={actual}")
    print("PASS dynamic rounding, precision changes and accrued flags vs QEMU")


def dependencies(sim, tmp, cross, programs=8, *, inorder=False):
    """A narrow register pool forces RAW, WAR and WAW across both lanes."""
    schedules = (
        {},
        dict(latency=1, jitter=0, read_limit=1),
        dict(latency=19, jitter=45, slow_first=230, block_writes=37),
        dict(latency=3, jitter=80, read_limit=2, block_writes=200),
    )
    forms = ("add sub addw subw and or xor slt sltu sll sllw srl srlw sra sraw mul "
             "mulh mulhsu mulhu mulw div divw divu divuw rem remw remu remuw").split()
    loads = [("lb", 1), ("lbu", 1), ("lh", 2), ("lhu", 2), ("lw", 4), ("lwu", 4), ("ld", 8)]
    for seed in range(programs):
        rng = random.Random(0x40020 + seed)
        text = [".option rvc", "mv s0,t3", "li s1,1", "li a0,-1", "li a1,0x8000000000000000",
                "li a2,0x7fffffff", "li a3,0x80000000", "li a4,-2", "li a5,63"]
        # Record each producer, not just the final value of its register.
        for i in range(768):
            dst, a, b = [f"x{rng.randrange(9, 16)}" for _ in range(3)]
            offset = rng.randrange(16)*8
            if i % 24 == 0:
                text += [f"div {dst},{a},{b}", f"sd {dst},{offset}(s0)",
                         f"sb {b},{offset+1}(s0)", f"sh {a},{offset+2}(s0)",
                         f"ld {dst},{offset}(s0)", f"sb {a},{offset+129}(s0)",
                         f"ld t2,{offset+128}(s0)", f"xor {dst},{dst},t2"]
            elif i % 23 == 0:
                text += [f"andi {dst},{a},1", f"c.beqz {dst},1f", f"divu {dst},{a},{b}",
                         "c.j 2f", "1:", f"mulhsu {dst},{a},{b}", "2:"]
            elif i % 19 == 0:
                # A late result and consumers of both versions of dst.
                text += [f"divuw {dst},{a},{b}", f"add t1,{dst},{b}", f"li {dst},-3",
                         f"xor {dst},{dst},t1"]
            elif i % 17 == 0:
                text += [f"addi t0,s0,{offset}", f"lr.d.aq t1,(t0)", f"sc.d.rl t2,{b},(t0)",
                         f"xor {dst},t1,t2"]
            elif i % 13 == 0:
                text += [f"addi t0,s0,{offset}", f"amoadd.w.aqrl {dst},{a},(t0)"]
            elif i % 11 == 0:
                text += [f"fmv.d.x f0,{a}", f"fsd f0,{offset}(s0)", f"fld f0,{offset}(s0)",
                         f"fmv.x.d {dst},f0"]
            elif i % 7 == 0:
                op, width = rng.choice(loads)
                text.append(f"{op} {dst},{offset+width*rng.randrange(8//width)}(s0)")
            elif i % 5 == 0:
                text += [f"c.mv {dst},{a}", f"c.srai {dst},{rng.choice((1, 31, 32, 63))}",
                         f"c.addiw {dst},{rng.randrange(-32, 32)}"]
            elif i % 3 == 0:
                op = rng.choice(("addi", "addiw", "xori", "ori", "andi", "slti", "sltiu"))
                text.append(f"{op} {dst},{a},{rng.randrange(-2048, 2048)}")
            else:
                text.append(f"{rng.choice(forms)} {dst},{a},{b}")
            text += [f"sd {dst},0(t4)", "addi t4,t4,8"]
        text.append("fence rw,rw")
        for offset in range(0, 128, 8):
            text += [f"ld t0,{offset}(s0)", f"sd t0,{offset}(t4)"]
        data = ".quad " + ",".join(str(rng.getrandbits(64)) for _ in range(16))
        timing = schedules[seed % len(schedules)]
        ref, got, stats = signature(sim, tmp, cross, "\n".join(text), data, 784*8, seed*7301, **timing)
        for i, (want, actual) in enumerate(zip(struct.iter_unpack("<Q", ref),
                                                 struct.iter_unpack("<Q", got))):
            require(want == actual, f"mixed seed={seed} word={i} expected={want} actual={actual}")
        if inorder:
            require(stats["peak"] == 1 and stats["squashed"], (seed, stats))
        else:
            require(all(stats[k] for k in ("dual_issue", "dual_retire", "bypasses", "squashed",
                                            "forwarded", "merged")), (seed, stats))
        if timing:
            require(stats["retries"] >= timing.get("block_writes", 0), (seed, stats))
            require(stats["peak"] <= timing.get("read_limit", 4), (seed, stats))
    print(f"PASS {programs} mixed dependency programs, {programs*784} result and memory words vs QEMU")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("sim")
    parser.add_argument("cross", help="RISC-V compiler prefix")
    parser.add_argument("--extended", action="store_true", help="run 64 floating batches and 256 dependency programs")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="ooo-pipeline-") as tmp:
        floating(args.sim, Path(tmp), args.cross, 64 if args.extended else 1)
        floating_state(args.sim, Path(tmp), args.cross)
        dependencies(args.sim, Path(tmp), args.cross, 256 if args.extended else 8)
