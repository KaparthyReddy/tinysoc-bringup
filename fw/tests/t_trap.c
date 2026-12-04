/* fw/tests/t_trap.c : synchronous exceptions - cause, epc, tval, resume, register preservation */
#include "nostd_test.h"
#include "test_util.h"

static uint32_t scratch[4] __attribute__((aligned(16)));
static volatile uint32_t resume_pc;
static volatile uint32_t sink;

/* resume at an address the test stored in resume_pc */
static uint32_t go_resume(uint32_t cause, uint32_t epc, uint32_t tval)
{
    (void)cause; (void)epc; (void)tval;
    return resume_pc;
}

#define EXPECT_TRAP(stmt, cause, tval_expect, count)              \
    do {                                                          \
        stmt;                                                     \
        NT_ASSERT_EQ(nt_trap_count, (count));                     \
        NT_ASSERT_EQ(nt_last_cause, (cause));                     \
        NT_ASSERT_EQ(nt_last_tval, (tval_expect));                \
    } while (0)

NT_TEST(ecall_ebreak)
{
    uint32_t a_ecall, a_ebreak;
    nt_set_exception_handler(CAUSE_ECALL_M, nt_skip_insn);
    nt_set_exception_handler(CAUSE_BREAKPOINT, nt_skip_insn);

    __asm__ volatile ("la %0, 1f\n\t1: ecall" : "=r"(a_ecall));
    NT_ASSERT_EQ(nt_trap_count, 1u);
    NT_ASSERT_EQ(nt_last_cause, CAUSE_ECALL_M);
    NT_ASSERT_EQ(nt_last_epc, a_ecall);
    NT_ASSERT_EQ(nt_last_tval, 0u);

    __asm__ volatile ("la %0, 1f\n\t1: ebreak" : "=r"(a_ebreak));
    NT_ASSERT_EQ(nt_trap_count, 2u);
    NT_ASSERT_EQ(nt_last_cause, CAUSE_BREAKPOINT);
    NT_ASSERT_EQ(nt_last_epc, a_ebreak);
    NT_ASSERT_EQ(nt_last_tval, a_ebreak);
    return 0;
}

NT_TEST(illegal_instructions)
{
    nt_set_exception_handler(CAUSE_ILLEGAL, nt_skip_insn);

    EXPECT_TRAP(__asm__ volatile (".word 0xFFFFFFFF"), CAUSE_ILLEGAL, 0xFFFFFFFFu, 1u);
    /* MUL: the M extension is not implemented, so it must trap */
    EXPECT_TRAP(__asm__ volatile (".word 0x02A50533" ::: "a0"), CAUSE_ILLEGAL, 0x02A50533u, 2u);
    __asm__ volatile ("fence");                                /* a NOP, must not trap */
    NT_ASSERT_EQ(nt_trap_count, 2u);
    return 0;
}

NT_TEST(misaligned_access)
{
    nt_set_exception_handler(CAUSE_LOAD_MISALIGNED, nt_skip_insn);
    nt_set_exception_handler(CAUSE_STORE_MISALIGNED, nt_skip_insn);

    volatile uint32_t off = 1;
    uint32_t base = (uint32_t)scratch;

    EXPECT_TRAP(sink = *(volatile uint32_t *)(base + off),     CAUSE_LOAD_MISALIGNED,  base + 1u, 1u);
    EXPECT_TRAP(sink = *(volatile uint16_t *)(base + off),     CAUSE_LOAD_MISALIGNED,  base + 1u, 2u);
    EXPECT_TRAP(sink = *(volatile uint32_t *)(base + off + 1), CAUSE_LOAD_MISALIGNED,  base + 2u, 3u);
    EXPECT_TRAP(*(volatile uint32_t *)(base + off + 2) = 1,    CAUSE_STORE_MISALIGNED, base + 3u, 4u);
    EXPECT_TRAP(*(volatile uint16_t *)(base + off) = 1,        CAUSE_STORE_MISALIGNED, base + 1u, 5u);

    /* aligned halfwords and any byte access are fine */
    sink = *(volatile uint16_t *)(base + off + 1);
    sink = *(volatile uint8_t *)(base + off);
    NT_ASSERT_EQ(nt_trap_count, 5u);
    return 0;
}

NT_TEST(access_faults)
{
    nt_set_exception_handler(CAUSE_LOAD_ACCESS, nt_skip_insn);
    nt_set_exception_handler(CAUSE_STORE_ACCESS, nt_skip_insn);

    volatile uint32_t unmapped = 0x40000000u;
    volatile uint32_t after_rom = BOOTROM_BASE + BOOTROM_SIZE;     /* first byte past the ROM */
    volatile uint32_t after_sys = SYSCTRL_BASE + 0x1000u;          /* first byte past SYSCTRL */
    volatile uint32_t rom_off = BOOTROM_BASE;

    EXPECT_TRAP(sink = *(volatile uint32_t *)unmapped,   CAUSE_LOAD_ACCESS,  0x40000000u, 1u);
    EXPECT_TRAP(*(volatile uint32_t *)unmapped = 1,      CAUSE_STORE_ACCESS, 0x40000000u, 2u);
    EXPECT_TRAP(sink = *(volatile uint32_t *)after_rom,  CAUSE_LOAD_ACCESS,  after_rom,   3u);
    EXPECT_TRAP(sink = *(volatile uint32_t *)after_sys,  CAUSE_LOAD_ACCESS,  after_sys,   4u);
    /* the boot ROM is read-only */
    EXPECT_TRAP(*(volatile uint32_t *)(rom_off + 0x100u) = 0, CAUSE_STORE_ACCESS, 0x100u, 5u);

    sink = *(volatile uint32_t *)rom_off;                          /* reading it is fine */
    NT_ASSERT(sink != 0u);
    NT_ASSERT_EQ(nt_trap_count, 5u);
    return 0;
}

NT_TEST(instruction_faults)
{
    nt_set_exception_handler(CAUSE_INSN_ACCESS, go_resume);
    nt_set_exception_handler(CAUSE_INSN_MISALIGNED, go_resume);

    /* jump into unmapped memory: the fetch fails, the handler resumes at label 1 */
    __asm__ volatile (
        "la   t0, 1f\n\t"
        "sw   t0, %0\n\t"
        "li   t1, 0x40000000\n\t"
        "jr   t1\n\t"
        "1:"
        : "=m"(resume_pc) :: "t0", "t1");
    NT_ASSERT_EQ(nt_trap_count, 1u);
    NT_ASSERT_EQ(nt_last_cause, CAUSE_INSN_ACCESS);
    NT_ASSERT_EQ(nt_last_epc, 0x40000000u);
    NT_ASSERT_EQ(nt_last_tval, 0x40000000u);

    /* jump to a target with bit 1 set: instruction-address-misaligned, jr itself traps */
    __asm__ volatile (
        "la   t0, 1f\n\t"
        "sw   t0, %0\n\t"
        "la   t1, 1f\n\t"
        "addi t1, t1, 2\n\t"
        "jr   t1\n\t"
        "1:"
        : "=m"(resume_pc) :: "t0", "t1");
    NT_ASSERT_EQ(nt_trap_count, 2u);
    NT_ASSERT_EQ(nt_last_cause, CAUSE_INSN_MISALIGNED);
    NT_ASSERT_EQ(nt_last_tval, resume_pc + 2u);
    return 0;
}

NT_TEST(trap_preserves_registers)
{
    uint32_t r0, r1, r2, r3;
    nt_set_exception_handler(CAUSE_ECALL_M, nt_skip_insn);
    __asm__ volatile (
        "li t0, 0x11111111\n\t"
        "li t1, 0x22222222\n\t"
        "li t2, 0x33333333\n\t"
        "li a3, 0x44444444\n\t"
        "ecall\n\t"
        "mv %0, t0\n\t"
        "mv %1, t1\n\t"
        "mv %2, t2\n\t"
        "mv %3, a3"
        : "=&r"(r0), "=&r"(r1), "=&r"(r2), "=&r"(r3) :: "t0", "t1", "t2", "a3");
    NT_ASSERT_EQ(r0, 0x11111111u);
    NT_ASSERT_EQ(r1, 0x22222222u);
    NT_ASSERT_EQ(r2, 0x33333333u);
    NT_ASSERT_EQ(r3, 0x44444444u);
    return 0;
}

int main(void)
{
    static const nt_test_t tests[] = {
        NT_CASE(ecall_ebreak), NT_CASE(illegal_instructions), NT_CASE(misaligned_access),
        NT_CASE(access_faults), NT_CASE(instruction_faults), NT_CASE(trap_preserves_registers),
    };
    nt_init();
    return nt_run(tests, NT_ARRAY_SIZE(tests));
}
