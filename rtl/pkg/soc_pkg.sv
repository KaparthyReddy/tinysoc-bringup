// rtl/pkg/soc_pkg.sv
// SoC-level constants. Mirrors docs/memory-map.md and fw/common/soc_regs.h.
package soc_pkg;

  // ---------------- Address map ----------------
  localparam logic [31:0] BOOTROM_BASE = 32'h0000_0000;
  localparam logic [31:0] BOOTROM_SIZE = 32'h0000_1000;

  localparam logic [31:0] UART_BASE    = 32'h1000_0000;
  localparam logic [31:0] CLINT_BASE   = 32'h1000_1000;
  localparam logic [31:0] INTC_BASE    = 32'h1000_2000;
  localparam logic [31:0] DMA_BASE     = 32'h1000_3000;
  localparam logic [31:0] IOMMU_BASE   = 32'h1000_4000;
  localparam logic [31:0] SYSCTRL_BASE = 32'h1000_5000;
  localparam logic [31:0] PERIPH_SIZE  = 32'h0000_1000;

  localparam logic [31:0] SRAM_BASE    = 32'h2000_0000;
  localparam logic [31:0] SRAM_SIZE    = 32'h0001_0000;

  // ---------------- Interrupt source IDs (0 = none) ----------------
  localparam int unsigned NUM_IRQ_SRC     = 8;
  localparam int unsigned IRQ_UART        = 1;
  localparam int unsigned IRQ_DMA_DONE    = 2;
  localparam int unsigned IRQ_DMA_ERR     = 3;
  localparam int unsigned IRQ_IOMMU_FAULT = 4;

  // ---------------- SYSCTRL constants ----------------
  localparam logic [31:0] SOC_CHIP_ID = 32'h715C_0001;
  localparam logic [31:0] SOC_REV     = 32'h0000_0001;
  localparam int unsigned CLK_HZ_DEFAULT = 50_000_000;

  // ---------------- DMA error codes ----------------
  localparam logic [3:0] DMA_ERR_NONE      = 4'd0;
  localparam logic [3:0] DMA_ERR_SRC_FAULT = 4'd1;
  localparam logic [3:0] DMA_ERR_DST_FAULT = 4'd2;
  localparam logic [3:0] DMA_ERR_BUS       = 4'd3;
  localparam logic [3:0] DMA_ERR_BAD_LEN   = 4'd4;

  // ---------------- IOMMU ----------------
  localparam logic [2:0] IOMMU_FAULT_NONE     = 3'd0;
  localparam logic [2:0] IOMMU_FAULT_INVALID  = 3'd1;
  localparam logic [2:0] IOMMU_FAULT_PERM_R   = 3'd2;
  localparam logic [2:0] IOMMU_FAULT_PERM_W   = 3'd3;
  localparam logic [2:0] IOMMU_FAULT_RESERVED = 3'd4;
  localparam logic [2:0] IOMMU_FAULT_PTW_BUS  = 3'd5;

  localparam int unsigned PTE_V = 0;
  localparam int unsigned PTE_R = 1;
  localparam int unsigned PTE_W = 2;
  localparam int unsigned PTE_X = 3;

endpackage
