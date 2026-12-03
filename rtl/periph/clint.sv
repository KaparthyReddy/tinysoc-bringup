// rtl/periph/clint.sv
// Machine timer (64-bit mtime/mtimecmp) + software interrupt bit.
module clint (
  input  logic        clk,
  input  logic        rst_n,

  input  logic        req,
  input  logic        we,
  input  logic [31:0] addr,
  input  logic [31:0] wdata,
  output logic [31:0] rdata,
  output logic        ready,
  output logic        err,

  output logic        irq_timer,
  output logic        irq_sw
);

  logic        msip;
  logic [63:0] mtime, mtimecmp;

  wire [2:0] reg_idx = addr[4:2];
  wire       wr      = req && we;

  assign ready = req;
  assign err   = 1'b0;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      msip     <= 1'b0;
      mtime    <= 64'd0;
      mtimecmp <= 64'hFFFF_FFFF_FFFF_FFFF;
    end else begin
      mtime <= mtime + 64'd1;
      if (wr) begin
        case (reg_idx)
          3'd0: msip              <= wdata[0];
          3'd1: mtimecmp[31:0]    <= wdata;
          3'd2: mtimecmp[63:32]   <= wdata;
          3'd3: mtime[31:0]       <= wdata;
          3'd4: mtime[63:32]      <= wdata;
          default: ;
        endcase
      end
    end
  end

  always_comb begin
    case (reg_idx)
      3'd0:    rdata = {31'b0, msip};
      3'd1:    rdata = mtimecmp[31:0];
      3'd2:    rdata = mtimecmp[63:32];
      3'd3:    rdata = mtime[31:0];
      3'd4:    rdata = mtime[63:32];
      default: rdata = 32'b0;
    endcase
  end

  assign irq_timer = (mtime >= mtimecmp);
  assign irq_sw    = msip;

endmodule
