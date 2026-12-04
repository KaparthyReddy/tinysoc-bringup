// rtl/soc_top.sv
// SoC integration: CPU + DMA(+IOMMU) -> arbiter -> decoder -> memories/peripherals.
module soc_top
  import soc_pkg::*;
#(
  parameter int unsigned CLK_HZ       = CLK_HZ_DEFAULT,
  parameter string       BOOTROM_INIT = "",
  parameter string       SRAM_INIT    = ""
) (
  input  logic        clk,
  input  logic        rst_n,

  input  logic        uart_rxd,
  output logic        uart_txd,
  input  logic [1:0]  boot_mode,

  // test-end signalling (SYSCTRL TEST_RESULT)
  output logic        test_valid,
  output logic [31:0] test_value,

  // CPU retire trace (testbench / debug)
  output logic        trace_valid,
  output logic [31:0] trace_pc,
  output logic [31:0] trace_insn
);

  localparam int NS = 8; // slave indices below
  localparam int S_ROM = 0, S_UART = 1, S_CLINT = 2, S_INTC = 3,
                 S_DMA = 4, S_IOMMU = 5, S_SYS = 6, S_SRAM = 7;

  // ---------------- Interrupts ----------------
  logic irq_timer, irq_sw, irq_ext;
  logic uart_irq, dma_irq_done, dma_irq_err, iommu_irq;
  logic [NUM_IRQ_SRC-1:0] irq_src;

  always_comb begin
    irq_src                  = '0;
    irq_src[IRQ_UART]        = uart_irq;
    irq_src[IRQ_DMA_DONE]    = dma_irq_done;
    irq_src[IRQ_DMA_ERR]     = dma_irq_err;
    irq_src[IRQ_IOMMU_FAULT] = iommu_irq;
  end

  // ---------------- Masters ----------------
  // CPU
  logic        cpu_req, cpu_we, cpu_ready, cpu_err;
  logic [31:0] cpu_addr, cpu_wdata, cpu_rdata;
  logic [3:0]  cpu_wstrb;

  rv32_core #(.RESET_PC(BOOTROM_BASE)) u_cpu (
    .clk         (clk),
    .rst_n       (rst_n),
    .bus_req     (cpu_req),
    .bus_we      (cpu_we),
    .bus_addr    (cpu_addr),
    .bus_wdata   (cpu_wdata),
    .bus_wstrb   (cpu_wstrb),
    .bus_rdata   (cpu_rdata),
    .bus_ready   (cpu_ready),
    .bus_err     (cpu_err),
    .irq_ext     (irq_ext),
    .irq_timer   (irq_timer),
    .irq_sw      (irq_sw),
    .trace_valid (trace_valid),
    .trace_pc    (trace_pc),
    .trace_insn  (trace_insn)
  );

  // DMA (virtual side)
  logic        dma_req, dma_we, dma_ready, dma_err, dma_xfault;
  logic [31:0] dma_addr, dma_wdata, dma_rdata;
  logic [3:0]  dma_wstrb;

  // IOMMU downstream (physical side) -> arbiter m1
  logic        mmu_req, mmu_we, mmu_ready, mmu_err;
  logic [31:0] mmu_addr, mmu_wdata, mmu_rdata;
  logic [3:0]  mmu_wstrb;

  // ---------------- Arbiter ----------------
  logic        bus_req, bus_we, bus_ready, bus_err;
  logic [31:0] bus_addr, bus_wdata, bus_rdata;
  logic [3:0]  bus_wstrb;

  sbus_arbiter u_arb (
    .clk      (clk),
    .rst_n    (rst_n),
    .m0_req   (cpu_req),   .m0_we    (cpu_we),    .m0_addr  (cpu_addr),
    .m0_wdata (cpu_wdata), .m0_wstrb (cpu_wstrb), .m0_rdata (cpu_rdata),
    .m0_ready (cpu_ready), .m0_err   (cpu_err),
    .m1_req   (mmu_req),   .m1_we    (mmu_we),    .m1_addr  (mmu_addr),
    .m1_wdata (mmu_wdata), .m1_wstrb (mmu_wstrb), .m1_rdata (mmu_rdata),
    .m1_ready (mmu_ready), .m1_err   (mmu_err),
    .s_req    (bus_req),   .s_we     (bus_we),    .s_addr   (bus_addr),
    .s_wdata  (bus_wdata), .s_wstrb  (bus_wstrb), .s_rdata  (bus_rdata),
    .s_ready  (bus_ready), .s_err    (bus_err)
  );

  // ---------------- Decoder ----------------
  logic [NS-1:0]       sl_req, sl_ready, sl_err;
  logic [NS-1:0][31:0] sl_rdata;
  logic                sl_we;
  logic [31:0]         sl_addr, sl_wdata;
  logic [3:0]          sl_wstrb;

  sbus_decoder #(
    .NUM_SLAVES (NS),
    .BASES ({SRAM_BASE, SYSCTRL_BASE, IOMMU_BASE, DMA_BASE,
             INTC_BASE, CLINT_BASE, UART_BASE, BOOTROM_BASE}),
    .SIZES ({SRAM_SIZE, PERIPH_SIZE, PERIPH_SIZE, PERIPH_SIZE,
             PERIPH_SIZE, PERIPH_SIZE, PERIPH_SIZE, BOOTROM_SIZE})
  ) u_dec (
    .m_req    (bus_req),   .m_we     (bus_we),    .m_addr   (bus_addr),
    .m_wdata  (bus_wdata), .m_wstrb  (bus_wstrb), .m_rdata  (bus_rdata),
    .m_ready  (bus_ready), .m_err    (bus_err),
    .s_req    (sl_req),    .s_we     (sl_we),     .s_addr   (sl_addr),
    .s_wdata  (sl_wdata),  .s_wstrb  (sl_wstrb),  .s_rdata  (sl_rdata),
    .s_ready  (sl_ready),  .s_err    (sl_err)
  );

  // ---------------- Slaves ----------------
  bootrom #(.INIT_FILE(BOOTROM_INIT)) u_rom (
    .req   (sl_req[S_ROM]),  .we    (sl_we),  .addr (sl_addr),
    .rdata (sl_rdata[S_ROM]), .ready (sl_ready[S_ROM]), .err (sl_err[S_ROM])
  );

  uart #(.CLK_HZ(CLK_HZ)) u_uart (
    .clk   (clk), .rst_n (rst_n),
    .req   (sl_req[S_UART]), .we (sl_we), .addr (sl_addr), .wdata (sl_wdata),
    .rdata (sl_rdata[S_UART]), .ready (sl_ready[S_UART]), .err (sl_err[S_UART]),
    .rxd   (uart_rxd), .txd (uart_txd), .irq (uart_irq)
  );

  clint u_clint (
    .clk   (clk), .rst_n (rst_n),
    .req   (sl_req[S_CLINT]), .we (sl_we), .addr (sl_addr), .wdata (sl_wdata),
    .rdata (sl_rdata[S_CLINT]), .ready (sl_ready[S_CLINT]), .err (sl_err[S_CLINT]),
    .irq_timer (irq_timer), .irq_sw (irq_sw)
  );

  intc u_intc (
    .clk   (clk), .rst_n (rst_n),
    .req   (sl_req[S_INTC]), .we (sl_we), .addr (sl_addr), .wdata (sl_wdata),
    .rdata (sl_rdata[S_INTC]), .ready (sl_ready[S_INTC]), .err (sl_err[S_INTC]),
    .irq_src (irq_src), .irq_ext (irq_ext)
  );

  dma_engine u_dma (
    .clk   (clk), .rst_n (rst_n),
    .req   (sl_req[S_DMA]), .we (sl_we), .addr (sl_addr), .wdata (sl_wdata),
    .rdata (sl_rdata[S_DMA]), .ready (sl_ready[S_DMA]), .err (sl_err[S_DMA]),
    .m_req   (dma_req),   .m_we    (dma_we),    .m_addr (dma_addr),
    .m_wdata (dma_wdata), .m_wstrb (dma_wstrb), .m_rdata (dma_rdata),
    .m_ready (dma_ready), .m_err   (dma_err),   .m_xfault (dma_xfault),
    .irq_done (dma_irq_done), .irq_err (dma_irq_err)
  );

  iommu u_iommu (
    .clk   (clk), .rst_n (rst_n),
    .req   (sl_req[S_IOMMU]), .we (sl_we), .addr (sl_addr), .wdata (sl_wdata),
    .rdata (sl_rdata[S_IOMMU]), .ready (sl_ready[S_IOMMU]), .err (sl_err[S_IOMMU]),
    .up_req   (dma_req),   .up_we    (dma_we),    .up_addr  (dma_addr),
    .up_wdata (dma_wdata), .up_wstrb (dma_wstrb), .up_rdata (dma_rdata),
    .up_ready (dma_ready), .up_err   (dma_err),   .up_xfault (dma_xfault),
    .dn_req   (mmu_req),   .dn_we    (mmu_we),    .dn_addr  (mmu_addr),
    .dn_wdata (mmu_wdata), .dn_wstrb (mmu_wstrb), .dn_rdata (mmu_rdata),
    .dn_ready (mmu_ready), .dn_err   (mmu_err),
    .irq (iommu_irq)
  );

  sysctrl #(.CLK_HZ(CLK_HZ)) u_sys (
    .clk   (clk), .rst_n (rst_n),
    .req   (sl_req[S_SYS]), .we (sl_we), .addr (sl_addr), .wdata (sl_wdata),
    .rdata (sl_rdata[S_SYS]), .ready (sl_ready[S_SYS]), .err (sl_err[S_SYS]),
    .boot_mode  (boot_mode),
    .test_valid (test_valid),
    .test_value (test_value)
  );

  sram #(.INIT_FILE(SRAM_INIT)) u_sram (
    .clk   (clk), .rst_n (rst_n),
    .req   (sl_req[S_SRAM]), .we (sl_we), .addr (sl_addr),
    .wdata (sl_wdata), .wstrb (sl_wstrb),
    .rdata (sl_rdata[S_SRAM]), .ready (sl_ready[S_SRAM]), .err (sl_err[S_SRAM])
  );

endmodule
