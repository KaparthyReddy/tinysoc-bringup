# Bring-up playbook

Silicon or FPGA bring-up is a ladder: each rung must work before the next one is
worth trying, and each rung has a cheap observation that proves it. This
playbook uses the same ladder for simulation, the FPGA board, and any new netlist.

## The ladder

| # | Goal | How to observe | If it fails, suspect |
|---|------|----------------|----------------------|
| 0 | Clock and reset are alive | `led[3]` blinks (FPGA); in simulation, `mcycle` advances | MMCM not locked, reset stuck low, wrong constraint |
| 1 | CPU fetches from the boot ROM | `+trace=<file>` shows PCs starting at `00000000` and advancing | ROM init file not found (the ROM then holds `j .` and the PC never moves), reset vector |
| 2 | UART TX works | banner `tinysoc boot rom, chip 715C0001, mode N` | baud divider vs. clock frequency, TX pin, firmware built with the wrong `NT_BAUD_DIV` |
| 3 | Chip ID readable | banner shows `715C0001` | bus decode, SYSCTRL address |
| 4 | SRAM and CLINT work | boot mode 2: `SELFTEST: PASS` | SRAM init/timing, mtime not counting |
| 5 | UART RX and loopback work | self-test passes its UART step; loader prompts `BOOT: send LEN,DATA,CRC32` | RX pin, 2-flop synchroniser, divider |
| 6 | Image loading | `BOOT: image ok`, then `BOOT: jumping to 20000000` | CRC mismatch means host/baud/byte-order problems; `bad length` means framing is off |
| 7 | Smoke test passes | `t_smoke` all `[PASS]` | ALU/branch/load-store bug in the core |
| 8 | CSRs and traps | `t_csr`, `t_trap` | trap entry/return, `mtvec`, `mepc` handling |
| 9 | Interrupts | `t_irq`, `t_intc` | edge vs level, claim/complete, `mie`/`mstatus` |
| 10 | DMA | `t_dma` | arbitration, strobes, error propagation |
| 11 | IOMMU | `t_iommu` | page-table format, TLB flush, walker bus errors |

## Tools in this repository

| Need | Command |
|------|---------|
| Run one test in simulation | `make run T=t_dma` |
| Run it the way hardware boots | `make run-uart T=t_dma` |
| Waveform | `make vcd T=t_dma` → `build/t_dma.vcd` |
| Instruction trace (PC, instruction) | add `+trace=build/t.trc` to the simulator command |
| Disassembly of a test | `make dump T=t_dma` |
| Everything, many seeds | `make regress ARGS="--seeds 5"` |
| Find the failing simulation's log | `build/logs/<job>.log` |

A `[TB] RESULT=TIMEOUT` almost always means the CPU is stuck: open the retire
trace, look at the last PC, and match it against `make dump`.

## Triage rules of thumb

1. **Reproduce in the smallest setting.** Same failure with `make run` (SRAM
   preloaded)? Then the loader is not involved. Same failure with a single seed?
   Then it is not an initialisation race.
2. **Fails only with some seeds** → uninitialised state: a register or memory
   that the design or firmware assumed to be zero. (The register file is
   deliberately not reset; `crt0.S` clears it.)
3. **Fails in `run-uart` only** → the UART RX path, the loader, or an image
   that is larger than the loader's buffer.
4. **Works in simulation, fails on the board** → clock-domain crossing on a
   board input, timing (check `fpga/arty_a7/out/timing.rpt`), the memory-init
   file path, or a baud mismatch.
5. **Change one thing at a time**, and keep a log of what you changed and what you saw.

## Reading a test failure

```
[RUN ] page_table_faults
    ASSERT FAILED: check_fault(...) == 0  (fw/tests/t_iommu.c:219)
      got      0x00000001
      expected 0x00000000
[FAIL] page_table_faults
```

The file and line point into the test; the test comments say which behaviour
is being checked. An `unexpected trap` message prints `mcause`, `mepc` and
`mtval`; look `mepc` up in `make dump` to see the faulting instruction.
