# Memory Map and Register Specification

This is the contract between RTL, firmware, and testbenches. Any change here
must be reflected in `rtl/pkg/soc_pkg.sv` and `fw/common/soc_regs.h`.

## Address map

| Region    | Base         | Size   | Notes                         |
|-----------|--------------|--------|-------------------------------|
| BOOTROM   | `0x0000_0000`| 4 KiB  | Read-only, reset vector       |
| UART      | `0x1000_0000`| 4 KiB  |                               |
| CLINT     | `0x1000_1000`| 4 KiB  | Machine timer + software IRQ  |
| INTC      | `0x1000_2000`| 4 KiB  | PLIC-style external IRQ ctrl  |
| DMA       | `0x1000_3000`| 4 KiB  | Register interface            |
| IOMMU     | `0x1000_4000`| 4 KiB  | Register interface            |
| SYSCTRL   | `0x1000_5000`| 4 KiB  | ID, boot mode, test result    |
| SRAM      | `0x2000_0000`| 64 KiB | Code + data + page tables     |

Any access to an unmapped address returns a bus error. The core then traps
with cause 1 (fetch), 5 (load) or 7 (store).

All registers are 32-bit, word-aligned, and reset to 0 unless noted.

## UART (`0x1000_0000`)

| Off  | Name     | Access | Description |
|------|----------|--------|-------------|
| 0x00 | TXDATA   | W      | [7:0] byte to transmit (ignored if TX not ready) |
| 0x04 | RXDATA   | R      | [7:0] received byte; reading pops the RX FIFO |
| 0x08 | STATUS   | R/W1C  | [0] TX_READY, [1] RX_VALID, [2] RX_OVERRUN (W1C) |
| 0x0C | CTRL     | RW     | [0] RX_IRQ_EN, [1] TX_IRQ_EN, [2] LOOPBACK |
| 0x10 | BAUD_DIV | RW     | clock cycles per bit (reset: `CLK_HZ/115200`) |

IRQ line = `(RX_IRQ_EN & RX_VALID) | (TX_IRQ_EN & TX_READY)`.

## CLINT (`0x1000_1000`)

| Off  | Name         | Access | Description |
|------|--------------|--------|-------------|
| 0x00 | MSIP         | RW     | [0] machine software interrupt pending |
| 0x04 | MTIMECMP_LO  | RW     | reset: `0xFFFF_FFFF` |
| 0x08 | MTIMECMP_HI  | RW     | reset: `0xFFFF_FFFF` |
| 0x0C | MTIME_LO     | RW     | free-running 64-bit counter, +1 per clock |
| 0x10 | MTIME_HI     | RW     | |

`MTIP = (MTIME >= MTIMECMP)`. It drives the core's `irq_timer` directly.
`MSIP` drives `irq_sw`.

## INTC (`0x1000_2000`) - single-hart PLIC-style

Source 0 is reserved ("no interrupt"). Sources are level-sensitive.

| ID | Source          |
|----|-----------------|
| 1  | UART            |
| 2  | DMA done        |
| 3  | DMA error       |
| 4  | IOMMU fault     |

| Off  | Name       | Access | Description |
|------|------------|--------|-------------|
| 0x00 | PENDING    | R      | bit n = raw level of source n |
| 0x04 | ENABLE     | RW     | bit n enables source n |
| 0x08 | CLAIM / COMPLETE | R / W | Read: lowest-numbered source in `PENDING & ENABLE & ~INSERVICE` (0 if none) and marks it in service. Write: source id to complete. |
| 0x0C | INSERVICE  | R      | bit n = source n claimed, not yet completed |

`irq_ext = |(PENDING & ENABLE & ~INSERVICE)`.

## DMA (`0x1000_3000`) - word copy engine, bus master through the IOMMU

| Off  | Name   | Access | Description |
|------|--------|--------|-------------|
| 0x00 | CTRL   | RW     | [0] START (self-clearing), [1] IRQ_EN, [2] SRC_FIXED, [3] DST_FIXED, [4] ABORT (self-clearing) |
| 0x04 | STATUS | R/W1C  | [0] BUSY (R), [1] DONE (W1C), [2] ERROR (W1C), [11:8] ERR_CODE |
| 0x08 | SRC    | RW     | source address (virtual when IOMMU enabled) |
| 0x0C | DST    | RW     | destination address |
| 0x10 | LEN    | RW     | bytes, must be a non-zero multiple of 4 |
| 0x14 | REMAIN | R      | bytes remaining |

ERR_CODE: 1 = source translation fault, 2 = destination translation fault,
3 = bus error, 4 = bad length/alignment.
IRQ lines: DONE -> source 2, ERROR -> source 3 (each gated by IRQ_EN).

## IOMMU (`0x1000_4000`) - Sv32, DMA path only

| Off  | Name       | Access | Description |
|------|------------|--------|-------------|
| 0x00 | CTRL       | RW     | [0] ENABLE (0 = bypass), [1] FAULT_IRQ_EN |
| 0x04 | PTBR       | RW     | root page-table physical page number (phys addr >> 12) |
| 0x08 | FLUSH      | W      | [0] = 1 invalidates the whole TLB |
| 0x0C | STATUS     | R/W1C  | [0] FAULT_VALID (W1C), [3:1] FAULT_TYPE |
| 0x10 | FAULT_ADDR | R      | faulting virtual address |
| 0x14 | TLB_HITS   | R      | counter |
| 0x18 | TLB_MISSES | R      | counter |

FAULT_TYPE: 1 = invalid PTE, 2 = read permission, 3 = write permission,
4 = reserved PTE encoding (W without R), 5 = bus error during page-table walk.
IRQ line: `FAULT_VALID & FAULT_IRQ_EN` -> source 4.

PTE format (Sv32 subset):

| Bits    | Field | Meaning |
|---------|-------|---------|
| 0       | V     | valid |
| 1       | R     | readable |
| 2       | W     | writable (requires R) |
| 3       | X     | ignored by the IOMMU |
| 31:10   | PPN   | physical page number |

A PTE with V=1 and R=W=X=0 points to the next level. A level-1 leaf is a
4 MiB superpage (PPN[9:0] must be 0).

## SYSCTRL (`0x1000_5000`)

| Off  | Name        | Access | Description |
|------|-------------|--------|-------------|
| 0x00 | CHIP_ID     | R      | `0x715C_0001` |
| 0x04 | REVISION    | R      | `0x0000_0001` |
| 0x08 | BOOT_MODE   | R      | 0 = UART load, 1 = jump to SRAM, 2 = self-test then halt |
| 0x0C | SCRATCH     | RW     | free scratch register |
| 0x10 | TEST_RESULT | W      | write `1` = PASS; any other value `v` = FAIL with code `v >> 1`. Sim and FPGA treat any non-zero write as end of test. |
| 0x14 | RESET_CAUSE | R      | [0] power-on |
| 0x18 | CLK_HZ      | R      | core clock frequency in Hz |

## Implementation notes

- **IOMMU address widths:** the SoC has a 32-bit physical address space, so the
  IOMMU uses PTE bits `[29:10]` (20-bit PPN) and `PTBR[19:0]`. Upper PPN bits are ignored.
- **IOMMU faults:** the first fault is latched and later faults are dropped
  until software clears `STATUS.FAULT_VALID`. The faulting DMA transfer ends
  with `DMA.STATUS.ERROR` and `ERR_CODE` 1 or 2.
- **TLB:** 4 entries, fully associative, round-robin replacement. Software must
  write `FLUSH` after editing page tables.
- **DMA ABORT:** takes effect at the next word boundary. A started bus access
  always completes. A transfer stopped by ABORT sets neither DONE nor ERROR.
- **DMA start:** writing START clears DONE, ERROR and ERR_CODE. A bad
  length or alignment sets ERROR with code 4 immediately.
