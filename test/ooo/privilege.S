    # LEVELS is supplied by privileged.py. The very same image boots at
    # physical 0 on CoreOOO and at physical 0x80000000 on QEMU virt.
    .option norvc
    .text
    .globl _start
_start:
    auipc s0, 0
    addi t0, s0, 0x700
    csrw mtvec, t0
    beqz s0, tables
    # QEMU virt implements PMP. Give S/U access to all of its RAM.
    li t0, -1
    csrw pmpaddr0, t0
    li t0, 15
    csrw pmpcfg0, t0
tables:
    # Connect the zero-th entry of each table to the next physical page.
    li t0, 0x8000
    add t0, t0, s0
    li t1, 0x1000
    li t2, 3
1:  add t3, t0, t1
    srli t4, t3, 2
    ori t4, t4, 1
    sd t4, 0(t0)
    mv t0, t3
    addi t2, t2, -1
    bnez t2, 1b

    # Map S code, U code, S signature, U data and a read-only U alias.
    srli t3, s0, 2
    ori t4, t3, 0x4b
    sd t4, 0(t0)
    addi t3, t3, 1024
    ori t4, t3, 0x5b
    sd t4, 8(t0)
    addi t3, t3, 1024
    ori t4, t3, 0xc7
    sd t4, 16(t0)
    addi t3, t3, 1024
    ori t4, t3, 0xd7
    sd t4, 24(t0)
    ori t4, t3, 0x53
    sd t4, 40(t0)

    srli t0, s0, 12
    .if LEVELS == 3
    li t1, 0x8000000000000009
    .else
    li t1, 0x9000000000000008
    .endif
    or t0, t0, t1
    csrw satp, t0
    sfence.vma
    li t0, 0xb10c
    csrw medeleg, t0
    li t0, 0x400
    csrw mepc, t0
    li t0, 0x800
    csrw mstatus, t0
    mret

    .org 0x400
supervisor:
    li t0, 0x600
    csrw stvec, t0
    li s1, 0x2000
    li t0, 0x1000
    csrw sepc, t0
    csrsi sstatus, 2
    li t0, 32
    csrs sstatus, t0
    sret

    .org 0x600
handle:
    csrr t0, scause
    csrr t1, sepc
    csrr t2, stval
    csrr t3, sstatus
    andi t3, t3, 0x122
    sd t0, 0(s1)
    sd t1, 8(s1)
    sd t2, 16(s1)
    sd t3, 24(s1)
    addi s1, s1, 32
    li t4, 8
    beq t0, t4, done
    # Only the breakpoint in this image is a 16-bit instruction.
    li t4, 3
    addi t1, t1, 2
    beq t0, t4, resume
    addi t1, t1, 2
resume:
    csrw sepc, t1
    sret
done:
    sd a1, 0(s1)
    ecall

    .org 0x700
machine:
    csrr t6, mcause
    beqz s0, stop
    # QEMU virt serial output and test finisher.
    li t0, 0x2000
    add t0, t0, s0
    li t1, 6*32+8
    li t2, 0x10000000
2:  lbu t3, 0(t0)
    sb t3, 0(t2)
    addi t0, t0, 1
    addi t1, t1, -1
    bnez t1, 2b
    li t0, 0x100000
    li t1, 0x5555
    li t2, 9
    beq t6, t2, 3f
    li t1, 0x13333
3:  sw t1, 0(t0)
stop:
    ebreak

    .org 0x1000
user:
    li a0, 0x3000
    li a1, 61
    sd a1, 0(a0)
    li a2, 0x4000
    ld a1, 0(a2)
    li a2, 0x5000
    sd zero, 0(a2)
    ld a1, 0(zero)
    .half 0x9002                  # C.EBREAK, resume at a halfword boundary
    csrr a1, sstatus
    ld a1, 0(a0)
    ecall
