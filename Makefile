# Makefile - tinysoc-bringup
#   make help       list targets
# Every recipe is on ONE line after ';' so the file survives editors that
# replace tabs with spaces.

CROSS       ?= riscv64-elf-
PYTHON      ?= python3
# UART divider compiled into the test programs (16 keeps simulations fast).
# For real hardware: make clean && make fw NT_BAUD_DIV=0
NT_BAUD_DIV ?= 16
# Simulated clock: 1843200 Hz / 115200 baud = divider 16
SIM_CLK_HZ  ?= 1843200

CC      := $(CROSS)gcc
OBJCOPY := $(CROSS)objcopy
OBJDUMP := $(CROSS)objdump
SIZE    := $(CROSS)size

BUILD := build
FW    := $(BUILD)/fw

FW_CFLAGS  := -march=rv32i_zicsr -mabi=ilp32 -Os -g -ffreestanding -nostdlib -mno-relax \
              -Wall -Wextra -Ifw/common -Ifw/framework -Ifw/tests -DNT_BAUD_DIV=$(NT_BAUD_DIV)
FW_LDFLAGS := -nostdlib -Wl,-melf32lriscv -Wl,--no-warn-rwx-segments

RTL_SRCS := rtl/pkg/soc_pkg.sv rtl/pkg/rv32_pkg.sv \
            $(wildcard rtl/core/*.sv) $(wildcard rtl/bus/*.sv) $(wildcard rtl/mem/*.sv) \
            $(wildcard rtl/periph/*.sv) $(wildcard rtl/dma/*.sv) $(wildcard rtl/iommu/*.sv) \
            rtl/soc_top.sv

TEST_NAMES  := $(basename $(notdir $(wildcard fw/tests/t_*.c)))
TEST_ELFS   := $(addprefix $(FW)/,$(addsuffix .elf,$(TEST_NAMES)))
TEST_HEXES  := $(addprefix $(FW)/,$(addsuffix .hex,$(TEST_NAMES)))
COMMON_OBJS := $(FW)/crt0.o $(FW)/nostd_test.o $(FW)/rt.o
FW_HDRS     := fw/common/soc_regs.h fw/framework/nostd_test.h fw/tests/test_util.h

LINT_FLAGS  := -Wall -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM -Wno-DECLFILENAME

# ---- Verilator SoC simulation ----
SIM_DIR   := $(BUILD)/sim
SIM_EXE   := $(SIM_DIR)/Vsoc_top
SIM_FLAGS := $(LINT_FLAGS) --top-module soc_top --cc --exe --build -j 0 --trace \
             --x-initial unique --x-assign unique -GCLK_HZ=$(SIM_CLK_HZ) -DSIM_CONSOLE \
             --Mdir $(SIM_DIR) -o Vsoc_top -CFLAGS "-O2"

T          ?= t_smoke
MAXC       ?= 30000000
MAXC_UART  ?= 80000000
RAND       ?= +verilator+rand+reset+2 +verilator+seed+1

# ---- block-level SystemVerilog benches ----
B                 ?= iommu_tb
SV_COMMON         := rtl/pkg/soc_pkg.sv tb/sv/sbus_mem_model.sv
SV_DUT_iommu_tb   := $(wildcard rtl/iommu/*.sv)
SV_DUT_dma_tb     := rtl/dma/dma_engine.sv
SV_DUT_intc_tb    := rtl/periph/intc.sv

.PHONY: all fw boot tests lint clean help dump sim run run-uart selftest vcd regress sv sv-all
.SECONDARY:

all: fw

# ---------------- firmware ----------------
fw: boot tests ; @$(SIZE) $(FW)/bootrom.elf $(TEST_ELFS)
boot: $(FW)/bootrom.hex
tests: $(TEST_HEXES)

$(FW)/crt0.o: fw/common/crt0.S ; @mkdir -p $(FW) && $(CC) $(FW_CFLAGS) -c $< -o $@
$(FW)/nostd_test.o: fw/framework/nostd_test.c $(FW_HDRS) ; @mkdir -p $(FW) && $(CC) $(FW_CFLAGS) -c $< -o $@
$(FW)/rt.o: fw/framework/rt.c ; @mkdir -p $(FW) && $(CC) $(FW_CFLAGS) -c $< -o $@
$(FW)/bootrom.o: fw/boot/bootrom.c $(FW_HDRS) ; @mkdir -p $(FW) && $(CC) $(FW_CFLAGS) -c $< -o $@
$(FW)/bootrom.elf: $(FW)/crt0.o $(FW)/bootrom.o fw/boot/boot.ld ; $(CC) $(FW_CFLAGS) $(FW_LDFLAGS) -T fw/boot/boot.ld $(FW)/crt0.o $(FW)/bootrom.o -o $@

$(FW)/%.o: fw/tests/%.c $(FW_HDRS) ; @mkdir -p $(FW) && $(CC) $(FW_CFLAGS) -c $< -o $@
$(FW)/%.elf: $(FW)/%.o $(COMMON_OBJS) fw/common/link.ld ; $(CC) $(FW_CFLAGS) $(FW_LDFLAGS) -T fw/common/link.ld $(COMMON_OBJS) $< -o $@
$(FW)/%.bin: $(FW)/%.elf ; $(OBJCOPY) -O binary $< $@
$(FW)/%.hex: $(FW)/%.bin scripts/bin2hex.py ; $(PYTHON) scripts/bin2hex.py $< $@

dump: ; $(OBJDUMP) -d -M no-aliases $(FW)/$(T).elf

# ---------------- RTL ----------------
lint: ; verilator --lint-only $(LINT_FLAGS) --top-module soc_top $(RTL_SRCS)

sim: $(SIM_EXE)
$(SIM_EXE): $(RTL_SRCS) tb/verilator/sim_main.cpp ; verilator $(SIM_FLAGS) $(RTL_SRCS) tb/verilator/sim_main.cpp

# run one test: SRAM preloaded, boot ROM jumps straight to it
run: $(SIM_EXE) fw ; $(SIM_EXE) +BOOTROM_INIT=$(FW)/bootrom.hex +SRAM_INIT=$(FW)/$(T).hex +boot_mode=1 +max_cycles=$(MAXC) $(RAND)
# run one test the way real hardware does: boot ROM receives the .bin over the UART (CRC-checked)
run-uart: $(SIM_EXE) fw ; $(SIM_EXE) +BOOTROM_INIT=$(FW)/bootrom.hex +uart_load=$(FW)/$(T).bin +boot_mode=0 +max_cycles=$(MAXC_UART) $(RAND)
# boot ROM built-in self-test
selftest: $(SIM_EXE) fw ; $(SIM_EXE) +BOOTROM_INIT=$(FW)/bootrom.hex +boot_mode=2 +max_cycles=$(MAXC) $(RAND)
# same as run, plus a waveform in build/<T>.vcd
vcd: $(SIM_EXE) fw ; $(SIM_EXE) +BOOTROM_INIT=$(FW)/bootrom.hex +SRAM_INIT=$(FW)/$(T).hex +boot_mode=1 +max_cycles=$(MAXC) +vcd=$(BUILD)/$(T).vcd $(RAND)

# full regression (every test, SRAM + UART boot, several seeds)
regress: $(SIM_EXE) fw ; $(PYTHON) scripts/run_tests.py $(ARGS)

# ---------------- block-level SystemVerilog benches ----------------
sv: ; mkdir -p $(BUILD)/sv && verilator --binary --timing -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD --top-module $(B) --Mdir $(BUILD)/sv/$(B) -o $(B) $(SV_COMMON) $(SV_DUT_$(B)) tb/sv/$(B).sv && $(BUILD)/sv/$(B)/$(B)
sv-all: ; for b in iommu_tb dma_tb intc_tb; do $(MAKE) --no-print-directory sv B=$$b || exit 1; done

clean: ; rm -rf $(BUILD)

help: ; @printf '%s\n' 'targets:' '  make lint                  lint the SoC' '  make fw                    build boot ROM + all tests' '  make sim                   build the Verilator simulator' '  make run T=t_smoke         run one test (SRAM preloaded)' '  make run-uart T=t_smoke    run one test loaded over UART by the boot ROM' '  make selftest              boot ROM self-test' '  make vcd T=t_dma           run + waveform build/t_dma.vcd' '  make regress ARGS="--seeds 3"   full regression' '  make sv B=iommu_tb         one block bench (iommu_tb dma_tb intc_tb)' '  make sv-all                all block benches' '  make dump T=t_smoke        disassemble a test' '  make clean'
