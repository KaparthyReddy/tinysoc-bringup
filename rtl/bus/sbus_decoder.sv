// rtl/bus/sbus_decoder.sv
// 1 master -> N slaves, address-decoded. Unmapped addresses get an
// immediate error response (ready + err in the same cycle).
module sbus_decoder #(
  parameter int unsigned NUM_SLAVES = 8,
  parameter logic [NUM_SLAVES-1:0][31:0] BASES = '0,
  parameter logic [NUM_SLAVES-1:0][31:0] SIZES = '0
) (
  // master side
  input  logic        m_req,
  input  logic        m_we,
  input  logic [31:0] m_addr,
  input  logic [31:0] m_wdata,
  input  logic [3:0]  m_wstrb,
  output logic [31:0] m_rdata,
  output logic        m_ready,
  output logic        m_err,

  // slave side (shared request fields, per-slave select/response)
  output logic [NUM_SLAVES-1:0]        s_req,
  output logic                         s_we,
  output logic [31:0]                  s_addr,
  output logic [31:0]                  s_wdata,
  output logic [3:0]                   s_wstrb,
  input  logic [NUM_SLAVES-1:0][31:0]  s_rdata,
  input  logic [NUM_SLAVES-1:0]        s_ready,
  input  logic [NUM_SLAVES-1:0]        s_err
);

  logic [NUM_SLAVES-1:0] hit;

  always_comb begin
    for (int i = 0; i < NUM_SLAVES; i++) begin
      hit[i] = ((m_addr - BASES[i]) < SIZES[i]);
    end
  end

  assign s_we    = m_we;
  assign s_addr  = m_addr;
  assign s_wdata = m_wdata;
  assign s_wstrb = m_wstrb;
  assign s_req   = m_req ? hit : '0;

  always_comb begin
    m_rdata = 32'b0;
    m_ready = 1'b0;
    m_err   = 1'b0;
    if (m_req) begin
      if (|hit) begin
        for (int i = 0; i < NUM_SLAVES; i++) begin
          if (hit[i]) begin
            m_rdata = s_rdata[i];
            m_ready = s_ready[i];
            m_err   = s_err[i];
          end
        end
      end else begin
        m_ready = 1'b1;   // unmapped: decode error
        m_err   = 1'b1;
      end
    end
  end

endmodule
