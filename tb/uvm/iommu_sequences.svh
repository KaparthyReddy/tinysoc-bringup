// tb/uvm/iommu_sequences.svh : virtual sequences (they drive both sequencers and the memory backdoor)

class iommu_base_vseq extends uvm_sequence #(uvm_sequence_item);
  `uvm_object_utils(iommu_base_vseq)

  sbus_sequencer reg_sqr;
  sbus_sequencer up_sqr;
  sbus_mem_store store;

  localparam bit [31:0] R_CTRL = 32'h00, R_PTBR = 32'h04, R_FLUSH = 32'h08,
                        R_STATUS = 32'h0C, R_FADDR = 32'h10, R_HITS = 32'h14, R_MISS = 32'h18;
  localparam bit [3:0]  F_V = 4'b0001, F_R = 4'b0010, F_W = 4'b0100, F_X = 4'b1000;

  function new(string name = "iommu_base_vseq");
    super.new(name);
  endfunction

  function bit [31:0] mk_pte(bit [31:0] pa, bit [3:0] flags);
    return ((pa >> 12) << 10) | {28'b0, flags};
  endfunction

  task reg_write(bit [31:0] off, bit [31:0] data);
    sbus_item it;
    it = sbus_item::type_id::create("reg_wr");
    start_item(it, -1, reg_sqr);
    it.we = 1; it.addr = IOMMU_BASE + off; it.wdata = data; it.wstrb = 4'hF;
    it.idle_cycles = $urandom_range(0, 2);
    finish_item(it);
  endtask

  task reg_read(bit [31:0] off, output bit [31:0] data);
    sbus_item it;
    it = sbus_item::type_id::create("reg_rd");
    start_item(it, -1, reg_sqr);
    it.we = 0; it.addr = IOMMU_BASE + off; it.wdata = 0; it.wstrb = 4'h0;
    it.idle_cycles = $urandom_range(0, 2);
    finish_item(it);
    data = it.rdata;
  endtask

  // one access on the virtual (upstream) side; the item comes back with rdata/err/xfault filled in
  task access(bit is_wr, bit [31:0] va, bit [31:0] wd, bit [3:0] ws, output sbus_item res);
    res = sbus_item::type_id::create("up_acc");
    start_item(res, -1, up_sqr);
    res.we = is_wr; res.addr = va; res.wdata = wd; res.wstrb = is_wr ? ws : 4'h0;
    res.idle_cycles = $urandom_range(0, 2);
    finish_item(res);
  endtask

  // L1 table at 0x0000 (PTBR = 0), four L0 tables at 0x1000..0x4000, data pages at 0x8000..0xF000
  function void build_random_tables();
    int        c, r;
    bit [31:0] data_pa, pte;
    store.clear_words(32'h0, 5 * 1024);
    for (int v1 = 0; v1 < 8; v1++) begin
      c = $urandom_range(0, 9);
      if (c <= 4)      store.write_word(v1 * 4, mk_pte(32'h1000 + 32'h1000 * $urandom_range(0, 3), F_V));
      else if (c == 5) store.write_word(v1 * 4, 32'h0);
      else if (c == 6) store.write_word(v1 * 4, mk_pte(32'h0000_0000, F_V | F_R | F_W));  // superpage
      else if (c == 7) store.write_word(v1 * 4, mk_pte(32'h0000_8000, F_V | F_R | F_W));  // misaligned superpage
      else if (c == 8) store.write_word(v1 * 4, mk_pte(32'h0000_0000, F_V | F_R));        // read-only superpage
      else             store.write_word(v1 * 4, mk_pte(32'h0010_0000, F_V));              // table pointer into a hole
    end
    for (int t = 0; t < 4; t++) begin
      for (int v0 = 0; v0 < 20; v0++) begin
        r       = $urandom_range(0, 19);
        data_pa = (32'd8 + $urandom_range(0, 7)) << 12;
        case (r)
          0, 1, 2:                    pte = 32'b0;
          3, 4:                       pte = mk_pte(data_pa, F_V | F_R);
          5, 6, 7, 8, 9, 10, 11, 12:  pte = mk_pte(data_pa, F_V | F_R | F_W);
          13:                         pte = mk_pte(data_pa, F_V | F_W);                  // W without R
          14:                         pte = mk_pte(data_pa, F_V | F_X);                  // X only
          15:                         pte = mk_pte(32'h0000_5000, F_V);                  // non-leaf at level 0
          16:                         pte = mk_pte(32'h0004_0000 + data_pa, F_V | F_R | F_W); // data in a hole
          default:                    pte = mk_pte(data_pa, F_V | F_R | F_W | F_X);
        endcase
        store.write_word(32'h1000 * (t + 1) + 4 * v0, pte);
      end
    end
  endfunction

  virtual task body();
  endtask
endclass

// ---------------------------------------------------------------------------------------
class iommu_smoke_vseq extends iommu_base_vseq;
  `uvm_object_utils(iommu_smoke_vseq)

  function new(string name = "iommu_smoke_vseq");
    super.new(name);
  endfunction

  task body();
    sbus_item  r;
    bit [31:0] d;

    // ---- bypass ----
    reg_write(R_CTRL, 32'h0);
    store.write_word(32'h9000, 32'hCAFEF00D);
    access(0, 32'h9000, 0, 0, r);
    if (r.err || r.rdata != 32'hCAFEF00D) `uvm_error("SMOKE", "bypass read returned wrong data")
    access(1, 32'h9004, 32'h11223344, 4'b0101, r);
    if (r.err || store.read_word(32'h9004) != 32'h0022_0044) `uvm_error("SMOKE", "bypass byte-strobe write wrong")
    access(0, 32'h0010_0000, 0, 0, r);
    if (!r.err || r.xfault) `uvm_error("SMOKE", "unmapped bypass access must give a plain bus error")

    // ---- translation: VA 0x0000 -> PA 0x8000 (RW), VA 0x1000 -> PA 0x9000 (read-only) ----
    store.clear_words(32'h0, 5 * 1024);
    store.write_word(32'h0000, mk_pte(32'h1000, F_V));
    store.write_word(32'h1000, mk_pte(32'h8000, F_V | F_R | F_W));
    store.write_word(32'h1004, mk_pte(32'h9000, F_V | F_R));
    store.write_word(32'h8010, 32'h600DBEEF);
    reg_write(R_PTBR, 32'h0);
    reg_write(R_FLUSH, 32'h1);
    reg_write(R_CTRL, 32'h1);

    access(0, 32'h0010, 0, 0, r);
    if (r.err || r.rdata != 32'h600DBEEF) `uvm_error("SMOKE", "translated read returned wrong data")
    access(1, 32'h0020, 32'hA5A5A5A5, 4'hF, r);
    if (r.err || store.read_word(32'h8020) != 32'hA5A5A5A5) `uvm_error("SMOKE", "translated write did not land at PA 0x8020")

    access(1, 32'h1000, 32'h1, 4'hF, r);                      // write to a read-only page
    if (!r.err || !r.xfault) `uvm_error("SMOKE", "expected a permission fault")
    reg_read(R_STATUS, d);
    if (d != 32'h7) `uvm_error("SMOKE", $sformatf("STATUS=%08h, expected 7 (PERM_W, valid)", d))
    reg_read(R_FADDR, d);
    if (d != 32'h1000) `uvm_error("SMOKE", $sformatf("FAULT_ADDR=%08h", d))
    reg_write(R_STATUS, 32'h1);
    reg_read(R_STATUS, d);
    reg_read(R_HITS, d);
    reg_read(R_MISS, d);
  endtask
endclass

// ---------------------------------------------------------------------------------------
// Remapping a page without a flush must keep using the cached (stale) translation.
class iommu_stale_tlb_vseq extends iommu_base_vseq;
  `uvm_object_utils(iommu_stale_tlb_vseq)

  function new(string name = "iommu_stale_tlb_vseq");
    super.new(name);
  endfunction

  task body();
    sbus_item r;
    store.clear_words(32'h0, 5 * 1024);
    store.write_word(32'h0000, mk_pte(32'h1000, F_V));
    store.write_word(32'h1000, mk_pte(32'h8000, F_V | F_R | F_W));
    store.write_word(32'h8000, 32'hAAAA0001);
    store.write_word(32'h9000, 32'hBBBB0002);
    reg_write(R_PTBR, 32'h0);
    reg_write(R_FLUSH, 32'h1);
    reg_write(R_CTRL, 32'h1);

    access(0, 32'h0, 0, 0, r);
    if (r.rdata != 32'hAAAA0001) `uvm_error("STALE", "first read wrong")

    store.write_word(32'h1000, mk_pte(32'h9000, F_V | F_R | F_W));    // remap, NO flush
    access(0, 32'h0, 0, 0, r);
    if (r.rdata != 32'hAAAA0001) `uvm_error("STALE", "stale translation must still be used before a flush")

    reg_write(R_FLUSH, 32'h1);
    access(0, 32'h0, 0, 0, r);
    if (r.rdata != 32'hBBBB0002) `uvm_error("STALE", "new mapping must be used after a flush")
  endtask
endclass

// ---------------------------------------------------------------------------------------
// Constrained-random: random page tables every round, address locality for TLB hits,
// random fault clearing/flushing; the scoreboard checks everything.
class iommu_random_vseq extends iommu_base_vseq;
  `uvm_object_utils(iommu_random_vseq)

  int        rounds   = 25;
  int        accesses = 200;
  bit [19:0] hist[$];

  function new(string name = "iommu_random_vseq");
    super.new(name);
  endfunction

  task body();
    sbus_item  r;
    bit [31:0] d, va, wd;
    bit [3:0]  ws;
    bit        is_wr, en;

    for (int round = 0; round < rounds; round++) begin
      build_random_tables();
      hist.delete();
      en = (round % 7 != 3);                                  // every 7th round runs in bypass
      reg_write(R_PTBR, 32'h0);
      reg_write(R_FLUSH, 32'h1);
      reg_write(R_CTRL, en ? ((round % 2) ? 32'h3 : 32'h1) : 32'h0);

      for (int k = 0; k < accesses; k++) begin
        va = ($urandom_range(0, 9) << 22) | ($urandom_range(0, 19) << 12) | ($urandom_range(0, 1023) << 2);
        if (hist.size() > 0 && $urandom_range(0, 1)) va[31:12] = hist[$urandom_range(0, hist.size() - 1)];
        hist.push_back(va[31:12]);
        if (hist.size() > 6) void'(hist.pop_front());
        if (!en && $urandom_range(0, 9) != 0) va = va & 32'h0000_FFFC;

        is_wr = ($urandom_range(0, 9) < 4);
        wd    = $urandom;
        ws    = 4'($urandom_range(1, 15));

        if ($urandom_range(0, 1)) reg_write(R_STATUS, 32'h1);   // re-arm fault capture
        access(is_wr, va, wd, ws, r);
        reg_read(R_STATUS, d);
        reg_read(R_FADDR, d);
        if (k % 5 == 0) begin
          reg_read(R_HITS, d);
          reg_read(R_MISS, d);
        end
        if (k % 50 == 49) reg_write(R_FLUSH, 32'h1);
      end
    end
  endtask
endclass
