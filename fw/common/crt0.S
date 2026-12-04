/* fw/common/crt0.S
 * Startup code shared by the boot ROM and SRAM test images.
 *  - zeroes every register (the register file has no reset)
 *  - sets sp, mtvec
 *  - copies .data (if its load address differs) and zeroes .bss
 *  - calls main(); its return value is the test result:
 *      0       -> PASS  (SYSCTRL TEST_RESULT = 1)
 *      n != 0  -> FAIL  (SYSCTRL TEST_RESULT = n << 1)
 *  - a trap entry that saves all registers and calls nt_trap_dispatch()
 *    (weak: if the framework is not linked, any trap = FAIL code 0x7E).
 */

    .equ SYSCTRL_TEST_RESULT, 0x10005010

    .weak nt_trap_dispatch

    .section .text.init, "ax", @progbits
    .globl _start
_start:
    li x1,  0
    li x2,  0
    li x3,  0
    li x4,  0
    li x5,  0
    li x6,  0
    li x7,  0
    li x8,  0
    li x9,  0
    li x10, 0
    li x11, 0
    li x12, 0
    li x13, 0
    li x14, 0
    li x15, 0
    li x16, 0
    li x17, 0
    li x18, 0
    li x19, 0
    li x20, 0
    li x21, 0
    li x22, 0
    li x23, 0
    li x24, 0
    li x25, 0
    li x26, 0
    li x27, 0
    li x28, 0
    li x29, 0
    li x30, 0
    li x31, 0

    la   sp, _stack_top
    la   t0, _trap_entry
    csrw mtvec, t0

    /* copy .data from load address to run address (skipped if identical) */
    la   t0, _data_lma
    la   t1, _data_start
    la   t2, _data_end
    beq  t0, t1, 2f
1:  bgeu t1, t2, 2f
    lw   t3, 0(t0)
    sw   t3, 0(t1)
    addi t0, t0, 4
    addi t1, t1, 4
    j    1b

    /* zero .bss */
2:  la   t0, _bss_start
    la   t1, _bss_end
3:  bgeu t0, t1, 4f
    sw   zero, 0(t0)
    addi t0, t0, 4
    j    3b

4:  call main
    /* fall through: a0 = result */

    .globl _exit
_exit:
    li   t0, SYSCTRL_TEST_RESULT
    beqz a0, 5f
    slli t1, a0, 1
    j    6f
5:  li   t1, 1
6:  sw   t1, 0(t0)
7:  wfi
    j    7b

/* ------------------------------------------------------------------ */
/* Trap entry: save everything, call C, restore, mret                  */
/* ------------------------------------------------------------------ */
    .balign 4
    .globl _trap_entry
_trap_entry:
    addi sp, sp, -128
    sw   x1,    4(sp)
    sw   x3,   12(sp)
    sw   x4,   16(sp)
    sw   x5,   20(sp)
    sw   x6,   24(sp)
    sw   x7,   28(sp)
    sw   x8,   32(sp)
    sw   x9,   36(sp)
    sw   x10,  40(sp)
    sw   x11,  44(sp)
    sw   x12,  48(sp)
    sw   x13,  52(sp)
    sw   x14,  56(sp)
    sw   x15,  60(sp)
    sw   x16,  64(sp)
    sw   x17,  68(sp)
    sw   x18,  72(sp)
    sw   x19,  76(sp)
    sw   x20,  80(sp)
    sw   x21,  84(sp)
    sw   x22,  88(sp)
    sw   x23,  92(sp)
    sw   x24,  96(sp)
    sw   x25, 100(sp)
    sw   x26, 104(sp)
    sw   x27, 108(sp)
    sw   x28, 112(sp)
    sw   x29, 116(sp)
    sw   x30, 120(sp)
    sw   x31, 124(sp)

    csrr a0, mcause
    csrr a1, mepc
    csrr a2, mtval
    la   t0, nt_trap_dispatch
    beqz t0, 9f
    jalr t0                 /* returns the mepc to resume at, in a0 */
    csrw mepc, a0

    lw   x1,    4(sp)
    lw   x3,   12(sp)
    lw   x4,   16(sp)
    lw   x5,   20(sp)
    lw   x6,   24(sp)
    lw   x7,   28(sp)
    lw   x8,   32(sp)
    lw   x9,   36(sp)
    lw   x10,  40(sp)
    lw   x11,  44(sp)
    lw   x12,  48(sp)
    lw   x13,  52(sp)
    lw   x14,  56(sp)
    lw   x15,  60(sp)
    lw   x16,  64(sp)
    lw   x17,  68(sp)
    lw   x18,  72(sp)
    lw   x19,  76(sp)
    lw   x20,  80(sp)
    lw   x21,  84(sp)
    lw   x22,  88(sp)
    lw   x23,  92(sp)
    lw   x24,  96(sp)
    lw   x25, 100(sp)
    lw   x26, 104(sp)
    lw   x27, 108(sp)
    lw   x28, 112(sp)
    lw   x29, 116(sp)
    lw   x30, 120(sp)
    lw   x31, 124(sp)
    addi sp, sp, 128
    mret

9:  li   a0, 0x7E           /* no dispatcher linked: unexpected trap = FAIL */
    j    _exit
