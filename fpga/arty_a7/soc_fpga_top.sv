// fpga/arty_a7/soc_fpga_top.sv : Arty A7-35T wrapper around soc_top
//   100 MHz board clock -> 50 MHz SoC clock (MMCM), synchronised reset,
//   BOOT_MODE from switches, UART through the on-board USB bridge, status LEDs.
//
//   sw[1:0] : boot mode  (00 = UART load, 01 = run SRAM image, 10 = self-test)
//   btn0    : reset
//   led[0]  : test finished        led[1] : PASS        led[2] : FAIL
//   led[3]  : heartbeat (clock alive, ~0.75 Hz)
module soc_fpga_top #(
  parameter string BOOTROM_HEX = "bootrom.hex"   // build.tcl runs synthesis next to this file
) (
  input  logic       CLK100MHZ,
  input  logic       btn0,
  input  logic [1:0] sw,
  input  logic       uart_rxd_in,     // from the USB-UART bridge (FPGA receives)
  output logic       uart_txd_out,    // to the USB-UART bridge   (FPGA transmits)
  output logic [3:0] led
);

  // ---------------- clock: 100 MHz -> 50 MHz ----------------
  logic clk_fb, clk50_raw, clk50, mmcm_locked;

  MMCME2_BASE #(
    .BANDWIDTH        ("OPTIMIZED"),
    .CLKIN1_PERIOD    (10.0),
    .DIVCLK_DIVIDE    (1),
    .CLKFBOUT_MULT_F  (10.0),     // VCO = 1000 MHz
    .CLKOUT0_DIVIDE_F (20.0)      // 50 MHz
  ) u_mmcm (
    .CLKIN1   (CLK100MHZ),
    .CLKFBIN  (clk_fb),
    .CLKFBOUT (clk_fb),
    .CLKOUT0  (clk50_raw),
    .LOCKED   (mmcm_locked),
    .PWRDWN   (1'b0),
    .RST      (1'b0)
  );

  BUFG u_bufg (.I(clk50_raw), .O(clk50));

  // ---------------- reset: async assert, synchronous release ----------------
  wire        rst_async_n = mmcm_locked & ~btn0;
  logic [2:0] rst_sync = 3'b000;
  always_ff @(posedge clk50 or negedge rst_async_n) begin
    if (!rst_async_n) rst_sync <= 3'b000;
    else              rst_sync <= {rst_sync[1:0], 1'b1};
  end
  wire rst_n = rst_sync[2];

  // boot-mode switches are slow human inputs; one registered stage is enough
  logic [1:0] boot_mode_q = 2'b00;
  always_ff @(posedge clk50) boot_mode_q <= sw;

  // ---------------- the SoC ----------------
  logic        test_valid;
  logic [31:0] test_value;

  soc_top #(
    .CLK_HZ       (50_000_000),
    .BOOTROM_INIT (BOOTROM_HEX),
    .SRAM_INIT    ("")
  ) u_soc (
    .clk         (clk50),
    .rst_n       (rst_n),
    .uart_rxd    (uart_rxd_in),
    .uart_txd    (uart_txd_out),
    .boot_mode   (boot_mode_q),
    .test_valid  (test_valid),
    .test_value  (test_value),
    .trace_valid (),
    .trace_pc    (),
    .trace_insn  ()
  );

  // ---------------- LEDs ----------------
  logic [25:0] heartbeat = 26'd0;
  always_ff @(posedge clk50) heartbeat <= heartbeat + 26'd1;

  assign led[0] = test_valid;
  assign led[1] = test_valid && (test_value == 32'd1);
  assign led[2] = test_valid && (test_value != 32'd1);
  assign led[3] = heartbeat[25];

endmodule
