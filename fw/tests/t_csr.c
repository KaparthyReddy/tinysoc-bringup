/* fw/tests/t_csr.c : CSR file - read/modify/write, counters, masks, illegal accesses */
#include "nostd_test.h"
#include "test_util.h"

static inline uint32_t rw_mscratch(uint32_t v)
{ uint32_t o; __asm__ volatile ("csrrw %0, mscratch, %1" : "=r"(o) : "r"(v)); return o; }
static inline uint32_t rs_mscratch(uint32_t v)
{ uint32_t o; __asm__ volatile ("csrrs %0, mscratch, %1" : "=r"(o) : "r"(v)); return o; }
static inline uint32_t rc_mscratch(uint32_t v)
{ uint32_t o; __asm__ volatile ("csrrc %0, mscratch, %1" : "=r"(o) : "r"(v)); return o; }

NT_TEST(id_csrs)
{
    uint32_t misa = csr_read(misa);
    NT_ASSERT_EQ(misa >> 30, 1u);               /* MXL = 32-bit */
    NT_ASSERT(misa & (1u << 8));                /* 'I' */
    NT_ASSERT_EQ(csr_read(mhartid), 0u);
    NT_ASSERT_EQ(csr_read(mvendorid), 0u);
    NT_ASSERT_EQ(csr_read(marchid), 0u);
    NT_ASSERT_EQ(csr_read(mimpid), 1u);
    NT_ASSERT_EQ(nt_trap_count, 0u);            /* reading read-only CSRs must not trap */
    return 0;
}

NT_TEST(scratch_rmw)
{
    csr_write(mscratch, 0xFF00FF00u);
    NT_ASSERT_EQ(rs_mscratch(0x000000F0u), 0xFF00FF00u);   /* returns the old value */
    NT_ASSERT_EQ(csr_read(mscratch), 0xFF00FFF0u);
    NT_ASSERT_EQ(rc_mscratch(0xF000F000u), 0xFF00FFF0u);
    NT_ASSERT_EQ(csr_read(mscratch), 0x0F000FF0u);
    NT_ASSERT_EQ(rw_mscratch(0x12345678u), 0x0F000FF0u);
    NT_ASSERT_EQ(csr_read(mscratch), 0x12345678u);
    __asm__ volatile ("csrwi mscratch, 21");
    NT_ASSERT_EQ(csr_read(mscratch), 21u);
    return 0;
}

NT_TEST(counters)
{
    uint32_t c0 = csr_read(mcycle), i0 = csr_read(minstret);
    for (int i = 0; i < 16; i++) __asm__ volatile ("nop");
    uint32_t c1 = csr_read(mcycle), i1 = csr_read(minstret);
    NT_ASSERT((i1 - i0) >= 16u);
    NT_ASSERT((c1 - c0) > (i1 - i0));           /* multi-cycle core: CPI > 1 */
    NT_ASSERT((csr_read(cycle) - c1) < 1000u);  /* read-only alias */

    csr_write(mcycle, 0x1000u);
    uint32_t c = csr_read(mcycle);
    NT_ASSERT(c >= 0x1000u && c < 0x1100u);
    csr_write(minstret, 0x2000u);
    uint32_t n = csr_read(minstret);
    NT_ASSERT(n >= 0x2000u && n < 0x2020u);
    csr_write(mcycleh, 1u);
    uint32_t hi = csr_read(mcycleh);
    csr_write(mcycleh, 0u);
    NT_ASSERT_EQ(hi, 1u);
    return 0;
}

NT_TEST(mstatus_bits)
{
    csr_write(mstatus, 0);
    NT_ASSERT_EQ(csr_read(mstatus), 0x1800u);                 /* MPP hard-wired to M */
    csr_write(mstatus, 1u << 7);
    NT_ASSERT_EQ(csr_read(mstatus), 0x1880u);                 /* MPIE only */
    csr_write(mstatus, MSTATUS_MIE);
    NT_ASSERT_EQ(csr_read(mstatus), 0x1808u);                 /* MIE only */
    csr_write(mstatus, 0);
    return 0;
}

NT_TEST(mie_mask)
{
    csr_write(mie, 0xFFFFFFFFu);
    NT_ASSERT_EQ(csr_read(mie), 0x888u);                      /* only MSIE/MTIE/MEIE exist */
    csr_write(mie, 0);
    NT_ASSERT_EQ(csr_read(mie), 0u);
    return 0;
}

NT_TEST(mtvec_mepc_masks)
{
    uint32_t saved = csr_read(mtvec);
    csr_write(mtvec, 0x20001237u);
    uint32_t a = csr_read(mtvec);
    csr_write(mtvec, 0x20001234u);
    uint32_t b = csr_read(mtvec);
    csr_write(mtvec, saved);                                  /* always restore */
    NT_ASSERT_EQ(a, 0x20001235u);                             /* MODE[1] reads as 0 */
    NT_ASSERT_EQ(b, 0x20001234u);

    csr_write(mepc, 0x20000003u);
    NT_ASSERT_EQ(csr_read(mepc), 0x20000000u);                /* no C extension: low bits 0 */
    csr_write(mcause, 0x8000000Bu);
    NT_ASSERT_EQ(csr_read(mcause), 0x8000000Bu);
    csr_write(mtval, 0xCAFEBABEu);
    NT_ASSERT_EQ(csr_read(mtval), 0xCAFEBABEu);
    return 0;
}

NT_TEST(illegal_csr_access)
{
    nt_set_exception_handler(CAUSE_ILLEGAL, nt_skip_insn);

    uint32_t x = 0x1234u;
    __asm__ volatile ("csrw mvendorid, %0" :: "r"(x));        /* write to a read-only CSR */
    NT_ASSERT_EQ(nt_trap_count, 1u);
    NT_ASSERT_EQ(nt_last_cause, CAUSE_ILLEGAL);

    uint32_t y = 0xAAAAAAAAu;
    __asm__ volatile ("csrr %0, 0x7c0" : "+r"(y));            /* unimplemented CSR */
    NT_ASSERT_EQ(nt_trap_count, 2u);
    NT_ASSERT_EQ(y, 0xAAAAAAAAu);                             /* rd untouched */

    uint32_t z = 0x5555u, one = 1u;
    __asm__ volatile ("csrrs %0, mhartid, %1" : "+r"(z) : "r"(one));  /* rs1 != x0 means "write" */
    NT_ASSERT_EQ(nt_trap_count, 3u);

    (void)csr_read(mvendorid);                                /* csrrs rd, csr, x0 is a pure read */
    NT_ASSERT_EQ(nt_trap_count, 3u);
    return 0;
}

int main(void)
{
    static const nt_test_t tests[] = {
        NT_CASE(id_csrs), NT_CASE(scratch_rmw), NT_CASE(counters), NT_CASE(mstatus_bits),
        NT_CASE(mie_mask), NT_CASE(mtvec_mepc_masks), NT_CASE(illegal_csr_access),
    };
    nt_init();
    return nt_run(tests, NT_ARRAY_SIZE(tests));
}
