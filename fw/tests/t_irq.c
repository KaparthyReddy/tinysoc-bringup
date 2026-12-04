/* fw/tests/t_irq.c : machine timer / software interrupts, masking, priority, vectored mode */
#include "nostd_test.h"
#include "test_util.h"

extern void _trap_entry(void);
extern char vec_table[];

/* Vector table for mtvec MODE=1. Slots 3/7/11 go through stubs that leave a marker
 * in mscratch so the test can prove the hardware really vectored. */
__asm__ (
    "   .section .text\n"
    "   .balign 4\n"
    "   .globl vec_table\n"
    "vec_table:\n"
    "   j _trap_entry\n"      /* 0  */
    "   j _trap_entry\n"      /* 1  */
    "   j _trap_entry\n"      /* 2  */
    "   j vec_stub3\n"        /* 3  machine software */
    "   j _trap_entry\n"      /* 4  */
    "   j _trap_entry\n"      /* 5  */
    "   j _trap_entry\n"      /* 6  */
    "   j vec_stub7\n"        /* 7  machine timer */
    "   j _trap_entry\n"      /* 8  */
    "   j _trap_entry\n"      /* 9  */
    "   j _trap_entry\n"      /* 10 */
    "   j vec_stub11\n"       /* 11 machine external */
    "vec_stub3:\n"
    "   csrwi mscratch, 3\n"
    "   j _trap_entry\n"
    "vec_stub7:\n"
    "   csrwi mscratch, 7\n"
    "   j _trap_entry\n"
    "vec_stub11:\n"
    "   csrwi mscratch, 11\n"
    "   j _trap_entry\n"
);

#define MAX_EVENTS 8
static volatile uint32_t events[MAX_EVENTS];
static volatile uint32_t n_events;
static volatile uint32_t mstatus_seen;

static void reset_events(void) { n_events = 0; mstatus_seen = 0; }

static void record(uint32_t v)
{
    if (n_events < MAX_EVENTS) events[n_events] = v;
    n_events++;
}

static void arm_timer(uint32_t delta)
{
    uint32_t now = CLINT_MTIME_LO;
    CLINT_MTIMECMP_HI = 0;                  /* HI first: never dips below mtime */
    CLINT_MTIMECMP_LO = now + delta;
}

static void disarm_timer(void)
{
    CLINT_MTIMECMP_HI = 0xFFFFFFFFu;
    CLINT_MTIMECMP_LO = 0xFFFFFFFFu;
}

static uint32_t h_timer(uint32_t cause, uint32_t epc, uint32_t tval)
{
    (void)tval;
    disarm_timer();
    mstatus_seen = csr_read(mstatus);
    record(cause);
    return epc;
}

static uint32_t h_soft(uint32_t cause, uint32_t epc, uint32_t tval)
{
    (void)tval;
    CLINT_MSIP = 0;
    mstatus_seen = csr_read(mstatus);
    record(cause);
    return epc;
}

static uint32_t h_periodic(uint32_t cause, uint32_t epc, uint32_t tval)
{
    (void)tval;
    record(cause);
    if (n_events < 3) arm_timer(300); else disarm_timer();
    return epc;
}

NT_TEST(timer_irq)
{
    reset_events();
    nt_set_irq_handler(IRQ_CODE_M_TIMER, h_timer);
    csr_write(mie, MIE_MTIE);
    arm_timer(300);
    NT_ASSERT_EQ(n_events, 0u);
    csr_set(mstatus, MSTATUS_MIE);
    int ok = NT_WAIT(n_events >= 1u, 50000u);
    uint32_t ms_after = csr_read(mstatus);
    csr_clear(mstatus, MSTATUS_MIE);
    NT_ASSERT(ok);
    NT_ASSERT_EQ(n_events, 1u);
    NT_ASSERT_EQ(events[0], 0x80000007u);
    NT_ASSERT_EQ(mstatus_seen & MSTATUS_MIE, 0u);   /* MIE cleared on trap entry */
    NT_ASSERT(mstatus_seen & (1u << 7));            /* MPIE saved the old MIE */
    NT_ASSERT(ms_after & MSTATUS_MIE);              /* mret restored MIE */
    return 0;
}

NT_TEST(masked_until_enabled)
{
    reset_events();
    nt_set_irq_handler(IRQ_CODE_M_TIMER, h_timer);
    csr_write(mie, MIE_MTIE);
    arm_timer(40);
    NT_ASSERT(NT_WAIT(csr_read(mip) & (1u << 7), 5000u));  /* pending... */
    delay_cycles(200);
    NT_ASSERT_EQ(n_events, 0u);                             /* ...but MIE=0 holds it off */
    csr_set(mstatus, MSTATUS_MIE);
    int ok = NT_WAIT(n_events >= 1u, 5000u);
    csr_clear(mstatus, MSTATUS_MIE);
    NT_ASSERT(ok);
    NT_ASSERT_EQ(n_events, 1u);
    return 0;
}

NT_TEST(mie_bit_blocks_source)
{
    reset_events();
    nt_set_irq_handler(IRQ_CODE_M_TIMER, h_timer);
    csr_write(mie, MIE_MSIE);                               /* timer source NOT enabled */
    arm_timer(40);
    NT_ASSERT(NT_WAIT(csr_read(mip) & (1u << 7), 5000u));
    csr_set(mstatus, MSTATUS_MIE);
    delay_cycles(300);
    csr_clear(mstatus, MSTATUS_MIE);
    NT_ASSERT_EQ(n_events, 0u);
    return 0;
}

NT_TEST(software_irq)
{
    reset_events();
    nt_set_irq_handler(IRQ_CODE_M_SOFT, h_soft);
    csr_write(mie, MIE_MSIE);
    csr_set(mstatus, MSTATUS_MIE);
    CLINT_MSIP = 1;
    int ok = NT_WAIT(n_events >= 1u, 5000u);
    csr_clear(mstatus, MSTATUS_MIE);
    NT_ASSERT(ok);
    NT_ASSERT_EQ(n_events, 1u);
    NT_ASSERT_EQ(events[0], 0x80000003u);
    NT_ASSERT_EQ(CLINT_MSIP, 0u);
    return 0;
}

NT_TEST(software_before_timer)
{
    reset_events();
    nt_set_irq_handler(IRQ_CODE_M_SOFT, h_soft);
    nt_set_irq_handler(IRQ_CODE_M_TIMER, h_timer);
    csr_write(mie, MIE_MSIE | MIE_MTIE);
    CLINT_MSIP = 1;
    arm_timer(10);
    NT_ASSERT(NT_WAIT((csr_read(mip) & 0x88u) == 0x88u, 5000u));   /* both pending, MIE=0 */
    csr_set(mstatus, MSTATUS_MIE);
    int ok = NT_WAIT(n_events >= 2u, 5000u);
    csr_clear(mstatus, MSTATUS_MIE);
    NT_ASSERT(ok);
    NT_ASSERT_EQ(events[0], 0x80000003u);                          /* software wins */
    NT_ASSERT_EQ(events[1], 0x80000007u);
    return 0;
}

NT_TEST(periodic_timer)
{
    reset_events();
    nt_set_irq_handler(IRQ_CODE_M_TIMER, h_periodic);
    csr_write(mie, MIE_MTIE);
    arm_timer(300);
    csr_set(mstatus, MSTATUS_MIE);
    int ok = NT_WAIT(n_events >= 3u, 20000u);
    csr_clear(mstatus, MSTATUS_MIE);
    NT_ASSERT(ok);
    delay_cycles(1000);
    NT_ASSERT_EQ(n_events, 3u);
    return 0;
}

NT_TEST(vectored_mode)
{
    reset_events();
    nt_set_irq_handler(IRQ_CODE_M_TIMER, h_timer);
    csr_write(mscratch, 0);
    csr_write(mtvec, (uint32_t)vec_table | 1u);
    csr_write(mie, MIE_MTIE);
    arm_timer(200);
    csr_set(mstatus, MSTATUS_MIE);
    int ok = NT_WAIT(n_events >= 1u, 50000u);
    csr_clear(mstatus, MSTATUS_MIE);
    uint32_t via = csr_read(mscratch);
    csr_write(mtvec, (uint32_t)_trap_entry);                        /* always restore direct mode */
    NT_ASSERT(ok);
    NT_ASSERT_EQ(via, 7u);                                          /* entered through slot 7 */
    NT_ASSERT_EQ(events[0], 0x80000007u);
    return 0;
}

int main(void)
{
    static const nt_test_t tests[] = {
        NT_CASE(timer_irq), NT_CASE(masked_until_enabled), NT_CASE(mie_bit_blocks_source),
        NT_CASE(software_irq), NT_CASE(software_before_timer), NT_CASE(periodic_timer),
        NT_CASE(vectored_mode),
    };
    nt_init();
    return nt_run(tests, NT_ARRAY_SIZE(tests));
}
