// tb/sv/sbus_mem_model.sv
// Behavioural sbus slave for the benches: random 1..MAX_LAT+1 cycle latency,
// byte strobes, bus error beyond the end of the array. `mem` is the backdoor.
module sbus_mem_model #(
  parameter int WORDS   = 16384,
  parameter int MAX_LAT = 3
) (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        req,
  input  logic        we,
  input  logic [31:0] addr,
  input  logic [31:0] wdata,
  input  logic [3:0]  wstrb,
  output logic [31:0] rdata,
  output logic        ready,
  output logic        err
);

  logic [31:0] mem [WORDS];
  logic        serving;
  int          cnt;

  initial begin
    for (int i = 0; i < WORDS; i++) mem[i] = 32'b0;
  end

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      serving <= 1'b0;
      cnt     <= 0;
      ready   <= 1'b0;
      err     <= 1'b0;
      rdata   <= 32'b0;
    end else begin
      ready <= 1'b0;
      err   <= 1'b0;
      if (req && !ready) begin
        if (!serving) begin
          serving <= 1'b1;
          cnt     <= (MAX_LAT > 0) ? int'($urandom_range(0, MAX_LAT)) : 0;
        end else if (cnt == 0) begin
          serving <= 1'b0;
          ready   <= 1'b1;
          if (addr[31:2] >= WORDS) begin
            err   <= 1'b1;
            rdata <= 32'b0;
          end else begin
            rdata <= mem[addr[31:2]];
            if (we) begin
              for (int i = 0; i < 4; i++)
                if (wstrb[i]) mem[addr[31:2]][8*i +: 8] <= wdata[8*i +: 8];
            end
          end
        end else begin
          cnt <= cnt - 1;
        end
      end
    end
  end

endmodule
