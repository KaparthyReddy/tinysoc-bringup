# UVM environment for the IOMMU

A class-based, constrained-random verification environment for `rtl/iommu/`.
It complements the Verilator benches in `tb/sv/` (which run anywhere): this one
shows the same checking done UVM-style, with agents, a layered reference model,
functional coverage and reusable sequences.

**Status:** written against UVM 1.2. UVM needs a commercial simulator (or EDA
Playground), so it is *not* part of `make regress` or CI. If your tool prints a
compile error, it is probably a small syntax or version difference, so fix and
send a PR.

## Architecture

```mermaid
flowchart LR
  subgraph env
    RA[reg agent<br/>driver+monitor] --> DUT
    UA[up agent<br/>driver+monitor] --> DUT
    DUT[iommu DUT] --> DA[dn agent<br/>memory responder+monitor]
    RA -. items .-> SB
    UA -. items .-> SB
    DA -. items .-> SB[scoreboard<br/>reference walker + TLB<br/>+ coverage]
  end
  VS[virtual sequences] --> RA
  VS --> UA
  VS -. backdoor page tables .-> ST[(sbus_mem_store)]
  ST --- DA
  ST --- SB
```

| File | Content |
|------|---------|
| `sbus_if.sv` | interface with master, slave and monitor clocking blocks |
| `sbus_seq_item.svh` | transaction and sparse memory store |
| `sbus_agent.svh` | driver, memory responder (random latency, bus errors), monitor, agents |
| `iommu_checker.svh` | reference page-table walker, TLB model, fault latch, scoreboard, covergroups |
| `iommu_env.svh` | environment |
| `iommu_sequences.svh` | smoke, stale-TLB and constrained-random virtual sequences |
| `iommu_tests.svh` | `iommu_smoke_test`, `iommu_stale_tlb_test`, `iommu_random_test`, `iommu_full_test` |
| `tb_top.sv` | clock, reset, interfaces, DUT, `run_test()` |

## What the scoreboard checks

* the exact downstream transfers per access: the page-walk reads (level-1, then
  level-0 address), then the data access with the right physical address, strobes and data
* the upstream response: ok / translation fault / plain bus error
* the fault latch (type, address, first-fault-wins, W1C), as seen by every register read
* TLB hit and miss counters, which requires modelling the replacement policy and stale entries

Coverage: access type x outcome (all fault classes), and TLB event kind x outcome.

## Running

Packages first, then the interface, UVM package and top. Replace `<uvm flag>`
with your tool's way of enabling UVM.

```bash
# Synopsys VCS
vcs -full64 -sverilog -ntb_opts uvm-1.2 -timescale=1ns/1ps +incdir+tb/uvm \
    rtl/pkg/soc_pkg.sv rtl/iommu/iommu_tlb.sv rtl/iommu/iommu_ptw.sv rtl/iommu/iommu.sv \
    tb/uvm/sbus_if.sv tb/uvm/iommu_uvm_pkg.sv tb/uvm/tb_top.sv -o simv
./simv +UVM_TESTNAME=iommu_random_test +ntb_random_seed=1

# Cadence Xcelium
xrun -uvm -sv -timescale 1ns/1ps +incdir+tb/uvm \
    rtl/pkg/soc_pkg.sv rtl/iommu/iommu_tlb.sv rtl/iommu/iommu_ptw.sv rtl/iommu/iommu.sv \
    tb/uvm/sbus_if.sv tb/uvm/iommu_uvm_pkg.sv tb/uvm/tb_top.sv \
    +UVM_TESTNAME=iommu_random_test -svseed 1

# Siemens Questa
vlog -sv -timescale 1ns/1ps +incdir+tb/uvm \
    rtl/pkg/soc_pkg.sv rtl/iommu/iommu_tlb.sv rtl/iommu/iommu_ptw.sv rtl/iommu/iommu.sv \
    tb/uvm/sbus_if.sv tb/uvm/iommu_uvm_pkg.sv tb/uvm/tb_top.sv
vsim -c -sv_seed 1 tb_top +UVM_TESTNAME=iommu_random_test -do "run -all; quit"
```

**EDA Playground** (free, browser): choose SystemVerilog/Verilog, enable UVM 1.2,
pick Synopsys VCS, Cadence Xcelium or Siemens Questa, add the files above, put
`+UVM_TESTNAME=iommu_random_test` in the run options, and add
`+incdir+.` plus `-timescale=1ns/1ps` (or the tool's equivalent) to the compile options.

Useful plusargs: `+rounds=<n> +accesses=<n>` (length of the random test),
`+UVM_VERBOSITY=UVM_HIGH`.

Expected end of a good run:

```
UVM_INFO ... [SB]  <N> upstream transfers checked: ... register reads checked
UVM_INFO ... [COV] functional coverage: <close to 100>%
UVM_INFO ... [RESULT] UVM_TEST PASSED
UVM_ERROR :    0
```

A mismatch prints the exact access and the expected versus observed value
(e.g. `[DNADDR] downstream[1] RD addr=00001010, expected RD addr=00001014`).
