# Makefile - tinysoc-bringup
#   make help     list targets
#   make lint     Verilator lint of the whole SoC
#   make fw       build boot ROM + all test programs (ELF, BIN, HEX)
#   make clean
# Note: every recipe is on ONE line after ';' so the file survives editors that
# replace tabs with spaces.

CROSS       ?= riscv64-elf-
PYTHON      ?= python3
# UART divider used by the test programs. 16 keeps simulations fast.
# Use `make clean && make fw NT_BAUD_DIV=0` for real hardware (115200 baud).
NT_BAUD_DIV ?= 16

CC      := $(CROSS)gcc
OBJCOPY := $(CROSS)objcopy
OBJDUMP := $(CROSS)objdump
SIZE    := $(CROSS)size

BUILD := build
FW    := $(BUILD)/fw

FW_CFLAGS  := -march=rv32i_zicsr -mabi=ilp32 -Os -g -ffreestanding -nostdlib -mno-relax \
              -Wall -Wextra -Ifw/common -Ifw/framework -Ifw/tests -DNT_BAUD_DIV=$(NT_BAUD_DIV)
FW_LDFLAGS := -nostdlib -Wl,-melf32lriscv

RTL_SRCS := rtl/pkg/soc_pkg.sv rtl/pkg/rv32_pkg.sv \
            $(wildcard rtl/core/*.sv) $(wildcard rtl/bus/*.sv) $(wildcard rtl/mem/*.sv) \
            $(wildcard rtl/periph/*.sv) $(wildcard rtl/dma/*.sv) $(wildcard rtl/iommu/*.sv) \
            rtl/soc_top.sv

TEST_NAMES  := $(basename $(notdir $(wildcard fw/tests/t_*.c)))
TEST_ELFS   := $(addprefix $(FW)/,$(addsuffix .elf,$(TEST_NAMES)))
TEST_HEXES  := $(addprefix $(FW)/,$(addsuffix .hex,$(TEST_NAMES)))
COMMON_OBJS := $(FW)/crt0.o $(FW)/nostd_test.o $(FW)/rt.o
FW_HDRS     := fw/common/soc_regs.h fw/framework/nostd_test.h fw/tests/test_util.h

.PHONY: all fw boot tests lint clean help dump
.SECONDARY:

all: fw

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

lint: ; verilator --lint-only -Wall -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM -Wno-DECLFILENAME --top-module soc_top $(RTL_SRCS)

dump: ; $(OBJDUMP) -d -M no-aliases $(FW)/$(T).elf

clean: ; rm -rf $(BUILD)

help: ; @printf '%s\n' 'targets:' '  make lint              lint the whole SoC with Verilator' '  make fw                build boot ROM and every fw/tests/t_*.c' '  make dump T=t_smoke    disassemble a built test' '  make clean             remove build/' 'variables: CROSS=riscv64-elf-  NT_BAUD_DIV=16'
