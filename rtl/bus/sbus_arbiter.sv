// rtl/bus/sbus_arbiter.sv
// 2-master -> 1-slave-port arbiter (m0 = CPU, m1 = DMA via IOMMU).
// Round-robin when both request; a grant is locked until the transfer completes.
module sbus_arbiter (
  input  logic        clk,
  input  logic        rst_n,

  // master 0
  input  logic        m0_req,
  input  logic        m0_we,
  input  logic [31:0] m0_addr,
  input  logic [31:0] m0_wdata,
  input  logic [3:0]  m0_wstrb,
  output logic [31:0] m0_rdata,
  output logic        m0_ready,
  output logic        m0_err,

  // master 1
  input  logic        m1_req,
  input  logic        m1_we,
  input  logic [31:0] m1_addr,
  input  logic [31:0] m1_wdata,
  input  logic [3:0]  m1_wstrb,
  output logic [31:0] m1_rdata,
  output logic        m1_ready,
  output logic        m1_err,

  // downstream
  output logic        s_req,
  output logic        s_we,
  output logic [31:0] s_addr,
  output logic [31:0] s_wdata,
  output logic [3:0]  s_wstrb,
  input  logic [31:0] s_rdata,
  input  logic        s_ready,
  input  logic        s_err
);

  logic locked_q;   // a transfer is in flight
  logic grant_q;    // which master owns the in-flight transfer
  logic last_q;     // last master that completed (round-robin state)
  logic sel;        // 0 = m0, 1 = m1

  always_comb begin
    if (locked_q)              sel = grant_q;
    else if (m0_req && m1_req) sel = ~last_q;
    else                       sel = m1_req;
  end

  assign s_req   = sel ? m1_req   : m0_req;
  assign s_we    = sel ? m1_we    : m0_we;
  assign s_addr  = sel ? m1_addr  : m0_addr;
  assign s_wdata = sel ? m1_wdata : m0_wdata;
  assign s_wstrb = sel ? m1_wstrb : m0_wstrb;

  assign m0_rdata = s_rdata;
  assign m1_rdata = s_rdata;
  assign m0_ready = s_ready & ~sel;
  assign m1_ready = s_ready &  sel;
  assign m0_err   = s_err   & ~sel;
  assign m1_err   = s_err   &  sel;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      locked_q <= 1'b0;
      grant_q  <= 1'b0;
      last_q   <= 1'b0;
    end else begin
      if (s_req && s_ready) begin
        locked_q <= 1'b0;
        last_q   <= sel;
      end else if (s_req) begin
        locked_q <= 1'b1;
        grant_q  <= sel;
      end
    end
  end

endmodule
