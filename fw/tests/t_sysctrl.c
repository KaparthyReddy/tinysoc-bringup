/* fw/tests/t_sysctrl.c : SYSCTRL identity and register behaviour */
#include "nostd_test.h"
#include "test_util.h"

NT_TEST(identity)
{
    NT_ASSERT_EQ(SYS_CHIP_ID, SOC_CHIP_ID_VALUE);
    NT_ASSERT_EQ(SYS_REVISION, 1u);
    NT_ASSERT_EQ(SYS_RESET_CAUSE, 1u);
    NT_ASSERT(SYS_CLK_HZ >= 1000000u);
    NT_ASSERT(SYS_BOOT_MODE <= 3u);
    return 0;
}

NT_TEST(scratch_rw)
{
    SYS_SCRATCH = 0xA5A5F00Fu;
    NT_ASSERT_EQ(SYS_SCRATCH, 0xA5A5F00Fu);
    SYS_SCRATCH = 0;
    NT_ASSERT_EQ(SYS_SCRATCH, 0u);
    return 0;
}

NT_TEST(read_only_registers_ignore_writes)
{
    uint32_t boot = SYS_BOOT_MODE, clk = SYS_CLK_HZ;
    SYS_CHIP_ID   = 0;
    SYS_REVISION  = 0;
    SYS_BOOT_MODE = boot ^ 3u;
    SYS_CLK_HZ    = 0;
    NT_ASSERT_EQ(SYS_CHIP_ID, SOC_CHIP_ID_VALUE);
    NT_ASSERT_EQ(SYS_REVISION, 1u);
    NT_ASSERT_EQ(SYS_BOOT_MODE, boot);
    NT_ASSERT_EQ(SYS_CLK_HZ, clk);
    return 0;
}

NT_TEST(test_result_zero_does_not_end_test)
{
    SYS_TEST_RESULT = 0;          /* only a non-zero write ends a run */
    NT_ASSERT_EQ(SYS_TEST_RESULT, 0u);
    return 0;
}

NT_TEST(undefined_offsets)
{
    REG32(SYSCTRL_BASE + 0x1Cu) = 0xFFFFFFFFu;
    NT_ASSERT_EQ(REG32(SYSCTRL_BASE + 0x1Cu), 0u);
    return 0;
}

int main(void)
{
    static const nt_test_t tests[] = {
        NT_CASE(identity), NT_CASE(scratch_rw), NT_CASE(read_only_registers_ignore_writes),
        NT_CASE(test_result_zero_does_not_end_test), NT_CASE(undefined_offsets),
    };
    nt_init();
    return nt_run(tests, NT_ARRAY_SIZE(tests));
}
