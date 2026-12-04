// tb/sv/iommu_tb.sv : constrained-random bench for the Sv32 IOMMU.
// A reference translation function walks the same page tables in the backdoor
// memory and predicts, per access: success / translation fault (and its type) /
// bus error / data. Also checks fault latching, the IRQ level, and that every
// enabled access causes exactly one TLB hit-or-miss event.
`timescale 1ns/1ps

module iommu_tb;
  import soc_pkg::*;

  localparam int WORDS     = 16384;          // 64 KiB: tables in pages 0..4, data in pages 8..15
  localparam int MEM_BYTES = WORDS * 4;

  localparam logic [3:0] F_V = 4'b0001, F_R = 4'b0010, F_W = 4'b0100, F_X = 4'b1000;
  localparam logic [31:0] R_CTRL = 32'h00, R_PTBR = 32'h04, R_FLUSH = 32'h08,
                          R_STATUS = 32'h0C, R_FADDR = 32'h10, R_HITS = 32'h14, R_MISS = 32'h18;

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  always #5 clk = ~clk;

  // register slave
  logic        r_req = 1'b0, r_we = 1'b0;
  logic [31:0] r_addr = 32'b0, r_wdata = 32'b0, r_rdata;
  logic        r_ready, r_err;
  // upstream (virtual)
  logic        up_req = 1'b0, up_we = 1'b0;
  logic [31:0] up_addr = 32'b0, up_wdata = 32'b0, up_rdata;
  logic [3:0]  up_wstrb = 4'b0;
  logic        up_ready, up_err, up_xfault;
  // downstream (physical)
  logic        dn_req, dn_we, dn_ready, dn_err;
  logic [31:0] dn_addr, dn_wdata, dn_rdata;
  logic [3:0]  dn_wstrb;
  logic        irq;

  iommu dut (
    .clk(clk), .rst_n(rst_n),
    .req(r_req), .we(r_we), .addr(r_addr), .wdata(r_wdata), .rdata(r_rdata), .ready(r_ready), .err(r_err),
    .up_req(up_req), .up_we(up_we), .up_addr(up_addr), .up_wdata(up_wdata), .up_wstrb(up_wstrb),
    .up_rdata(up_rdata), .up_ready(up_ready), .up_err(up_err), .up_xfault(up_xfault),
    .dn_req(dn_req), .dn_we(dn_we), .dn_addr(dn_addr), .dn_wdata(dn_wdata), .dn_wstrb(dn_wstrb),
    .dn_rdata(dn_rdata), .dn_ready(dn_ready), .dn_err(dn_err),
    .irq(irq)
  );

  sbus_mem_model #(.WORDS(WORDS), .MAX_LAT(3)) u_mem (
    .clk(clk), .rst_n(rst_n),
    .req(dn_req), .we(dn_we), .addr(dn_addr), .wdata(dn_wdata), .wstrb(dn_wstrb),
    .rdata(dn_rdata), .ready(dn_ready), .err(dn_err)
  );

  // ------------------------------------------------------------------
  int errors = 0;
  int n_ok = 0, n_fault = 0, n_buserr = 0, n_accesses = 0;
  bit irq_en_tb = 1'b0;

  task automatic check(input bit cond, input string msg);
    if (!cond) begin
      errors++;
      $display("[FAIL] t=%0t  %s", $time, msg);
      if (errors > 20) $fatal(1, "too many errors");
    end
  endtask

  function automatic logic [31:0] mask32(input logic [3:0] s);
    return {{8{s[3]}}, {8{s[2]}}, {8{s[1]}}, {8{s[0]}}};
  endfunction

  function automatic logic [31:0] mk_pte(input logic [31:0] pa, input logic [3:0] flags);
    return ((pa >> 12) << 10) | {28'b0, flags};
  endfunction

  // All testbench activity happens 1 time unit after a rising edge.
  task automatic reg_wr(input logic [31:0] off, input logic [31:0] d);
    r_req = 1'b1; r_we = 1'b1; r_addr = IOMMU_BASE + off; r_wdata = d;
    @(posedge clk); #1;
    r_req = 1'b0; r_we = 1'b0;
  endtask

  task automatic reg_rd(input logic [31:0] off, output logic [31:0] d);
    r_req = 1'b1; r_we = 1'b0; r_addr = IOMMU_BASE + off;
    #1;
    d = r_rdata;
    @(posedge clk); #1;
    r_req = 1'b0;
  endtask

  task automatic up_access(input bit we, input logic [31:0] va, input logic [31:0] wd,
                           input logic [3:0] ws, output logic [31:0] rd,
                           output logic e, output logic xf);
    int guard = 0;
    up_req = 1'b1; up_we = we; up_addr = va; up_wdata = wd; up_wstrb = ws;
    @(posedge clk); #1;
    while (!up_ready) begin
      @(posedge clk); #1;
      guard++;
      if (guard > 2000) $fatal(1, "IOMMU hang: no up_ready for va=%08x", va);
    end
    rd = up_rdata; e = up_err; xf = up_xfault;
    @(posedge clk); #1;
    up_req = 1'b0; up_we = 1'b0;
  endtask

  // ------------------------------------------------------------------
  // Reference model: ptbr is 0 (L1 table at physical address 0).
  function automatic void ref_translate(input logic [31:0] va, input bit we,
                                        output bit ok, output logic [31:0] pa, output logic [2:0] ft);
    logic [31:0] a1, a0, pte1, pte0;
    ok = 1'b0; pa = 32'b0; ft = IOMMU_FAULT_NONE;

    a1 = {20'b0, va[31:22], 2'b00};
    if (a1 >= MEM_BYTES) begin ft = IOMMU_FAULT_PTW_BUS; return; end
    pte1 = u_mem.mem[a1 >> 2];

    if (!pte1[PTE_V]) begin
      ft = IOMMU_FAULT_INVALID;
    end else if (pte1[PTE_W] && !pte1[PTE_R]) begin
      ft = IOMMU_FAULT_RESERVED;
    end else if (pte1[PTE_R] || pte1[PTE_W] || pte1[PTE_X]) begin        // 4 MiB superpage
      if (pte1[19:10] != 10'b0) ft = IOMMU_FAULT_RESERVED;
      else begin
        pa = {pte1[29:20], va[21:0]};
        if (we ? !pte1[PTE_W] : !pte1[PTE_R]) ft = we ? IOMMU_FAULT_PERM_W : IOMMU_FAULT_PERM_R;
        else ok = 1'b1;
      end
    end else begin                                                       // pointer to level 0
      a0 = {pte1[29:10], va[21:12], 2'b00};
      if (a0 >= MEM_BYTES) begin ft = IOMMU_FAULT_PTW_BUS; return; end
      pte0 = u_mem.mem[a0 >> 2];
      if (!pte0[PTE_V] || !(pte0[PTE_R] || pte0[PTE_W] || pte0[PTE_X])) ft = IOMMU_FAULT_INVALID;
      else if (pte0[PTE_W] && !pte0[PTE_R]) ft = IOMMU_FAULT_RESERVED;
      else begin
        pa = {pte0[29:10], va[11:0]};
        if (we ? !pte0[PTE_W] : !pte0[PTE_R]) ft = we ? IOMMU_FAULT_PERM_W : IOMMU_FAULT_PERM_R;
        else ok = 1'b1;
      end
    end
  endfunction

  // ------------------------------------------------------------------
  task automatic clear_tables();
    for (int i = 0; i < 5 * 1024; i++) u_mem.mem[i] = 32'b0;
  endtask

  // L1 @0x0000, four L0 tables @0x1000..0x4000, data pages 8..15
  task automatic build_random_tables();
    clear_tables();
    for (int v1 = 0; v1 < 8; v1++) begin
      int c;
      c = $urandom_range(0, 9);
      if (c <= 4)      u_mem.mem[v1] = mk_pte(32'h1000 + 32'h1000 * $urandom_range(0, 3), F_V);
      else if (c == 5) u_mem.mem[v1] = 32'b0;
      else if (c == 6) u_mem.mem[v1] = mk_pte(32'h0000_0000, F_V | F_R | F_W);   // superpage -> pa 0
      else if (c == 7) u_mem.mem[v1] = mk_pte(32'h0000_8000, F_V | F_R | F_W);   // misaligned superpage
      else if (c == 8) u_mem.mem[v1] = mk_pte(32'h0000_0000, F_V | F_R);         // read-only superpage
      else             u_mem.mem[v1] = mk_pte(32'h0010_0000, F_V);               // table pointer into a hole
    end
    for (int t = 0; t < 4; t++) begin
      for (int v0 = 0; v0 < 20; v0++) begin
        int r;
        logic [31:0] data_pa, pte;
        r       = $urandom_range(0, 19);
        data_pa = (32'd8 + $urandom_range(0, 7)) << 12;
        case (r)
          0, 1, 2:                      pte = 32'b0;
          3, 4:                         pte = mk_pte(data_pa, F_V | F_R);
          5, 6, 7, 8, 9, 10, 11, 12:    pte = mk_pte(data_pa, F_V | F_R | F_W);
          13:                           pte = mk_pte(data_pa, F_V | F_W);        // W without R
          14:                           pte = mk_pte(data_pa, F_V | F_X);        // X only
          15:                           pte = mk_pte(32'h0000_5000, F_V);        // non-leaf at level 0
          16:                           pte = mk_pte(32'h0004_0000 + data_pa, F_V | F_R | F_W); // data in a hole
          default:                      pte = mk_pte(data_pa, F_V | F_R | F_W | F_X);
        endcase
        u_mem.mem[1024 * (t + 1) + v0] = pte;
      end
    end
  endtask

  task automatic random_access();
    logic [31:0] va, wdata, pa, old, expw, rd, st, fa, h0, m0, h1, m1;
    logic [3:0]  wstrb;
    logic [2:0]  ft;
    logic        e, xf;
    bit          we, ok;

    va    = ($urandom_range(0, 9) << 22) | ($urandom_range(0, 19) << 12) | ($urandom_range(0, 1023) << 2);
    we    = ($urandom_range(0, 1) == 1);
    wdata = $urandom;
    wstrb = 4'($urandom_range(1, 15));
    ref_translate(va, we, ok, pa, ft);
    if (we && ok && pa < 32'h8000) we = 1'b0;                 // never overwrite page tables

    old  = (ok && pa < MEM_BYTES) ? u_mem.mem[pa >> 2] : 32'b0;
    expw = (old & ~mask32(wstrb)) | (wdata & mask32(wstrb));

    reg_wr(R_STATUS, 32'h1);                                  // re-arm fault capture
    reg_rd(R_HITS, h0);  reg_rd(R_MISS, m0);
    up_access(we, va, wdata, wstrb, rd, e, xf);
    reg_rd(R_STATUS, st); reg_rd(R_FADDR, fa);
    reg_rd(R_HITS, h1);  reg_rd(R_MISS, m1);

    n_accesses++;
    check(irq === (st[0] & irq_en_tb), $sformatf("irq=%0b but fault_valid=%0b irq_en=%0b", irq, st[0], irq_en_tb));
    check((h1 + m1) == (h0 + m0 + 32'd1),
          $sformatf("TLB events changed by %0d for one access (va=%08x)", (h1 + m1) - (h0 + m0), va));

    if (ft != IOMMU_FAULT_NONE) begin
      n_fault++;
      check(e && xf, $sformatf("va=%08x we=%0b: expected translation fault %0d", va, we, ft));
      check(st[0] == 1'b1, "fault_valid not set");
      check(st[3:1] == ft, $sformatf("va=%08x we=%0b: fault type %0d, expected %0d", va, we, st[3:1], ft));
      check(fa == va, $sformatf("fault address %08x, expected %08x", fa, va));
    end else if (pa >= MEM_BYTES) begin
      n_buserr++;
      check(e && !xf, $sformatf("va=%08x pa=%08x: expected plain bus error (e=%0b xf=%0b)", va, pa, e, xf));
      check(st[0] == 1'b0, "bus error must not latch an IOMMU fault");
    end else begin
      n_ok++;
      check(!e, $sformatf("va=%08x pa=%08x: unexpected error", va, pa));
      check(st[0] == 1'b0, "unexpected IOMMU fault");
      if (we) check(u_mem.mem[pa >> 2] == expw,
                    $sformatf("write va=%08x pa=%08x: mem=%08x expected %08x", va, pa, u_mem.mem[pa >> 2], expw));
      else    check(rd == u_mem.mem[pa >> 2],
                    $sformatf("read va=%08x pa=%08x: got %08x expected %08x", va, pa, rd, u_mem.mem[pa >> 2]));
    end
  endtask

  task automatic test_bypass();
    logic [31:0] rd, h, m;
    logic e, xf;
    reg_wr(R_CTRL, 32'h0);
    reg_rd(R_HITS, h); reg_rd(R_MISS, m);
    u_mem.mem[32'h9004 >> 2] = 32'b0;
    up_access(1, 32'h0000_9000, 32'hCAFE_F00D, 4'hF, rd, e, xf);
    check(!e && u_mem.mem[32'h9000 >> 2] == 32'hCAFE_F00D, "bypass write");
    up_access(0, 32'h0000_9000, 32'b0, 4'h0, rd, e, xf);
    check(!e && rd == 32'hCAFE_F00D, "bypass read");
    up_access(1, 32'h0000_9004, 32'h1122_3344, 4'b0101, rd, e, xf);
    check(!e && u_mem.mem[32'h9004 >> 2] == 32'h0022_0044, "bypass byte strobes");
    up_access(0, 32'h0010_0000, 32'b0, 4'h0, rd, e, xf);
    check(e && !xf, "bypass: unmapped address must give a plain bus error");
    begin
      logic [31:0] h2, m2;
      reg_rd(R_HITS, h2); reg_rd(R_MISS, m2);
      check(h2 == h && m2 == m, "bypass must not touch the TLB counters");
    end
  endtask

  task automatic test_stale_tlb();
    logic [31:0] rd;
    logic e, xf;
    clear_tables();
    u_mem.mem[0]            = mk_pte(32'h1000, F_V);
    u_mem.mem[1024 + 0]     = mk_pte(32'h8000, F_V | F_R | F_W);
    u_mem.mem[1024 + 1]     = mk_pte(32'h9000, F_V | F_R | F_W);
    u_mem.mem[32'h8000 >> 2] = 32'hAAAA_0001;
    u_mem.mem[32'h9000 >> 2] = 32'hBBBB_0002;
    reg_wr(R_PTBR, 32'h0);
    reg_wr(R_FLUSH, 32'h1);
    reg_wr(R_CTRL, 32'h1);
    up_access(0, 32'h0000_0000, 32'b0, 4'h0, rd, e, xf);
    check(!e && rd == 32'hAAAA_0001, "stale-TLB test: first read");
    u_mem.mem[1024] = mk_pte(32'h9000, F_V | F_R | F_W);      // remap WITHOUT a flush
    up_access(0, 32'h0000_0000, 32'b0, 4'h0, rd, e, xf);
    check(!e && rd == 32'hAAAA_0001, "stale-TLB test: old translation must still be used");
    reg_wr(R_FLUSH, 32'h1);
    up_access(0, 32'h0000_0000, 32'b0, 4'h0, rd, e, xf);
    check(!e && rd == 32'hBBBB_0002, "stale-TLB test: new mapping after flush");
  endtask

  // ------------------------------------------------------------------
  initial begin : watchdog
    #200_000_000;
    $fatal(1, "iommu_tb watchdog timeout");
  end

  initial begin : main
    repeat (6) @(posedge clk);
    #1 rst_n = 1'b1;
    repeat (3) @(posedge clk);
    #1;

    test_bypass();
    test_stale_tlb();

    for (int round = 0; round < 40; round++) begin
      build_random_tables();
      irq_en_tb = (round % 2) == 1;
      reg_wr(R_PTBR, 32'h0);
      reg_wr(R_FLUSH, 32'h1);
      reg_wr(R_CTRL, irq_en_tb ? 32'h3 : 32'h1);
      for (int k = 0; k < 250; k++) random_access();
    end

    $display("iommu_tb: %0d accesses: %0d ok, %0d translation faults, %0d bus errors, %0d check failures",
             n_accesses, n_ok, n_fault, n_buserr, errors);
    check(n_ok > 500 && n_fault > 500 && n_buserr > 20, "stimulus did not cover all outcome classes");
    if (errors == 0) begin
      $display("IOMMU_TB PASS");
      $finish;
    end else begin
      $fatal(1, "IOMMU_TB FAIL (%0d errors)", errors);
    end
  end

endmodule
