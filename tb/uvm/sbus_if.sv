// tb/uvm/sbus_if.sv : sbus interface with master / slave / monitor clocking blocks
`timescale 1ns/1ps

interface sbus_if (input logic clk, input logic rst_n);
  logic        req;
  logic        we;
  logic [31:0] addr;
  logic [31:0] wdata;
  logic [3:0]  wstrb;
  logic [31:0] rdata;
  logic        ready;
  logic        err;
  logic        xfault;     // only meaningful on the IOMMU upstream port

  // agent acting as bus master: drives the request, samples the response
  clocking mst_cb @(posedge clk);
    default input #1step output #1;
    output req, we, addr, wdata, wstrb;
    input  rdata, ready, err, xfault;
  endclocking

  // agent acting as bus slave: samples the request, drives the response
  clocking slv_cb @(posedge clk);
    default input #1step output #1;
    input  req, we, addr, wdata, wstrb;
    output rdata, ready, err, xfault;
  endclocking

  // passive observation of everything
  clocking mon_cb @(posedge clk);
    default input #1step;
    input req, we, addr, wdata, wstrb, rdata, ready, err, xfault;
  endclocking
endinterface
