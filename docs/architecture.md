# Architecture

## Block diagram

```mermaid
flowchart LR
  CPU[RV32I core] --> ARB[sbus arbiter]
  DMA[DMA engine] --> IOMMU[Sv32 IOMMU]
  IOMMU --> ARB
  ARB --> DEC[sbus decoder]
  DEC --> ROM[Boot ROM]
  DEC --> SRAM[SRAM]
  DEC --> UART
  DEC --> CLINT
  DEC --> INTC
  DEC --> DMAR[DMA regs]
  DEC --> IOMMUR[IOMMU regs]
  DEC --> SYS[SYSCTRL]
  UART -.irq.-> INTC
  DMA -.irq.-> INTC
  IOMMU -.irq.-> INTC
  INTC -.meip.-> CPU
  CLINT -.mtip/msip.-> CPU
```

## sbus - the simple bus

One request is outstanding per master at a time.

| Signal  | Dir (master view) | Description |
|---------|-------------------|-------------|
| req     | out | Asserted until `ready` is seen |
| we      | out | 1 = write |
| addr    | out | byte address |
| wdata   | out | write data (already lane-aligned) |
| wstrb   | out | byte strobes, 0 for reads |
| rdata   | in  | full aligned 32-bit word, valid while `ready` |
| ready   | in  | transfer completes in this cycle (only ever asserted while `req` is high) |
| err     | in  | valid with `ready`; the access failed |

Rules: master holds all request signals stable until `ready`. Slaves must
never assert `ready` without `req`. Reads always return the whole aligned
word; the master selects bytes/halfwords.

## CPU core (`rv32_core`)

- RV32I + Zicsr, M-mode only. No M/C extensions (firmware builds with `-march=rv32i`).
- Multi-cycle FSM with three states: `FETCH -> EXEC -> (MEM) -> FETCH`.
  One shared bus port is used for both instruction and data.
- Interrupts are sampled at the instruction boundary (in `FETCH`).
  Priority: external > software > timer.
- Synchronous exceptions: instruction/load/store misaligned, instruction/load/store
  access fault (bus error), illegal instruction, `ecall`, `ebreak`.
- `mtvec` supports direct (MODE=0) and vectored (MODE=1) modes for interrupts.
- A retire trace (`trace_valid/pc/insn`) feeds the testbenches.

### CSRs implemented

`mstatus` (MIE, MPIE, MPP fixed to M), `misa`, `mie`, `mtvec`, `mscratch`,
`mepc`, `mcause`, `mtval`, `mip` (read-only, from pins), `mcycle(h)`,
`minstret(h)`, read-only `cycle(h)`/`instret(h)`, `mvendorid`, `marchid`,
`mimpid`, `mhartid`.

## Conventions

- Active-low asynchronous reset `rst_n`, single clock `clk`.
- Register files are not reset (like real silicon); `crt0.S` zeroes them.
- Package files compile first: `soc_pkg.sv`, then `rv32_pkg.sv`.

## Peripheral access rule

All peripherals are word-access: firmware must use 32-bit loads/stores
(`volatile uint32_t *`). Reads of undefined offsets return 0 and writes to
them are ignored. Only the boot ROM (writes) and unmapped addresses return a
bus error.
