// tb/uvm/tb_top.sv : UVM top - clock/reset, three sbus interfaces, the IOMMU as DUT
`timescale 1ns/1ps

module tb_top;
  import uvm_pkg::*;
  `include "uvm_macros.svh"
  import iommu_uvm_pkg::*;

  logic clk   = 1'b0;
  logic rst_n = 1'b0;
  always #5 clk = ~clk;

  initial begin
    rst_n = 1'b0;
    repeat (6) @(posedge clk);
    #1 rst_n = 1'b1;
  end

  sbus_if reg_if (.clk(clk), .rst_n(rst_n));   // IOMMU register slave port
  sbus_if up_if  (.clk(clk), .rst_n(rst_n));   // upstream (virtual) port
  sbus_if dn_if  (.clk(clk), .rst_n(rst_n));   // downstream (physical) port

  assign reg_if.xfault = 1'b0;                 // not part of the register port
  logic irq;

  iommu dut (
    .clk(clk), .rst_n(rst_n),
    .req(reg_if.req), .we(reg_if.we), .addr(reg_if.addr), .wdata(reg_if.wdata),
    .rdata(reg_if.rdata), .ready(reg_if.ready), .err(reg_if.err),
    .up_req(up_if.req), .up_we(up_if.we), .up_addr(up_if.addr), .up_wdata(up_if.wdata),
    .up_wstrb(up_if.wstrb), .up_rdata(up_if.rdata), .up_ready(up_if.ready),
    .up_err(up_if.err), .up_xfault(up_if.xfault),
    .dn_req(dn_if.req), .dn_we(dn_if.we), .dn_addr(dn_if.addr), .dn_wdata(dn_if.wdata),
    .dn_wstrb(dn_if.wstrb), .dn_rdata(dn_if.rdata), .dn_ready(dn_if.ready), .dn_err(dn_if.err),
    .irq(irq)
  );

  initial begin
    uvm_config_db#(virtual sbus_if)::set(null, "uvm_test_top.env.reg_agent*", "vif", reg_if);
    uvm_config_db#(virtual sbus_if)::set(null, "uvm_test_top.env.up_agent*",  "vif", up_if);
    uvm_config_db#(virtual sbus_if)::set(null, "uvm_test_top.env.dn_agent*",  "vif", dn_if);
    run_test();
  end
endmodule
