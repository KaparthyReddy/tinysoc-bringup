/* fw/tests/test_util.h : helpers shared by the test programs */
#ifndef TEST_UTIL_H
#define TEST_UTIL_H

#include "nostd_test.h"

/* Trap handler that skips the faulting instruction. */
static inline uint32_t nt_skip_insn(uint32_t cause, uint32_t epc, uint32_t tval)
{
    (void)cause; (void)tval;
    return epc + 4u;
}

static inline void delay_cycles(uint32_t n)
{
    uint32_t t0 = nt_cycles();
    while ((nt_cycles() - t0) < n) { }
}

/* ---- data patterns ---- */
static inline uint32_t pattern(uint32_t i, uint32_t seed)
{
    return seed ^ (i << 8) ^ (i >> 2) ^ 0x5A5A5A5Au ^ (i << 21);
}

static inline void fill_pattern(volatile uint32_t *p, uint32_t words, uint32_t seed)
{
    for (uint32_t i = 0; i < words; i++) p[i] = pattern(i, seed);
}

static inline void fill_const(volatile uint32_t *p, uint32_t words, uint32_t v)
{
    for (uint32_t i = 0; i < words; i++) p[i] = v;
}

/* 0 = all words match, otherwise (index of first mismatch) + 1 */
static inline uint32_t check_pattern(const volatile uint32_t *p, uint32_t words, uint32_t seed)
{
    for (uint32_t i = 0; i < words; i++)
        if (p[i] != pattern(i, seed)) return i + 1u;
    return 0;
}

/* ---- DMA helpers ---- */
static inline void dma_start(uint32_t src, uint32_t dst, uint32_t len, uint32_t flags)
{
    DMA_SRC  = src;
    DMA_DST  = dst;
    DMA_LEN  = len;
    DMA_CTRL = DMA_CTRL_START | flags;
}

static inline uint32_t dma_wait(uint32_t timeout_cycles)
{
    (void)NT_WAIT(!(DMA_STATUS & DMA_ST_BUSY), timeout_cycles);
    return DMA_STATUS;
}

static inline uint32_t dma_copy(uint32_t src, uint32_t dst, uint32_t len, uint32_t flags)
{
    dma_start(src, dst, len, flags);
    return dma_wait(2000000u);
}

/* true when a transfer finished with DONE set, no ERROR and not busy */
#define DMA_OK(st)  (((st) & (DMA_ST_DONE | DMA_ST_ERROR | DMA_ST_BUSY)) == DMA_ST_DONE)

static inline void wait_uart_tx_idle(void)
{
    while (!(UART_STATUS & UART_ST_TX_READY)) { }
}

#endif /* TEST_UTIL_H */
