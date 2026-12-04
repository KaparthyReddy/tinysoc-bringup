# FPGA bring-up (Digilent Arty A7-35T)

The same RTL that passes the Verilator regression, running on real silicon
fabric at 50 MHz. **Status:** written for Vivado (Linux/Windows) and not yet
verified on hardware. The first run will probably need small fixes (clock
constraints, memory-init path), and fixing them is the point of the exercise;
see `docs/bringup-playbook.md`.

## What you need

* Arty A7-35T, USB cable (power, JTAG and UART share the one micro-USB port)
* Vivado with the Artix-7 device support (the free WebPACK edition works)
* `pip3 install pyserial` for `scripts/uart_load.py`

## Build

```bash
make fw NT_BAUD_DIV=0        # real 115200-baud timing in the test programs
cd fpga/arty_a7
vivado -mode batch -source build.tcl
vivado -mode batch -source program.tcl
```

`build.tcl` copies `build/fw/bootrom.hex` next to the synthesis run so that
`$readmemh("bootrom.hex")` in `rtl/mem/bootrom.sv` finds it. Reports land in
`out/` (`utilization.rpt`, `timing.rpt`).

## Boot modes (switches SW1:SW0)

| SW1 SW0 | Mode | What happens |
|---------|------|--------------|
| 0 0 | UART load | ROM waits for an image over the USB-UART |
| 0 1 | SRAM | jumps straight into SRAM (empty after power-up, so only useful with a loader) |
| 1 0 | self-test | chip-id, SRAM pattern, CLINT and UART-loopback checks; LED2 = PASS or FAIL |

## Running a test on the board

1. SW1:SW0 = `00`, press BTN0 (reset). Open the serial port at 115200 8N1
   (`screen /dev/tty.usbserial-* 115200`) and see the banner
   `tinysoc boot rom, chip 715C0001, mode 0`, then `BOOT: send LEN,DATA,CRC32`.
2. Close the terminal and send an image; the ROM checks the CRC-32, then jumps to it:

```bash
python3 scripts/uart_load.py /dev/tty.usbserial-XXXX build/fw/t_smoke.bin --monitor
```

3. The test prints `[PASS]` lines. When it finishes, `led[0]` lights;
   `led[1]` means PASS and `led[2]` means FAIL.

`led[3]` blinks about every 1.3 s so you can see the clock is alive.

## Debug tips

* No banner: check `led[3]` (MMCM locked?), then BTN0, then the serial port name.
* Garbage characters: the firmware was built with `NT_BAUD_DIV=16`, which is for
  simulation. Rebuild with `NT_BAUD_DIV=0`. The ROM itself always uses the
  reset divider (`50 MHz / 115200`).
* Passes in simulation, fails on the board: suspect clock-domain issues on
  the inputs, uninitialised state (the sim regression runs with random
  initialisation for this reason), or timing (`out/timing.rpt` must show no
  negative slack at 50 MHz).
