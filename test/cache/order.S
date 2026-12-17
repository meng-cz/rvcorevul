// Each trial uses fresh locations. Keep observations in RAM until the host
// checks them, including the zero outcomes. Address offsets are physical
// page offsets even when different harts use different VAs for that page.
#if CLIENTS > 1
    addi a0, s1, 0x300
    li a1, 16
    li a7, 0x900
    add a7, a7, s1
order_trial:
#if CLIENTS == 2
    // Reversed load order and missing store visibility would allow (0,0)
    // in SB. Separate the two sets of addresses from the MP payload.
    slli t0, s0, 3
    add a2, a0, t0
    xori a3, a2, 8
    sd s4, 0(a2)
    fence rw,rw
    ld t1, 0(a3)
    addi t1, t1, 1
    sd t1, 16(a2)

    // LB with data dependencies. Each stored value depends on the
    // preceding load. A cycle in which both read a peer write is forbidden.
    ld t1, 32(a3)
    addi t1, t1, 1
    sd t1, 32(a2)

    // Release/acquire message passing, payload on a different cache line.
    bnez s0, acquire
    sd a1, 0(a7)
    addi t0, a0, 48
    amoswap.d.rl zero, s4, (t0)
    j next_trial
acquire:
    addi t0, a0, 48
1:  lr.d.aq t1, (t0)
    beqz t1, 1b
    ld t1, 0(a7)
    sd t1, 56(a0)
#else
    // IRIW with ordered readers. Harts 0 and 1 publish X and Y.
    // Harts 2 and 3 read X,Y and Y,X respectively.
    andi t0, s0, 1
    slli t0, t0, 3
    add a2, a0, t0
    xori a3, a2, 8
    bltu s4, s0, reader
    sd s4, 0(a2)
    j next_trial
reader:
    ld t1, 0(a2)
    fence r,r
    ld t2, 0(a3)
    slli t1, t1, 1
    or t1, t1, t2
    addi t1, t1, 1
    sd t1, 16(a2)
#endif
next_trial:
    addi a0, a0, 64
    addi a7, a7, 8
    addi a1, a1, -1
    bnez a1, order_trial
#endif
