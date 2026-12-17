#!/usr/bin/env python3
"""Run the same architectural checks on the blocking five-stage pipeline."""
import argparse
from pathlib import Path
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "ooo"))
import check
import pipeline
import privileged


def refetch(sim, tmp, cross):
    # Leave a taken BTB entry for PC 0. Change that word into two compressed
    # instructions and verify that EX repairs the old target after FENCE.I.
    image = check.assemble(tmp, cross, """
        .option norvc
        .globl _start
    _start:
        j patch
        ebreak
    patch:
        li t0, 0x0505451d    # c.li a0,7; c.addi a0,1
        sw t0, 0(zero)
        fence.i
        j _start
    """)
    trap, x, _, stats, _ = check.simulate(sim, tmp, image, seed=31, block_writes=7)
    check.require(trap[:2] == (5, 4) and x[10] == 8 and stats["writes"] == 1 and
                  stats["instret"] == 8, (trap, x, stats))
    print("PASS FENCE.I replaced a predicted jump with two compressed instructions")


def interrupt_math(sim, tmp, cross):
    # The handler reuses the busy unit before the interrupted operation has
    # returned. Skip that operation on MRET so a leaked write is observable.
    for pending, handler in [("div a0,a1,a2", "mul a3,a1,a2"),
                             ("fdiv.d f3,f1,f2", "fadd.d f4,f1,f1")]:
        image = check.assemble(tmp, cross, f"""
            .option norvc
            .globl _start
        _start:
            li t0,0x100
            csrw mtvec,t0
            csrsi mie,8
            csrsi mstatus,8
            li a1,10
            li a2,3
            fcvt.d.l f1,a1
            fcvt.d.l f2,a2
            j stamp
            .org 0x80
        stamp:
            rdcycle s0
            {pending}
            ebreak
            .org 0x100
            {handler}
            csrr s1,mepc
            csrr s2,mcause
            addi t0,s1,4
            csrw mepc,t0
            mret
        """)
        trap, ref, fp, _, _ = check.simulate(sim, tmp, image)
        check.require(trap[:2] == (5, 0x88) and ref[8] and (ref[10] == 3 or fp[3]), (trap, ref))
        at = ref[8] + 2
        trap, x, f, _, _ = check.simulate(sim, tmp, image, priv=1, irq=8,
                                           irq_begin=at, irq_end=at + 1)
        check.require(trap[:2] == (5, 0x88) and trap[4] == 0 and x[9] == 0x84 and
                      x[18] == (1 << 63) | 3 and x[10] == 0 and f[3] == 0 and
                      (x[13] == 30 if pending.startswith("div") else f[4] == 0x4034000000000000),
                      (pending, trap, x, f))
    print("PASS MSIP during DIV and FDIV, reuse in handler, discarded results and flags")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("sim")
    parser.add_argument("cross")
    parser.add_argument("suite", choices=("gc", "priv", "diff"))
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="rv-inorder-") as tmp:
        target = args.sim, Path(tmp), args.cross
        if args.suite == "gc":
            check.directed(*target, inorder=True)
            check.atomic_matrix(*target)
            check.division_matrix(*target)
            check.precise(*target)
            refetch(*target)
            check.encodings(*target)
            check.random_memory(*target)
        elif args.suite == "priv":
            interrupt_math(*target)
            privileged.main(*target)
            privileged.boot(*target, compare=False)
        else:
            check.differential(*target)
            pipeline.floating(*target)
            pipeline.floating_state(*target)
            pipeline.dependencies(*target, inorder=True)
            privileged.boot(*target, compare=True)


if __name__ == "__main__":
    main()
