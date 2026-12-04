/* fw/common/soc_regs.h
 * Register map for tinysoc-bringup. Mirrors docs/memory-map.md and
 * rtl/pkg/soc_pkg.sv. Keep all three in sync.
 */
#ifndef SOC_REGS_H
#define SOC_REGS_H

#include <stdint.h>

/* ------------------------------------------------------------------ */
/* Address map                                                         */
/* ------------------------------------------------------------------ */
#define BOOTROM_BASE    0x00000000u
#define BOOTROM_SIZE    0x00001000u
#define UART_BASE       0x10000000u
#define CLINT_BASE      0x10001000u
#define INTC_BASE       0x10002000u
#define DMA_BASE        0x10003000u
#define IOMMU_BASE      0x10004000u
#define SYSCTRL_BASE    0x10005000u
#define SRAM_BASE       0x20000000u
#define SRAM_SIZE       0x00010000u

#define REG32(addr)     (*(volatile uint32_t *)(addr))

/* ------------------------------------------------------------------ */
/* UART                                                                */
/* ------------------------------------------------------------------ */
#define UART_TXDATA     REG32(UART_BASE + 0x00u)
#define UART_RXDATA     REG32(UART_BASE + 0x04u)
#define UART_STATUS     REG32(UART_BASE + 0x08u)
#define UART_CTRL       REG32(UART_BASE + 0x0Cu)
#define UART_BAUD_DIV   REG32(UART_BASE + 0x10u)

#define UART_ST_TX_READY    (1u << 0)
#define UART_ST_RX_VALID    (1u << 1)
#define UART_ST_RX_OVERRUN  (1u << 2)   /* W1C */
#define UART_CTRL_RX_IRQ_EN (1u << 0)
#define UART_CTRL_TX_IRQ_EN (1u << 1)
#define UART_CTRL_LOOPBACK  (1u << 2)

/* ------------------------------------------------------------------ */
/* CLINT                                                               */
/* ------------------------------------------------------------------ */
#define CLINT_MSIP          REG32(CLINT_BASE + 0x00u)
#define CLINT_MTIMECMP_LO   REG32(CLINT_BASE + 0x04u)
#define CLINT_MTIMECMP_HI   REG32(CLINT_BASE + 0x08u)
#define CLINT_MTIME_LO      REG32(CLINT_BASE + 0x0Cu)
#define CLINT_MTIME_HI      REG32(CLINT_BASE + 0x10u)

/* ------------------------------------------------------------------ */
/* INTC                                                                */
/* ------------------------------------------------------------------ */
#define INTC_PENDING        REG32(INTC_BASE + 0x00u)
#define INTC_ENABLE         REG32(INTC_BASE + 0x04u)
#define INTC_CLAIM          REG32(INTC_BASE + 0x08u)   /* read: claim, write: complete */
#define INTC_INSERVICE      REG32(INTC_BASE + 0x0Cu)

#define INTC_SRC_UART       1u
#define INTC_SRC_DMA_DONE   2u
#define INTC_SRC_DMA_ERR    3u
#define INTC_SRC_IOMMU      4u
#define INTC_BIT(src)       (1u << (src))

/* ------------------------------------------------------------------ */
/* DMA                                                                 */
/* ------------------------------------------------------------------ */
#define DMA_CTRL            REG32(DMA_BASE + 0x00u)
#define DMA_STATUS          REG32(DMA_BASE + 0x04u)
#define DMA_SRC             REG32(DMA_BASE + 0x08u)
#define DMA_DST             REG32(DMA_BASE + 0x0Cu)
#define DMA_LEN             REG32(DMA_BASE + 0x10u)
#define DMA_REMAIN          REG32(DMA_BASE + 0x14u)

#define DMA_CTRL_START      (1u << 0)
#define DMA_CTRL_IRQ_EN     (1u << 1)
#define DMA_CTRL_SRC_FIXED  (1u << 2)
#define DMA_CTRL_DST_FIXED  (1u << 3)
#define DMA_CTRL_ABORT      (1u << 4)

#define DMA_ST_BUSY         (1u << 0)
#define DMA_ST_DONE         (1u << 1)   /* W1C */
#define DMA_ST_ERROR        (1u << 2)   /* W1C */
#define DMA_ST_ERR_CODE(s)  (((s) >> 8) & 0xFu)

#define DMA_ERR_NONE        0u
#define DMA_ERR_SRC_FAULT   1u
#define DMA_ERR_DST_FAULT   2u
#define DMA_ERR_BUS         3u
#define DMA_ERR_BAD_LEN     4u

/* ------------------------------------------------------------------ */
/* IOMMU                                                               */
/* ------------------------------------------------------------------ */
#define IOMMU_CTRL          REG32(IOMMU_BASE + 0x00u)
#define IOMMU_PTBR          REG32(IOMMU_BASE + 0x04u)
#define IOMMU_FLUSH         REG32(IOMMU_BASE + 0x08u)
#define IOMMU_STATUS        REG32(IOMMU_BASE + 0x0Cu)
#define IOMMU_FAULT_ADDR    REG32(IOMMU_BASE + 0x10u)
#define IOMMU_TLB_HITS      REG32(IOMMU_BASE + 0x14u)
#define IOMMU_TLB_MISSES    REG32(IOMMU_BASE + 0x18u)

#define IOMMU_CTRL_ENABLE       (1u << 0)
#define IOMMU_CTRL_FAULT_IRQ_EN (1u << 1)
#define IOMMU_ST_FAULT_VALID    (1u << 0)   /* W1C */
#define IOMMU_ST_FAULT_TYPE(s)  (((s) >> 1) & 0x7u)

#define IOMMU_FAULT_NONE        0u
#define IOMMU_FAULT_INVALID     1u
#define IOMMU_FAULT_PERM_R      2u
#define IOMMU_FAULT_PERM_W      3u
#define IOMMU_FAULT_RESERVED    4u
#define IOMMU_FAULT_PTW_BUS     5u

/* Sv32 PTE helpers (physical address space is 32 bits) */
#define PTE_V   (1u << 0)
#define PTE_R   (1u << 1)
#define PTE_W   (1u << 2)
#define PTE_X   (1u << 3)
#define PTE_TABLE(pa)           ((((uint32_t)(pa)) >> 12 << 10) | PTE_V)
#define PTE_LEAF(pa, flags)     ((((uint32_t)(pa)) >> 12 << 10) | PTE_V | (flags))
#define VPN1(va)                (((uint32_t)(va) >> 22) & 0x3FFu)
#define VPN0(va)                (((uint32_t)(va) >> 12) & 0x3FFu)

/* ------------------------------------------------------------------ */
/* SYSCTRL                                                             */
/* ------------------------------------------------------------------ */
#define SYS_CHIP_ID         REG32(SYSCTRL_BASE + 0x00u)
#define SYS_REVISION        REG32(SYSCTRL_BASE + 0x04u)
#define SYS_BOOT_MODE       REG32(SYSCTRL_BASE + 0x08u)
#define SYS_SCRATCH         REG32(SYSCTRL_BASE + 0x0Cu)
#define SYS_TEST_RESULT     REG32(SYSCTRL_BASE + 0x10u)
#define SYS_RESET_CAUSE     REG32(SYSCTRL_BASE + 0x14u)
#define SYS_CLK_HZ          REG32(SYSCTRL_BASE + 0x18u)

#define SOC_CHIP_ID_VALUE   0x715C0001u

#define BOOT_MODE_UART_LOAD 0u
#define BOOT_MODE_SRAM      1u
#define BOOT_MODE_SELFTEST  2u

/* ------------------------------------------------------------------ */
/* CSRs and trap causes                                                */
/* ------------------------------------------------------------------ */
#define csr_read(csr) ({ uint32_t _v; \
    __asm__ volatile ("csrr %0, " #csr : "=r"(_v)); _v; })
#define csr_write(csr, val) \
    __asm__ volatile ("csrw " #csr ", %0" :: "r"((uint32_t)(val)))
#define csr_set(csr, val) \
    __asm__ volatile ("csrs " #csr ", %0" :: "r"((uint32_t)(val)))
#define csr_clear(csr, val) \
    __asm__ volatile ("csrc " #csr ", %0" :: "r"((uint32_t)(val)))

#define MSTATUS_MIE     (1u << 3)
#define MIE_MSIE        (1u << 3)
#define MIE_MTIE        (1u << 7)
#define MIE_MEIE        (1u << 11)

/* exception cause codes */
#define CAUSE_INSN_MISALIGNED   0u
#define CAUSE_INSN_ACCESS       1u
#define CAUSE_ILLEGAL           2u
#define CAUSE_BREAKPOINT        3u
#define CAUSE_LOAD_MISALIGNED   4u
#define CAUSE_LOAD_ACCESS       5u
#define CAUSE_STORE_MISALIGNED  6u
#define CAUSE_STORE_ACCESS      7u
#define CAUSE_ECALL_M           11u
/* interrupt cause codes (mcause bit 31 set) */
#define IRQ_CODE_M_SOFT         3u
#define IRQ_CODE_M_TIMER        7u
#define IRQ_CODE_M_EXT          11u

static inline void wfi(void)   { __asm__ volatile ("wfi"); }
static inline void fence(void) { __asm__ volatile ("fence" ::: "memory"); }

#endif /* SOC_REGS_H */
