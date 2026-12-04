/* fw/tests/t_smoke.c : CPU sanity - ALU, load/store sizes, branches, calls, runtime helpers */
#include "nostd_test.h"
#include "test_util.h"

void *memcpy(void *, const void *, size_t);
void *memset(void *, int, size_t);
int   memcmp(const void *, const void *, size_t);

static volatile uint32_t va, vb;
static volatile int32_t  sa, sb;
static uint32_t scratch[4];

NT_TEST(alu_arith)
{
    sa = -5; sb = 3;
    NT_ASSERT_EQ(sa + sb, -2);
    NT_ASSERT_EQ(sa - sb, -8);
    NT_ASSERT_EQ(-sa, 5);
    NT_ASSERT_EQ(sa < sb, 1);
    NT_ASSERT_EQ((uint32_t)sa < (uint32_t)sb, 0);
    NT_ASSERT_EQ(sa < -4, 1);
    va = 0x7FFFFFFFu; NT_ASSERT_EQ(va + 1u, 0x80000000u);
    va = 0xFFFFFFFFu; NT_ASSERT_EQ(va + 1u, 0u);
    va = 0x12345678u; NT_ASSERT_EQ(va + 0xFFFFF800u, 0x12344E78u);
    return 0;
}

NT_TEST(alu_logic_shift)
{
    va = 0xF0F0F0F0u; vb = 0x0FF00FF0u;
    NT_ASSERT_EQ(va & vb, 0x00F000F0u);
    NT_ASSERT_EQ(va | vb, 0xFFF0FFF0u);
    NT_ASSERT_EQ(va ^ vb, 0xFF00FF00u);
    NT_ASSERT_EQ(~va, 0x0F0F0F0Fu);

    va = 0x80000001u; vb = 4;
    NT_ASSERT_EQ(va >> vb, 0x08000000u);
    NT_ASSERT_EQ((int32_t)va >> vb, 0xF8000000u);
    NT_ASSERT_EQ(va << vb, 0x00000010u);

    va = 1; vb = 31;
    NT_ASSERT_EQ(va << vb, 0x80000000u);
    sa = (int32_t)0x80000000u;
    NT_ASSERT_EQ(sa >> vb, 0xFFFFFFFFu);
    va = 0xFFFFFFFFu; vb = 0;
    NT_ASSERT_EQ(va >> vb, 0xFFFFFFFFu);
    return 0;
}

NT_TEST(load_store_sizes)
{
    volatile uint32_t *w = scratch;
    volatile uint8_t  *b = (volatile uint8_t *)scratch;
    volatile uint16_t *h = (volatile uint16_t *)scratch;

    w[0] = 0;
    b[0] = 0x11; b[1] = 0x22; b[2] = 0x33; b[3] = 0x44;
    NT_ASSERT_EQ(w[0], 0x44332211u);
    h[1] = 0xBEEFu;
    NT_ASSERT_EQ(w[0], 0xBEEF2211u);
    h[0] = 0xCAFEu;
    NT_ASSERT_EQ(w[0], 0xBEEFCAFEu);
    b[2] = 0x5A;
    NT_ASSERT_EQ(w[0], 0xBE5ACAFEu);

    /* sign / zero extension: w[1] bytes are 80 7F FF 80 (little endian) */
    w[1] = 0x80FF7F80u;
    volatile int8_t  *sbp = (volatile int8_t *)&scratch[1];
    volatile int16_t *shp = (volatile int16_t *)&scratch[1];
    NT_ASSERT_EQ(sbp[0], 0xFFFFFF80u);   /* lb  */
    NT_ASSERT_EQ(b[4],   0x80u);         /* lbu */
    NT_ASSERT_EQ(sbp[1], 0x7Fu);
    NT_ASSERT_EQ(sbp[2], 0xFFFFFFFFu);
    NT_ASSERT_EQ(shp[0], 0x7F80u);       /* lh  */
    NT_ASSERT_EQ(shp[1], 0xFFFF80FFu);
    NT_ASSERT_EQ(h[3],   0x80FFu);       /* lhu */

    /* a byte store must not disturb its neighbours */
    b[5] = 0x00;
    NT_ASSERT_EQ(w[1], 0x80FF0080u);
    return 0;
}

static uint32_t __attribute__((noinline)) branch_mask(int32_t a, int32_t b)
{
    uint32_t m = 0;
    if (a == b)                 m |= 1;
    if (a != b)                 m |= 2;
    if (a < b)                  m |= 4;
    if (a >= b)                 m |= 8;
    if ((uint32_t)a < (uint32_t)b)  m |= 16;
    if ((uint32_t)a >= (uint32_t)b) m |= 32;
    return m;
}

NT_TEST(branches_and_loops)
{
    sa = -1; sb = 1;  NT_ASSERT_EQ(branch_mask(sa, sb), 2u | 4u | 32u);
    sa = 5;  sb = 5;  NT_ASSERT_EQ(branch_mask(sa, sb), 1u | 8u | 32u);
    sa = 3;  sb = -2; NT_ASSERT_EQ(branch_mask(sa, sb), 2u | 8u | 16u);

    uint32_t sum = 0;
    va = 100;
    for (uint32_t i = 1; i <= va; i++) sum += i;
    NT_ASSERT_EQ(sum, 5050u);
    return 0;
}

static uint32_t __attribute__((noinline)) fib(uint32_t n) { return n < 2 ? n : fib(n - 1) + fib(n - 2); }

static uint32_t __attribute__((noinline)) sw(uint32_t x)
{
    switch (x) {
    case 0: return 7;
    case 1: return 11;
    case 2: return 13;
    case 3: return 17;
    case 4: return 19;
    case 5: return 23;
    case 6: return 29;
    default: return 0xFFu;
    }
}

NT_TEST(calls_recursion_switch)
{
    static uint32_t (*volatile fp)(uint32_t) = fib;
    NT_ASSERT_EQ(fib(15), 610u);
    NT_ASSERT_EQ(fp(10), 55u);
    NT_ASSERT_EQ(sw(0), 7u);
    NT_ASSERT_EQ(sw(3), 17u);
    NT_ASSERT_EQ(sw(6), 29u);
    NT_ASSERT_EQ(sw(9), 0xFFu);
    return 0;
}

NT_TEST(soft_mul_div)
{
    va = 1234; vb = 5678;
    NT_ASSERT_EQ(va * vb, 7006652u);
    va = 1000000; vb = 7;
    NT_ASSERT_EQ(va / vb, 142857u);
    NT_ASSERT_EQ(va % vb, 1u);
    sa = -100; sb = 7;
    NT_ASSERT_EQ(sa / sb, -14);
    NT_ASSERT_EQ(sa % sb, -2);
    sa = 100; sb = -7;
    NT_ASSERT_EQ(sa / sb, -14);
    NT_ASSERT_EQ(sa % sb, 2);
    return 0;
}

NT_TEST(mem_functions)
{
    uint8_t src[13], dst[13];
    for (uint32_t i = 0; i < sizeof src; i++) src[i] = (uint8_t)(i + 0x40);
    memset(dst, 0xEE, sizeof dst);
    memcpy(dst + 1, src, 11);
    NT_ASSERT_EQ(dst[0], 0xEEu);
    NT_ASSERT_EQ(dst[12], 0xEEu);
    NT_ASSERT_EQ(memcmp(dst + 1, src, 11), 0);
    src[5] ^= 1;
    NT_ASSERT(memcmp(dst + 1, src, 11) != 0);
    return 0;
}

int main(void)
{
    static const nt_test_t tests[] = {
        NT_CASE(alu_arith), NT_CASE(alu_logic_shift), NT_CASE(load_store_sizes),
        NT_CASE(branches_and_loops), NT_CASE(calls_recursion_switch),
        NT_CASE(soft_mul_div), NT_CASE(mem_functions),
    };
    nt_init();
    return nt_run(tests, NT_ARRAY_SIZE(tests));
}
