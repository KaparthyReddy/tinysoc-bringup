// rtl/core/rv32_alu.sv
// Combinational integer ALU for OP / OP-IMM.
module rv32_alu (
  input  logic [31:0] a,
  input  logic [31:0] b,
  input  logic [2:0]  funct3,
  input  logic        sub,   // ADD vs SUB (register-register only)
  input  logic        sra,   // SRL vs SRA
  output logic [31:0] y
);

  always_comb begin
    case (funct3)
      3'b000:  y = sub ? (a - b) : (a + b);
      3'b001:  y = a << b[4:0];
      3'b010:  y = {31'b0, $signed(a) < $signed(b)};
      3'b011:  y = {31'b0, a < b};
      3'b100:  y = a ^ b;
      3'b101:  y = sra ? 32'($signed(a) >>> b[4:0]) : (a >> b[4:0]);
      3'b110:  y = a | b;
      default: y = a & b;
    endcase
  end

endmodule
