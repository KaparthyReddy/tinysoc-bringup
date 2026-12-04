// rtl/iommu/iommu.sv
// Sv32 IOMMU sitting between the DMA engine (virtual addresses) and the bus
// (physical addresses). Includes TLB, hardware page-table walker, fault
// capture and counters. Register map: docs/memory-map.md.
//
// FSM: IDLE -> (lookup) -> ACCESS            on TLB hit with permission
//           -> WALK -> IDLE (refill, retry)  on TLB miss
//           -> FAULT -> IDLE                 on translation fault
module iommu
  import soc_pkg::*;
(
  input  logic        clk,
  input  logic        rst_n,

  // register slave
  input  logic        req,
  input  logic        we,
  input  logic [31:0] addr,
  input  logic [31:0] wdata,
  output logic [31:0] rdata,
  output logic        ready,
  output logic        err,

  // upstream (DMA): virtual addresses. Master holds signals until up_ready.
  input  logic        up_req,
  input  logic        up_we,
  input  logic [31:0] up_addr,
  input  logic [31:0] up_wdata,
  input  logic [3:0]  up_wstrb,
  output logic [31:0] up_rdata,
  output logic        up_ready,
  output logic        up_err,
  output logic        up_xfault,   // with up_err: error is a translation fault

  // downstream (bus): physical addresses
  output logic        dn_req,
  output logic        dn_we,
  output logic [31:0] dn_addr,
  output logic [31:0] dn_wdata,
  output logic [3:0]  dn_wstrb,
  input  logic [31:0] dn_rdata,
  input  logic        dn_ready,
  input  logic        dn_err,

  output logic        irq
);

  typedef enum logic [1:0] {ST_IDLE, ST_WALK, ST_ACCESS, ST_FAULT} state_t;
  state_t state;

  // ---------------- Registers ----------------
  logic        enable, fault_irq_en, fault_valid;
  logic [19:0] ptbr;
  logic [2:0]  fault_type;
  logic [31:0] fault_addr, hits, misses, paddr_q;
  logic        after_walk_q;

  wire [2:0] reg_idx   = addr[4:2];
  wire       wr        = req && we;
  wire       tlb_flush = wr && (reg_idx == 3'd2) && wdata[0];

  assign ready = req;
  assign err   = 1'b0;
  assign irq   = fault_valid && fault_irq_en;

  // ---------------- TLB ----------------
  logic        tlb_hit, tlb_r, tlb_w;
  logic [19:0] tlb_ppn;
  logic        tlb_fill;

  logic        ptw_start, ptw_done, ptw_fault, ptw_super, ptw_r, ptw_w;
  logic [2:0]  ptw_fault_type;
  logic [19:0] ptw_ppn;

  iommu_tlb #(.ENTRIES(4)) u_tlb (
    .clk        (clk),
    .rst_n      (rst_n),
    .flush      (tlb_flush),
    .lk_vpn     (up_addr[31:12]),
    .lk_hit     (tlb_hit),
    .lk_ppn     (tlb_ppn),
    .lk_r       (tlb_r),
    .lk_w       (tlb_w),
    .fill       (tlb_fill),
    .fill_vpn   (up_addr[31:12]),
    .fill_ppn   (ptw_ppn),
    .fill_r     (ptw_r),
    .fill_w     (ptw_w),
    .fill_super (ptw_super)
  );

  // ---------------- Page-table walker ----------------
  logic        ptw_mem_req;
  logic [31:0] ptw_mem_addr;

  iommu_ptw u_ptw (
    .clk        (clk),
    .rst_n      (rst_n),
    .start      (ptw_start),
    .vpn        (up_addr[31:12]),
    .ptbr       (ptbr),
    .mem_req    (ptw_mem_req),
    .mem_addr   (ptw_mem_addr),
    .mem_rdata  (dn_rdata),
    .mem_ready  (dn_ready && (state == ST_WALK)),
    .mem_err    (dn_err   && (state == ST_WALK)),
    .done       (ptw_done),
    .fault      (ptw_fault),
    .fault_type (ptw_fault_type),
    .res_ppn    (ptw_ppn),
    .res_r      (ptw_r),
    .res_w      (ptw_w),
    .res_super  (ptw_super)
  );

  wire perm_ok = up_we ? tlb_w : tlb_r;

  assign ptw_start = (state == ST_IDLE) && up_req && enable && !tlb_hit;
  assign tlb_fill  = (state == ST_WALK) && ptw_done;

  // ---------------- Fault capture ----------------
  logic       fault_set;
  logic [2:0] fault_set_type;

  always_comb begin
    fault_set      = 1'b0;
    fault_set_type = IOMMU_FAULT_NONE;
    if (state == ST_IDLE && up_req && enable && tlb_hit && !perm_ok) begin
      fault_set      = 1'b1;
      fault_set_type = up_we ? IOMMU_FAULT_PERM_W : IOMMU_FAULT_PERM_R;
    end else if (state == ST_WALK && ptw_fault) begin
      fault_set      = 1'b1;
      fault_set_type = ptw_fault_type;
    end
  end

  // ---------------- Sequencer + registers ----------------
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state        <= ST_IDLE;
      enable       <= 1'b0;
      fault_irq_en <= 1'b0;
      ptbr         <= 20'b0;
      fault_valid  <= 1'b0;
      fault_type   <= IOMMU_FAULT_NONE;
      fault_addr   <= 32'b0;
      hits         <= 32'b0;
      misses       <= 32'b0;
      paddr_q      <= 32'b0;
      after_walk_q <= 1'b0;
    end else begin
      // register writes
      if (wr) begin
        case (reg_idx)
          3'd0: begin enable <= wdata[0]; fault_irq_en <= wdata[1]; end
          3'd1: ptbr <= wdata[19:0];
          3'd3: if (wdata[0]) begin fault_valid <= 1'b0; fault_type <= IOMMU_FAULT_NONE; end
          default: ;
        endcase
      end

      // first fault is kept until software clears it
      if (fault_set && !fault_valid) begin
        fault_valid <= 1'b1;
        fault_type  <= fault_set_type;
        fault_addr  <= up_addr;
      end

      // translation FSM
      case (state)
        ST_IDLE: begin
          if (up_req) begin
            if (!enable) begin
              paddr_q <= up_addr;                       // bypass
              state   <= ST_ACCESS;
            end else if (tlb_hit) begin
              if (!after_walk_q) hits <= hits + 32'd1;
              after_walk_q <= 1'b0;
              if (perm_ok) begin
                paddr_q <= {tlb_ppn, up_addr[11:0]};
                state   <= ST_ACCESS;
              end else begin
                state <= ST_FAULT;
              end
            end else begin
              misses <= misses + 32'd1;
              state  <= ST_WALK;
            end
          end
        end

        ST_WALK: begin
          if (ptw_done) begin
            after_walk_q <= 1'b1;                       // retry; do not count as a hit
            state        <= ST_IDLE;
          end else if (ptw_fault) begin
            after_walk_q <= 1'b0;
            state        <= ST_FAULT;
          end
        end

        ST_ACCESS: if (dn_ready) state <= ST_IDLE;

        ST_FAULT: state <= ST_IDLE;

        default: state <= ST_IDLE;
      endcase
    end
  end

  // ---------------- Datapath muxing ----------------
  always_comb begin
    dn_req    = 1'b0;
    dn_we     = 1'b0;
    dn_addr   = paddr_q;
    dn_wdata  = up_wdata;
    dn_wstrb  = up_wstrb;
    up_rdata  = dn_rdata;
    up_ready  = 1'b0;
    up_err    = 1'b0;
    up_xfault = 1'b0;

    case (state)
      ST_WALK: begin
        dn_req   = ptw_mem_req;
        dn_we    = 1'b0;
        dn_addr  = ptw_mem_addr;
        dn_wstrb = 4'b0000;
      end
      ST_ACCESS: begin
        dn_req   = 1'b1;
        dn_we    = up_we;
        dn_addr  = paddr_q;
        up_ready = dn_ready;
        up_err   = dn_err;
      end
      ST_FAULT: begin
        up_ready  = 1'b1;
        up_err    = 1'b1;
        up_xfault = 1'b1;
      end
      default: ;
    endcase
  end

  // ---------------- Register read ----------------
  always_comb begin
    case (reg_idx)
      3'd0:    rdata = {30'b0, fault_irq_en, enable};
      3'd1:    rdata = {12'b0, ptbr};
      3'd3:    rdata = {28'b0, fault_type, fault_valid};
      3'd4:    rdata = fault_addr;
      3'd5:    rdata = hits;
      3'd6:    rdata = misses;
      default: rdata = 32'b0;
    endcase
  end

endmodule
