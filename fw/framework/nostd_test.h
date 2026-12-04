/* fw/framework/nostd_test.h : tiny bare-metal test framework (no libc, no OS).
 *
 * Usage:
 *   #include "nostd_test.h"
 *   NT_TEST(my_test) { NT_ASSERT_EQ(1 + 1, 2); return 0; }
 *   int main(void) {
 *       static const nt_test_t tests[] = { NT_CASE(my_test) };
 *       nt_init();
 *       return nt_run(tests, NT_ARRAY_SIZE(tests));   // 0 = all passed
 *   }
 * crt0 turns main()'s return value into the SYSCTRL TEST_RESULT.
 * A test returns 0 on success; the NT_ASSERT* macros return 1 on failure.
 */
#ifndef NOSTD_TEST_H
#define NOSTD_TEST_H

#include <stdint.h>
#include <stddef.h>
#include "soc_regs.h"

typedef int (*nt_test_fn)(void);
typedef struct {
    const char *name;
    nt_test_fn  fn;
} nt_test_t;

/* trap handlers return the mepc to resume at (epc + 4 to skip the faulting insn) */
typedef uint32_t (*nt_trap_fn)(uint32_t cause, uint32_t epc, uint32_t tval);

/* ---- setup / running ---- */
void nt_init(void);
int  nt_run(const nt_test_t *tests, uint32_t n);        /* returns #failed */
void nt_exit(uint32_t failures) __attribute__((noreturn));
void nt_quiesce(void);                                  /* put every block back to reset state */

/* ---- console ---- */
void nt_putc(char c);
void nt_puts(const char *s);
void nt_put_hex(uint32_t v);
void nt_put_dec(uint32_t v);

/* ---- failure reporting (used by the macros) ---- */
void nt_fail(const char *file, int line, const char *expr);
void nt_fail_eq(const char *file, int line, const char *expr, uint32_t got, uint32_t expected);

/* ---- traps ---- */
void nt_set_exception_handler(uint32_t cause_code, nt_trap_fn fn);
void nt_set_irq_handler(uint32_t irq_code, nt_trap_fn fn);   /* 3 soft, 7 timer, 11 ext */
void nt_clear_handlers(void);
extern volatile uint32_t nt_last_cause, nt_last_epc, nt_last_tval, nt_trap_count;

/* ---- time ---- */
static inline uint32_t nt_cycles(void) { return csr_read(mcycle); }

/* ---- macros ---- */
#define NT_TEST(name)        static int name(void)
#define NT_CASE(name)        { #name, name }
#define NT_ARRAY_SIZE(a)     (sizeof(a) / sizeof((a)[0]))

#define NT_ASSERT(cond) \
    do { if (!(cond)) { nt_fail(__FILE__, __LINE__, #cond); return 1; } } while (0)

#define NT_ASSERT_EQ(a, b) \
    do { uint32_t _a = (uint32_t)(a), _b = (uint32_t)(b); \
         if (_a != _b) { nt_fail_eq(__FILE__, __LINE__, #a " == " #b, _a, _b); return 1; } } while (0)

/* Poll `cond` for up to `cycles` clock cycles; evaluates to the final value of cond. */
#define NT_WAIT(cond, cycles) \
    ({ uint32_t _t0 = nt_cycles(); \
       while (!(cond) && (nt_cycles() - _t0) < (uint32_t)(cycles)) { } \
       (cond) ? 1 : 0; })

#endif /* NOSTD_TEST_H */
