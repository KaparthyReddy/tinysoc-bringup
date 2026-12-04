/* fw/tests/t_iommu.c : Sv32 IOMMU - translation, TLB, page-table faults, superpages, fault IRQ */
#include "nostd_test.h"
#include "test_util.h"

/* ---- page tables and physical pages (4 KiB aligned) ---- */
static uint32_t l1[1024]   __attribute__((aligned(4096)));
static uint32_t l0[1024]   __attribute__((aligned(4096)));
static uint32_t pg_a[1024] __attribute__((aligned(4096)));
static uint32_t pg_b[1024] __attribute__((aligned(4096)));
static uint32_t pg_c[1024] __attribute__((aligned(4096)));

/* ---- virtual layout ---- */
#define VA_BASE    0x40000000u                       /* L1 index 256 -> l0[] */
#define VA(n)      (VA_BASE + ((uint32_t)(n) << 12))
#define VA_SUPER   0x40400000u                       /* L1 index 257: 4 MiB superpage -> SRAM_BASE */
#define VA_BADSUP  0x40800000u                       /* L1 index 258: superpage, PPN[9:0] != 0 */
#define VA_BADPTW  0x40C00000u                       /* L1 index 259: table pointer into a hole */
#define VA_NOL1    0x41000000u                       /* L1 index 260: invalid */
/*  l0 pages:  0 pg_a RW | 1 pg_b RW | 2 pg_a R-only | 3 invalid | 4 W-only (reserved)
 *             5 non-leaf at level 0 | 6 pg_a RW (remappable) | 7,8,9 pg_a RW
 *             10 pg_c RW | 12 X-only (no R, no W) */

static void build_tables(void)
{
    for (uint32_t i = 0; i < 1024; i++) { l1[i] = 0; l0[i] = 0; }
    l1[VPN1(VA_BASE)]   = PTE_TABLE(l0);
    l1[VPN1(VA_SUPER)]  = PTE_LEAF(SRAM_BASE, PTE_R | PTE_W);
    l1[VPN1(VA_BADSUP)] = PTE_LEAF(SRAM_BASE + 0x1000u, PTE_R | PTE_W);
    l1[VPN1(VA_BADPTW)] = PTE_TABLE(0x40000000u);

    l0[0]  = PTE_LEAF(pg_a, PTE_R | PTE_W);
    l0[1]  = PTE_LEAF(pg_b, PTE_R | PTE_W);
    l0[2]  = PTE_LEAF(pg_a, PTE_R);
    l0[3]  = 0;
    l0[4]  = PTE_LEAF(pg_b, PTE_W);
    l0[5]  = PTE_TABLE(pg_a);
    l0[6]  = PTE_LEAF(pg_a, PTE_R | PTE_W);
    l0[7]  = PTE_LEAF(pg_a, PTE_R | PTE_W);
    l0[8]  = PTE_LEAF(pg_a, PTE_R | PTE_W);
    l0[9]  = PTE_LEAF(pg_a, PTE_R | PTE_W);
    l0[10] = PTE_LEAF(pg_c, PTE_R | PTE_W);
    l0[12] = PTE_LEAF(pg_a, PTE_X);
}

static void setup(void)
{
    build_tables();
    IOMMU_PTBR   = (uint32_t)l1 >> 12;
    IOMMU_FLUSH  = 1u;
    IOMMU_STATUS = IOMMU_ST_FAULT_VALID;
    IOMMU_CTRL   = IOMMU_CTRL_ENABLE;
}

NT_TEST(bypass_baseline)
{
    IOMMU_CTRL = 0;
    uint32_t m0 = IOMMU_TLB_MISSES, h0 = IOMMU_TLB_HITS;
    fill_pattern(pg_a, 64, 0x10u);
    fill_const(pg_b, 64, 0u);
    uint32_t st = dma_copy((uint32_t)pg_a, (uint32_t)pg_b, 256u, 0);
    NT_ASSERT(DMA_OK(st));
    NT_ASSERT_EQ(check_pattern(pg_b, 64, 0x10u), 0u);
    NT_ASSERT_EQ(IOMMU_TLB_MISSES, m0);              /* bypass never touches the TLB */
    NT_ASSERT_EQ(IOMMU_TLB_HITS, h0);
    return 0;
}

NT_TEST(translate_copy)
{
    setup();
    fill_pattern(pg_a, 1024, 0xA0u);
    fill_const(pg_b, 1024, 0u);
    uint32_t st = dma_copy(VA(0), VA(1), 4096u, 0);
    NT_ASSERT(DMA_OK(st));
    NT_ASSERT_EQ(check_pattern(pg_b, 1024, 0xA0u), 0u);
    NT_ASSERT_EQ(IOMMU_STATUS & IOMMU_ST_FAULT_VALID, 0u);
    return 0;
}

NT_TEST(translate_under_cpu_load)
{
    setup();
    fill_pattern(pg_a, 256, 0xC3u);
    fill_const(pg_b, 256, 0u);
    dma_start(VA(0), VA(1), 1024u, 0);               /* page walks compete with the CPU for the bus */
    volatile uint32_t acc = 0;
    for (uint32_t r = 0; r < 30; r++)
        for (uint32_t i = 0; i < 32; i++) acc += i;
    NT_ASSERT_EQ(acc, 30u * 496u);
    uint32_t st = dma_wait(2000000u);
    NT_ASSERT(DMA_OK(st));
    NT_ASSERT_EQ(check_pattern(pg_b, 256, 0xC3u), 0u);
    return 0;
}

NT_TEST(page_crossing)
{
    setup();
    fill_pattern(pg_a, 1024, 0xA1u);
    fill_pattern(pg_b, 1024, 0xB2u);
    fill_const(pg_c, 64, 0u);
    /* source straddles pages 0 and 1: 64 bytes from pg_a's tail, then 64 bytes from pg_b's head */
    uint32_t st = dma_copy(VA(0) + 0xFC0u, VA(10), 128u, 0);
    NT_ASSERT(DMA_OK(st));
    for (uint32_t i = 0; i < 16; i++) {
        NT_ASSERT_EQ(pg_c[i],      pattern(1008u + i, 0xA1u));
        NT_ASSERT_EQ(pg_c[16 + i], pattern(i, 0xB2u));
    }
    return 0;
}

NT_TEST(tlb_counters)
{
    setup();
    fill_pattern(pg_a, 16, 0x21u);
    uint32_t m0 = IOMMU_TLB_MISSES, h0 = IOMMU_TLB_HITS;
    uint32_t st = dma_copy(VA(0), VA(1), 64u, 0);    /* 16 reads + 16 writes = 32 accesses */
    NT_ASSERT(DMA_OK(st));
    NT_ASSERT_EQ(IOMMU_TLB_MISSES - m0, 2u);         /* one walk per page */
    NT_ASSERT_EQ(IOMMU_TLB_HITS - h0, 30u);

    m0 = IOMMU_TLB_MISSES; h0 = IOMMU_TLB_HITS;
    st = dma_copy(VA(0), VA(1), 64u, 0);             /* fully cached now */
    NT_ASSERT(DMA_OK(st));
    NT_ASSERT_EQ(IOMMU_TLB_MISSES - m0, 0u);
    NT_ASSERT_EQ(IOMMU_TLB_HITS - h0, 32u);
    return 0;
}

NT_TEST(stale_tlb_until_flush)
{
    setup();
    fill_const(pg_a, 4, 0xAAAA0001u);
    fill_const(pg_c, 4, 0xCCCC0002u);
    uint32_t st = dma_copy(VA(6), VA(1), 4u, 0);
    NT_ASSERT(DMA_OK(st));
    NT_ASSERT_EQ(pg_b[0], 0xAAAA0001u);

    l0[6] = PTE_LEAF(pg_c, PTE_R | PTE_W);           /* remap WITHOUT flushing */
    pg_b[0] = 0;
    st = dma_copy(VA(6), VA(1), 4u, 0);
    NT_ASSERT(DMA_OK(st));
    NT_ASSERT_EQ(pg_b[0], 0xAAAA0001u);              /* stale translation still used */

    IOMMU_FLUSH = 1u;
    pg_b[0] = 0;
    st = dma_copy(VA(6), VA(1), 4u, 0);
    NT_ASSERT(DMA_OK(st));
    NT_ASSERT_EQ(pg_b[0], 0xCCCC0002u);              /* new mapping after the flush */
    return 0;
}

NT_TEST(tlb_eviction)
{
    setup();
    fill_pattern(pg_a, 4, 1u);
    static const uint32_t pages[] = { 0, 2, 6, 7, 8 };   /* 5 source pages + the destination page 1 */
    for (uint32_t i = 0; i < 5; i++) {
        uint32_t st = dma_copy(VA(pages[i]), VA(1), 4u, 0);
        NT_ASSERT(DMA_OK(st));
    }
    NT_ASSERT(IOMMU_TLB_MISSES >= 6u);
    uint32_t m0 = IOMMU_TLB_MISSES;
    uint32_t st = dma_copy(VA(0), VA(1), 4u, 0);     /* page 0 was evicted by the 4-entry TLB */
    NT_ASSERT(DMA_OK(st));
    NT_ASSERT(IOMMU_TLB_MISSES - m0 >= 1u);
    return 0;
}

NT_TEST(superpage_translation)
{
    setup();
    uint32_t off_a = (uint32_t)pg_a - SRAM_BASE;
    uint32_t off_b = (uint32_t)pg_b - SRAM_BASE;
    fill_pattern(pg_a, 256, 0x5Eu);
    fill_const(pg_b, 256, 0u);
    uint32_t m0 = IOMMU_TLB_MISSES, h0 = IOMMU_TLB_HITS;
    uint32_t st = dma_copy(VA_SUPER + off_a, VA_SUPER + off_b, 1024u, 0);
    NT_ASSERT(DMA_OK(st));
    NT_ASSERT_EQ(check_pattern(pg_b, 256, 0x5Eu), 0u);
    NT_ASSERT_EQ(IOMMU_TLB_MISSES - m0, 1u);         /* one entry covers 4 MiB */
    NT_ASSERT_EQ(IOMMU_TLB_HITS - h0, 511u);
    return 0;
}

/* Run a 16-byte copy that must fault and check every report path. */
static int check_fault(uint32_t s, uint32_t d, uint32_t dma_code, uint32_t type, uint32_t fault_va)
{
    IOMMU_STATUS = IOMMU_ST_FAULT_VALID;
    DMA_STATUS   = DMA_ST_DONE | DMA_ST_ERROR;
    uint32_t st = dma_copy(s, d, 16u, 0);
    NT_ASSERT(st & DMA_ST_ERROR);
    NT_ASSERT(!(st & DMA_ST_DONE));
    NT_ASSERT_EQ(DMA_ST_ERR_CODE(st), dma_code);
    uint32_t is = IOMMU_STATUS;
    NT_ASSERT(is & IOMMU_ST_FAULT_VALID);
    NT_ASSERT_EQ(IOMMU_ST_FAULT_TYPE(is), type);
    NT_ASSERT_EQ(IOMMU_FAULT_ADDR, fault_va);
    return 0;
}

NT_TEST(page_table_faults)
{
    setup();
    NT_ASSERT_EQ(check_fault(VA(3) + 8u, VA(1), DMA_ERR_SRC_FAULT, IOMMU_FAULT_INVALID,  VA(3) + 8u), 0);
    NT_ASSERT_EQ(check_fault(VA(5),      VA(1), DMA_ERR_SRC_FAULT, IOMMU_FAULT_INVALID,  VA(5)),      0);  /* non-leaf at L0 */
    NT_ASSERT_EQ(check_fault(VA_NOL1,    VA(1), DMA_ERR_SRC_FAULT, IOMMU_FAULT_INVALID,  VA_NOL1),    0);  /* empty L1 slot */
    NT_ASSERT_EQ(check_fault(VA(4),      VA(1), DMA_ERR_SRC_FAULT, IOMMU_FAULT_RESERVED, VA(4)),      0);  /* W without R */
    NT_ASSERT_EQ(check_fault(VA(1),      VA(4), DMA_ERR_DST_FAULT, IOMMU_FAULT_RESERVED, VA(4)),      0);
    NT_ASSERT_EQ(check_fault(VA_BADSUP,  VA(1), DMA_ERR_SRC_FAULT, IOMMU_FAULT_RESERVED, VA_BADSUP),  0);  /* misaligned superpage */
    NT_ASSERT_EQ(check_fault(VA_BADPTW,  VA(1), DMA_ERR_SRC_FAULT, IOMMU_FAULT_PTW_BUS,  VA_BADPTW),  0);  /* walker bus error */
    return 0;
}

NT_TEST(permission_faults)
{
    setup();
    fill_const(pg_a, 4, 0x600DF00Du);
    NT_ASSERT_EQ(check_fault(VA(1), VA(2),  DMA_ERR_DST_FAULT, IOMMU_FAULT_PERM_W, VA(2)),  0);  /* write to R-only */
    NT_ASSERT_EQ(pg_a[0], 0x600DF00Du);                                                          /* untouched */
    NT_ASSERT_EQ(check_fault(VA(12), VA(1), DMA_ERR_SRC_FAULT, IOMMU_FAULT_PERM_R, VA(12)), 0);  /* read of X-only */
    NT_ASSERT_EQ(check_fault(VA(1), VA(12), DMA_ERR_DST_FAULT, IOMMU_FAULT_PERM_W, VA(12)), 0);  /* write to X-only */
    return 0;
}

NT_TEST(first_fault_is_latched)
{
    setup();
    uint32_t st = dma_copy(VA(3) + 8u, VA(1), 16u, 0);        /* fault #1: invalid */
    NT_ASSERT(st & DMA_ST_ERROR);
    st = dma_copy(VA(4), VA(1), 16u, 0);                      /* fault #2: reserved, not cleared before */
    NT_ASSERT(st & DMA_ST_ERROR);
    uint32_t is = IOMMU_STATUS;
    NT_ASSERT_EQ(IOMMU_ST_FAULT_TYPE(is), IOMMU_FAULT_INVALID);   /* still the first one */
    NT_ASSERT_EQ(IOMMU_FAULT_ADDR, VA(3) + 8u);

    IOMMU_STATUS = IOMMU_ST_FAULT_VALID;                      /* W1C re-arms the capture */
    NT_ASSERT_EQ(IOMMU_STATUS & IOMMU_ST_FAULT_VALID, 0u);
    st = dma_copy(VA(4), VA(1), 16u, 0);
    NT_ASSERT(st & DMA_ST_ERROR);
    NT_ASSERT_EQ(IOMMU_ST_FAULT_TYPE(IOMMU_STATUS), IOMMU_FAULT_RESERVED);
    NT_ASSERT_EQ(IOMMU_FAULT_ADDR, VA(4));
    return 0;
}

static volatile uint32_t irq_seen_id, irq_n;

static uint32_t h_ext(uint32_t cause, uint32_t epc, uint32_t tval)
{
    (void)cause; (void)tval;
    uint32_t id = INTC_CLAIM;
    irq_seen_id = id;
    irq_n++;
    if (id == INTC_SRC_IOMMU) IOMMU_STATUS = IOMMU_ST_FAULT_VALID;   /* W1C drops the level */
    if (id) INTC_CLAIM = id;
    return epc;
}

NT_TEST(fault_interrupt)
{
    setup();
    irq_n = 0; irq_seen_id = 0;
    nt_set_irq_handler(IRQ_CODE_M_EXT, h_ext);
    INTC_ENABLE = INTC_BIT(INTC_SRC_IOMMU);
    IOMMU_CTRL  = IOMMU_CTRL_ENABLE | IOMMU_CTRL_FAULT_IRQ_EN;
    csr_write(mie, MIE_MEIE);
    csr_set(mstatus, MSTATUS_MIE);
    uint32_t st = dma_copy(VA(3), VA(1), 16u, 0);
    int ok = NT_WAIT(irq_n >= 1u, 20000u);
    delay_cycles(300);
    csr_clear(mstatus, MSTATUS_MIE);
    NT_ASSERT(ok);
    NT_ASSERT_EQ(DMA_ST_ERR_CODE(st), DMA_ERR_SRC_FAULT);
    NT_ASSERT_EQ(irq_n, 1u);
    NT_ASSERT_EQ(irq_seen_id, INTC_SRC_IOMMU);
    NT_ASSERT_EQ(IOMMU_STATUS & IOMMU_ST_FAULT_VALID, 0u);
    return 0;
}

int main(void)
{
    static const nt_test_t tests[] = {
        NT_CASE(bypass_baseline), NT_CASE(translate_copy), NT_CASE(translate_under_cpu_load),
        NT_CASE(page_crossing), NT_CASE(tlb_counters), NT_CASE(stale_tlb_until_flush),
        NT_CASE(tlb_eviction), NT_CASE(superpage_translation), NT_CASE(page_table_faults),
        NT_CASE(permission_faults), NT_CASE(first_fault_is_latched), NT_CASE(fault_interrupt),
    };
    nt_init();
    return nt_run(tests, NT_ARRAY_SIZE(tests));
}
