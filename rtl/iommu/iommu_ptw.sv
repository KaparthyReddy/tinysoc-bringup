// rtl/iommu/iommu_ptw.sv
// Sv32 two-level hardware page-table walker.
// Physical addresses are 32 bits, so only PPN bits [19:0] (PTE bits [29:10]) are used.
// Level-1 leaf = 4 MiB superpage (PPN[9:0] must be zero).
module iommu_ptw
  import soc_pkg::*;
(
  input  logic        clk,
  input  logic        rst_n,

  input  logic        start,
  input  logic [19:0] vpn,
  input  logic [19:0] ptbr,

  // memory read port (sbus-style, reads only)
  output logic        mem_req,
  output logic [31:0] mem_addr,
  input  logic [31:0] mem_rdata,
  input  logic        mem_ready,
  input  logic        mem_err,

  // result pulses (one cycle), result fields stay valid until the next walk
  output logic        done,
  output logic        fault,
  output logic [2:0]  fault_type,
  output logic [19:0] res_ppn,
  output logic        res_r,
  output logic        res_w,
  output logic        res_super
);

  typedef enum logic [1:0] {P_IDLE, P_L1, P_L0} pstate_t;
  pstate_t state;

  logic [19:0] vpn_q, ptbr_q, l0_base_q;

  assign mem_req  = (state != P_IDLE);
  assign mem_addr = (state == P_L1) ? {ptbr_q,    vpn_q[19:10], 2'b00}
                                    : {l0_base_q, vpn_q[9:0],   2'b00};

  wire [31:0] pte      = mem_rdata;
  wire        pte_leaf = pte[PTE_R] | pte[PTE_W] | pte[PTE_X];

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state      <= P_IDLE;
      vpn_q      <= 20'b0;
      ptbr_q     <= 20'b0;
      l0_base_q  <= 20'b0;
      done       <= 1'b0;
      fault      <= 1'b0;
      fault_type <= IOMMU_FAULT_NONE;
      res_ppn    <= 20'b0;
      res_r      <= 1'b0;
      res_w      <= 1'b0;
      res_super  <= 1'b0;
    end else begin
      done  <= 1'b0;
      fault <= 1'b0;

      case (state)
        P_IDLE: begin
          if (start) begin
            vpn_q  <= vpn;
            ptbr_q <= ptbr;
            state  <= P_L1;
          end
        end

        P_L1: if (mem_ready) begin
          if (mem_err) begin
            fault <= 1'b1; fault_type <= IOMMU_FAULT_PTW_BUS;  state <= P_IDLE;
          end else if (!pte[PTE_V]) begin
            fault <= 1'b1; fault_type <= IOMMU_FAULT_INVALID;  state <= P_IDLE;
          end else if (pte[PTE_W] && !pte[PTE_R]) begin
            fault <= 1'b1; fault_type <= IOMMU_FAULT_RESERVED; state <= P_IDLE;
          end else if (pte_leaf) begin
            if (pte[19:10] != 10'b0) begin            // misaligned superpage
              fault <= 1'b1; fault_type <= IOMMU_FAULT_RESERVED; state <= P_IDLE;
            end else begin
              done      <= 1'b1;
              res_ppn   <= pte[29:10];
              res_r     <= pte[PTE_R];
              res_w     <= pte[PTE_W];
              res_super <= 1'b1;
              state     <= P_IDLE;
            end
          end else begin
            l0_base_q <= pte[29:10];                   // pointer to level-0 table
            state     <= P_L0;
          end
        end

        P_L0: if (mem_ready) begin
          if (mem_err) begin
            fault <= 1'b1; fault_type <= IOMMU_FAULT_PTW_BUS;  state <= P_IDLE;
          end else if (!pte[PTE_V] || !pte_leaf) begin
            fault <= 1'b1; fault_type <= IOMMU_FAULT_INVALID;  state <= P_IDLE;
          end else if (pte[PTE_W] && !pte[PTE_R]) begin
            fault <= 1'b1; fault_type <= IOMMU_FAULT_RESERVED; state <= P_IDLE;
          end else begin
            done      <= 1'b1;
            res_ppn   <= pte[29:10];
            res_r     <= pte[PTE_R];
            res_w     <= pte[PTE_W];
            res_super <= 1'b0;
            state     <= P_IDLE;
          end
        end

        default: state <= P_IDLE;
      endcase
    end
  end

endmodule
