    .option norvc
    .text
    .globl _start
_start:
    li t0, 84
    li t1, 3
    div t2, t0, t1
    addi s0, t2, 1          # blocked, can be bypassed
    li t2, 5                # WAW must not change s0's captured source
    add s1, t2, t1
    addi s2, s0, 1
    mul s3, s1, s2
    li s4, 1024
    sd s3, 0(s4)
    ld s5, 0(s4)
    div a0, s5, t1
    beq a0, a0, taken       # first encounter predicts fallthrough
    div s6, a0, t1          # result in flight at squash
    sd t1, 0(s4)            # no wrong-path store or fault
    ld zero, 1(zero)
    .word 0
taken:
    li s6, 17
    .rept 40
    addi s6, s6, 1          # exercise wraparound and stale result rejection
    .endr
    ld s7, 0(s4)
    ebreak
