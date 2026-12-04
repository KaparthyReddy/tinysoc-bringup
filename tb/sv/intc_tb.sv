// tb/sv/intc_tb.sv : random-stimulus bench for the PLIC-style interrupt controller.
// A cycle-accurate reference model (pending / enable / in-service / claim priority)
// is compared against the DUT on every register read and on the irq_ext output.
`timescale 1ns/1ps

module intc_tb;
  import soc_pkg::*;

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  always #5 clk = ~clk;

  logic        req = 1'b0, we = 1'b0;
  logic [31:0] addr = 32'b0, wdata = 32'b0, rdata;
  logic        ready, err;
  logic [NUM_IRQ_SRC-1:0] irq_src = '0;
  logic        irq_ext;

  intc dut (.clk(clk), .rst_n(rst_n), .req(req), .we(we), .addr(addr), .wdata(wdata),
            .rdata(rdata), .ready(ready), .err(err), .irq_src(irq_src), .irq_ext(irq_ext));

  int errors = 0;
  int n_claims = 0, n_completes = 0, n_irq_cycles = 0, n_empty_claims = 0;
  logic [7:0] m_enable = 8'b0, m_insvc = 8'b0;

  task automatic check(input bit cond, input string msg);
    if (!cond) begin
      errors++;
      $display("[FAIL] t=%0t  %s", $time, msg);
      if (errors > 20) $fatal(1, "too many errors");
    end
  endtask

  function automatic logic [7:0] active_of(input logic [7:0] src, input logic [7:0] en, input logic [7:0] ins);
    return {src[7:1], 1'b0} & en & ~ins;
  endfunction

  function automatic logic [31:0] claim_of(input logic [7:0] act);
    logic [31:0] id;
    id = 32'b0;
    for (int i = 7; i >= 1; i--) if (act[i]) id = i;           // lowest id wins
    return id;
  endfunction

  initial begin : watchdog
    #100_000_000;
    $fatal(1, "intc_tb watchdog timeout");
  end

  initial begin : main
    logic [7:0]  act;
    logic [31:0] claim, expect_rd;
    int          op, reg_i;

    repeat (4) @(posedge clk);
    #1 rst_n = 1'b1;
    repeat (2) @(posedge clk);
    #1;

    for (int cyc = 0; cyc < 60000; cyc++) begin
      // ---- drive new inputs just after the edge ----
      if ($urandom_range(0, 2) == 0) irq_src = 8'($urandom);
      op    = $urandom_range(0, 9);
      reg_i = $urandom_range(0, 3);
      req = 1'b0; we = 1'b0;
      if (op < 4) begin
        req = 1'b1; we = 1'b0; addr = INTC_BASE + 4 * reg_i;
      end else if (op < 7) begin
        req = 1'b1; we = 1'b1; addr = INTC_BASE + 4 * reg_i;
        wdata = ($urandom_range(0, 1) == 1) ? $urandom_range(0, 7) : $urandom;
      end
      #1;

      // ---- check combinational outputs against the model ----
      act   = active_of(irq_src, m_enable, m_insvc);
      claim = claim_of(act);
      check(irq_ext === (|act), $sformatf("irq_ext=%0b expected %0b (src=%02x en=%02x ins=%02x)", irq_ext, |act, irq_src, m_enable, m_insvc));
      if (irq_ext) n_irq_cycles++;
      if (req && !we) begin
        case (reg_i)
          0: expect_rd = {24'b0, irq_src[7:1], 1'b0};
          1: expect_rd = {24'b0, m_enable};
          2: expect_rd = claim;
          default: expect_rd = {24'b0, m_insvc};
        endcase
        check(rdata === expect_rd, $sformatf("read reg %0d = %08x expected %08x", reg_i, rdata, expect_rd));
      end

      @(posedge clk);

      // ---- update the model with what the DUT just saw ----
      if (req && !we && reg_i == 2) begin
        if (claim != 0) begin m_insvc[claim[2:0]] = 1'b1; n_claims++; end
        else n_empty_claims++;
      end
      if (req && we) begin
        if (reg_i == 1) m_enable = wdata[7:0];
        if (reg_i == 2) begin
          for (int id = 1; id < 8; id++)
            if (wdata == id) begin
              if (m_insvc[id]) n_completes++;
              m_insvc[id] = 1'b0;
            end
        end
      end
      #1;
    end

    $display("intc_tb: %0d claims, %0d completes, %0d empty claims, irq high in %0d cycles, %0d check failures",
             n_claims, n_completes, n_empty_claims, n_irq_cycles, errors);
    check(n_claims > 500 && n_completes > 200 && n_irq_cycles > 5000, "stimulus did not cover enough activity");
    if (errors == 0) begin
      $display("INTC_TB PASS");
      $finish;
    end else begin
      $fatal(1, "INTC_TB FAIL (%0d errors)", errors);
    end
  end

endmodule
