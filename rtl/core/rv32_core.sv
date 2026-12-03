// rtl/core/rv32_core.sv
// RV32I + Zicsr, M-mode only, multi-cycle (FETCH -> EXEC -> [MEM]).
// Single sbus master port shared by instruction fetch and data access.
module rv32_core
  import soc_pkg::*;
  import rv32_pkg::*;
#(
  parameter logic [31:0] RESET_PC = BOOTROM_BASE
) (
  input  logic        clk,
  input  logic        rst_n,

  // sbus master
  output logic        bus_req,
  output logic        bus_we,
  output logic [31:0] bus_addr,
  output logic [31:0] bus_wdata,
  output logic [3:0]  bus_wstrb,
  input  logic [31:0] bus_rdata,
  input  logic        bus_ready,
  input  logic        bus_err,

  // interrupts
  input  logic        irq_ext,
  input  logic        irq_timer,
  input  logic        irq_sw,

  // retire trace (for testbenches)
  output logic        trace_valid,
  output logic [31:0] trace_pc,
  output logic [31:0] trace_insn
);

  typedef enum logic [1:0] {ST_FETCH, ST_EXEC, ST_MEM} state_t;
  state_t state;

  logic [31:0] pc, ir;

  // ---------------- Decode ----------------
  wire [6:0]  opcode = ir[6:0];
  wire [4:0]  rd     = ir[11:7];
  wire [2:0]  funct3 = ir[14:12];
  wire [4:0]  rs1    = ir[19:15];
  wire [4:0]  rs2    = ir[24:20];
  wire [6:0]  funct7 = ir[31:25];

  wire [31:0] imm_i = {{20{ir[31]}}, ir[31:20]};
  wire [31:0] imm_s = {{20{ir[31]}}, ir[31:25], ir[11:7]};
  wire [31:0] imm_b = {{19{ir[31]}}, ir[31], ir[7], ir[30:25], ir[11:8], 1'b0};
  wire [31:0] imm_u = {ir[31:12], 12'b0};
  wire [31:0] imm_j = {{11{ir[31]}}, ir[31], ir[19:12], ir[20], ir[30:21], 1'b0};

  // ---------------- Register file ----------------
  logic [31:0] rs1_val, rs2_val;
  logic        rf_we;
  logic [31:0] rf_wdata;

  rv32_regfile u_rf (
    .clk    (clk),
    .raddr1 (rs1),
    .raddr2 (rs2),
    .rdata1 (rs1_val),
    .rdata2 (rs2_val),
    .we     (rf_we),
    .waddr  (rd),
    .wdata  (rf_wdata)
  );

  // ---------------- ALU ----------------
  wire        is_op_reg = (opcode == OP_REG);
  logic [31:0] alu_y;

  rv32_alu u_alu (
    .a      (rs1_val),
    .b      (is_op_reg ? rs2_val : imm_i),
    .funct3 (funct3),
    .sub    (is_op_reg & ir[30]),
    .sra    (ir[30]),
    .y      (alu_y)
  );

  // ---------------- Branch compare ----------------
  logic br_taken;
  wire  br_valid = (funct3 != 3'b010) && (funct3 != 3'b011);

  always_comb begin
    case (funct3)
      3'b000:  br_taken = (rs1_val == rs2_val);
      3'b001:  br_taken = (rs1_val != rs2_val);
      3'b100:  br_taken = ($signed(rs1_val) <  $signed(rs2_val));
      3'b101:  br_taken = ($signed(rs1_val) >= $signed(rs2_val));
      3'b110:  br_taken = (rs1_val <  rs2_val);
      3'b111:  br_taken = (rs1_val >= rs2_val);
      default: br_taken = 1'b0;
    endcase
  end

  // ---------------- Load / store helpers ----------------
  wire        is_store  = (opcode == OP_STORE);
  wire [31:0] eff_addr  = rs1_val + (is_store ? imm_s : imm_i);
  wire        misaligned = ((funct3[1:0] == 2'b01) &&  eff_addr[0]) ||
                           ((funct3[1:0] == 2'b10) && (|eff_addr[1:0]));

  wire [31:0] rdata_sh = bus_rdata >> {eff_addr[1:0], 3'b000};
  logic [31:0] load_data;
  always_comb begin
    case (funct3)
      3'b000:  load_data = {{24{rdata_sh[7]}},  rdata_sh[7:0]};
      3'b001:  load_data = {{16{rdata_sh[15]}}, rdata_sh[15:0]};
      3'b100:  load_data = {24'b0, rdata_sh[7:0]};
      3'b101:  load_data = {16'b0, rdata_sh[15:0]};
      default: load_data = rdata_sh;
    endcase
  end

  logic [31:0] st_data;
  logic [3:0]  st_strb;
  always_comb begin
    case (funct3[1:0])
      2'b00:   begin st_data = {4{rs2_val[7:0]}};  st_strb = 4'b0001 << eff_addr[1:0]; end
      2'b01:   begin st_data = {2{rs2_val[15:0]}}; st_strb = 4'b0011 << {eff_addr[1], 1'b0}; end
      default: begin st_data = rs2_val;            st_strb = 4'b1111; end
    endcase
  end

  // ---------------- CSR interface ----------------
  wire is_system = (opcode == OP_SYSTEM);
  wire is_csr_op = is_system && (funct3 != 3'b000) && (funct3 != 3'b100);
  wire [31:0] csr_src = funct3[2] ? {27'b0, rs1} : rs1_val;

  logic [31:0] csr_rdata, csr_wdata;
  logic        csr_illegal;
  logic [31:0] mtvec_o, mepc_o;
  logic        irq_take;
  logic [31:0] irq_cause;
  logic        trap_valid, mret_valid, retire;
  logic [31:0] trap_cause, trap_tval;

  always_comb begin
    case (funct3[1:0])
      2'b01:   csr_wdata = csr_src;
      2'b10:   csr_wdata = csr_rdata | csr_src;
      default: csr_wdata = csr_rdata & ~csr_src;
    endcase
  end

  // CSRRW always writes; CSRRS/CSRRC only when rs1 field != 0.
  wire csr_wr_req = (state == ST_EXEC) && is_csr_op &&
                    ((funct3[1:0] == 2'b01) || (rs1 != 5'd0));

  rv32_csr u_csr (
    .clk           (clk),
    .rst_n         (rst_n),
    .csr_addr      (ir[31:20]),
    .csr_wr_req    (csr_wr_req),
    .csr_wdata     (csr_wdata),
    .csr_rdata     (csr_rdata),
    .csr_illegal   (csr_illegal),
    .trap_valid    (trap_valid),
    .trap_epc      (pc),
    .trap_cause    (trap_cause),
    .trap_tval     (trap_tval),
    .mret_valid    (mret_valid),
    .instret_pulse (retire),
    .irq_ext       (irq_ext),
    .irq_timer     (irq_timer),
    .irq_sw        (irq_sw),
    .mtvec_o       (mtvec_o),
    .mepc_o        (mepc_o),
    .irq_take      (irq_take),
    .irq_cause     (irq_cause)
  );

  // ---------------- Execute (combinational) ----------------
  logic        exec_illegal, exec_trap, exec_rd_we, exec_go_mem, exec_mret;
  logic [31:0] exec_cause, exec_tval, exec_rd_data, exec_next_pc;

  always_comb begin
    exec_illegal = 1'b0;
    exec_trap    = 1'b0;
    exec_cause   = 32'b0;
    exec_tval    = 32'b0;
    exec_rd_we   = 1'b0;
    exec_rd_data = alu_y;
    exec_next_pc = pc + 32'd4;
    exec_go_mem  = 1'b0;
    exec_mret    = 1'b0;

    case (opcode)
      OP_LUI: begin
        exec_rd_we   = 1'b1;
        exec_rd_data = imm_u;
      end

      OP_AUIPC: begin
        exec_rd_we   = 1'b1;
        exec_rd_data = pc + imm_u;
      end

      OP_JAL: begin
        exec_rd_we   = 1'b1;
        exec_rd_data = pc + 32'd4;
        exec_next_pc = pc + imm_j;
      end

      OP_JALR: begin
        if (funct3 == 3'b000) begin
          exec_rd_we   = 1'b1;
          exec_rd_data = pc + 32'd4;
          exec_next_pc = (rs1_val + imm_i) & 32'hFFFF_FFFE;
        end else begin
          exec_illegal = 1'b1;
        end
      end

      OP_BRANCH: begin
        if (br_valid) begin
          if (br_taken) exec_next_pc = pc + imm_b;
        end else begin
          exec_illegal = 1'b1;
        end
      end

      OP_LOAD: begin
        if (funct3 == 3'b011 || funct3 == 3'b110 || funct3 == 3'b111) begin
          exec_illegal = 1'b1;
        end else if (misaligned) begin
          exec_trap  = 1'b1;
          exec_cause = CAUSE_LOAD_MISALIGNED;
          exec_tval  = eff_addr;
        end else begin
          exec_go_mem = 1'b1;
        end
      end

      OP_STORE: begin
        if (funct3[2] || (funct3[1:0] == 2'b11)) begin
          exec_illegal = 1'b1;
        end else if (misaligned) begin
          exec_trap  = 1'b1;
          exec_cause = CAUSE_STORE_MISALIGNED;
          exec_tval  = eff_addr;
        end else begin
          exec_go_mem = 1'b1;
        end
      end

      OP_IMM: begin
        exec_rd_we = 1'b1;
        if (funct3 == 3'b001 && funct7 != 7'b0000000) exec_illegal = 1'b1;
        else if (funct3 == 3'b101 && funct7 != 7'b0000000 && funct7 != 7'b0100000)
          exec_illegal = 1'b1;
      end

      OP_REG: begin
        exec_rd_we = 1'b1;
        if (!((funct7 == 7'b0000000) ||
              (funct7 == 7'b0100000 && (funct3 == 3'b000 || funct3 == 3'b101))))
          exec_illegal = 1'b1;
      end

      OP_FENCE: begin
        // FENCE / FENCE.I: no caches or reordering, so a NOP.
      end

      OP_SYSTEM: begin
        if (funct3 == 3'b000) begin
          case (ir[31:20])
            12'h000: begin // ECALL
              if (rs1 == 5'd0 && rd == 5'd0) begin
                exec_trap  = 1'b1;
                exec_cause = CAUSE_ECALL_M;
              end else exec_illegal = 1'b1;
            end
            12'h001: begin // EBREAK
              exec_trap  = 1'b1;
              exec_cause = CAUSE_BREAKPOINT;
              exec_tval  = pc;
            end
            12'h302: begin // MRET
              exec_mret    = 1'b1;
              exec_next_pc = mepc_o;
            end
            12'h105: begin
              // WFI: treated as NOP
            end
            default: exec_illegal = 1'b1;
          endcase
        end else if (funct3 == 3'b100) begin
          exec_illegal = 1'b1;
        end else begin
          exec_rd_we   = 1'b1;
          exec_rd_data = csr_rdata;
          if (csr_illegal) exec_illegal = 1'b1;
        end
      end

      default: exec_illegal = 1'b1;
    endcase

    if (exec_illegal) begin
      exec_trap    = 1'b1;
      exec_cause   = CAUSE_ILLEGAL;
      exec_tval    = ir;
      exec_rd_we   = 1'b0;
      exec_go_mem  = 1'b0;
      exec_mret    = 1'b0;
    end else if (!exec_trap && (exec_next_pc[1:0] != 2'b00)) begin
      exec_trap    = 1'b1;
      exec_cause   = CAUSE_INSN_MISALIGNED;
      exec_tval    = exec_next_pc;
      exec_mret    = 1'b0;
    end
  end

  // ---------------- Trap arbitration ----------------
  always_comb begin
    trap_valid = 1'b0;
    trap_cause = 32'b0;
    trap_tval  = 32'b0;
    case (state)
      ST_FETCH: begin
        if (irq_take) begin
          trap_valid = 1'b1;
          trap_cause = irq_cause;
        end else if (bus_ready && bus_err) begin
          trap_valid = 1'b1;
          trap_cause = CAUSE_INSN_ACCESS;
          trap_tval  = pc;
        end
      end
      ST_EXEC: begin
        trap_valid = exec_trap;
        trap_cause = exec_cause;
        trap_tval  = exec_tval;
      end
      ST_MEM: begin
        if (bus_ready && bus_err) begin
          trap_valid = 1'b1;
          trap_cause = is_store ? CAUSE_STORE_ACCESS : CAUSE_LOAD_ACCESS;
          trap_tval  = eff_addr;
        end
      end
      default: ;
    endcase
  end

  assign mret_valid = (state == ST_EXEC) && exec_mret && !exec_trap;

  logic [31:0] trap_vec;
  always_comb begin
    trap_vec = {mtvec_o[31:2], 2'b00};
    if (mtvec_o[0] && trap_cause[31])
      trap_vec = trap_vec + {25'b0, trap_cause[4:0], 2'b00};
  end

  // ---------------- Register write-back ----------------
  always_comb begin
    rf_we    = 1'b0;
    rf_wdata = exec_rd_data;
    if (state == ST_EXEC) begin
      rf_we    = exec_rd_we && !exec_trap;
      rf_wdata = exec_rd_data;
    end else if (state == ST_MEM) begin
      rf_we    = bus_ready && !bus_err && !is_store;
      rf_wdata = load_data;
    end
  end

  // ---------------- Bus request ----------------
  always_comb begin
    bus_req   = 1'b0;
    bus_we    = 1'b0;
    bus_addr  = pc;
    bus_wdata = 32'b0;
    bus_wstrb = 4'b0000;
    case (state)
      ST_FETCH: begin
        bus_req  = !irq_take;
        bus_addr = pc;
      end
      ST_MEM: begin
        bus_req   = 1'b1;
        bus_we    = is_store;
        bus_addr  = eff_addr;
        bus_wdata = st_data;
        bus_wstrb = is_store ? st_strb : 4'b0000;
      end
      default: ;
    endcase
  end

  // ---------------- Retire trace ----------------
  assign retire = ((state == ST_EXEC) && !exec_trap && !exec_go_mem) ||
                  ((state == ST_MEM)  && bus_ready && !bus_err);
  assign trace_valid = retire;
  assign trace_pc    = pc;
  assign trace_insn  = ir;

  // ---------------- Sequencer ----------------
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state <= ST_FETCH;
      pc    <= RESET_PC;
      ir    <= 32'h0000_0013; // NOP
    end else begin
      case (state)
        ST_FETCH: begin
          if (trap_valid) begin
            pc <= trap_vec;               // interrupt or instruction access fault
          end else if (bus_ready) begin
            ir    <= bus_rdata;
            state <= ST_EXEC;
          end
        end

        ST_EXEC: begin
          if (trap_valid) begin
            pc    <= trap_vec;
            state <= ST_FETCH;
          end else if (exec_go_mem) begin
            state <= ST_MEM;
          end else begin
            pc    <= exec_next_pc;
            state <= ST_FETCH;
          end
        end

        ST_MEM: begin
          if (bus_ready) begin
            pc    <= trap_valid ? trap_vec : (pc + 32'd4);
            state <= ST_FETCH;
          end
        end

        default: state <= ST_FETCH;
      endcase
    end
  end

endmodule
