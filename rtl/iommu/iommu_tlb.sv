// rtl/iommu/iommu_tlb.sv
// Small fully-associative TLB with round-robin replacement.
// Supports 4 KiB pages and 4 MiB superpages (level-1 leaves).
module iommu_tlb #(
  parameter int unsigned ENTRIES = 4   // must be a power of two
) (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        flush,

  // lookup (combinational)
  input  logic [19:0] lk_vpn,
  output logic        lk_hit,
  output logic [19:0] lk_ppn,    // final physical page number (superpage merged)
  output logic        lk_r,
  output logic        lk_w,

  // fill
  input  logic        fill,
  input  logic [19:0] fill_vpn,
  input  logic [19:0] fill_ppn,
  input  logic        fill_r,
  input  logic        fill_w,
  input  logic        fill_super
);

  localparam int PW = $clog2(ENTRIES);

  logic          v_q   [ENTRIES];
  logic [19:0]   vpn_q [ENTRIES];
  logic [19:0]   ppn_q [ENTRIES];
  logic          r_q   [ENTRIES];
  logic          w_q   [ENTRIES];
  logic          sup_q [ENTRIES];
  logic [PW-1:0] rr_q;

  always_comb begin
    lk_hit = 1'b0;
    lk_ppn = 20'b0;
    lk_r   = 1'b0;
    lk_w   = 1'b0;
    for (int i = 0; i < ENTRIES; i++) begin
      if (v_q[i] && (sup_q[i] ? (vpn_q[i][19:10] == lk_vpn[19:10])
                              : (vpn_q[i]        == lk_vpn))) begin
        lk_hit = 1'b1;
        lk_ppn = sup_q[i] ? {ppn_q[i][19:10], lk_vpn[9:0]} : ppn_q[i];
        lk_r   = r_q[i];
        lk_w   = w_q[i];
      end
    end
  end

  // Valid bits + replacement pointer (reset / flush)
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      for (int i = 0; i < ENTRIES; i++) v_q[i] <= 1'b0;
      rr_q <= '0;
    end else if (flush) begin
      for (int i = 0; i < ENTRIES; i++) v_q[i] <= 1'b0;
    end else if (fill) begin
      v_q[rr_q] <= 1'b1;
      rr_q      <= rr_q + 1'b1;
    end
  end

  // Entry payload (no reset needed, qualified by valid)
  always_ff @(posedge clk) begin
    if (fill && !flush) begin
      vpn_q[rr_q] <= fill_vpn;
      ppn_q[rr_q] <= fill_ppn;
      r_q[rr_q]   <= fill_r;
      w_q[rr_q]   <= fill_w;
      sup_q[rr_q] <= fill_super;
    end
  end

endmodule
