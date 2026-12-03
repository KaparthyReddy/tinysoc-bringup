// rtl/periph/sysctrl.sv
// Chip ID, boot-mode pins, scratch register and the test-result "tohost"
// register used by bare-metal tests to end a simulation / FPGA run.
module sysctrl
  import soc_pkg::*;
#(
  parameter int unsigned CLK_HZ = CLK_HZ_DEFAULT
) (
  input  logic        clk,
  input  logic        rst_n,

  input  logic        req,
  input  logic        we,
  input  logic [31:0] addr,
  input  logic [31:0] wdata,
  output logic [31:0] rdata,
  output logic        ready,
  output logic        err,

  input  logic [1:0]  boot_mode,    // pins / switches
  output logic        test_valid,   // sticky: a non-zero value was written
  output logic [31:0] test_value    // 1 = PASS, else FAIL with code value>>1
);

  logic [31:0] scratch;

  wire [2:0] reg_idx = addr[4:2];
  wire       wr      = req && we;

  assign ready = req;
  assign err   = 1'b0;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      scratch    <= 32'b0;
      test_valid <= 1'b0;
      test_value <= 32'b0;
    end else if (wr) begin
      case (reg_idx)
        3'd3: scratch <= wdata;
        3'd4: if (wdata != 32'b0) begin
          test_valid <= 1'b1;
          test_value <= wdata;
        end
        default: ;
      endcase
    end
  end

  always_comb begin
    case (reg_idx)
      3'd0:    rdata = SOC_CHIP_ID;
      3'd1:    rdata = SOC_REV;
      3'd2:    rdata = {30'b0, boot_mode};
      3'd3:    rdata = scratch;
      3'd4:    rdata = test_value;
      3'd5:    rdata = 32'h0000_0001;   // power-on reset
      3'd6:    rdata = 32'(CLK_HZ);
      default: rdata = 32'b0;
    endcase
  end

endmodule
