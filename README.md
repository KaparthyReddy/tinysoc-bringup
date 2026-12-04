# tinysoc-bringup

![CI](https://github.com/kaparthyreddy/tinysoc-bringup/actions/workflows/ci.yml/badge.svg)

A small RISC-V SoC in SystemVerilog, built around the part of chip work that is
usually missing from hobby CPUs: **everything that happens around the core**: a
boot ROM, a DMA engine that goes through an Sv32 IOMMU, an interrupt controller,
a **bare-metal, no-OS test framework**, a simulation regression that boots the
design the way hardware does, and constrained-random benches checked against
independent reference models.

```
CPU (RV32I+Zicsr) ─┐
                   ├─ arbiter ─ decoder ─┬─ boot ROM        ┌─ UART  ─┐
DMA ─ IOMMU(Sv32) ─┘                     ├─ SRAM            ├─ CLINT  ├─ INTC ─► CPU
                                         ├─ UART/CLINT/INTC ┘         ┘
                                         └─ DMA, IOMMU, SYSCTRL registers
```

## What is verified, and how

| Layer | What | Status |
|-------|------|--------|
| Lint | Verilator `-Wall` over the whole SoC | clean |
| Firmware tests | 64 test cases in 9 bare-metal programs, run twice each: image preloaded into SRAM **and** loaded over the UART by the boot ROM (CRC-32 checked) | all pass |
| Boot ROM self-test | chip-id, SRAM pattern, CLINT, UART loopback | pass |
| Block benches | constrained-random IOMMU, DMA and INTC benches (Verilator, `--timing`) against reference models | all pass |
| Random initialisation | every regression run uses random register/memory initial state with its own seed | enabled |
| UVM | `tb/uvm`: agents, scoreboard with TLB/page-walk model, functional coverage | written, needs a commercial simulator (not in CI) |
| FPGA | `fpga/arty_a7` Vivado flow for a Digilent Arty A7-35T | written, not yet run on hardware |

CI runs lint, firmware build, a ROM-size gate (the boot ROM must fit in 4 KiB),
the full regression and the block benches on every push.

## Quick start

Prerequisites: Verilator 5.x, a RISC-V GCC (`rv32i_zicsr` capable), Python 3, make.

```bash
# macOS
brew install verilator riscv64-elf-gcc
# Ubuntu / Debian:  sudo apt install verilator gcc-riscv64-unknown-elf binutils-riscv64-unknown-elf
#                   then add  CROSS=riscv64-unknown-elf-  to every make command

make lint                 # lint the SoC
make fw                   # boot ROM + all test programs
make sim                  # build the Verilator simulator
make run T=t_dma          # one test, SRAM preloaded
make run-uart T=t_iommu   # same test, loaded over the UART by the boot ROM
make selftest             # boot ROM self-test
make vcd T=t_irq          # run + waveform in build/t_irq.vcd
make regress ARGS="--seeds 3"   # everything, 3 random-init seeds
make sv-all               # IOMMU, DMA, INTC constrained-random benches
make help
```

A run looks like this:

```
=== tinysoc no-OS tests ===
[RUN ] basic_copy
[PASS] basic_copy
...
=== 9/9 passed ===
[TB] RESULT=PASS cycles=... instret=...
```

## Architecture

* **Core** `rv32_core`: RV32I + Zicsr, machine mode, multi-cycle (`FETCH → EXEC → MEM`),
  one shared bus port. Precise traps (misaligned, access fault, illegal, ecall/ebreak),
  external/timer/software interrupts, direct and vectored `mtvec`, retire trace output.
* **Bus** `sbus`: a small request/ready protocol with an arbiter (CPU and DMA,
  round-robin with locked grants) and an address decoder that turns unmapped
  addresses into bus errors.
* **DMA**: word copy with fixed/incrementing addresses, error codes,
  abort at word boundaries, done/error interrupts.
* **IOMMU**: two-level Sv32 page walker, 4-entry TLB, 4 MiB superpages,
  permission checks, first-fault latch, hit/miss counters, fault interrupt.
* **Peripherals**: UART (FIFO, overrun, loopback, IRQ), CLINT-style timer,
  PLIC-style interrupt controller (claim/complete), SYSCTRL (chip id, boot mode, test result).
* **Boot ROM** (`fw/boot`): three modes selected by pins: UART load with CRC check,
  jump to SRAM, built-in self-test.

Register-level detail is in [`docs/memory-map.md`](docs/memory-map.md) and
[`docs/architecture.md`](docs/architecture.md).

## The no-OS test framework

`fw/framework` is a tiny framework for tests that run directly on the bare-metal SoC:

```c
NT_TEST(dma_copy)  { /* ... */ NT_ASSERT_EQ(dst[3], src[3]); return 0; }

int main(void) {
    static const nt_test_t tests[] = { NT_CASE(dma_copy) };
    nt_init();
    return nt_run(tests, NT_ARRAY_SIZE(tests));      // 0 = pass
}
```

It provides assertions with file/line reporting, UART console output, a
trap dispatcher with per-test exception and interrupt handlers (handlers return
the PC to resume at), a timeout-bounded wait macro, a `nt_quiesce()` that
returns every peripheral to its reset state between tests, and a tiny runtime
(`__mulsi3`, `memcpy`, ...) because the core has no M extension. `crt0.S`
zeroes the register file, sets up the stack and trap vector, and turns
`main()`'s return value into the SYSCTRL test result that ends the simulation.

## Repository layout

```
rtl/        pkg/ core/ bus/ mem/ periph/ dma/ iommu/ soc_top.sv
fw/         common/ (crt0, linker script, register header)  boot/  framework/  tests/
tb/         verilator/ (C++ SoC testbench)  sv/ (block benches)  uvm/ (UVM env)
scripts/    bin2hex.py  uart_load.py  run_tests.py
fpga/       arty_a7/ (wrapper, constraints, Vivado scripts)
docs/       memory-map  architecture  bringup-playbook  verification-plan
.github/    workflows/ci.yml
```

## Documentation

* [`docs/memory-map.md`](docs/memory-map.md): address map and every register
* [`docs/architecture.md`](docs/architecture.md): block diagram, bus protocol, core
* [`docs/bringup-playbook.md`](docs/bringup-playbook.md): how a new board/netlist is brought up, step by step, and how to triage failures
* [`docs/verification-plan.md`](docs/verification-plan.md): features, tests, coverage, known gaps
* [`tb/uvm/README.md`](tb/uvm/README.md) and [`fpga/README.md`](fpga/README.md)

## Known limitations

* No M or C extension, no caches, single hart, machine mode only; the IOMMU
  translates DMA traffic only (the CPU runs untranslated).
* The DMA is word-granular and single-channel; the bus has no bursts or
  outstanding transactions.
* The IOMMU uses the Sv32 table format with a 32-bit physical address space
  (20-bit PPN).
* The UVM environment and the FPGA flow have not been run by the author; see the status table.

## Next

[`tinysoc-os`](https://github.com/kaparthyreddy/tinysoc-os): a minimal kernel and driver layer on top of this SoC
(scheduler, interrupt-driven drivers, DMA/IOMMU use from software).

## License

MIT
