// rtl/periph/uart.sv
// 8N1 UART: baud generator, TX shifter, centre-sampling RX, 8-deep RX FIFO,
// loopback mode. Register map: docs/memory-map.md.
// Peripherals are word-access only (use 32-bit loads/stores from firmware).
module uart
  import soc_pkg::*;
#(
  parameter int unsigned CLK_HZ        = CLK_HZ_DEFAULT,
  parameter int unsigned RX_FIFO_DEPTH = 8   // must be a power of two
) (
  input  logic        clk,
  input  logic        rst_n,

  input  logic        req,
  input  logic        we,
  input  logic [31:0] addr,
  input  logic [31:0] wdata,
  output logic [31:0] rdata,
  output logic        ready,
  output logic        err,

  input  logic        rxd,
  output logic        txd,
  output logic        irq
);

  localparam logic [15:0] BAUD_RESET = 16'(CLK_HZ / 115200);
  localparam int          PTR_W      = $clog2(RX_FIFO_DEPTH);

  // ---------------- Registers ----------------
  logic        rx_irq_en, tx_irq_en, loopback, rx_overrun;
  logic [15:0] baud_div;

  wire  [2:0]  reg_idx = addr[4:2];
  wire         wr      = req && we;
  wire         rd      = req && !we;
  wire  [15:0] bit_cycles = (baud_div == 16'd0) ? 16'd1 : baud_div;

  assign ready = req;
  assign err   = 1'b0;

  // ---------------- TX ----------------
  logic [9:0]  tx_shift;
  logic [3:0]  tx_bits;
  logic [15:0] tx_cnt;

  wire tx_busy  = (tx_bits != 4'd0);
  wire tx_ready = !tx_busy;
  wire tx_start = wr && (reg_idx == 3'd0) && tx_ready;
  wire tx_line  = tx_busy ? tx_shift[0] : 1'b1;

  assign txd = tx_line;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      tx_shift <= 10'h3FF;
      tx_bits  <= 4'd0;
      tx_cnt   <= 16'd0;
    end else if (tx_start) begin
      tx_shift <= {1'b1, wdata[7:0], 1'b0};  // stop, data, start
      tx_bits  <= 4'd10;
      tx_cnt   <= bit_cycles - 16'd1;
    end else if (tx_busy) begin
      if (tx_cnt == 16'd0) begin
        tx_shift <= {1'b1, tx_shift[9:1]};
        tx_bits  <= tx_bits - 4'd1;
        tx_cnt   <= bit_cycles - 16'd1;
      end else begin
        tx_cnt <= tx_cnt - 16'd1;
      end
    end
  end

  // ---------------- RX ----------------
  typedef enum logic [1:0] {RX_IDLE, RX_START, RX_DATA, RX_STOP} rx_state_t;
  rx_state_t   rx_state;
  logic [15:0] rx_cnt;
  logic [2:0]  rx_bit;
  logic [7:0]  rx_shift, rx_byte;
  logic        rx_s1, rx_s2, rx_push;

  wire rx_line = loopback ? tx_line : rxd;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rx_s1    <= 1'b1;
      rx_s2    <= 1'b1;
      rx_state <= RX_IDLE;
      rx_cnt   <= 16'd0;
      rx_bit   <= 3'd0;
      rx_shift <= 8'd0;
      rx_byte  <= 8'd0;
      rx_push  <= 1'b0;
    end else begin
      rx_s1   <= rx_line;
      rx_s2   <= rx_s1;
      rx_push <= 1'b0;

      case (rx_state)
        RX_IDLE: begin
          if (!rx_s2) begin
            rx_cnt   <= bit_cycles >> 1;   // wait to the middle of the start bit
            rx_state <= RX_START;
          end
        end
        RX_START: begin
          if (rx_cnt == 16'd0) begin
            if (!rx_s2) begin
              rx_cnt   <= bit_cycles - 16'd1;
              rx_bit   <= 3'd0;
              rx_state <= RX_DATA;
            end else begin
              rx_state <= RX_IDLE;         // glitch, not a real start bit
            end
          end else rx_cnt <= rx_cnt - 16'd1;
        end
        RX_DATA: begin
          if (rx_cnt == 16'd0) begin
            rx_shift <= {rx_s2, rx_shift[7:1]};
            rx_cnt   <= bit_cycles - 16'd1;
            rx_bit   <= rx_bit + 3'd1;
            if (rx_bit == 3'd7) rx_state <= RX_STOP;
          end else rx_cnt <= rx_cnt - 16'd1;
        end
        RX_STOP: begin
          if (rx_cnt == 16'd0) begin
            if (rx_s2) begin               // valid stop bit
              rx_push <= 1'b1;
              rx_byte <= rx_shift;
            end
            rx_state <= RX_IDLE;
          end else rx_cnt <= rx_cnt - 16'd1;
        end
        default: rx_state <= RX_IDLE;
      endcase
    end
  end

  // ---------------- RX FIFO + registers ----------------
  logic [7:0]       fifo [RX_FIFO_DEPTH];
  logic [PTR_W-1:0] wr_ptr, rd_ptr;
  logic [PTR_W:0]   count;

  wire fifo_empty = (count == '0);
  wire fifo_full  = (count == (PTR_W+1)'(RX_FIFO_DEPTH));
  wire rx_valid   = !fifo_empty;
  wire pop_ok     = rd && (reg_idx == 3'd1) && !fifo_empty;
  wire push_ok    = rx_push && !fifo_full;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rx_irq_en  <= 1'b0;
      tx_irq_en  <= 1'b0;
      loopback   <= 1'b0;
      baud_div   <= BAUD_RESET;
      rx_overrun <= 1'b0;
      wr_ptr     <= '0;
      rd_ptr     <= '0;
      count      <= '0;
    end else begin
      if (wr) begin
        case (reg_idx)
          3'd2: if (wdata[2]) rx_overrun <= 1'b0;   // W1C
          3'd3: begin
            rx_irq_en <= wdata[0];
            tx_irq_en <= wdata[1];
            loopback  <= wdata[2];
          end
          3'd4: baud_div <= wdata[15:0];
          default: ;
        endcase
      end

      if (rx_push) begin
        if (fifo_full) rx_overrun <= 1'b1;
        else begin
          fifo[wr_ptr] <= rx_byte;
          wr_ptr       <= wr_ptr + 1'b1;
        end
      end
      if (pop_ok) rd_ptr <= rd_ptr + 1'b1;

      case ({push_ok, pop_ok})
        2'b10:   count <= count + 1'b1;
        2'b01:   count <= count - 1'b1;
        default: ;
      endcase
    end
  end

  always_comb begin
    rdata = 32'b0;
    case (reg_idx)
      3'd1:    rdata = {24'b0, fifo_empty ? 8'h00 : fifo[rd_ptr]};
      3'd2:    rdata = {29'b0, rx_overrun, rx_valid, tx_ready};
      3'd3:    rdata = {29'b0, loopback, tx_irq_en, rx_irq_en};
      3'd4:    rdata = {16'b0, baud_div};
      default: rdata = 32'b0;
    endcase
  end

  assign irq = (rx_irq_en && rx_valid) || (tx_irq_en && tx_ready);

  `ifdef SIM_CONSOLE
  // Simulation console: show every accepted TX byte (not in loopback mode).
  always_ff @(posedge clk) begin
    if (tx_start && !loopback) $write("%c", wdata[7:0]);
  end
`endif

endmodule
