// rtl/core/rv32_regfile.sv
// 32 x 32 register file, two async read ports, one write port.
// Deliberately NOT reset (as in real silicon); firmware zeroes it in crt0.S.
module rv32_regfile (
  input  logic        clk,
  input  logic [4:0]  raddr1,
  input  logic [4:0]  raddr2,
  output logic [31:0] rdata1,
  output logic [31:0] rdata2,
  input  logic        we,
  input  logic [4:0]  waddr,
  input  logic [31:0] wdata
);

  logic [31:0] regs [31:1];

  always_ff @(posedge clk) begin
    if (we && (waddr != 5'd0)) regs[waddr] <= wdata;
  end

  assign rdata1 = (raddr1 == 5'd0) ? 32'b0 : regs[raddr1];
  assign rdata2 = (raddr2 == 5'd0) ? 32'b0 : regs[raddr2];

endmodule
