// rtl/core/rv32_csr.sv
// Machine-mode CSR file with trap entry/return and interrupt arbitration.
module rv32_csr
  import rv32_pkg::*;
(
  input  logic        clk,
  input  logic        rst_n,

  // CSR instruction interface
  input  logic [11:0] csr_addr,
  input  logic        csr_wr_req,    // instruction intends to write
  input  logic [31:0] csr_wdata,     // value to write (already RMW-combined)
  output logic [31:0] csr_rdata,
  output logic        csr_illegal,   // unknown CSR or write to read-only CSR

  // Trap interface
  input  logic        trap_valid,
  input  logic [31:0] trap_epc,
  input  logic [31:0] trap_cause,
  input  logic [31:0] trap_tval,
  input  logic        mret_valid,
  input  logic        instret_pulse,

  // Interrupt inputs
  input  logic        irq_ext,
  input  logic        irq_timer,
  input  logic        irq_sw,

  // Outputs to core
  output logic [31:0] mtvec_o,
  output logic [31:0] mepc_o,
  output logic        irq_take,
  output logic [31:0] irq_cause
);

  localparam logic [31:0] MIE_MASK = 32'h0000_0888; // MEIE, MTIE, MSIE

  logic        mie_g, mpie;
  logic [31:0] mie_r, mtvec, mscratch, mepc, mcause, mtval;
  logic [63:0] mcycle, minstret;

  wire [31:0] mip     = {20'b0, irq_ext, 3'b0, irq_timer, 3'b0, irq_sw, 3'b0};
  wire [31:0] mstatus = {19'b0, 2'b11, 3'b0, mpie, 3'b0, mie_g, 3'b0};

  // ---------------- Read / legality ----------------
  always_comb begin
    csr_illegal = 1'b0;
    csr_rdata   = 32'b0;
    case (csr_addr)
      CSR_MSTATUS:                 csr_rdata = mstatus;
      CSR_MISA:                    csr_rdata = 32'h4000_0100; // RV32, I
      CSR_MIE:                     csr_rdata = mie_r;
      CSR_MTVEC:                   csr_rdata = mtvec;
      CSR_MSCRATCH:                csr_rdata = mscratch;
      CSR_MEPC:                    csr_rdata = mepc;
      CSR_MCAUSE:                  csr_rdata = mcause;
      CSR_MTVAL:                   csr_rdata = mtval;
      CSR_MIP:                     csr_rdata = mip;
      CSR_MCYCLE,   CSR_CYCLE:     csr_rdata = mcycle[31:0];
      CSR_MCYCLEH,  CSR_CYCLEH:    csr_rdata = mcycle[63:32];
      CSR_MINSTRET, CSR_INSTRET:   csr_rdata = minstret[31:0];
      CSR_MINSTRETH,CSR_INSTRETH:  csr_rdata = minstret[63:32];
      CSR_MVENDORID:               csr_rdata = 32'h0;
      CSR_MARCHID:                 csr_rdata = 32'h0;
      CSR_MIMPID:                  csr_rdata = 32'h1;
      CSR_MHARTID:                 csr_rdata = 32'h0;
      default:                     csr_illegal = 1'b1;
    endcase
    // Addresses with [11:10] == 2'b11 are read-only by the privileged spec.
    if (csr_wr_req && (csr_addr[11:10] == 2'b11)) csr_illegal = 1'b1;
  end

  // ---------------- Interrupt arbitration ----------------
  wire [31:0] pend = mip & mie_r;
  assign irq_take = mie_g && (|pend);

  always_comb begin
    if (pend[11])     irq_cause = IRQ_M_EXT;
    else if (pend[3]) irq_cause = IRQ_M_SOFT;
    else              irq_cause = IRQ_M_TIMER;
  end

  assign mtvec_o = mtvec;
  assign mepc_o  = mepc;

  // ---------------- State update ----------------
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      mie_g    <= 1'b0;
      mpie     <= 1'b0;
      mie_r    <= 32'b0;
      mtvec    <= 32'b0;
      mscratch <= 32'b0;
      mepc     <= 32'b0;
      mcause   <= 32'b0;
      mtval    <= 32'b0;
      mcycle   <= 64'b0;
      minstret <= 64'b0;
    end else begin
      mcycle <= mcycle + 64'd1;
      if (instret_pulse) minstret <= minstret + 64'd1;

      if (csr_wr_req && !csr_illegal) begin
        case (csr_addr)
          CSR_MSTATUS:   begin mie_g <= csr_wdata[3]; mpie <= csr_wdata[7]; end
          CSR_MIE:       mie_r    <= csr_wdata & MIE_MASK;
          CSR_MTVEC:     mtvec    <= {csr_wdata[31:2], 1'b0, csr_wdata[0]};
          CSR_MSCRATCH:  mscratch <= csr_wdata;
          CSR_MEPC:      mepc     <= {csr_wdata[31:2], 2'b00};
          CSR_MCAUSE:    mcause   <= csr_wdata;
          CSR_MTVAL:     mtval    <= csr_wdata;
          CSR_MCYCLE:    mcycle[31:0]    <= csr_wdata;
          CSR_MCYCLEH:   mcycle[63:32]   <= csr_wdata;
          CSR_MINSTRET:  minstret[31:0]  <= csr_wdata;
          CSR_MINSTRETH: minstret[63:32] <= csr_wdata;
          default: ;
        endcase
      end

      // Trap entry / return take priority over CSR writes.
      if (trap_valid) begin
        mepc   <= {trap_epc[31:2], 2'b00};
        mcause <= trap_cause;
        mtval  <= trap_tval;
        mpie   <= mie_g;
        mie_g  <= 1'b0;
      end else if (mret_valid) begin
        mie_g <= mpie;
        mpie  <= 1'b1;
      end
    end
  end

endmodule
