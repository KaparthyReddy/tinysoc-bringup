# Verification plan

## Strategy

Three complementary layers, each catching what the others cannot:

1. **Firmware tests on the whole SoC** (`fw/tests`, run by `make regress`).
   The real CPU executes real software against the real RTL, exactly as on
   hardware: preloaded and through the boot ROM's UART loader. This is where
   integration, interrupts, arbitration and the boot flow are proven.
2. **Block-level constrained-random benches** (`tb/sv`, `make sv-all`).
   Random stimulus, driven at pin level, compared against an independent
   behavioural reference. This reaches corner cases that hand-written tests do
   not (random page tables, random latency, random fault sequences).
3. **UVM environment** (`tb/uvm`). The IOMMU again, with a layered
   architecture and functional coverage; needs a commercial simulator.

Every regression run uses random initial state (`+verilator+rand+reset+2`) with
a per-run seed, so a design that works only because something happened to
start at zero is caught.

## Feature to test matrix

### CPU core

| Feature | Where checked |
|---------|---------------|
| ALU, shifts, comparisons, sign handling | `t_smoke` (`alu_*`) |
| Byte/half/word loads and stores, sign/zero extension, strobes | `t_smoke` (`load_store_sizes`) |
| Branches, calls, recursion, jump tables | `t_smoke` |
| CSR read/modify/write, masks, counters, illegal accesses | `t_csr` |
| Exceptions: misaligned, access fault, illegal, ecall/ebreak, instruction faults | `t_trap` |
| Register preservation across traps | `t_trap` (`trap_preserves_registers`) |
| Timer/software interrupts, masking, priority, vectored mode | `t_irq` |

### Interrupt controller

| Feature | Where checked |
|---------|---------------|
| pending/enable, claim/complete, in-service masking, lowest-id priority | `t_intc`, `intc_tb` (reference model, every cycle) |
| End-to-end external interrupts (UART, DMA) | `t_intc`, `t_dma`, `t_uart` |

### DMA

| Feature | Where checked |
|---------|---------------|
| Copies, fixed-address modes, length/alignment errors | `t_dma`, `dma_tb` |
| Bus-error handling and recovery, partial progress (`REMAIN`) | `t_dma`, `dma_tb` |
| Abort at a word boundary, writes ignored while busy | `t_dma`, `dma_tb` (random abort time, prefix-copy check) |
| Done/error interrupt levels | `t_dma`, `dma_tb` |
| CPU and DMA sharing the bus | `t_dma` (`cpu_and_dma_share_the_bus`), `t_iommu` |

### IOMMU

| Feature | Where checked |
|---------|---------------|
| Bypass mode | `t_iommu`, `iommu_tb` |
| 2-level translation, page crossing, superpages | `t_iommu`, `iommu_tb`, UVM |
| TLB hit/miss counting, eviction, flush, stale entries | `t_iommu`, `iommu_tb`, UVM (exact counter model) |
| Faults: invalid, reserved, permission R/W, walker bus error | `t_iommu`, `iommu_tb`, UVM |
| First-fault latch, W1C, fault address, fault interrupt | `t_iommu`, `iommu_tb`, UVM |

### Peripherals and boot

| Feature | Where checked |
|---------|---------------|
| UART loopback, busy behaviour, FIFO depth/overrun, IRQ lines, baud timing | `t_uart` |
| SYSCTRL identity, read-only registers | `t_sysctrl` |
| Boot ROM UART loader with CRC | `run-uart` for every test image |
| Boot ROM self-test | `make selftest`, regression |
| ROM fits in 4 KiB | CI gate |

## Coverage

* **Functional** (UVM): access type x outcome and TLB-event x outcome, with
  impossible combinations excluded explicitly.
* **Stimulus** (SV benches): each bench asserts minimum counts of every outcome
  class (ok, translation fault, bus error, aborted transfer, ...), so a bench
  that silently stopped exercising something fails.
* **Code coverage** is not collected yet; Verilator's `--coverage` is the next step.

## Exit criteria

* `make lint` clean
* `make regress` green for several seeds (`ARGS="--seeds 5"`)
* `make sv-all` green
* CI green on the head of `main`

## Known gaps

* No formal verification (e.g. bus-protocol or FSM-reachability properties).
* The core is checked by directed software only; there is no instruction-level
  random test against a golden ISS or the official RISC-V compliance suite.
* No power, reset-sequencing or clock-gating checks (single clock).
* The UVM environment and FPGA flow are not exercised in CI.
