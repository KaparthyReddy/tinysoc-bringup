// tb/sv/dma_tb.sv : constrained-random bench for the DMA engine.
// The engine drives a behavioural memory directly. A word-by-word reference copy
// (identical overlap semantics) predicts memory, status, error code and REMAIN.
// Also covers bad parameters, bus errors, fixed-address modes, ABORT and the IRQ levels.
`timescale 1ns/1ps

module dma_tb;
  import soc_pkg::*;

  localparam int WORDS = 4096;                 // 16 KiB
  localparam logic [31:0] R_CTRL = 32'h00, R_STATUS = 32'h04, R_SRC = 32'h08,
                          R_DST = 32'h0C, R_LEN = 32'h10, R_REMAIN = 32'h14;

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  always #5 clk = ~clk;

  logic        r_req = 1'b0, r_we = 1'b0;
  logic [31:0] r_addr = 32'b0, r_wdata = 32'b0, r_rdata;
  logic        r_ready, r_err;

  logic        m_req, m_we, m_ready, m_err;
  logic [31:0] m_addr, m_wdata, m_rdata;
  logic [3:0]  m_wstrb;
  logic        m_xfault = 1'b0;
  logic        irq_done, irq_err;

  dma_engine dut (
    .clk(clk), .rst_n(rst_n),
    .req(r_req), .we(r_we), .addr(r_addr), .wdata(r_wdata), .rdata(r_rdata), .ready(r_ready), .err(r_err),
    .m_req(m_req), .m_we(m_we), .m_addr(m_addr), .m_wdata(m_wdata), .m_wstrb(m_wstrb),
    .m_rdata(m_rdata), .m_ready(m_ready), .m_err(m_err), .m_xfault(m_xfault),
    .irq_done(irq_done), .irq_err(irq_err)
  );

  sbus_mem_model #(.WORDS(WORDS), .MAX_LAT(3)) u_mem (
    .clk(clk), .rst_n(rst_n),
    .req(m_req), .we(m_we), .addr(m_addr), .wdata(m_wdata), .wstrb(m_wstrb),
    .rdata(m_rdata), .ready(m_ready), .err(m_err)
  );

  int errors = 0;
  int n_done = 0, n_err = 0, n_bad = 0, n_abort = 0;
  logic [31:0] ref_mem [WORDS];

  task automatic check(input bit cond, input string msg);
    if (!cond) begin
      errors++;
      $display("[FAIL] t=%0t  %s", $time, msg);
      if (errors > 20) $fatal(1, "too many errors");
    end
  endtask

  task automatic reg_wr(input logic [31:0] off, input logic [31:0] d);
    r_req = 1'b1; r_we = 1'b1; r_addr = DMA_BASE + off; r_wdata = d;
    @(posedge clk); #1;
    r_req = 1'b0; r_we = 1'b0;
  endtask

  task automatic reg_rd(input logic [31:0] off, output logic [31:0] d);
    r_req = 1'b1; r_we = 1'b0; r_addr = DMA_BASE + off;
    #1;
    d = r_rdata;
    @(posedge clk); #1;
    r_req = 1'b0;
  endtask

  task automatic wait_idle();
    logic [31:0] st;
    int guard = 0;
    reg_rd(R_STATUS, st);
    while (st[0]) begin
      reg_rd(R_STATUS, st);
      guard++;
      if (guard > 100000) $fatal(1, "DMA hang");
    end
  endtask

  task automatic backup_mem();
    for (int i = 0; i < WORDS; i++) ref_mem[i] = u_mem.mem[i];
  endtask

  task automatic compare_mem(input string what);
    for (int i = 0; i < WORDS; i++)
      if (u_mem.mem[i] !== ref_mem[i]) begin
        check(1'b0, $sformatf("%s: word %0d is %08x, expected %08x", what, i, u_mem.mem[i], ref_mem[i]));
        return;
      end
  endtask

  // Reference: word-sequential copy. err_kind: 0 ok, 1 source out of range, 2 destination out of range.
  task automatic ref_copy(input logic [31:0] src, input logic [31:0] dst, input int words,
                          input bit sfix, input bit dfix, output int done_words, output int err_kind);
    logic [31:0] cs, cd, v;
    cs = src; cd = dst; done_words = words; err_kind = 0;
    for (int i = 0; i < words; i++) begin
      if (cs[31:2] >= WORDS) begin err_kind = 1; done_words = i; return; end
      v = ref_mem[cs >> 2];
      if (cd[31:2] >= WORDS) begin err_kind = 2; done_words = i; return; end
      ref_mem[cd >> 2] = v;
      if (!sfix) cs += 4;
      if (!dfix) cd += 4;
    end
  endtask

  task automatic program_start(input logic [31:0] src, input logic [31:0] dst, input logic [31:0] len,
                               input bit sfix, input bit dfix, input bit irq_en);
    reg_wr(R_SRC, src);
    reg_wr(R_DST, dst);
    reg_wr(R_LEN, len);
    reg_wr(R_CTRL, 32'h1 | (irq_en ? 32'h2 : 32'h0) | (sfix ? 32'h4 : 32'h0) | (dfix ? 32'h8 : 32'h0));
  endtask

  task automatic random_fill();
    for (int i = 0; i < WORDS; i++) u_mem.mem[i] = $urandom;
  endtask

  task automatic one_transfer(input int kind);
    logic [31:0] src, dst, len, st, rem;
    int          words, done_words, err_kind;
    bit          sfix, dfix, irq_en, xf, bad;
    int          exp_code;

    xf     = ($urandom_range(0, 1) == 1);
    m_xfault = xf;
    sfix   = ($urandom_range(0, 4) == 0);
    dfix   = ($urandom_range(0, 4) == 0);
    irq_en = ($urandom_range(0, 1) == 1);
    words  = $urandom_range(1, 40);
    len    = 4 * words;
    src    = 4 * $urandom_range(0, WORDS - 1 - words);
    dst    = 4 * $urandom_range(0, WORDS - 1 - words);
    bad    = 1'b0;

    case (kind)
      0: begin len = 0; bad = 1'b1; end
      1: begin len = 4 * words + $urandom_range(1, 3); bad = 1'b1; end
      2: begin src = src + $urandom_range(1, 3); bad = 1'b1; end
      3: begin dst = dst + $urandom_range(1, 3); bad = 1'b1; end
      4: begin src = 4 * (WORDS - $urandom_range(1, 4)); len = 4 * $urandom_range(5, 10); end
      5: begin dst = 4 * (WORDS - $urandom_range(1, 4)); len = 4 * $urandom_range(5, 10); end
      default: ;
    endcase

    backup_mem();
    program_start(src, dst, len, sfix, dfix, irq_en);

    if (bad) begin
      n_bad++;
      reg_rd(R_STATUS, st);
      check(!st[0], "bad parameters: engine must not become busy");
      check(st[2] && st[11:8] == DMA_ERR_BAD_LEN, $sformatf("bad parameters: status=%08x", st));
      check(irq_err === (irq_en && st[2]), "irq_err level (bad params)");
      compare_mem("bad parameters must not touch memory");
    end else begin
      wait_idle();
      ref_copy(src, dst, len >> 2, sfix, dfix, done_words, err_kind);
      reg_rd(R_STATUS, st);
      reg_rd(R_REMAIN, rem);
      check(!st[0], "still busy");
      if (err_kind == 0) begin
        n_done++;
        check(st[1] && !st[2], $sformatf("expected DONE, status=%08x", st));
        check(rem == 0, $sformatf("REMAIN=%0d after a clean copy", rem));
      end else begin
        n_err++;
        exp_code = (err_kind == 1) ? (xf ? DMA_ERR_SRC_FAULT : DMA_ERR_BUS)
                                   : (xf ? DMA_ERR_DST_FAULT : DMA_ERR_BUS);
        check(st[2] && !st[1], $sformatf("expected ERROR, status=%08x", st));
        check(st[11:8] == exp_code, $sformatf("error code %0d, expected %0d (kind %0d xf %0b)", st[11:8], exp_code, err_kind, xf));
        check(rem == len - 4 * done_words, $sformatf("REMAIN=%0d expected %0d", rem, len - 4 * done_words));
      end
      check(irq_done === (irq_en && st[1]), "irq_done level");
      check(irq_err  === (irq_en && st[2]), "irq_err level");
      compare_mem($sformatf("kind %0d memory", kind));
    end
    reg_wr(R_STATUS, 32'h6);                                   // W1C both flags
    reg_rd(R_STATUS, st);
    check(st[2:1] == 2'b00 && st[11:8] == 4'd0, "status flags not cleared by W1C");
  endtask

  task automatic abort_test();
    logic [31:0] st, rem, src_rb;
    int          words, wait_cycles, done_words, err_kind, total_words;
    total_words = 1000;
    backup_mem();
    program_start(32'h0, 32'h2000, 4 * total_words, 1'b0, 1'b0, 1'b0);   // overlapping on purpose? no: 0 -> 0x2000
    wait_cycles = $urandom_range(5, 3000);
    repeat (wait_cycles) @(posedge clk);
    #1;
    reg_wr(R_SRC, 32'hDEAD_0000);                              // must be ignored while busy
    reg_wr(R_CTRL, 32'h10);                                    // ABORT
    wait_idle();
    reg_rd(R_STATUS, st);
    reg_rd(R_REMAIN, rem);
    reg_rd(R_SRC, src_rb);
    check(!st[2], "abort must not raise ERROR");
    check(src_rb == 32'h0, $sformatf("SRC register changed while busy: %08x", src_rb));
    if (st[1]) begin
      check(rem == 0, "finished before the abort landed: REMAIN must be 0");
      done_words = total_words;
    end else begin
      n_abort++;
      check(rem > 0 && rem <= 4 * total_words, $sformatf("aborted REMAIN=%0d", rem));
      done_words = total_words - (rem >> 2);
    end
    ref_copy(32'h0, 32'h2000, done_words, 1'b0, 1'b0, words, err_kind);
    compare_mem("abort: memory must equal an exact prefix copy");
    reg_wr(R_STATUS, 32'h6);
  endtask

  initial begin : watchdog
    #400_000_000;
    $fatal(1, "dma_tb watchdog timeout");
  end

  initial begin : main
    repeat (6) @(posedge clk);
    #1 rst_n = 1'b1;
    repeat (3) @(posedge clk);
    #1;

    random_fill();
    for (int it = 0; it < 400; it++) begin
      if (it % 40 == 0) random_fill();
      one_transfer($urandom_range(0, 11));
    end
    for (int it = 0; it < 30; it++) abort_test();

    $display("dma_tb: %0d clean copies, %0d bus/fault errors, %0d bad-parameter starts, %0d mid-transfer aborts, %0d check failures",
             n_done, n_err, n_bad, n_abort, errors);
    check(n_done > 100 && n_err > 10 && n_bad > 20 && n_abort > 5, "stimulus did not cover all outcome classes");
    if (errors == 0) begin
      $display("DMA_TB PASS");
      $finish;
    end else begin
      $fatal(1, "DMA_TB FAIL (%0d errors)", errors);
    end
  end

endmodule
