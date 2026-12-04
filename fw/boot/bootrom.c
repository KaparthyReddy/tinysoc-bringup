/* fw/boot/bootrom.c : boot ROM for tinysoc-bringup.
 *
 * BOOT_MODE (SYSCTRL, from pins/switches):
 *   0  UART load : receive an image over UART into SRAM, verify CRC-32, run it
 *   1  SRAM      : jump straight to SRAM_BASE (simulator / FPGA preloaded)
 *   2  SELFTEST  : chip-id, SRAM pattern, CLINT and UART-loopback checks,
 *                  then report PASS/FAIL through SYSCTRL TEST_RESULT
 *
 * UART load protocol (host -> SoC), all little-endian:
 *     u32 LEN, LEN bytes of image, u32 CRC32(image)
 * CRC32 is the standard IEEE one (init 0xFFFFFFFF, reflected, final xor
 * 0xFFFFFFFF), i.e. the same value as Python's zlib.crc32(). On a bad length
 * or CRC the ROM prints an error and waits for a fresh image.
 */
#include "soc_regs.h"

#define BOOT_IMAGE_BASE  SRAM_BASE
#define BOOT_MAX_IMAGE   0xF000u     /* top 4 KiB of SRAM belongs to the ROM */

/* ---------------- UART helpers ---------------- */
static void uart_putc(char c)
{
    while (!(UART_STATUS & UART_ST_TX_READY)) { }
    UART_TXDATA = (uint32_t)(uint8_t)c;
}

static void puts_(const char *s)
{
    while (*s) uart_putc(*s++);
}

static void put_hex(uint32_t v)
{
    static const char hex[] = "0123456789ABCDEF";
    for (int i = 28; i >= 0; i -= 4) uart_putc(hex[(v >> i) & 0xFu]);
}

static uint8_t uart_getc(void)
{
    while (!(UART_STATUS & UART_ST_RX_VALID)) { }
    return (uint8_t)UART_RXDATA;
}

static uint32_t rx_u32(void)
{
    uint32_t v = 0;
    for (int i = 0; i < 4; i++) v |= (uint32_t)uart_getc() << (8 * i);
    return v;
}

static uint32_t crc32_update(uint32_t crc, uint8_t b)
{
    crc ^= b;
    for (int i = 0; i < 8; i++)
        crc = (crc >> 1) ^ (0xEDB88320u & ((uint32_t)0 - (crc & 1u)));
    return crc;
}

/* ---------------- boot actions ---------------- */
static void run_image(void) __attribute__((noreturn));
static void run_image(void)
{
    puts_("BOOT: jumping to ");
    put_hex(BOOT_IMAGE_BASE);
    uart_putc('\n');
    while (!(UART_STATUS & UART_ST_TX_READY)) { }
    ((void (*)(void))BOOT_IMAGE_BASE)();
    for (;;) { }
}

static int load_image_uart(void)
{
    puts_("BOOT: send LEN,DATA,CRC32\n");

    uint32_t len = rx_u32();
    if (len == 0 || len > BOOT_MAX_IMAGE) {
        puts_("BOOT: bad length\n");
        return -1;
    }

    volatile uint8_t *dst = (volatile uint8_t *)BOOT_IMAGE_BASE;
    uint32_t crc = 0xFFFFFFFFu;
    for (uint32_t i = 0; i < len; i++) {
        uint8_t b = uart_getc();
        dst[i] = b;
        crc = crc32_update(crc, b);
    }
    crc = ~crc;

    uint32_t rx_crc = rx_u32();
    if (rx_crc != crc) {
        puts_("BOOT: crc mismatch, calc=");
        put_hex(crc);
        uart_putc('\n');
        return -2;
    }
    puts_("BOOT: image ok\n");
    return 0;
}

#define ST_FAIL_ID      (1u << 0)
#define ST_FAIL_SRAM    (1u << 1)
#define ST_FAIL_CLINT   (1u << 2)
#define ST_FAIL_UART    (1u << 3)

static uint32_t selftest(void)
{
    uint32_t fails = 0;

    if (SYS_CHIP_ID != SOC_CHIP_ID_VALUE) fails |= ST_FAIL_ID;

    /* SRAM: address-dependent pattern, then its inverse, 4 KiB scratch area */
    volatile uint32_t *m = (volatile uint32_t *)(SRAM_BASE + 0x8000u);
    for (uint32_t i = 0; i < 1024; i++) m[i] = 0xA5A5A5A5u ^ i ^ (i << 16);
    for (uint32_t i = 0; i < 1024; i++)
        if (m[i] != (0xA5A5A5A5u ^ i ^ (i << 16))) fails |= ST_FAIL_SRAM;
    for (uint32_t i = 0; i < 1024; i++) m[i] = ~(0xA5A5A5A5u ^ i ^ (i << 16));
    for (uint32_t i = 0; i < 1024; i++)
        if (m[i] != ~(0xA5A5A5A5u ^ i ^ (i << 16))) fails |= ST_FAIL_SRAM;

    /* CLINT: mtime must advance */
    uint32_t t0 = CLINT_MTIME_LO;
    for (int i = 0; i < 64; i++) __asm__ volatile ("nop");
    if (CLINT_MTIME_LO == t0) fails |= ST_FAIL_CLINT;

    /* UART loopback with a fast baud divider */
    while (!(UART_STATUS & UART_ST_TX_READY)) { }
    uint32_t old_div = UART_BAUD_DIV;
    UART_BAUD_DIV = 16;
    UART_CTRL = UART_CTRL_LOOPBACK;
    while (UART_STATUS & UART_ST_RX_VALID) (void)UART_RXDATA;

    UART_TXDATA = 0xA5u;
    uint32_t start = csr_read(mcycle);
    while (!(UART_STATUS & UART_ST_RX_VALID)) {
        if ((csr_read(mcycle) - start) > 50000u) break;
    }
    if (!(UART_STATUS & UART_ST_RX_VALID) || (UART_RXDATA & 0xFFu) != 0xA5u)
        fails |= ST_FAIL_UART;

    while (!(UART_STATUS & UART_ST_TX_READY)) { }
    UART_CTRL = 0;
    UART_STATUS = UART_ST_RX_OVERRUN;
    UART_BAUD_DIV = old_div;

    return fails;
}

int main(void)
{
    uint32_t mode = SYS_BOOT_MODE & 3u;

    puts_("\ntinysoc boot rom, chip ");
    put_hex(SYS_CHIP_ID);
    puts_(", mode ");
    uart_putc((char)('0' + mode));
    uart_putc('\n');

    switch (mode) {
    case BOOT_MODE_UART_LOAD:
        while (load_image_uart() != 0) { }
        run_image();
        break;
    case BOOT_MODE_SELFTEST: {
        uint32_t f = selftest();
        puts_(f ? "SELFTEST: FAIL mask " : "SELFTEST: PASS");
        if (f) put_hex(f);
        uart_putc('\n');
        return (int)f;           /* crt0 writes TEST_RESULT */
    }
    default:
        run_image();
        break;
    }
    return 0;
}
