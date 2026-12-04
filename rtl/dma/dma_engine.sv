// rtl/dma/dma_engine.sv
// Word-granular memory-to-memory DMA. Bus master goes through the IOMMU.
// Per word: READ (src) -> WRITE (dst). Supports fixed src/dst addresses for
// FIFO-style peripherals. Register map: docs/memory-map.md.
//
// ABORT takes effect at the next word boundary (a started bus access is
// never dropped), so it cannot desync the IOMMU/bus.
module dma_engine
  import soc_pkg::*;
(
  input  logic        clk,
  input  logic        rst_n,

  // register slave
  input  logic        req,
  input  logic        we,
  input  logic [31:0] addr,
  input  logic [31:0] wdata,
  output logic [31:0] rdata,
  output logic        ready,
  output logic        err,

  // bus master (to IOMMU)
  output logic        m_req,
  output logic        m_we,
  output logic [31:0] m_addr,
  output logic [31:0] m_wdata,
  output logic [3:0]  m_wstrb,
  input  logic [31:0] m_rdata,
  input  logic        m_ready,
  input  logic        m_err,
  input  logic        m_xfault,

  output logic        irq_done,
  output logic        irq_err
);

  typedef enum logic [1:0] {D_IDLE, D_READ, D_WRITE} dstate_t;
  dstate_t state;

  logic        irq_en, src_fixed, dst_fixed, done, error, abort_q;
  logic [3:0]  err_code;
  logic [31:0] src, dst, len, cur_src, cur_dst, remain, data_q;

  wire [2:0] reg_idx = addr[4:2];
  wire       wr      = req && we;
  wire       busy    = (state != D_IDLE);
  wire       len_ok  = (len != 32'b0) && (len[1:0] == 2'b00) &&
                       (src[1:0] == 2'b00) && (dst[1:0] == 2'b00);

  assign ready    = req;
  assign err      = 1'b0;
  assign irq_done = done  && irq_en;
  assign irq_err  = error && irq_en;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state     <= D_IDLE;
      irq_en    <= 1'b0;
      src_fixed <= 1'b0;
      dst_fixed <= 1'b0;
      done      <= 1'b0;
      error     <= 1'b0;
      abort_q   <= 1'b0;
      err_code  <= DMA_ERR_NONE;
      src       <= 32'b0;
      dst       <= 32'b0;
      len       <= 32'b0;
      cur_src   <= 32'b0;
      cur_dst   <= 32'b0;
      remain    <= 32'b0;
      data_q    <= 32'b0;
    end else begin
      // ---------------- register writes ----------------
      if (wr) begin
        case (reg_idx)
          3'd0: begin
            irq_en <= wdata[1];
            if (!busy) begin
              src_fixed <= wdata[2];
              dst_fixed <= wdata[3];
              if (wdata[0]) begin
                done     <= 1'b0;
                error    <= 1'b0;
                err_code <= DMA_ERR_NONE;
                if (len_ok) begin
                  cur_src <= src;
                  cur_dst <= dst;
                  remain  <= len;
                  state   <= D_READ;
                end else begin
                  error    <= 1'b1;
                  err_code <= DMA_ERR_BAD_LEN;
                end
              end
            end else if (wdata[4]) begin
              abort_q <= 1'b1;
            end
          end
          3'd1: begin
            if (wdata[1]) done <= 1'b0;
            if (wdata[2]) begin error <= 1'b0; err_code <= DMA_ERR_NONE; end
          end
          3'd2: if (!busy) src <= wdata;
          3'd3: if (!busy) dst <= wdata;
          3'd4: if (!busy) len <= wdata;
          default: ;
        endcase
      end

      // ---------------- transfer FSM ----------------
      case (state)
        D_READ: if (m_ready) begin
          if (m_err) begin
            error    <= 1'b1;
            err_code <= m_xfault ? DMA_ERR_SRC_FAULT : DMA_ERR_BUS;
            abort_q  <= 1'b0;
            state    <= D_IDLE;
          end else if (abort_q) begin
            abort_q  <= 1'b0;
            state    <= D_IDLE;
          end else begin
            data_q   <= m_rdata;
            state    <= D_WRITE;
          end
        end

        D_WRITE: if (m_ready) begin
          if (m_err) begin
            error    <= 1'b1;
            err_code <= m_xfault ? DMA_ERR_DST_FAULT : DMA_ERR_BUS;
            abort_q  <= 1'b0;
            state    <= D_IDLE;
          end else begin
            remain <= remain - 32'd4;
            if (!src_fixed) cur_src <= cur_src + 32'd4;
            if (!dst_fixed) cur_dst <= cur_dst + 32'd4;
            if (remain == 32'd4) begin
              done    <= 1'b1;
              abort_q <= 1'b0;
              state   <= D_IDLE;
            end else if (abort_q) begin
              abort_q <= 1'b0;
              state   <= D_IDLE;
            end else begin
              state   <= D_READ;
            end
          end
        end

        default: ;
      endcase
    end
  end

  // ---------------- master port ----------------
  always_comb begin
    m_req   = 1'b0;
    m_we    = 1'b0;
    m_addr  = cur_src;
    m_wdata = data_q;
    m_wstrb = 4'b0000;
    case (state)
      D_READ:  begin m_req = 1'b1; m_we = 1'b0; m_addr = cur_src; end
      D_WRITE: begin m_req = 1'b1; m_we = 1'b1; m_addr = cur_dst; m_wstrb = 4'b1111; end
      default: ;
    endcase
  end

  // ---------------- register read ----------------
  always_comb begin
    case (reg_idx)
      3'd0:    rdata = {28'b0, dst_fixed, src_fixed, irq_en, 1'b0};
      3'd1:    rdata = {20'b0, err_code, 5'b0, error, done, busy};
      3'd2:    rdata = src;
      3'd3:    rdata = dst;
      3'd4:    rdata = len;
      3'd5:    rdata = remain;
      default: rdata = 32'b0;
    endcase
  end

endmodule
