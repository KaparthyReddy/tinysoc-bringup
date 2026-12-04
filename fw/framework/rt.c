/* fw/framework/rt.c : minimal runtime for -march=rv32i, -nostdlib builds.
 * The core has no M extension, so the compiler calls these for * / % ; and
 * it may emit memcpy/memset/memcmp calls on its own, so they are provided too.
 */
#pragma GCC optimize ("no-tree-loop-distribute-patterns")

#include <stddef.h>
#include <stdint.h>

void *memcpy(void *dst, const void *src, size_t n)
{
    uint8_t *d = (uint8_t *)dst;
    const uint8_t *s = (const uint8_t *)src;
    while (n--) *d++ = *s++;
    return dst;
}

void *memmove(void *dst, const void *src, size_t n)
{
    uint8_t *d = (uint8_t *)dst;
    const uint8_t *s = (const uint8_t *)src;
    if (d < s) { while (n--) *d++ = *s++; }
    else       { d += n; s += n; while (n--) *--d = *--s; }
    return dst;
}

void *memset(void *dst, int c, size_t n)
{
    uint8_t *d = (uint8_t *)dst;
    while (n--) *d++ = (uint8_t)c;
    return dst;
}

int memcmp(const void *a, const void *b, size_t n)
{
    const uint8_t *x = (const uint8_t *)a;
    const uint8_t *y = (const uint8_t *)b;
    for (; n; n--, x++, y++)
        if (*x != *y) return (int)*x - (int)*y;
    return 0;
}

uint32_t __mulsi3(uint32_t a, uint32_t b)
{
    uint32_t r = 0;
    while (b) {
        if (b & 1u) r += a;
        a <<= 1;
        b >>= 1;
    }
    return r;
}

static uint32_t udivmod(uint32_t n, uint32_t d, uint32_t *rem)
{
    uint32_t q = 0, r = 0;
    if (d == 0) { *rem = n; return 0xFFFFFFFFu; }
    for (int i = 31; i >= 0; i--) {
        r = (r << 1) | ((n >> i) & 1u);
        if (r >= d) { r -= d; q |= (1u << i); }
    }
    *rem = r;
    return q;
}

uint32_t __udivsi3(uint32_t n, uint32_t d) { uint32_t r; return udivmod(n, d, &r); }
uint32_t __umodsi3(uint32_t n, uint32_t d) { uint32_t r; udivmod(n, d, &r); return r; }

int32_t __divsi3(int32_t n, int32_t d)
{
    uint32_t un = (n < 0) ? (uint32_t)0 - (uint32_t)n : (uint32_t)n;
    uint32_t ud = (d < 0) ? (uint32_t)0 - (uint32_t)d : (uint32_t)d;
    uint32_t q  = __udivsi3(un, ud);
    return ((n < 0) != (d < 0)) ? -(int32_t)q : (int32_t)q;
}

int32_t __modsi3(int32_t n, int32_t d)
{
    uint32_t un = (n < 0) ? (uint32_t)0 - (uint32_t)n : (uint32_t)n;
    uint32_t ud = (d < 0) ? (uint32_t)0 - (uint32_t)d : (uint32_t)d;
    uint32_t r  = __umodsi3(un, ud);
    return (n < 0) ? -(int32_t)r : (int32_t)r;
}
