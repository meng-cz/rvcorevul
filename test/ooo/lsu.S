    .option norvc
    .globl _start
_start:
    lui t0, 0x10
    li t1, 99
    li t2, 3
    li t3, 0x77
    li t4, -1
    .rept 8
    nop
    .endr
    # The delayed store occupies slot 14. The third store wraps to slot 0.
    div t5, t1, t2
    sd t5, 0(t0)
    sh t4, 2(t0)
    sb t3, 3(t0)
    ld s0, 8(t0)            # different address, may pass the pending store
    ld s1, 0(t0)            # wait for t5, then combine three older stores
    sw t4, 20(t0)
    sb t3, 21(t0)
    ld s2, 16(t0)           # merge with the read snapshot
    lwu s3, 20(t0)
    fence rw,rw

    # The store address is unknown until the division completes. A load
    # from the matching address must not sample old memory.
    li t1, 0x20000
    li t2, 2
    div t5, t1, t2
    sd t3, 0(t5)
    ld s4, 0(t0)
    fence rw,rw
    ld s5, 0(t0)
    ebreak
