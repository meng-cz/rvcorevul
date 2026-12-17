    .text
    .globl _start
    .option rvc
_start:
    li s0, 96
    la s1, outer
    li a0, 0
    li a1, 0
loop:
    # The same return site alternates between a 2-byte and a 4-byte call.
    c.jalr s1
    jal ra, outer
    addi s0, s0, -1
    bnez s0, loop

    jal ra, guard
    fence.i
    # Coroutine switch. Pop x1 and push x5, then return through x5.
    jal ra, fiber
    c.jr x5

outer:
    jal x5, inner
    c.jr ra
inner:
    addi a0, a0, 1
    c.jr x5

guard:
    divu t1, a0, a0
    bnez t1, resume
    # Fetch can run ahead of DIVU and push a younger link.
    jal ra, poison
poison:
    addi a1, a1, 1
    j poison
resume:
    c.jr ra
fiber:
    jalr x5, 0(ra)
    addi a0, a0, 1
    c.ebreak
