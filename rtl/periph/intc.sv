// rtl/periph/intc.sv
// PLIC-style single-hart interrupt controller. Level-sensitive sources;
// a claimed source is masked (in service) until completed.
// Source 0 is reserved and never asserts.
module intc
  import soc_pkg::*;
(
  input  logic                   clk,
  input  logic                   rst_n,

  input  logic                   req,
  input  logic                   we,
  input  logic [31:0]            addr,
  input  logic [31:0]            wdata,
  output logic [31:0]            rdata,
  output logic                   ready,
  output logic                   err,

  input  logic [NUM_IRQ_SRC-1:0] irq_src,
  output logic                   irq_ext
);

  logic [NUM_IRQ_SRC-1:0] enable, inservice;

  wire [NUM_IRQ_SRC-1:0] pending = {irq_src[NUM_IRQ_SRC-1:1], 1'b0};
  wire [NUM_IRQ_SRC-1:0] active  = pending & enable & ~inservice;

  assign irq_ext = |active;
  assign ready   = req;
  assign err     = 1'b0;

  // Lowest-numbered active source wins.
  logic [31:0] claim_id;
  always_comb begin
    claim_id = 32'b0;
    for (int i = NUM_IRQ_SRC - 1; i >= 1; i--) begin
      if (active[i]) claim_id = 32'(i);
    end
  end

  wire [1:0] reg_idx   = addr[3:2];
  wire       claim_rd  = req && !we && (reg_idx == 2'd2) && (claim_id != 32'b0);
  wire       complete  = req &&  we && (reg_idx == 2'd2);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      enable    <= '0;
      inservice <= '0;
    end else begin
      if (req && we && (reg_idx == 2'd1)) enable <= wdata[NUM_IRQ_SRC-1:0];

      for (int i = 1; i < NUM_IRQ_SRC; i++) begin
        if (claim_rd && (claim_id == 32'(i))) inservice[i] <= 1'b1;
        if (complete && (wdata    == 32'(i))) inservice[i] <= 1'b0;
      end
    end
  end

  always_comb begin
    case (reg_idx)
      2'd0:    rdata = 32'(pending);
      2'd1:    rdata = 32'(enable);
      2'd2:    rdata = claim_id;
      default: rdata = 32'(inservice);
    endcase
  end

endmodule
