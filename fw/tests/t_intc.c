/* fw/tests/t_intc.c : PLIC-style controller - pending/enable, claim/complete, priority, end-to-end */
#include "nostd_test.h"
#include "test_util.h"

#define B(src) INTC_BIT(src)

static uint32_t sbuf[4], dbuf[4];
static volatile uint32_t handled[8];
static volatile uint32_t n_handled;

/* Drain handler: services every pending source in one trap, lowest id first. */
static uint32_t h_ext(uint32_t cause, uint32_t epc, uint32_t tval)
{
    (void)cause; (void)tval;
    uint32_t id;
    while ((id = INTC_CLAIM) != 0u) {
        if (n_handled < 8) handled[n_handled] = id;
        n_handled++;
        if (id == INTC_SRC_UART)          UART_CTRL = 0;              /* drop the level */
        else if (id == INTC_SRC_DMA_DONE) DMA_STATUS = DMA_ST_DONE;   /* W1C */
        INTC_CLAIM = id;                                              /* complete */
    }
    return epc;
}

NT_TEST(claim_complete_protocol)
{
    wait_uart_tx_idle();
    UART_CTRL = UART_CTRL_TX_IRQ_EN;                 /* level source: "TX ready" */
    NT_ASSERT(INTC_PENDING & B(INTC_SRC_UART));
    NT_ASSERT_EQ(INTC_PENDING & 1u, 0u);             /* source 0 never pends */

    INTC_ENABLE = 0;
    NT_ASSERT_EQ(INTC_CLAIM, 0u);                    /* pending but not enabled */
    NT_ASSERT_EQ(csr_read(mip) & MIE_MEIE, 0u);

    INTC_ENABLE = B(INTC_SRC_UART);
    NT_ASSERT(csr_read(mip) & MIE_MEIE);             /* MEIP now raised */
    NT_ASSERT_EQ(INTC_CLAIM, INTC_SRC_UART);
    NT_ASSERT(INTC_INSERVICE & B(INTC_SRC_UART));
    NT_ASSERT_EQ(INTC_CLAIM, 0u);                    /* masked while in service */
    NT_ASSERT_EQ(csr_read(mip) & MIE_MEIE, 0u);

    INTC_CLAIM = INTC_SRC_UART;                      /* complete */
    NT_ASSERT_EQ(INTC_INSERVICE, 0u);
    NT_ASSERT_EQ(INTC_CLAIM, INTC_SRC_UART);         /* level still high: claimable again */
    INTC_CLAIM = INTC_SRC_UART;

    UART_CTRL = 0;
    NT_ASSERT_EQ(INTC_PENDING & B(INTC_SRC_UART), 0u);
    NT_ASSERT_EQ(INTC_CLAIM, 0u);
    return 0;
}

NT_TEST(lowest_source_wins)
{
    wait_uart_tx_idle();
    INTC_ENABLE = B(INTC_SRC_UART) | B(INTC_SRC_DMA_DONE);
    UART_CTRL   = UART_CTRL_TX_IRQ_EN;
    uint32_t st = dma_copy((uint32_t)sbuf, (uint32_t)dbuf, 16u, DMA_CTRL_IRQ_EN);
    NT_ASSERT(DMA_OK(st));
    NT_ASSERT_EQ(INTC_PENDING & (B(1) | B(2)), B(1) | B(2));

    NT_ASSERT_EQ(INTC_CLAIM, INTC_SRC_UART);
    NT_ASSERT_EQ(INTC_CLAIM, INTC_SRC_DMA_DONE);
    NT_ASSERT_EQ(INTC_CLAIM, 0u);
    NT_ASSERT_EQ(INTC_INSERVICE, B(1) | B(2));

    INTC_CLAIM = INTC_SRC_DMA_DONE;
    NT_ASSERT_EQ(INTC_INSERVICE, B(1));
    INTC_CLAIM = INTC_SRC_UART;
    NT_ASSERT_EQ(INTC_INSERVICE, 0u);
    return 0;
}

NT_TEST(enable_and_spurious_complete)
{
    INTC_ENABLE = 0xFFFFFFFFu;
    NT_ASSERT_EQ(INTC_ENABLE, 0xFFu);                /* 8 sources */
    INTC_ENABLE = 0;
    INTC_CLAIM = 3u;                                 /* complete something never claimed */
    INTC_CLAIM = 0u;
    INTC_CLAIM = 7u;
    NT_ASSERT_EQ(INTC_INSERVICE, 0u);
    return 0;
}

NT_TEST(external_irq_end_to_end)
{
    wait_uart_tx_idle();
    n_handled = 0;
    nt_set_irq_handler(IRQ_CODE_M_EXT, h_ext);
    INTC_ENABLE = B(INTC_SRC_UART);
    csr_write(mie, MIE_MEIE);
    UART_CTRL = UART_CTRL_TX_IRQ_EN;
    csr_set(mstatus, MSTATUS_MIE);
    int ok = NT_WAIT(n_handled >= 1u, 20000u);
    delay_cycles(300);                               /* it must not fire again */
    csr_clear(mstatus, MSTATUS_MIE);
    NT_ASSERT(ok);
    NT_ASSERT_EQ(n_handled, 1u);
    NT_ASSERT_EQ(handled[0], INTC_SRC_UART);
    NT_ASSERT_EQ(nt_trap_count, 1u);
    NT_ASSERT_EQ(INTC_INSERVICE, 0u);
    return 0;
}

NT_TEST(two_sources_one_trap)
{
    wait_uart_tx_idle();
    n_handled = 0;
    nt_set_irq_handler(IRQ_CODE_M_EXT, h_ext);
    INTC_ENABLE = B(INTC_SRC_UART) | B(INTC_SRC_DMA_DONE);
    uint32_t st = dma_copy((uint32_t)sbuf, (uint32_t)dbuf, 16u, DMA_CTRL_IRQ_EN);
    NT_ASSERT(DMA_OK(st));
    UART_CTRL = UART_CTRL_TX_IRQ_EN;
    csr_write(mie, MIE_MEIE);
    csr_set(mstatus, MSTATUS_MIE);
    int ok = NT_WAIT(n_handled >= 2u, 20000u);
    delay_cycles(300);
    csr_clear(mstatus, MSTATUS_MIE);
    NT_ASSERT(ok);
    NT_ASSERT_EQ(n_handled, 2u);
    NT_ASSERT_EQ(handled[0], INTC_SRC_UART);         /* lowest id first */
    NT_ASSERT_EQ(handled[1], INTC_SRC_DMA_DONE);
    NT_ASSERT_EQ(nt_trap_count, 1u);                 /* both served within a single trap */
    NT_ASSERT_EQ(DMA_STATUS & DMA_ST_DONE, 0u);
    NT_ASSERT_EQ(INTC_INSERVICE, 0u);
    return 0;
}

int main(void)
{
    static const nt_test_t tests[] = {
        NT_CASE(claim_complete_protocol), NT_CASE(lowest_source_wins),
        NT_CASE(enable_and_spurious_complete), NT_CASE(external_irq_end_to_end),
        NT_CASE(two_sources_one_trap),
    };
    nt_init();
    return nt_run(tests, NT_ARRAY_SIZE(tests));
}
