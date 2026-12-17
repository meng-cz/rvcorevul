    .text
    .globl _start
    .option rvc
_start:
    c.li s0, 1
    .option push
    .option norvc
    addi s1, s0, 4          # 32-bit instruction at byte offset 2
    .option pop
    c.addi s0, -2
    c.addiw s0, 3
    c.slli s0, 33
    c.srai s0, 32
    c.srli s0, 1
    c.andi s0, 3
    c.sub s1, s0
    c.xor s1, s0
    c.or s1, s0
    c.and s1, s0
    c.subw s1, s0
    c.addw s1, s0
    c.mv s2, s1
    c.add s2, s0
    c.lui s3, 1
    mv sp, s3
    c.addi16sp sp, -128
    c.addi4spn a0, sp, 256
    c.sw s1, 68(a0)
    c.lw a1, 68(a0)
    c.sd s0, 200(a0)
    c.ld a2, 200(a0)
    c.sdsp s2, 488(sp)
    c.ldsp s4, 488(sp)
    c.swsp s3, 244(sp)
    c.lwsp s5, 244(sp)
    c.fld fa0, 200(a0)
    c.fsd fa0, 144(a0)
    c.fldsp ft0, 488(sp)
    c.fsdsp ft0, 456(sp)
    c.ld a3, 144(a0)
    c.ldsp s6, 456(sp)
    c.li a4, 7
loop:
    c.addi a4, -1
    c.bnez a4, loop
    c.beqz a4, skip
    .word 0
skip:
    la t0, subroutine
    c.jalr t0
returned:
    la t0, returned
    sub s7, ra, t0
    c.j end
subroutine:
    c.li a5, 13
    c.jr ra
end:
    c.ebreak
