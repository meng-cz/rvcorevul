    .text
    .globl _start
_start:
    li t0, 1024
    li t1, -7
    sd t1, 0(t0)
    lr.d.aq s0, (t0)
    sc.d.rl s1, zero, (t0)
    sc.d s2, t1, (t0)
    ld s3, 0(t0)
    addi t0, t0, 4
    sw t1, 0(t0)
    lr.w s4, (t0)
    sc.w s5, zero, (t0)
    lr.w s6, (t0)
    sw t1, 0(t0)
    sc.w s7, zero, (t0)
    lw s8, 0(t0)
    fence rw,rw
    rdinstret s9
    rdcycle s10
    ebreak
