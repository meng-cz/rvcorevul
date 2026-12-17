    .text
    .globl _start
_start:
    li t0, 8
    fcvt.d.w f0, t0
    li t1, 3
    fcvt.d.w f1, t1
    frflags zero            # wait for the source FP instructions to retire
    li t1, 2
    div t2, t0, t1
    bnez t2, correct
    fdiv.d f2, f0, f1       # wrong-path 8/3 would set NX
    fsd f2, 1024(zero)
    .word 0
correct:
    .rept 24
    addi t1, t1, 1          # reuse the old ROB slot before the FPU responds
    .endr
    fadd.d f2, f0, f0
    fcvt.w.d s0, f2
    frflags s1
    ld s2, 1024(zero)
    li t0, 3
    csrrwi s3, frm, 1
    fcvt.d.w f3, t0
    fdiv.d f4, f0, f3
    fcvt.w.d s4, f4, dyn
    frflags s5
    csrrwi s6, fcsr, 0
    ebreak
