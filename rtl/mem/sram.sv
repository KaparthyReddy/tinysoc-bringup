// rtl/mem/sram.sv
// 64 KiB byte-writable SRAM with a synchronous (BRAM-friendly) port.
// Every access takes 2 cycles: req seen -> ready one cycle later.
// Simulation: +SRAM_INIT=<file.hex> preloads the SRAM at run time.
module sram #(
  parameter int unsigned DEPTH_WORDS = 16384,
  parameter string       INIT_FILE   = ""
) (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        req,
  input  logic        we,
  input  logic [31:0] addr,
  input  logic [31:0] wdata,
  input  logic [3:0]  wstrb,
  output logic [31:0] rdata,
  output logic        ready,
  output logic        err
);

  localparam int AW = $clog2(DEPTH_WORDS);

  logic [31:0] mem [DEPTH_WORDS];
  logic        ready_q;
  logic [31:0] rdata_q;

  initial begin
    for (int i = 0; i < DEPTH_WORDS; i++) mem[i] = 32'b0;
    if (INIT_FILE != "") $readmemh(INIT_FILE, mem);
`ifndef SYNTHESIS
    begin
      string f;
      if ($value$plusargs("SRAM_INIT=%s", f)) $readmemh(f, mem);
    end
`endif
  end

  wire [AW-1:0] idx = addr[AW+1:2];

  always_ff @(posedge clk) begin
    if (req && !ready_q) begin
      if (we) begin
        for (int i = 0; i < 4; i++) begin
          if (wstrb[i]) mem[idx][8*i +: 8] <= wdata[8*i +: 8];
        end
      end
      rdata_q <= mem[idx]; // read-before-write
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) ready_q <= 1'b0;
    else        ready_q <= req && !ready_q;
  end

  assign rdata = rdata_q;
  assign ready = ready_q;
  assign err   = 1'b0;

endmodule
