/* fw/tests/t_dma.c : DMA engine with the IOMMU in bypass - copies, modes, errors, abort, IRQs, arbitration */
#include "nostd_test.h"
#include "test_util.h"

static uint32_t src[256], dst[256];
static uint32_t big_src[512], big_dst[512];
static uint32_t stress[64];

NT_TEST(basic_copy)
{
    fill_pattern(src, 64, 0x1111u);
    fill_const(dst, 80, 0xDEADBEEFu);
    uint32_t st = dma_copy((uint32_t)src, (uint32_t)dst, 64u * 4u, 0);
    NT_ASSERT(DMA_OK(st));
    NT_ASSERT_EQ(DMA_REMAIN, 0u);
    NT_ASSERT_EQ(check_pattern(dst, 64, 0x1111u), 0u);
    NT_ASSERT_EQ(dst[64], 0xDEADBEEFu);              /* nothing written past the end */

    src[0] = 0x0BADF00Du;
    st = dma_copy((uint32_t)src, (uint32_t)dst, 4u, 0);   /* single word */
    NT_ASSERT(DMA_OK(st));
    NT_ASSERT_EQ(dst[0], 0x0BADF00Du);
    NT_ASSERT_EQ(dst[1], pattern(1, 0x1111u));
    return 0;
}

NT_TEST(fixed_address_modes)
{
    fill_const(dst, 8, 0);
    src[0] = 0xCAFEF00Du;
    uint32_t st = dma_copy((uint32_t)src, (uint32_t)dst, 32u, DMA_CTRL_SRC_FIXED);
    NT_ASSERT(DMA_OK(st));
    for (uint32_t i = 0; i < 8; i++) NT_ASSERT_EQ(dst[i], 0xCAFEF00Du);   /* replicated */

    fill_const(dst, 8, 0);
    src[0] = 10; src[1] = 20; src[2] = 30; src[3] = 40;
    st = dma_copy((uint32_t)src, (uint32_t)dst, 16u, DMA_CTRL_DST_FIXED);
    NT_ASSERT(DMA_OK(st));
    NT_ASSERT_EQ(dst[0], 40u);                       /* last write wins */
    NT_ASSERT_EQ(dst[1], 0u);
    return 0;
}

NT_TEST(bad_parameters)
{
    uint32_t s;

    dma_start((uint32_t)src, (uint32_t)dst, 0u, 0);               /* zero length */
    s = DMA_STATUS;
    NT_ASSERT(s & DMA_ST_ERROR);
    NT_ASSERT(!(s & DMA_ST_BUSY));
    NT_ASSERT_EQ(DMA_ST_ERR_CODE(s), DMA_ERR_BAD_LEN);

    dma_start((uint32_t)src, (uint32_t)dst, 6u, 0);               /* length not a multiple of 4 */
    NT_ASSERT_EQ(DMA_ST_ERR_CODE(DMA_STATUS), DMA_ERR_BAD_LEN);
    dma_start((uint32_t)src + 1u, (uint32_t)dst, 8u, 0);          /* unaligned source */
    NT_ASSERT_EQ(DMA_ST_ERR_CODE(DMA_STATUS), DMA_ERR_BAD_LEN);
    dma_start((uint32_t)src, (uint32_t)dst + 2u, 8u, 0);          /* unaligned destination */
    NT_ASSERT_EQ(DMA_ST_ERR_CODE(DMA_STATUS), DMA_ERR_BAD_LEN);

    DMA_STATUS = DMA_ST_ERROR;                                    /* W1C */
    s = DMA_STATUS;
    NT_ASSERT_EQ(s & DMA_ST_ERROR, 0u);
    NT_ASSERT_EQ(DMA_ST_ERR_CODE(s), 0u);
    return 0;
}

NT_TEST(bus_errors_and_recovery)
{
    uint32_t st;
    fill_const(dst, 16, 0x77u);

    st = dma_copy(0x40000000u, (uint32_t)dst, 16u, 0);            /* unmapped source */
    NT_ASSERT(st & DMA_ST_ERROR);
    NT_ASSERT_EQ(DMA_ST_ERR_CODE(st), DMA_ERR_BUS);
    NT_ASSERT_EQ(dst[0], 0x77u);

    st = dma_copy((uint32_t)src, 0x40000000u, 16u, 0);            /* unmapped destination */
    NT_ASSERT_EQ(DMA_ST_ERR_CODE(st), DMA_ERR_BUS);

    st = dma_copy((uint32_t)src, BOOTROM_BASE + 0x200u, 16u, 0);  /* boot ROM is read-only */
    NT_ASSERT_EQ(DMA_ST_ERR_CODE(st), DMA_ERR_BUS);

    /* error in the middle: last two words of SYSCTRL are writable-but-ignored, then the hole */
    st = dma_copy((uint32_t)src, SYSCTRL_BASE + 0xFF8u, 16u, 0);
    NT_ASSERT(st & DMA_ST_ERROR);
    NT_ASSERT_EQ(DMA_ST_ERR_CODE(st), DMA_ERR_BUS);
    NT_ASSERT_EQ(DMA_REMAIN, 8u);                                 /* two words completed */

    fill_pattern(src, 16, 0x42u);                                 /* the engine must still work */
    st = dma_copy((uint32_t)src, (uint32_t)dst, 64u, 0);
    NT_ASSERT(DMA_OK(st));
    NT_ASSERT_EQ(check_pattern(dst, 16, 0x42u), 0u);
    return 0;
}

NT_TEST(abort_and_busy_writes)
{
    fill_pattern(big_src, 512, 7u);
    fill_const(big_dst, 512, 0u);

    dma_start((uint32_t)big_src, (uint32_t)big_dst, 2048u, 0);
    NT_ASSERT(DMA_STATUS & DMA_ST_BUSY);
    DMA_SRC = 0x12345678u;                           /* ignored while busy */
    DMA_LEN = 4u;
    DMA_CTRL = DMA_CTRL_ABORT;
    uint32_t st = dma_wait(100000u);

    NT_ASSERT(!(st & DMA_ST_BUSY));
    NT_ASSERT_EQ(st & (DMA_ST_DONE | DMA_ST_ERROR), 0u);
    uint32_t remain = DMA_REMAIN;
    NT_ASSERT(remain > 0u && remain < 2048u);
    NT_ASSERT_EQ(DMA_SRC, (uint32_t)big_src);
    NT_ASSERT_EQ(DMA_LEN, 2048u);

    uint32_t done_words = (2048u - remain) >> 2;     /* progress is word-exact */
    NT_ASSERT_EQ(check_pattern(big_dst, done_words, 7u), 0u);
    NT_ASSERT_EQ(big_dst[done_words], 0u);

    st = dma_copy((uint32_t)big_src, (uint32_t)big_dst, 64u, 0);  /* usable again */
    NT_ASSERT(DMA_OK(st));
    return 0;
}

/* --------- interrupts --------- */
static volatile uint32_t irq_id, irq_count;

static uint32_t h_ext(uint32_t cause, uint32_t epc, uint32_t tval)
{
    (void)cause; (void)tval;
    uint32_t id = INTC_CLAIM;
    irq_id = id;
    irq_count++;
    if (id == INTC_SRC_DMA_DONE)     DMA_STATUS = DMA_ST_DONE;
    else if (id == INTC_SRC_DMA_ERR) DMA_STATUS = DMA_ST_ERROR;
    if (id) INTC_CLAIM = id;
    return epc;
}

NT_TEST(done_interrupt)
{
    irq_count = 0; irq_id = 0;
    nt_set_irq_handler(IRQ_CODE_M_EXT, h_ext);
    INTC_ENABLE = INTC_BIT(INTC_SRC_DMA_DONE);
    csr_write(mie, MIE_MEIE);
    csr_set(mstatus, MSTATUS_MIE);
    dma_start((uint32_t)src, (uint32_t)dst, 64u, DMA_CTRL_IRQ_EN);
    int ok = NT_WAIT(irq_count >= 1u, 50000u);
    delay_cycles(300);
    csr_clear(mstatus, MSTATUS_MIE);
    NT_ASSERT(ok);
    NT_ASSERT_EQ(irq_count, 1u);
    NT_ASSERT_EQ(irq_id, INTC_SRC_DMA_DONE);
    NT_ASSERT_EQ(DMA_STATUS & DMA_ST_DONE, 0u);      /* handler cleared it */
    return 0;
}

NT_TEST(error_interrupt)
{
    irq_count = 0; irq_id = 0;
    nt_set_irq_handler(IRQ_CODE_M_EXT, h_ext);
    INTC_ENABLE = INTC_BIT(INTC_SRC_DMA_ERR);
    csr_write(mie, MIE_MEIE);
    csr_set(mstatus, MSTATUS_MIE);
    dma_start((uint32_t)src, (uint32_t)dst, 6u, DMA_CTRL_IRQ_EN);   /* bad length -> error */
    int ok = NT_WAIT(irq_count >= 1u, 5000u);
    csr_clear(mstatus, MSTATUS_MIE);
    NT_ASSERT(ok);
    NT_ASSERT_EQ(irq_id, INTC_SRC_DMA_ERR);
    return 0;
}

NT_TEST(no_interrupt_without_irq_en)
{
    uint32_t st = dma_copy((uint32_t)src, (uint32_t)dst, 64u, 0);
    NT_ASSERT(DMA_OK(st));
    NT_ASSERT_EQ(INTC_PENDING & (INTC_BIT(INTC_SRC_DMA_DONE) | INTC_BIT(INTC_SRC_DMA_ERR)), 0u);
    return 0;
}

NT_TEST(cpu_and_dma_share_the_bus)
{
    for (uint32_t i = 0; i < 64; i++) stress[i] = i;
    fill_pattern(big_src, 256, 0x99u);
    fill_const(big_dst, 256, 0u);

    dma_start((uint32_t)big_src, (uint32_t)big_dst, 1024u, 0);
    uint32_t bad = 0, overlapped = 0;
    for (uint32_t r = 0; r < 40; r++) {
        uint32_t sum = 0;
        for (uint32_t i = 0; i < 64; i++) sum += stress[i];
        if (sum != 2016u) bad++;
        if (DMA_STATUS & DMA_ST_BUSY) overlapped++;
    }
    uint32_t st = dma_wait(2000000u);
    NT_ASSERT(DMA_OK(st));
    NT_ASSERT_EQ(bad, 0u);
    NT_ASSERT(overlapped > 0u);                      /* the CPU really ran while the DMA was busy */
    NT_ASSERT_EQ(check_pattern(big_dst, 256, 0x99u), 0u);
    return 0;
}

int main(void)
{
    static const nt_test_t tests[] = {
        NT_CASE(basic_copy), NT_CASE(fixed_address_modes), NT_CASE(bad_parameters),
        NT_CASE(bus_errors_and_recovery), NT_CASE(abort_and_busy_writes),
        NT_CASE(done_interrupt), NT_CASE(error_interrupt), NT_CASE(no_interrupt_without_irq_en),
        NT_CASE(cpu_and_dma_share_the_bus),
    };
    nt_init();
    return nt_run(tests, NT_ARRAY_SIZE(tests));
}
