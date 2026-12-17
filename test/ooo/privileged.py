#!/usr/bin/env python3
"""Assemble privileged programs and inspect the signature left by real trap handlers."""
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

from check import assemble, require, simulate

V, R, W, X, U, G, A, D = (1 << i for i in range(8))
RX = V | R | X | A
RW = V | R | W | A | D
VA = 0x404000
USER = 0x400000
PA = 0x10000
VALUE = 0x12345678
MASK = (1 << 64) - 1


class Tables:
    def __init__(self, levels):
        self.levels = levels
        self.image = bytearray(128 * 1024)
        self.root = 0x12000
        self.free = self.root + 4096
        self.satp = ((levels + 5) << 60) | (0x1234 << 44) | (self.root >> 12)
        self.put(PA, VALUE)
        self.map(0, 0, RX)  # supervisor entry and trap vectors

    def put(self, addr, data):
        struct.pack_into("<Q", self.image, addr, data)

    def map(self, va, pa, flags, level=0):
        base = self.root
        for i in reversed(range(level, self.levels)):
            addr = base + ((va >> (12 + i * 9)) & 511) * 8
            if i == level:
                self.put(addr, (pa >> 12 << 10) | flags)
                return addr
            entry = struct.unpack_from("<Q", self.image, addr)[0]
            if not entry:
                entry = (self.free >> 12 << 10) | V
                self.free += 4096
                self.put(addr, entry)
            base = (entry >> 10) << 12


# The last unhandled EBREAK enters M and stops the testbench. For every
# other exception leave cause, PC, tval, status and handler level in x22..27.
SUPERVISOR = """
    csrr s6, scause
    csrr s7, sepc
    csrr s8, stval
    csrr s9, sstatus
    li s11, 1
    ebreak
"""
MACHINE = """
    csrr s6, mcause
    csrr s7, mepc
    csrr s8, mtval
    csrr s9, mstatus
    li s11, 3
    ebreak
"""


def main(sim, tmp, cross):
    count = 0

    def run(body, tables=None, *, mode=1, status=0x2000, entry=0x800,
            setup="", handler=SUPERVISOR, machine=MACHINE, delegate=0xb3f7,
            vector=0x400, **timing):
        nonlocal count
        satp = tables.satp if tables else 0
        code = assemble(tmp, cross, f"""
            .option norvc
            .globl _start
        _start:
            li t0, 0x600
            csrw mtvec, t0
            li t0, {vector}
            csrw stvec, t0
            li t0, {delegate}
            csrw medeleg, t0
            li t0, {satp}
            csrw satp, t0
            li t0, {entry}
            csrw mepc, t0
            li t0, {status | mode << 11}
            csrw mstatus, t0
            {setup}
            mret
            .org 0x400
            {handler}
            .org 0x600
            {machine}
            .org 0x800
            {body}
            ebreak
        """)
        if tables:
            require(len(code) <= PA, "test program overlaps data")
            tables.image[:len(code)] = code
            code = tables.image
        trap, x, f, stats, mem = simulate(sim, tmp, code, priv=1, **timing)
        require(trap[0] == 5, (trap, x))
        count += 1
        return x, stats, mem

    def fault(result, cause, pc, value, mode=1):
        x, _, _ = result
        require(x[22:25] == [cause, pc, value & MASK] and x[27] == mode,
                f"expected {cause} at {pc:#x} tval={value:#x} mode={mode}, got {x[22:28]}")

    # A single non-trapping instruction after an exception must not commit.
    for mode, insn, cause, tval, target in [
        (0, "ecall", 8, 0, 1), (1, "ecall", 9, 0, 1),
        (0, "sret", 2, 0x10200073, 1), (1, "mret", 2, 0x30200073, 1),
        (0, "sfence.vma", 2, 0x12000073, 1), (0, "wfi", 2, 0x10500073, 1),
        (0, "csrr a0, sstatus", 2, 0x10002573, 1),
        (1, "csrr a0, mstatus", 2, 0x30002573, 1),
        (1, "csrw cycle, zero", 2, 0xc0001073, 1),
        (1, "csrr a0, cycle", 2, 0xc0002573, 1),
        (1, "ld a0, 1(zero)", 4, 1, 1), (0, "sw zero, 3(zero)", 6, 3, 1),
        (3, "ecall", 11, 0, 3),
    ]:
        result = run(insn + "\nli a1, 99", mode=mode)
        fault(result, cause, 0x800, tval, target)
        require(result[0][11] == 0, insn)
    for bit, insn, raw in [(20, "csrr a0,satp", 0x18002573), (20, "sfence.vma", 0x12000073),
                           (21, "wfi", 0x10500073), (22, "sret", 0x10200073)]:
        fault(run(insn, status=1 << bit), 2, 0x800, raw)
    fault(run("ecall", delegate=0), 9, 0x800, 0, 3)
    fault(run("csrr a0, fcsr", status=0), 2, 0x800, 0x00302573)
    fault(run("fld fa0, 0(zero)", status=0), 2, 0x800, 0x00003507)
    # Disable FP with a deliberately misaligned base. Check the unexpanded
    # instruction in stval, then enable FP and check the address instead.
    for insn, raw, misaligned in [
        ("flw fa0,1(zero)", 0x00102507, 4), ("fsw fa0,1(zero)", 0x00a020a7, 6),
        ("fld fa0,1(zero)", 0x00103507, 4), ("fsd fa0,1(zero)", 0x00a030a7, 6),
        (".half 0x2000", 0x2000, 4), (".half 0xa000", 0xa000, 6),  # C.FLD/C.FSD
        (".half 0x2002", 0x2002, 4), (".half 0xa002", 0xa002, 6),  # C.FLDSP/C.FSDSP
    ]:
        for status in (0, 0x2000):
            result = run(insn + "\nli a1,99", status=status, setup="li s0,1\nli sp,1")
            fault(result, misaligned if status else 2, 0x800, 1 if status else raw)
            require(result[0][11] == 0 and result[1]["writes"] == 0, (insn, status, result[:2]))

    # Lazy FP enable. Delegate only illegal instructions to S. On SRET the
    # very same U instruction must now fault on its data address in M.
    enable_fp = """
        csrr a2, scause
        csrr a3, sepc
        csrr a4, stval
        li t0, 0x2000
        csrs sstatus, t0
        sret
    """
    for sp, cause in [(1, 6), (0x20000, 7)]:
        result = run(".half 1, 0xa002\nli a1,99", mode=0, status=0, delegate=4,
                     setup=f"li sp,{sp}", handler=enable_fp)
        fault(result, cause, 0x802, sp, 3)
        x, stats, _ = result
        require(x[11:15] == [0, 2, 0x802, 0xa002] and not stats["writes"], (x, stats))
    print("PASS FP exception priority and U-mode retry after S-mode lazy enable")
    result = run("""
        csrrwi a0, sscratch, 5
        csrrsi a1, sscratch, 2
        csrrci a2, sscratch, 4
        csrr a3, sscratch
        li t0, 7
        csrrw a4, sscratch, t0
        csrrc a5, sscratch, t0
        csrrs a6, sscratch, t0
        csrr a7, sscratch
        csrw sepc, t0
        csrr s0, sepc
        wfi
        csrw fcsr, zero
        csrr s1, sstatus
        ecall
    """, status=0x2022)
    x = result[0]
    require(x[10:18] == [0, 5, 7, 3, 3, 7, 0, 7] and x[8] == 6, x)
    require(x[9] >> 63 and x[9] & 0x6000 == 0x6000 and x[25] & 0x122 == 0x120, x)
    print("PASS privilege, CSR forms, FS, xepc, trap priority and delegation")

    # C is fixed on, so all possible branch/jump targets satisfy IALIGN.
    # Neither instruction misalignment nor ECALL from M can be delegated.
    x, _, _ = run("""
        li t0,-1
        csrw misa,t0
        csrr a0,misa
        csrw medeleg,t0
        csrr a1,medeleg
        csrw mideleg,t0
        csrr a2,mideleg
        csrw mie,t0
        csrr a3,mie
        csrr a4,sie
        csrw sie,zero
        csrr a5,mie
        csrw mideleg,zero
        csrw sie,t0
        csrr a6,sie
        csrr a7,mie
    """, mode=3)
    require(x[10:18] == [0x800000000014112d, 0xb3fe, 0x222, 0xaaa, 0x222, 0x888, 0, 0x888]
            and not x[27], x)
    print("PASS fixed RV64GC misa, delegation masks and supervisor interrupt aliases")

    # MRET to M preserves MPRV. Returning below M (also via SRET in M)
    # must clear it. Observe mstatus in the subsequent M trap handler.
    x, _, _ = run("csrr a0,mstatus", mode=3, status=0x20080)
    require(x[10] & 0x21888 == 0x20088 and not x[27], x)
    for mode in (0, 1):
        result = run("ecall", mode=mode, status=0x20080, delegate=0)
        fault(result, 8+mode, 0x800, 0, 3)
        require(result[0][25] & 0x21888 == (mode << 11) | 128, result[0])
    result = run("""
        li t0,0x902
        csrw sepc,t0
        li t0,0x20020
        csrw mstatus,t0
        sret
        .org 0x902
        ecall
    """, mode=3, delegate=0)
    fault(result, 8, 0x902, 0, 3)
    require(result[0][25] & 0x219aa == 0x22, result[0])

    # Off covers compressed FP loads/stores, computation and CSR accesses.
    # Check the unexpanded bits in stval and absence of memory traffic.
    for raw in (0x2000, 0xa000, 0x2002, 0xa002, 0x02000053, 0x00301073):
        op = ".half" if raw & 3 != 3 else ".word"
        result = run(f"{op} {raw}", status=0)
        fault(result, 2, 0x800, raw)
        require(not result[1]["reads"] and not result[1]["writes"], result[1])
    x, _, _ = run("""
        csrr a0,sstatus
        fclass.d a1,f0
        csrr a2,sstatus
        fmv.d.x f0,zero
        csrr a3,sstatus
        fdiv.d f1,f0,f0
        csrr a4,fflags
    """, status=0x4000)
    require(x[10] == x[12] == (2 << 32) | 0x4000 and x[13] == (1 << 63) | (2 << 32) | 0x6000
            and x[14] == 16 and not x[27], x)
    print("PASS xRET privilege stack, MPRV clearing, FS gating and SD")

    # Older assemblers do not recognize the names menvcfg and senvcfg.
    # Test independent FIOM bits even while satp is temporarily Bare.
    x, _, _ = run("""
        li t0, -1
        csrrw a0, 0x30a, t0
        csrr a1, 0x30a
        csrrsi a2, 0x10a, 1
        csrrci a3, 0x30a, 1
        csrr a4, 0x10a
        csrr a5, 0x30a
        csrrci a6, 0x10a, 1
        csrr a7, 0x10a
    """, mode=3)
    require(x[10:18] == [0, 1, 0, 1, 1, 0, 1, 0] and not x[27], x)
    x, _, _ = run("csrwi 0x10a,1\ncsrr a0,0x10a", setup="csrwi 0x30a,1")
    require(x[10] == 1 and not x[27], x)
    fault(run("csrr a0,0x30a"), 2, 0x800, 0x30a02573)
    fault(run("csrr a0,0x10a", mode=0), 2, 0x800, 0x10a02573)

    # Machine probes must see zero for every inactive event and counter.
    # Counter shadows remain read-only and inaccessible below M.
    probe = ["li t0,-1", "li a0,0"]
    for n in range(3, 32):
        for base in (0x320, 0xb00):
            probe += [f"csrw {base+n},t0", f"csrr a1,{base+n}", "or a0,a0,a1"]
        probe += [f"csrr a1,{0xc00+n}", "or a0,a0,a1"]
    x, _, _ = run("\n".join(probe + ["li a2,1"]), mode=3)
    require(x[10] == 0 and x[12] == 1 and not x[27], x)
    fault(run("csrw 0xc03,zero", mode=3), 2, 0x800, 0xc0301073, 3)
    for mode in (0, 1):
        fault(run("csrr a0,0xc1f", mode=mode,
                  setup="li t0,-1\ncsrw mcounteren,t0\ncsrw scounteren,t0"), 2, 0x800, 0xc1f02573)
    print("PASS independent FIOM controls and inactive HPM counters, selectors and shadows")

    for levels in (3, 4):
        name = "Sv39" if levels == 3 else "Sv48"

        def data(flags, insn="ld a0, 0(a2)", *, va=VA, pa=PA, status=0, mode=1, **kw):
            t = Tables(levels)
            t.map(va, pa, flags)
            if mode == 0:
                t.map(USER, 0x1000, RX | U)
            return run((".org 0x1000\n" if mode == 0 else "") + insn + "\nli a1, 42", t,
                       mode=mode, status=status, entry=USER if mode == 0 else 0x800,
                       setup=f"li a2, {va}", **kw)

        for flags in (0, V, V | W | A, V | X | W | A, V | R, RX | (1 << 54),
                      RW | (1 << 60), RW | (1 << 61), RW | (1 << 63), V | X | A, RW | U):
            fault(data(flags), 13, 0x800, VA)
        for flags, status, mode in [(RW, 0, 1), (RW | 0x320, 0, 1), (RW | U, 1 << 18, 1),
                                    (V | X | A, 1 << 19, 1), (RW | U, 0, 0)]:
            x, _, _ = data(flags, status=status, mode=mode)
            require(x[10:12] == [VALUE, 42] and not x[27], (name, x))
        fault(data(RW, mode=0), 13, USER, VA)
        for op in ["sd zero,0(a2)", "amoswap.d a0,zero,(a2)", "sc.d a0,zero,(a2)"]:
            for flags in [RX, RW & ~D, RW & ~A]:
                result = data(flags, op, seed=26)
                fault(result, 15, 0x800, VA)
                require(result[1]["writes"] == 0 and result[0][11] == 0, (op, result[1]))
                require(struct.unpack_from("<Q", result[2], PA)[0] == VALUE, op)
        fault(data(V | X | A, "lr.d a0,(a2)"), 13, 0x800, VA)
        fault(data(RW, pa=0x30000), 5, 0x800, VA)
        fault(data(RW, "sd zero,0(a2)", pa=0x30000), 7, 0x800, VA)
        # Canonical high half and a noncanonical alias sharing its low VPNs.
        bits = 12 + 9 * levels
        high = ((-1 << (bits - 1)) + VA) & MASK
        x, _, _ = data(RW, va=high)
        require(x[10] == VALUE and x[11] == 42, x)
        fault(data(RW, va=1 << (bits - 1) | VA), 13, 0x800, 1 << (bits - 1) | VA)
        fault(data(RW, va=1 << bits | VA), 13, 0x800, 1 << bits | VA)
        for level in range(1, levels):
            va = (1 << (12 + 9 * level)) + PA
            t = Tables(levels)
            t.map(va, 0, RW, level)
            x, _, _ = run("ld a0,0(a2)", t, setup=f"li a2,{va}")
            require(x[10] == VALUE and not x[27], (name, level, x))
            t.map(va, 4096, RW, level)
            fault(run("ld a0,0(a2)", t, setup=f"li a2,{va}"), 13, 0x800, va)
        for flag in (U, A, D, G, 0):
            t = Tables(levels)
            va = 1 << (3 + 9 * levels)
            t.map(va, 0x30000, V | flag, levels - 1)
            fault(run("ld a0,0(a2)", t, setup=f"li a2,{va}"),
                  13 if flag in (U, A, D) else 5, 0x800, va)
        print(f"PASS {name} canonical addresses, every leaf size, permissions, Svade and access faults")

        # S guards the U execution boundary even with SUM=1. A fetch of
        # the second half of a split instruction reports xepc != xtval.
        for flags, mode, cause in [(RX | U, 1, 12), (RX, 0, 12), (V | R | A | U, 0, 12),
                                   (RX | U, 0, 1), (RX & ~A, 1, 12)]:
            t = Tables(levels)
            t.map(USER, 0x30000 if cause == 1 else 0x1000, flags)
            fault(run("", t, entry=USER, mode=mode, status=1 << 18), cause, USER, USER)
        t = Tables(levels)
        t.map(USER, 0x1000, RX | U)
        for second, flags, cause in [(0, 0, 12), (0x3000, RW | U, 12), (0x30000, RX | U, 1),
                                     (0x3000, RX | U, 0)]:
            t.map(USER + 4096, second, flags)
            result = run("""
                .org 0x1ffe
                .half 0x0513
                .org 0x3000
                .half 0x0370
            """, t, mode=0, entry=USER + 4094)
            if cause:
                fault(result, cause, USER + 4094, USER + 4096)
            else:
                require(result[0][10] == 55 and not result[0][27], result[0])
        t.map(USER + 4096, 0, 0)
        x, _, _ = run(".org 0x1ffe\n.half 0x9002", t, mode=0, entry=USER + 4094)
        require(not x[27], x)  # C.EBREAK itself does not touch the next page
        bad_pc = (1 << (12 + 9 * levels)) + 0x800
        fault(run("", t, entry=bad_pc), 12, bad_pc, bad_pc)

        # Replace a translation in RAM with the store buffer under pressure,
        # then access it through a synonym and exercise physical LR/SC.
        t = Tables(levels)
        pointer = t.map(VA, PA, RW)
        t.map(0x8000, pointer & ~4095, RW)
        t.map(VA + 4096, PA + 4096, RW)
        t.put(PA + 4096, 57)
        x, stats, mem = run(f"""
            li a2, {VA}
            ld a0, 0(a2)
            li t0, {0x8000 + (pointer & 4095)}
            li t1, {((PA + 4096) >> 2) | RW}
            sd t1, 0(t0)
            li t2, 0x1234
            sfence.vma a2, t2
            ld a1, 0(a2)
            li a3, {VA + 4096}
            li t3, 98
            sd t3, 0(a2)
            ld a4, 0(a3)
            lr.d a5, (a2)
            sc.d a6, a0, (a2)
            amoadd.d a7, a1, (a3)
        """, t, seed=83, block_writes=13)
        require(x[10:12] == [VALUE, 57] and x[14:18] == [98, 98, 0, VALUE] and
                struct.unpack_from("<Q", mem, PA + 4096)[0] == VALUE + 57, (name, x, stats))

        # The S handler repairs a U-mode D fault and retries the same store.
        t = Tables(levels)
        t.map(USER, 0x1000, RX | U)
        pointer = t.map(VA, PA, (RW | U) & ~D)
        t.map(0x8000, pointer & ~4095, RW)
        handler = f"""
            csrr s6, scause
            csrr s7, sepc
            csrr s8, stval
            csrr s9, sstatus
            addi s5, s5, 1
            li t0, {0x8000 + (pointer & 4095)}
            ld t1, 0(t0)
            ori t1, t1, 128
            sd t1, 0(t0)
            sfence.vma
            sret
        """
        x, stats, mem = run(f"""
            li t0, {USER}
            csrw sepc, t0
            li a2, {VA}
            li a0, 73
            csrsi sstatus, 2
            sret
            .org 0x1000
            sd a0, 0(a2)
            ld a1, 0(a2)
        """, t, handler=handler, seed=12)
        require(x[21:25] == [1, 15, USER, VA] and x[25] & 0x122 == 0 and
                x[11] == 73 and stats["writes"] == 2 and not x[27], (name, x, stats))

        # Change satp from S while younger bare instructions may already be
        # buffered. The new page has different code at the same virtual PC.
        t = Tables(levels)
        t.map(0, 0x3000, RX)
        x, _, _ = run("""
            csrw satp, a2
            li a0, 13
            ebreak
            nop
            li a3, 93
            ebreak
            .org 0x3804
            li a0, 91
            csrr a1, satp
            csrw satp, zero
            ebreak
        """, t, setup=f"csrw satp, zero\nli a2, {t.satp}")
        require(x[10:14] == [91, t.satp, t.satp, 93], x)

        # A physical failure on an implicit read must report the access
        # type and virtual address of the original instruction.
        t = Tables(levels)
        t.satp = (levels + 5) << 60 | 0x30
        fault(run("", t, delegate=0), 1, 0x800, 0x800, 3)
        t = Tables(levels)
        t.map(VA, 0x30000, V, 1)
        fault(run("sd zero, 0(a2)", t, setup=f"li a2,{VA}"), 7, 0x800, VA)

        # MPRV changes data privilege only. A U-mode leaf is readable without
        # SUM in this case, but the M-mode instruction fetch remains physical.
        t = Tables(levels)
        t.map(VA, PA, RW | U)
        x, _, _ = run(f"""
            li t0, 0x20000
            csrw mstatus, t0
            li t0, {VA}
            ld a0, 0(t0)
            csrw mstatus, zero
            csrr a1, satp
            li t1, 0xf000000000000001
            csrw satp, t1
            csrr a2, satp
        """, t, mode=3)
        require(x[10:13] == [VALUE, t.satp, t.satp] and not x[27], x)
        # Flush a younger load that already encountered an invalid PTE.
        x, stats, _ = run("""
            li a0, 8
            div a1, a0, a0
            bnez a1, skip
            ld a2, 0(a3)
            sd a0, 0(a3)
        skip:
            li a4, 34
        """, t, setup="li a3,0x800000")
        require(x[14] == 34 and not x[27] and not stats["writes"] and stats["squashed"], (x, stats))
        print(f"PASS {name} split fetch, SFENCE.VMA, synonyms, LR/SC, SRET retry, MPRV and squash")

    # Permission to read from U is the intersection of both counter enables.
    for machine_enable, supervisor_enable in ((0, 7), (7, 0), (7, 7)):
        x, stats, _ = run("""
            rdcycle a0
            rdtime a1
            rdinstret a2
        """, mode=0, setup=f"csrwi mcounteren,{machine_enable}\ncsrwi scounteren,{supervisor_enable}")
        if machine_enable and supervisor_enable:
            require(0 < x[10] < x[11] and x[12] == stats["instret"] - 1 and not x[27], (x, stats))
        else:
            require(x[22:25] == [2, 0x800, 0xc0002573], x)

    # SEIP is a level input. Test the software latch separately from the
    # pin, delegation masking in S, vectored entry and interrupt priority.
    x, _, _ = run("""
        li a1, 2
        csrrs a2, mip, a1
        li a1, 512
        csrc mip, a1
        csrr a3, mip
    """, mode=3, irq=512)
    require(x[12:14] == [512, 514], x)
    setup = "li t0,0x222\ncsrw mideleg,t0\ncsrw mie,t0\ncsrwi mip,2"
    result = run("li a0,99", mode=0, setup=setup, irq=512,
                 vector=0x401, handler=".space 36\n" + SUPERVISOR)
    fault(result, (1 << 63) | 9, 0x800, 0)
    require(result[0][10] == 0, result[0])
    result = run("csrsi sstatus,2\nli a0, 99", setup=setup,
                 handler="csrci sip,2\n" + SUPERVISOR)
    fault(result, (1 << 63) | 1, 0x804, 0)
    require(result[0][25] & 0x122 == 0x120 and result[0][10] == 0, result[0])
    result = run("li a0,99", setup=setup + "\nli t0,0x888\ncsrs mie,t0",
                 irq=0xa88, mode=0)
    fault(result, (1 << 63) | 11, 0x800, 0, 3)
    # A nonzero rs1 naming a zero-valued register is still a write
    # attempt on a read-only CSR. CSRR[S/C] with x0 does not write.
    fault(run("csrrs a0, cycle, a1", setup="csrwi mcounteren,1"),
          2, 0x800, 0xc005a573)
    x, _, _ = run("""
        li t0, 79
        csrw minstret, t0
        csrr a0, minstret
        csrr a1, instret
        csrr a2, mstatus
        csrr a3, sstatus
    """, mode=3)
    require(x[10:12] == [79, 80] and x[12] >> 32 == 10 and x[13] >> 32 == 2, x)

    # Setting SSIP while external SEIP is high must not latch SEIP.
    x, _, _ = run("""
        csrsi mip, 2
        li t0, 150
    spin:
        addi t0, t0, -1
        bnez t0, spin
        csrr a0, mip
    """, mode=3, irq=512, irq_end=110)
    require(x[10] == 2 and not x[27], x)
    # Delegated timer interrupt, taken after SIE is set. Disable the
    # source and return to the interrupted instruction exactly once.
    handler = """
        csrr s6, scause
        csrr s7, sepc
        csrr s8, sstatus
        csrw sie, zero
        sret
    """
    x, _, _ = run("""
        csrsi sstatus, 2
        addi a0, a0, 1
        csrr a1, sstatus
    """, setup="li t0,32\ncsrw mideleg,t0\ncsrw mie,t0\ncsrw mip,t0", handler=handler)
    require(x[22:24] == [(1 << 63) | 5, 0x804] and x[24] & 0x122 == 0x120 and
            x[10] == 1 and x[11] & 0x122 == 0x22, x)

    # Timestamp the serial instruction immediately before the transition.
    # The next cycle retires xRET or the status write. Pulse SEIP in each
    # subsequent frontend stage, including the gap before rename.
    enable = "li t0,512\ncsrw mideleg,t0\ncsrw mie,t0\ncsrwi mcounteren,1"
    for op, body, setup, entry, status, pc, saved, stages in [
        ("MRET", ".org 0xffe", enable + "\nrdcycle s3", 0xffe, 2, 0xffe, 0x120, 3),
        ("SRET", "li t0,0x902\ncsrw sepc,t0\nrdcycle s3\nsret\n.org 0x902",
         enable, 0x800, 0, 0x902, 0, 2),
        ("SIE", "rdcycle s3\ncsrsi sstatus,2", enable, 0x800, 0, 0x808, 0x120, 2),
    ]:
        body += "\naddi a0,a0,1"
        args = dict(setup=setup, entry=entry, status=status)
        ref, _, _ = run(body, **args)
        require(ref[10] == 1 and ref[19] and not ref[27], (op, ref))
        for at in range(ref[19]+2, ref[19]+2+stages):
            result = run(body, irq=512, irq_begin=at, irq_end=at+1, **args)
            fault(result, (1 << 63) | 9, pc, 0)
            x = result[0]
            require(x[10] == 0 and x[25] & 0x122 == saved, (op, at, x))
    print("PASS one-cycle SEIP after MRET, SRET and SIE writes, including split fetch")

    # First measure the acceptance cycles, then interrupt on both sides of
    # each request. An accepted device read or AMO must never be replayed.
    trace = tmp / "irq.trace"
    program = """
        li a0, 0x10000
        li a1, 7
        li a2, 0x10000000
        sd a1,0(a0)
        amoadd.d.aqrl a3,a1,(a0)
        sd a3,0(a2)
        ld a4,0(a2)
        ld a5,0(a0)
        div a6,a5,a4
        fcvt.d.l f1,a5
        fcvt.d.l f2,a4
        fdiv.d f3,f1,f2
        fcvt.l.d a7,f3,rtz
        sd a7,8(a0)
    """
    # minstret starts at zero just before MRET. With no branches and
    # .option norvc the first handler instruction can predict sepc exactly.
    handler = """
        rdinstret s4
        addi s5,s5,1
        csrr s6,scause
        csrr s7,sepc
        csrw sie,zero
        sret
    """
    args = dict(handler=handler, status=0x2002, latency=12, seed=31, setup="""
        li t0,512
        csrw mideleg,t0
        csrw mie,t0
        csrwi mcounteren,4
        csrw minstret,zero
    """)
    _, ref, _ = run(program, trace=trace, **args)
    stamps = {int(row.split()[0]) for row in trace.read_text().splitlines()}
    interrupts = {t+delta for t in stamps for delta in (-1, 0, 1, 2)}
    interrupts.update(range(min(stamps), max(stamps), 7))
    resumed = set()
    for at in sorted(interrupts):
        if at >= ref["cycles"]-2:
            continue
        x, stats, mem = run(program, irq=512, irq_begin=at, **args)
        resumed.add(x[23])
        require(x[13:18] == [7, 7, 14, 2, 2] and x[21:23] == [1, (1 << 63) | 9] and
                1 <= x[20] <= ref["instret"] and x[23] == 0x800 + 4*(x[20]-1) and
                stats["io"] == 2 and stats["writes"] == 4 and stats["instret"] == ref["instret"] + 6 and
                struct.unpack_from("<QQ", mem, 0x10000) == (14, 2), (at, x, stats, ref))
    # Include AMO, device read, RAM read, DIV and FDIV restart points.
    require({0x810, 0x818, 0x81c, 0x820, 0x82c} <= resumed, sorted(resumed))
    print("PASS interrupt restart during AMO, MMIO, outstanding loads, DIV and FPU")
    print(f"PASS counter permissions, SEIP/SSIP/MEIP and priority, {count} privileged programs")


def boot(sim, tmp, cross, compare):
    source = Path(__file__).with_name("privilege.S").read_text()
    traps = [(13, 0x1010, 0x4000), (15, 0x1018, 0x5000), (13, 0x101c, 0),
             (3, 0x1020, 0x1020), (2, 0x1022, 0x100025f3), (8, 0x102a, 0)]
    layout = struct.Struct(f"<{4*len(traps)+1}Q")
    for levels in (3, 4):
        image = assemble(tmp, cross, f".equ LEVELS, {levels}\n" + source)
        _, x, _, _, mem = simulate(sim, tmp, image, priv=1, seed=219)
        words = layout.unpack_from(mem, 0x2000)
        require(x[31] == 9 and words[-1] == 61, (x, words))
        for i, (cause, pc, value) in enumerate(traps):
            require(words[i*4:i*4+4] == (cause, pc, value, 32), words)
        if compare:
            oracle = subprocess.run(["qemu-system-riscv64", "-machine", "virt", "-bios", "none",
                                     "-display", "none", "-monitor", "none", "-serial", "stdio",
                                     "-device", f"loader,file={tmp/'test.bin'},addr=0x80000000,force-raw=on"],
                                    capture_output=True, timeout=12, check=True)
            require(len(oracle.stdout) == layout.size, (oracle.stdout, oracle.stderr))
            expected = list(layout.unpack(oracle.stdout))
            # Both illegal-instruction bits and breakpoint PC are optional in stval.
            for i, (cause, _, value) in enumerate(traps):
                if cause in (2, 3) and expected[4*i+2] == 0:
                    expected[4*i+2] = value
            require(tuple(expected) == words, (expected, words))
        print(f"PASS Sv{12 + 9 * levels} M/S/U boot, {len(traps)} traps and data signature" +
              (" vs QEMU virt" if compare else ""))


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="rv-priv-") as tmp:
        compare = "--qemu" in sys.argv
        if not compare:
            main(sys.argv[1], Path(tmp), sys.argv[2])
        boot(sys.argv[1], Path(tmp), sys.argv[2], compare)
