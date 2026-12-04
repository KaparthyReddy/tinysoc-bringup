// tb/uvm/iommu_checker.svh : reference model + scoreboard + functional coverage
//
// The scoreboard predicts, for every upstream access:
//   * the exact downstream transfers (page-walk reads, then the data access)
//   * the response (ok / translation fault / plain bus error)
//   * TLB hit/miss counters, fault latch and every register read
// The TLB model deliberately copies the RTL policy (4 entries, round-robin, flush
// keeps the pointer) so counters and stale-translation behaviour can be checked exactly.

`uvm_analysis_imp_decl(_reg)
`uvm_analysis_imp_decl(_up)
`uvm_analysis_imp_decl(_dn)

typedef struct {
  bit        ok;       // walk found a leaf
  bit [2:0]  ftype;    // fault type when !ok
  bit [19:0] ppn;
  bit        r;
  bit        w;
  bit        sp;       // 4 MiB superpage
} iommu_walk_t;

typedef struct {
  bit        valid;
  bit [19:0] vpn;
  bit [19:0] ppn;
  bit        r;
  bit        w;
  bit        sp;
} iommu_tlb_ent_t;

typedef struct {
  bit [31:0] addr;
  bit        we;
  bit [31:0] wdata;
  bit [3:0]  wstrb;
} iommu_exp_dn_t;

class iommu_scoreboard extends uvm_scoreboard;
  `uvm_component_utils(iommu_scoreboard)

  uvm_analysis_imp_reg #(sbus_item, iommu_scoreboard) reg_imp;
  uvm_analysis_imp_up  #(sbus_item, iommu_scoreboard) up_imp;
  uvm_analysis_imp_dn  #(sbus_item, iommu_scoreboard) dn_imp;

  sbus_mem_store store;

  localparam int TLB_ENTRIES = 4;

  // ---- model state ----
  bit             enable, irq_en, fault_valid;
  bit [19:0]      ptbr;
  bit [2:0]       fault_type;
  bit [31:0]      fault_addr, hits, misses;
  iommu_tlb_ent_t tlb [TLB_ENTRIES];
  int unsigned    rr;

  sbus_item       up_q[$];
  sbus_item       dn_q[$];

  int unsigned    n_up, n_reg_reads, n_ok, n_fault, n_buserr, n_bypass;

  // ---- functional coverage ----
  // outcome: 0 ok, 1..5 = IOMMU fault type, 6 = plain bus error on the data access
  // kind:    0 TLB hit, 1 miss->4K leaf, 2 miss->superpage, 3 miss->walk fault, 4 bypass
  covergroup cg with function sample(bit we, int outcome, int kind);
    cp_we  : coverpoint we;
    cp_out : coverpoint outcome {
      bins ok      = {0};
      bins f_inv   = {1};
      bins f_pr    = {2};
      bins f_pw    = {3};
      bins f_res   = {4};
      bins f_ptw   = {5};
      bins bus_err = {6};
    }
    cp_kind : coverpoint kind {
      bins hit        = {0};
      bins miss_l0    = {1};
      bins miss_sp    = {2};
      bins miss_fault = {3};
      bins bypass     = {4};
    }
    x_we_out : cross cp_we, cp_out {
      ignore_bins rd_pw = binsof(cp_we) intersect {0} && binsof(cp_out.f_pw);
      ignore_bins wr_pr = binsof(cp_we) intersect {1} && binsof(cp_out.f_pr);
    }
    x_kind_out : cross cp_kind, cp_out {
      ignore_bins byp_f  = binsof(cp_kind.bypass)     && binsof(cp_out) intersect {1,2,3,4,5};
      ignore_bins hit_wf = binsof(cp_kind.hit)        && binsof(cp_out) intersect {1,4,5};
      ignore_bins ml0_wf = binsof(cp_kind.miss_l0)    && binsof(cp_out) intersect {1,4,5};
      ignore_bins msp_wf = binsof(cp_kind.miss_sp)    && binsof(cp_out) intersect {1,4,5};
      ignore_bins mf_ok  = binsof(cp_kind.miss_fault) && binsof(cp_out) intersect {0,2,3,6};
    }
  endgroup

  function new(string name, uvm_component parent);
    super.new(name, parent);
    cg = new();
    reset_model();
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    reg_imp = new("reg_imp", this);
    up_imp  = new("up_imp", this);
    dn_imp  = new("dn_imp", this);
  endfunction

  function void reset_model();
    enable = 0; irq_en = 0; fault_valid = 0; ptbr = 0; fault_type = 0;
    fault_addr = 0; hits = 0; misses = 0; rr = 0;
    for (int i = 0; i < TLB_ENTRIES; i++) tlb[i] = '{default: 0};
  endfunction

  // ---------------------------------------------------------------- analysis inputs
  function void write_dn(sbus_item t);
    dn_q.push_back(t);
  endfunction

  function void write_up(sbus_item t);
    up_q.push_back(t);          // checked in run_phase, once same-edge downstream items arrived
  endfunction

  function void write_reg(sbus_item t);
    bit [2:0]  idx;
    bit [31:0] exp;
    idx = t.addr[4:2];
    if (t.err) `uvm_error("REGERR", {"register port returned an error: ", t.convert2string()})
    if (t.we) begin
      case (idx)
        3'd0: begin enable = t.wdata[0]; irq_en = t.wdata[1]; end
        3'd1: ptbr = t.wdata[19:0];
        3'd2: if (t.wdata[0]) for (int i = 0; i < TLB_ENTRIES; i++) tlb[i].valid = 0;   // flush
        3'd3: if (t.wdata[0]) begin fault_valid = 0; fault_type = 0; end                // W1C
        default: ;
      endcase
    end else begin
      case (idx)
        3'd0:    exp = {30'b0, irq_en, enable};
        3'd1:    exp = {12'b0, ptbr};
        3'd3:    exp = {28'b0, fault_type, fault_valid};
        3'd4:    exp = fault_addr;
        3'd5:    exp = hits;
        3'd6:    exp = misses;
        default: exp = 32'b0;
      endcase
      n_reg_reads++;
      if (t.rdata !== exp)
        `uvm_error("REGRD", $sformatf("reg[%0d] read %08h, expected %08h", idx, t.rdata, exp))
    end
  endfunction

  // ---------------------------------------------------------------- model pieces
  function int tlb_find(bit [19:0] vpn);
    int found;
    found = -1;
    for (int i = 0; i < TLB_ENTRIES; i++)
      if (tlb[i].valid && (tlb[i].sp ? (tlb[i].vpn[19:10] == vpn[19:10]) : (tlb[i].vpn == vpn)))
        found = i;                      // highest index wins, like the RTL lookup loop
    return found;
  endfunction

  function void latch_fault(bit [2:0] ft, bit [31:0] va);
    if (!fault_valid) begin
      fault_valid = 1;
      fault_type  = ft;
      fault_addr  = va;
    end
  endfunction

  // Two-level Sv32 walk against the shared store; records every address the walker reads.
  function iommu_walk_t do_walk(bit [31:0] va, ref bit [31:0] addrs[$]);
    iommu_walk_t wk;
    bit [31:0]   a1, a0, pte1, pte0;
    wk = '{default: 0};
    a1 = {ptbr, va[31:22], 2'b00};
    addrs.push_back(a1);
    if (!store.in_range(a1)) begin
      wk.ftype = IOMMU_FAULT_PTW_BUS;
      return wk;
    end
    pte1 = store.read_word(a1);
    if (!pte1[PTE_V]) begin
      wk.ftype = IOMMU_FAULT_INVALID;
    end else if (pte1[PTE_W] && !pte1[PTE_R]) begin
      wk.ftype = IOMMU_FAULT_RESERVED;
    end else if (pte1[PTE_R] || pte1[PTE_W] || pte1[PTE_X]) begin      // 4 MiB superpage
      if (pte1[19:10] != 10'b0) begin
        wk.ftype = IOMMU_FAULT_RESERVED;
      end else begin
        wk.ok = 1; wk.ppn = pte1[29:10]; wk.r = pte1[PTE_R]; wk.w = pte1[PTE_W]; wk.sp = 1;
      end
    end else begin                                                       // pointer to level 0
      a0 = {pte1[29:10], va[21:12], 2'b00};
      addrs.push_back(a0);
      if (!store.in_range(a0)) begin
        wk.ftype = IOMMU_FAULT_PTW_BUS;
      end else begin
        pte0 = store.read_word(a0);
        if (!pte0[PTE_V] || !(pte0[PTE_R] || pte0[PTE_W] || pte0[PTE_X])) begin
          wk.ftype = IOMMU_FAULT_INVALID;
        end else if (pte0[PTE_W] && !pte0[PTE_R]) begin
          wk.ftype = IOMMU_FAULT_RESERVED;
        end else begin
          wk.ok = 1; wk.ppn = pte0[29:10]; wk.r = pte0[PTE_R]; wk.w = pte0[PTE_W]; wk.sp = 0;
        end
      end
    end
    return wk;
  endfunction

  // ---------------------------------------------------------------- the check
  task run_phase(uvm_phase phase);
    sbus_item t;
    forever begin
      wait (up_q.size() > 0);
      #1ns;                              // let same-edge downstream items arrive first
      t = up_q.pop_front();
      check_up(t);
    end
  endtask

  function void check_up(sbus_item t);
    iommu_exp_dn_t  exp_q[$];
    iommu_exp_dn_t  x;
    iommu_walk_t    wk;
    iommu_tlb_ent_t e;
    bit [31:0]      walk_addrs[$];
    bit [31:0]      pa;
    bit             exp_err, exp_xf, do_data, perm_ok;
    int             hit_idx, outcome, kind;

    n_up++;
    exp_err = 0; exp_xf = 0; do_data = 0; outcome = 0; kind = 4;
    pa = 32'h0;

    if (!enable) begin
      pa = t.addr;
      do_data = 1;
      kind = 4;
      n_bypass++;
    end else begin
      hit_idx = tlb_find(t.addr[31:12]);
      if (hit_idx >= 0) begin
        hits++;
        e    = tlb[hit_idx];
        kind = 0;
      end else begin
        misses++;
        walk_addrs.delete();
        wk = do_walk(t.addr, walk_addrs);
        foreach (walk_addrs[i]) begin
          x.addr = walk_addrs[i]; x.we = 0; x.wdata = 0; x.wstrb = 0;
          exp_q.push_back(x);
        end
        if (wk.ok) begin
          e.valid = 1; e.vpn = t.addr[31:12]; e.ppn = wk.ppn; e.r = wk.r; e.w = wk.w; e.sp = wk.sp;
          tlb[rr] = e;
          rr = (rr + 1) % TLB_ENTRIES;
          kind = wk.sp ? 2 : 1;
        end else begin
          kind = 3;
          latch_fault(wk.ftype, t.addr);
          exp_err = 1; exp_xf = 1; outcome = int'(wk.ftype);
        end
      end

      if (kind != 3) begin
        perm_ok = t.we ? e.w : e.r;
        if (!perm_ok) begin
          latch_fault(t.we ? IOMMU_FAULT_PERM_W : IOMMU_FAULT_PERM_R, t.addr);
          exp_err = 1; exp_xf = 1; outcome = t.we ? 3 : 2;
        end else begin
          pa = e.sp ? {e.ppn[19:10], t.addr[21:0]} : {e.ppn, t.addr[11:0]};
          do_data = 1;
        end
      end
    end

    if (do_data) begin
      x.addr = pa; x.we = t.we; x.wdata = t.wdata; x.wstrb = t.wstrb;
      exp_q.push_back(x);
      if (!store.in_range(pa)) begin
        exp_err = 1; exp_xf = 0; outcome = 6;
      end
    end

    // ---- compare the downstream stream ----
    if (dn_q.size() != exp_q.size()) begin
      `uvm_error("DNCNT", $sformatf("expected %0d downstream transfers, saw %0d for [%s]",
                                    exp_q.size(), dn_q.size(), t.convert2string()))
    end else begin
      foreach (exp_q[i]) begin
        if (dn_q[i].addr !== exp_q[i].addr || dn_q[i].we !== exp_q[i].we)
          `uvm_error("DNADDR", $sformatf("downstream[%0d] %s addr=%08h, expected %s addr=%08h",
                     i, dn_q[i].we ? "WR" : "RD", dn_q[i].addr, exp_q[i].we ? "WR" : "RD", exp_q[i].addr))
        else if (exp_q[i].we && (dn_q[i].wdata !== exp_q[i].wdata || dn_q[i].wstrb !== exp_q[i].wstrb))
          `uvm_error("DNWR", $sformatf("downstream[%0d] write data/strobe %08h/%h, expected %08h/%h",
                     i, dn_q[i].wdata, dn_q[i].wstrb, exp_q[i].wdata, exp_q[i].wstrb))
      end
      if (do_data && !t.we && !exp_err && dn_q.size() > 0)
        if (t.rdata !== dn_q[$].rdata)
          `uvm_error("RDATA", $sformatf("upstream rdata %08h differs from downstream rdata %08h",
                     t.rdata, dn_q[$].rdata))
    end
    dn_q.delete();

    // ---- compare the upstream response ----
    if (t.err !== exp_err)
      `uvm_error("UPERR", $sformatf("err=%0b expected %0b (outcome %0d) for [%s]", t.err, exp_err, outcome, t.convert2string()))
    else if (exp_err && t.xfault !== exp_xf)
      `uvm_error("UPXF", $sformatf("xfault=%0b expected %0b (outcome %0d) for [%s]", t.xfault, exp_xf, outcome, t.convert2string()))
    else if (!exp_err && t.xfault)
      `uvm_error("UPXF", "xfault set without an error")

    if (outcome == 0)      n_ok++;
    else if (outcome == 6) n_buserr++;
    else                   n_fault++;
    cg.sample(t.we, outcome, kind);
  endfunction

  function void check_phase(uvm_phase phase);
    super.check_phase(phase);
    if (n_up == 0) `uvm_error("NOTRAFFIC", "no upstream transfer was checked")
    if (up_q.size() != 0 || dn_q.size() != 0)
      `uvm_error("LEFTOVER", $sformatf("unchecked items at end of test: up=%0d dn=%0d", up_q.size(), dn_q.size()))
  endfunction

  function void report_phase(uvm_phase phase);
    super.report_phase(phase);
    `uvm_info("SB", $sformatf("%0d upstream transfers checked: %0d ok, %0d translation faults, %0d bus errors (%0d in bypass); %0d register reads checked",
              n_up, n_ok, n_fault, n_buserr, n_bypass, n_reg_reads), UVM_NONE)
    `uvm_info("COV", $sformatf("functional coverage: %0.1f%%", cg.get_inst_coverage()), UVM_NONE)
  endfunction
endclass
