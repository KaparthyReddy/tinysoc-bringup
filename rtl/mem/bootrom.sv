// rtl/mem/bootrom.sv
// 4 KiB read-only boot ROM, combinational read (ready == req).
// Writes return a bus error. Unused words hold `j .` (hang) so a runaway
// PC is easy to spot in waves.
// Simulation: +BOOTROM_INIT=<file.hex> loads the ROM at run time.
module bootrom #(
  parameter int unsigned DEPTH_WORDS = 1024,
  parameter string       INIT_FILE   = ""
) (
  input  logic        req,
  input  logic        we,
  input  logic [31:0] addr,
  output logic [31:0] rdata,
  output logic        ready,
  output logic        err
);

  localparam int AW = $clog2(DEPTH_WORDS);

  logic [31:0] mem [DEPTH_WORDS];

  initial begin
    for (int i = 0; i < DEPTH_WORDS; i++) mem[i] = 32'h0000_006F; // jal x0, 0
    if (INIT_FILE != "") $readmemh(INIT_FILE, mem);
`ifndef SYNTHESIS
    begin
      string f;
      if ($value$plusargs("BOOTROM_INIT=%s", f)) $readmemh(f, mem);
    end
`endif
  end

  assign rdata = mem[addr[AW+1:2]];
  assign ready = req;
  assign err   = req & we;

endmodule
