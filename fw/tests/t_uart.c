/* fw/tests/t_uart.c : UART - loopback, FIFO/overrun, status, IRQ lines, baud timing */
#include "nostd_test.h"
#include "test_util.h"

static uint32_t byte_cycles(void)
{
    uint32_t d = UART_BAUD_DIV;
    if (d == 0) d = 1;
    return (d << 3) + (d << 2) + 200u;               /* ~12 bit-times + margin */
}

NT_TEST(loopback_bytes)
{
    static const uint8_t vals[] = { 0x00, 0x55, 0xAA, 0xFF, 0x41, 0x80, 0x01 };
    wait_uart_tx_idle();
    UART_CTRL = UART_CTRL_LOOPBACK;
    for (uint32_t i = 0; i < sizeof vals; i++) {
        wait_uart_tx_idle();
        UART_TXDATA = vals[i];
        NT_ASSERT(NT_WAIT(UART_STATUS & UART_ST_RX_VALID, byte_cycles() * 2u));
        NT_ASSERT_EQ(UART_RXDATA & 0xFFu, vals[i]);
    }
    NT_ASSERT_EQ(UART_STATUS & UART_ST_RX_VALID, 0u);
    return 0;
}

NT_TEST(tx_busy_ignores_writes)
{
    wait_uart_tx_idle();
    UART_CTRL = UART_CTRL_LOOPBACK;
    UART_TXDATA = 0x33;
    NT_ASSERT(!(UART_STATUS & UART_ST_TX_READY));    /* busy right after the write */
    UART_TXDATA = 0x44;                              /* dropped: shifter is busy */
    NT_ASSERT(NT_WAIT(UART_STATUS & UART_ST_TX_READY, byte_cycles() * 2u));
    delay_cycles(40);
    NT_ASSERT_EQ(UART_STATUS & UART_ST_RX_VALID, UART_ST_RX_VALID);
    NT_ASSERT_EQ(UART_RXDATA & 0xFFu, 0x33u);
    NT_ASSERT_EQ(UART_STATUS & UART_ST_RX_VALID, 0u);          /* exactly one byte arrived */
    return 0;
}

NT_TEST(rx_fifo_depth_and_overrun)
{
    wait_uart_tx_idle();
    UART_CTRL = UART_CTRL_LOOPBACK;
    for (uint32_t i = 0; i < 9; i++) {               /* 8-deep FIFO: the 9th byte overruns */
        wait_uart_tx_idle();
        UART_TXDATA = 0x10u + i;
        wait_uart_tx_idle();
        delay_cycles(20);
    }
    NT_ASSERT(UART_STATUS & UART_ST_RX_OVERRUN);
    for (uint32_t i = 0; i < 8; i++) {
        NT_ASSERT(UART_STATUS & UART_ST_RX_VALID);
        NT_ASSERT_EQ(UART_RXDATA & 0xFFu, 0x10u + i);                /* in order, 9th dropped */
    }
    NT_ASSERT_EQ(UART_STATUS & UART_ST_RX_VALID, 0u);
    UART_STATUS = UART_ST_RX_OVERRUN;                                /* W1C */
    NT_ASSERT_EQ(UART_STATUS & UART_ST_RX_OVERRUN, 0u);
    return 0;
}

NT_TEST(irq_lines)
{
    wait_uart_tx_idle();
    UART_CTRL = UART_CTRL_LOOPBACK | UART_CTRL_RX_IRQ_EN;
    NT_ASSERT_EQ(INTC_PENDING & INTC_BIT(INTC_SRC_UART), 0u);
    UART_TXDATA = 0x5A;
    NT_ASSERT(NT_WAIT(INTC_PENDING & INTC_BIT(INTC_SRC_UART), byte_cycles() * 2u));   /* RX level */
    NT_ASSERT_EQ(UART_RXDATA & 0xFFu, 0x5Au);
    NT_ASSERT_EQ(INTC_PENDING & INTC_BIT(INTC_SRC_UART), 0u);                          /* cleared by the read */

    wait_uart_tx_idle();
    UART_CTRL = UART_CTRL_TX_IRQ_EN;
    NT_ASSERT(INTC_PENDING & INTC_BIT(INTC_SRC_UART));                                 /* TX idle level */
    UART_TXDATA = 0x00;
    NT_ASSERT_EQ(INTC_PENDING & INTC_BIT(INTC_SRC_UART), 0u);                          /* low while busy */
    NT_ASSERT(NT_WAIT(INTC_PENDING & INTC_BIT(INTC_SRC_UART), byte_cycles() * 2u));
    return 0;
}

NT_TEST(baud_timing)
{
    uint32_t saved = UART_BAUD_DIV;
    uint32_t dt16, dt32;

    wait_uart_tx_idle();
    UART_BAUD_DIV = 16;
    uint32_t t0 = nt_cycles();
    UART_TXDATA = 0x55;
    wait_uart_tx_idle();
    dt16 = nt_cycles() - t0;

    UART_BAUD_DIV = 32;
    t0 = nt_cycles();
    UART_TXDATA = 0x55;
    wait_uart_tx_idle();
    dt32 = nt_cycles() - t0;

    UART_BAUD_DIV = saved;                           /* restore before asserting */
    NT_ASSERT(dt16 >= 155u && dt16 <= 220u);         /* 10 bits x 16 clocks */
    NT_ASSERT(dt32 >= 315u && dt32 <= 380u);         /* 10 bits x 32 clocks */
    return 0;
}

NT_TEST(baud_register_rw)
{
    uint32_t saved = UART_BAUD_DIV;
    UART_BAUD_DIV = 0x1234u;
    uint32_t rb = UART_BAUD_DIV;
    UART_BAUD_DIV = saved;
    NT_ASSERT_EQ(rb, 0x1234u);
    return 0;
}

int main(void)
{
    static const nt_test_t tests[] = {
        NT_CASE(loopback_bytes), NT_CASE(tx_busy_ignores_writes), NT_CASE(rx_fifo_depth_and_overrun),
        NT_CASE(irq_lines), NT_CASE(baud_timing), NT_CASE(baud_register_rw),
    };
    nt_init();
    return nt_run(tests, NT_ARRAY_SIZE(tests));
}
