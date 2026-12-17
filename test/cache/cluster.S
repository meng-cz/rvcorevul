// Every hart starts at the same reset vector. In paged runs each hart
// has its own root. Hart 1 uses a different VA for the same shared page.
    .text
    .globl _start
    .option norvc
_start:
    csrr s0, mhartid
    li s1, 0x10000
    li s2, 0x10000000
    li s3, CLIENTS
    li s4, 1
    la t0, fail_m
    csrw mtvec, t0
#if LEVEL != 3
    li s2, 0x19000
    beqz s0, 1f
    li s1, 0x18000
1:
    li t0, 0x8000000000000012
    slli t1, s0, 1
    add t1, t1, s0
    add t0, t0, t1
    csrw satp, t0
    sfence.vma
    li t0, 0x2800
    csrw mstatus, t0
    la t0, supervisor
    csrw mepc, t0
    mret
supervisor:
#if LEVEL == 1
    j run
#elif LEVEL == 2
    beqz s0, run
#endif
    la t0, run
    csrw sepc, t0
    sret
#else
    j run
#endif
fail_m:
    csrr t1, mcause
    li t0, 0x10e00
    slli t2, s0, 6
    add t0, t0, t2
    csrr t2, mtval
    sd t2, 8(t0)
    csrr t2, mepc
    sd t2, 16(t0)
    ori t1, t1, 0x400
    sd t1, 0(t0)
1:  j 1b

// Each barrier has a separate counter and uses the same physical address
// on both harts. Waiters acquire before inspecting a peer's writes.
    .macro barrier offset
    addi t0, s1, \offset
    amoadd.d.aqrl zero, s4, (t0)
1:  ld t1, 0(t0)
    bne t1, s3, 1b
    fence r,rw
    .endm

    .org 0x2000
    .option rvc
run:
#ifdef PROBE
    // Device PMA has no LR/SC or AMOs. These must never reach the device.
    .option norvc
#if PROBE == 1
    lr.d t0, (s2)
#elif PROBE == 2
    sc.w t0, s4, (s2)
#elif PROBE == 3
    amoadd.d t0, s4, (s2)
#elif PROBE == 4
    amoadd.d t0, s4, (s1)
#endif
    j fail_m
    .option rvc
#endif
    li s5, 0xe00
    add s5, s5, s1
    slli t0, s0, 6
    add s5, s5, t0
    li s6, ROUNDS
    li s7, 0
    li s8, 0
    addi s9, s1, 8
    addi s10, s1, 16
    // Adjacent words share a line, +2048 aliases both cache indexes.
    slli t0, s0, 3
    addi s11, s1, 192
    add s11, s11, t0
    li t1, 2048
    add a6, s11, t1
    jal ra, patch
    li t0, 7
    bne a0, t0, fail
    barrier 32
again:
    amoadd.d.aqrl t0, s4, (s1)
    add s7, s7, t0
    // A constrained LR/SC loop with no intervening data access.
1:  lr.d.aq t0, (s9)
    addi t0, t0, 1
    sc.d.rl t1, t0, (s9)
    add s8, s8, t1
    bnez t1, 1b
    // The lock protects a non-atomic read/modify/write.
2:  amoswap.w.aq t1, s4, (s10)
    bnez t1, 2b
    ld t2, 24(s1)
    addi t2, t2, 1
    sd t2, 24(s1)
    amoswap.w.rl zero, zero, (s10)
    ld t2, 0(s11)
    addi t2, t2, 1
    sd t2, 0(s11)
    ld t3, 0(a6)
    addi t3, t3, 3
    sd t3, 0(a6)
#ifdef BENCH
    // Exercise both shared multiply pipelines once per block, comparing
    // exact double-precision 2*n*n against the integer result.
    andi t0, s6, 15
    bne t0, s4, 3f
    fcvt.d.l f1, s6
    fmul.d f2, f1, f1
    fmadd.d f3, f1, f1, f2
    mul t1, s6, s6
    slli t1, t1, 1
    fcvt.l.d t0, f3
    bne t0, t1, fail
    ld t2, 264(s5)
    add t2, t2, t0
    sd t2, 264(s5)
3:
#endif
    addi s6, s6, -1
    bnez s6, again
    sd s7, 8(s5)
    sd s8, 16(s5)
    barrier 40

    // Publish both data and new code. Each consumer must execute FENCE.I.
    bnez s0, receive
    li t0, 0x12345678
    sd t0, 64(s1)
    la t0, patch
    li t1, 0x02a0
    sh t1, 2(t0)
    fence rw,w
    sd s4, 72(s1)
receive:
    ld t0, 72(s1)
    beqz t0, receive
    fence r,rw
    ld t1, 64(s1)
    sd t1, 24(s5)
    fence.i
    jal ra, patch
    sd a0, 32(s5)
    // Float loads through the same D port, including NaN boxing for FLW.
    li t0, 0x3f800000
    sw t0, 40(s5)
    flw f0, 40(s5)
    fadd.s f1, f0, f0
    fsd f1, 40(s5)
    // Test high-lane LR.W and SC.W, then check AMO.W sign extension.
    li t0, -1
    sw t0, 52(s5)
    addi t0, s5, 52
1:  lr.w.aq t1, (t0)
    sc.w.rl t2, t1, (t0)
    bnez t2, 1b
    amoadd.w t2, s4, (t0)
    bne t2, t1, fail
    sd t2, 48(s5)
    barrier 80
#if CLIENTS == 2
    // Force an ABA interference. The writer stores the original bits.
    addi a0, s1, 128
    bnez s0, interfere
    lr.d t0, (a0)
    sd s4, 136(s1)
1:  ld t1, 144(s1)
    beqz t1, 1b
    sc.d t2, s4, (a0)
    beqz t2, fail
    j litmus
interfere:
    ld t1, 136(s1)
    beqz t1, interfere
    sd zero, 0(a0)
    fence w,w
    sd s4, 144(s1)
litmus:
    // Store buffering with full fences. Both reads returning 0 is forbidden.
    barrier 88
    slli t0, s0, 3
    add t0, s1, t0
    xori t1, t0, 8
    sd s4, 256(t0)
    fence rw,rw
    ld t2, 256(t1)
    sd t2, 56(s5)
#endif
#include "order.S"
    // Exercise every AMO through the actual decoder and writeback path.
    // Each hart owns a scratch doubleword. W operations use its high lane
    // and must preserve the low lane and ignore the high half of rs2.
    addi a0, s5, 256
    addi a3, a0, 4
    li a1, -7
    li a2, 11
    li a4, 0x800000000000000b
    .macro amo_pair op, expected
    sd a1, 0(a0)
    \op\().d.aqrl t0, a2, (a0)
    bne t0, a1, fail
    ld t1, 0(a0)
    li t2, \expected
    bne t1, t2, fail
    sw a1, 0(a0)
    sw a1, 0(a3)
    \op\().w.aqrl t0, a4, (a3)
    bne t0, a1, fail
    lw t1, 0(a3)
    bne t1, t2, fail
    lw t1, 0(a0)
    bne t1, a1, fail
    .endm
    amo_pair amoadd, 4
    amo_pair amoswap, 11
    amo_pair amoxor, -14
    amo_pair amoor, -5
    amo_pair amoand, 9
    amo_pair amomin, -7
    amo_pair amomax, 11
    amo_pair amominu, 11
    amo_pair amomaxu, -7
    // Only one hart touches MMIO. Exactly one write and one read.
    bnez s0, finish
    li t0, 0x123
    sd t0, 0(s2)
    fence iorw,iorw
    ld t1, 0(s2)
    bne t1, t0, fail
finish:
    fence rw,rw
    li t0, 0x600d
    add t0, t0, s0
    sd t0, 0(s5)
#if defined(BENCH) && CLIENTS == 1
    // Uncached harness stops at a trap after the last store drains.
    fence rw,rw
    ebreak
#endif
1:  j 1b
fail:
    li t0, 0xbad
    sd t0, 0(s5)
1:  j 1b

    .org 0x31be
    .option norvc
patch:
    addi a0, zero, 7
    ret
