/* fw/framework/nostd_test.c */
#include "nostd_test.h"

#ifndef NT_BAUD_DIV
#define NT_BAUD_DIV 0          /* 0 = keep the reset value (CLK_HZ/115200); sims pass a small value */
#endif

volatile uint32_t nt_last_cause, nt_last_epc, nt_last_tval, nt_trap_count;

static nt_trap_fn exc_handlers[16];
static nt_trap_fn irq_handlers[16];

/* ------------------------------------------------------------------ */
/* console                                                             */
/* ------------------------------------------------------------------ */
void nt_putc(char c)
{
    while (!(UART_STATUS & UART_ST_TX_READY)) { }
    UART_TXDATA = (uint32_t)(uint8_t)c;
}

void nt_puts(const char *s)
{
    while (*s) nt_putc(*s++);
}

void nt_put_hex(uint32_t v)
{
    static const char hex[] = "0123456789abcdef";
    nt_puts("0x");
    for (int i = 28; i >= 0; i -= 4) nt_putc(hex[(v >> i) & 0xFu]);
}

void nt_put_dec(uint32_t v)
{
    static const uint32_t p10[] = {
        1000000000u, 100000000u, 10000000u, 1000000u, 100000u,
        10000u, 1000u, 100u, 10u, 1u
    };
    int started = 0;
    for (int i = 0; i < 10; i++) {
        uint32_t d = 0;
        while (v >= p10[i]) { v -= p10[i]; d++; }
        if (d || started || i == 9) { nt_putc((char)('0' + d)); started = 1; }
    }
}

/* ------------------------------------------------------------------ */
/* failure reporting                                                   */
/* ------------------------------------------------------------------ */
void nt_fail(const char *file, int line, const char *expr)
{
    nt_puts("    ASSERT FAILED: ");
    nt_puts(expr);
    nt_puts("  (");
    nt_puts(file);
    nt_putc(':');
    nt_put_dec((uint32_t)line);
    nt_puts(")\n");
}

void nt_fail_eq(const char *file, int line, const char *expr, uint32_t got, uint32_t expected)
{
    nt_fail(file, line, expr);
    nt_puts("      got      ");
    nt_put_hex(got);
    nt_puts("\n      expected ");
    nt_put_hex(expected);
    nt_putc('\n');
}

/* ------------------------------------------------------------------ */
/* traps                                                               */
/* ------------------------------------------------------------------ */
void nt_set_exception_handler(uint32_t cause_code, nt_trap_fn fn)
{
    if (cause_code < 16) exc_handlers[cause_code] = fn;
}

void nt_set_irq_handler(uint32_t irq_code, nt_trap_fn fn)
{
    if (irq_code < 16) irq_handlers[irq_code] = fn;
}

void nt_clear_handlers(void)
{
    for (int i = 0; i < 16; i++) { exc_handlers[i] = 0; irq_handlers[i] = 0; }
    nt_last_cause = nt_last_epc = nt_last_tval = nt_trap_count = 0;
}

/* called from crt0's _trap_entry; returns the mepc to resume at */
uint32_t nt_trap_dispatch(uint32_t cause, uint32_t epc, uint32_t tval)
{
    uint32_t code = cause & 0x7FFFFFFFu;

    nt_last_cause = cause;
    nt_last_epc   = epc;
    nt_last_tval  = tval;
    nt_trap_count++;

    if (code < 16) {
        nt_trap_fn fn = (cause >> 31) ? irq_handlers[code] : exc_handlers[code];
        if (fn) return fn(cause, epc, tval);
    }

    nt_puts("\n!! unexpected trap: mcause=");
    nt_put_hex(cause);
    nt_puts(" mepc=");
    nt_put_hex(epc);
    nt_puts(" mtval=");
    nt_put_hex(tval);
    nt_putc('\n');
    nt_exit(0x7Fu);
}

/* ------------------------------------------------------------------ */
/* lifecycle                                                           */
/* ------------------------------------------------------------------ */
void nt_exit(uint32_t failures)
{
    SYS_TEST_RESULT = failures ? (failures << 1) : 1u;
    for (;;) wfi();
}

void nt_init(void)
{
    if (NT_BAUD_DIV) UART_BAUD_DIV = NT_BAUD_DIV;
    UART_CTRL = 0;
    nt_clear_handlers();
}

/* Return every block to its reset-like state so tests stay independent. */
void nt_quiesce(void)
{
    csr_clear(mstatus, MSTATUS_MIE);
    csr_write(mie, 0);

    /* DMA: abort anything in flight, wait for idle, clear flags */
    if (DMA_STATUS & DMA_ST_BUSY) {
        DMA_CTRL = DMA_CTRL_ABORT;
        (void)NT_WAIT(!(DMA_STATUS & DMA_ST_BUSY), 1000000u);
    }
    DMA_CTRL   = 0;
    DMA_STATUS = DMA_ST_DONE | DMA_ST_ERROR;

    /* IOMMU */
    IOMMU_CTRL   = 0;
    IOMMU_FLUSH  = 1u;
    IOMMU_STATUS = IOMMU_ST_FAULT_VALID;

    /* UART */
    UART_CTRL   = 0;
    UART_STATUS = UART_ST_RX_OVERRUN;
    while (UART_STATUS & UART_ST_RX_VALID) (void)UART_RXDATA;

    /* CLINT: write HI first so mtimecmp never dips below mtime */
    CLINT_MSIP        = 0;
    CLINT_MTIMECMP_HI = 0xFFFFFFFFu;
    CLINT_MTIMECMP_LO = 0xFFFFFFFFu;

    /* INTC: disable everything and complete anything still in service */
    INTC_ENABLE = 0;
    for (uint32_t id = 1; id < 8; id++) INTC_CLAIM = id;
}

int nt_run(const nt_test_t *tests, uint32_t n)
{
    uint32_t failed = 0;

    nt_puts("\n=== tinysoc no-OS tests ===\n");
    for (uint32_t i = 0; i < n; i++) {
        nt_quiesce();
        nt_clear_handlers();

        nt_puts("[RUN ] ");
        nt_puts(tests[i].name);
        nt_putc('\n');

        int rc = tests[i].fn();

        nt_quiesce();
        nt_clear_handlers();

        nt_puts(rc == 0 ? "[PASS] " : "[FAIL] ");
        nt_puts(tests[i].name);
        nt_putc('\n');
        if (rc != 0) failed++;
    }

    nt_puts("=== ");
    nt_put_dec(n - failed);
    nt_putc('/');
    nt_put_dec(n);
    nt_puts(" passed ===\n");
    return (int)failed;
}
