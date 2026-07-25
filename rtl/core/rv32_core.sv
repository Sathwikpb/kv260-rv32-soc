// =============================================================================
// rv32_core.sv — 5-stage pipelined RV32IM CPU core
//
//     IF -> ID -> EX -> MEM -> WB      (single issue, in-order)
//
// PIPELINE TIMING MODEL (synchronous-read memories, Xilinx BRAM style):
//   * Instruction fetch: pc_reg drives imem_addr during cycle N; the memory
//     registers the read, so imem_rdata is valid during cycle N+1. There is
//     NO separate instruction pipeline register: the BRAM output register
//     *is* the IF/ID instruction register. The ID stage decodes imem_rdata
//     combinationally. A skid register (hold_*) captures imem_rdata whenever
//     the pipeline stalls so the instruction in ID is not lost.
//   * Data memory: the EX stage drives dmem_addr/wdata/wstrb/req during
//     cycle N; dmem_rdata is valid during cycle N+1 when the instruction is
//     in its MEM stage. Because memory side effects happen in EX — the same
//     stage where branches/jumps/traps resolve — no wrong-path load or store
//     ever reaches the memory bus.
//
// CONTROL FLOW:
//   * Predict not-taken (PC += 4). JAL/JALR/branches resolve in EX.
//   * A taken redirect flushes the instruction in ID (bubble into ID/EX) and
//     the in-flight fetch arriving next cycle (f_valid <= 0): 2-cycle penalty.
//   * ecall/ebreak/illegal trap to mtvec in EX (mepc = trapping PC); mret
//     jumps to mepc in EX. Both flush the two younger instructions exactly
//     like a taken branch; older instructions in MEM/WB retire normally.
//
// HAZARDS:
//   * Forwarding: EX/MEM -> EX and MEM/WB -> EX on both ALU operands
//     (EX/MEM has priority). Store data uses the same rs2 forwarding path.
//   * Load-use: exactly 1 stall cycle (bubble into EX), then MEM/WB -> EX
//     forwarding covers the dependent instruction.
//   * DIV/DIVU/REM/REMU: the iterative divider holds EX for ~34 cycles;
//     IF/ID/EX freeze and bubbles drain downstream.
//   * The register file writes in WB and reads in ID with a same-cycle
//     write-through bypass, so WB/ID overlap needs no stall.
//   * x0: decoder/forwards never treat x0 as a producer; regfile ignores
//     writes to x0.
// =============================================================================
module rv32_core (
  input  wire        clk,
  input  wire        resetn,
  output wire [31:0] imem_addr,
  input  wire [31:0] imem_rdata,
  output wire [31:0] dmem_addr,
  output wire [31:0] dmem_wdata,
  output wire [3:0]  dmem_wstrb,
  output wire        dmem_req,
  input  wire [31:0] dmem_rdata,
  output wire        trap_taken
);

  // ------------------------------------------------------------------
  // Encodings
  // ------------------------------------------------------------------
  localparam [3:0] ALU_ADD  = 4'd0;
  localparam [3:0] ALU_SUB  = 4'd1;
  localparam [3:0] ALU_SLL  = 4'd2;
  localparam [3:0] ALU_SLT  = 4'd3;
  localparam [3:0] ALU_SLTU = 4'd4;
  localparam [3:0] ALU_XOR  = 4'd5;
  localparam [3:0] ALU_SRL  = 4'd6;
  localparam [3:0] ALU_SRA  = 4'd7;
  localparam [3:0] ALU_OR   = 4'd8;
  localparam [3:0] ALU_AND  = 4'd9;

  localparam [1:0] A_RS1 = 2'd0;   // ALU operand A = (forwarded) rs1
  localparam [1:0] A_PC  = 2'd1;   // ALU operand A = PC (AUIPC)
  localparam [1:0] A_ZERO= 2'd2;   // ALU operand A = 0  (LUI: 0 + imm)

  localparam [6:0] OP_LUI     = 7'b0110111;
  localparam [6:0] OP_AUIPC   = 7'b0010111;
  localparam [6:0] OP_JAL     = 7'b1101111;
  localparam [6:0] OP_JALR    = 7'b1100111;
  localparam [6:0] OP_BRANCH  = 7'b1100011;
  localparam [6:0] OP_LOAD    = 7'b0000011;
  localparam [6:0] OP_STORE   = 7'b0100011;
  localparam [6:0] OP_OPIMM   = 7'b0010011;
  localparam [6:0] OP_OP      = 7'b0110011;
  localparam [6:0] OP_MISCMEM = 7'b0001111;
  localparam [6:0] OP_SYSTEM  = 7'b1110011;

  // ==================================================================
  // IF — instruction fetch
  //   pc_reg -> imem_addr (cycle N); imem_rdata valid cycle N+1.
  //   f_valid tracks whether the instruction on imem_rdata this cycle
  //   belongs to the committed path (killed for one cycle after any
  //   redirect: the fetch issued before the redirect was wrong-path).
  // ==================================================================
  logic [31:0] pc_reg;
  logic [31:0] if_id_pc;     // PC aligned with the instruction on imem_rdata
  logic        f_valid;

  // Skid register: holds the ID-stage instruction across stalls (the BRAM
  // output cannot be "held", so we capture it on the first stall cycle).
  logic        hold_valid;
  logic [31:0] hold_instr;
  logic [31:0] hold_pc;

  assign imem_addr = pc_reg;

  // ==================================================================
  // ID — decode + register read (combinational from imem_rdata / hold)
  // ==================================================================
  wire [31:0] id_instr = hold_valid ? hold_instr : imem_rdata;
  wire [31:0] id_pc    = hold_valid ? hold_pc    : if_id_pc;
  wire        id_valid = f_valid;   // f_valid is itself held across stalls

  wire [6:0] id_opcode = id_instr[6:0];
  wire [2:0] id_funct3 = id_instr[14:12];
  wire [6:0] id_funct7 = id_instr[31:25];
  wire [4:0] id_rs1    = id_instr[19:15];
  wire [4:0] id_rs2    = id_instr[24:20];
  wire [4:0] id_rd     = id_instr[11:7];
  wire [11:0] id_imm12 = id_instr[31:20];

  // Immediate formats
  wire [31:0] imm_i = {{20{id_instr[31]}}, id_instr[31:20]};
  wire [31:0] imm_s = {{20{id_instr[31]}}, id_instr[31:25], id_instr[11:7]};
  wire [31:0] imm_b = {{19{id_instr[31]}}, id_instr[31], id_instr[7],
                       id_instr[30:25], id_instr[11:8], 1'b0};
  wire [31:0] imm_u = {id_instr[31:12], 12'd0};
  wire [31:0] imm_j = {{11{id_instr[31]}}, id_instr[31], id_instr[19:12],
                       id_instr[20], id_instr[30:21], 1'b0};

  // --- decoder ------------------------------------------------------
  logic        dec_reg_write, dec_mem_read, dec_mem_write;
  logic        dec_is_branch, dec_is_jal, dec_is_jalr;
  logic        dec_is_mul, dec_is_div, dec_is_csr;
  logic        dec_ecall, dec_ebreak, dec_mret, dec_illegal;
  logic        dec_uses_rs1, dec_uses_rs2, dec_b_imm;
  logic [1:0]  dec_a_sel;
  logic [3:0]  dec_alu_op;
  logic [31:0] dec_imm;

  // Legal implemented CSR addresses (mirrors included)
  wire id_csr_known =
      (id_imm12 == 12'h300) || (id_imm12 == 12'h305) ||
      (id_imm12 == 12'h341) || (id_imm12 == 12'h342) ||
      (id_imm12 == 12'hB00) || (id_imm12 == 12'hB02) ||
      (id_imm12 == 12'hB80) || (id_imm12 == 12'hB82) ||
      (id_imm12 == 12'hC00) || (id_imm12 == 12'hC02) ||
      (id_imm12 == 12'hC80) || (id_imm12 == 12'hC82);
  // Read-only CSRs: counters' high halves + user mirrors
  wire id_csr_ro =
      (id_imm12 == 12'hB80) || (id_imm12 == 12'hB82) ||
      (id_imm12 == 12'hC00) || (id_imm12 == 12'hC02) ||
      (id_imm12 == 12'hC80) || (id_imm12 == 12'hC82);
  // A CSR op attempts a write if CSRRW/I, or CSRRS/C with non-zero source
  wire id_csr_will_write = (id_funct3[1:0] == 2'b01) || (id_rs1 != 5'd0);

  always_comb begin
    // defaults: a harmless NOP
    dec_reg_write = 1'b0;
    dec_mem_read  = 1'b0;
    dec_mem_write = 1'b0;
    dec_is_branch = 1'b0;
    dec_is_jal    = 1'b0;
    dec_is_jalr   = 1'b0;
    dec_is_mul    = 1'b0;
    dec_is_div    = 1'b0;
    dec_is_csr    = 1'b0;
    dec_ecall     = 1'b0;
    dec_ebreak    = 1'b0;
    dec_mret      = 1'b0;
    dec_illegal   = 1'b0;
    dec_uses_rs1  = 1'b0;
    dec_uses_rs2  = 1'b0;
    dec_b_imm     = 1'b0;
    dec_a_sel     = A_RS1;
    dec_alu_op    = ALU_ADD;
    dec_imm       = imm_i;

    case (id_opcode)
      OP_LUI: begin
        dec_reg_write = 1'b1;
        dec_a_sel     = A_ZERO;
        dec_b_imm     = 1'b1;
        dec_alu_op    = ALU_ADD;
        dec_imm       = imm_u;
      end

      OP_AUIPC: begin
        dec_reg_write = 1'b1;
        dec_a_sel     = A_PC;
        dec_b_imm     = 1'b1;
        dec_alu_op    = ALU_ADD;
        dec_imm       = imm_u;
      end

      OP_JAL: begin
        dec_reg_write = 1'b1;      // rd = PC+4
        dec_is_jal    = 1'b1;
        dec_imm       = imm_j;
      end

      OP_JALR: begin
        if (id_funct3 == 3'b000) begin
          dec_reg_write = 1'b1;    // rd = PC+4
          dec_is_jalr   = 1'b1;
          dec_uses_rs1  = 1'b1;
          dec_imm       = imm_i;
        end else dec_illegal = 1'b1;
      end

      OP_BRANCH: begin
        dec_is_branch = 1'b1;
        dec_uses_rs1  = 1'b1;
        dec_uses_rs2  = 1'b1;
        dec_imm       = imm_b;
        case (id_funct3)
          3'b000, 3'b001, 3'b100, 3'b101, 3'b110, 3'b111: ;
          default: dec_illegal = 1'b1;
        endcase
      end

      OP_LOAD: begin
        dec_uses_rs1 = 1'b1;
        dec_b_imm    = 1'b1;
        dec_alu_op   = ALU_ADD;    // address = rs1 + imm
        dec_imm      = imm_i;
        case (id_funct3)
          3'b000, 3'b001, 3'b010, 3'b100, 3'b101: begin
            dec_mem_read  = 1'b1;
            dec_reg_write = 1'b1;
          end
          default: dec_illegal = 1'b1;
        endcase
      end

      OP_STORE: begin
        dec_uses_rs1 = 1'b1;
        dec_uses_rs2 = 1'b1;       // rs2 is the store data
        dec_b_imm    = 1'b1;
        dec_alu_op   = ALU_ADD;    // address = rs1 + imm
        dec_imm      = imm_s;
        case (id_funct3)
          3'b000, 3'b001, 3'b010: dec_mem_write = 1'b1;
          default: dec_illegal = 1'b1;
        endcase
      end

      OP_OPIMM: begin
        dec_reg_write = 1'b1;
        dec_uses_rs1  = 1'b1;
        dec_b_imm     = 1'b1;      // shifts use imm[4:0] via ALU b[4:0]
        dec_imm       = imm_i;
        case (id_funct3)
          3'b000: dec_alu_op = ALU_ADD;                      // ADDI
          3'b001: begin
            if (id_funct7 == 7'b0000000) dec_alu_op = ALU_SLL;  // SLLI
            else dec_illegal = 1'b1;
          end
          3'b010: dec_alu_op = ALU_SLT;                      // SLTI
          3'b011: dec_alu_op = ALU_SLTU;                     // SLTIU
          3'b100: dec_alu_op = ALU_XOR;                      // XORI
          3'b101: begin
            if (id_funct7 == 7'b0000000)      dec_alu_op = ALU_SRL; // SRLI
            else if (id_funct7 == 7'b0100000) dec_alu_op = ALU_SRA; // SRAI
            else dec_illegal = 1'b1;
          end
          3'b110: dec_alu_op = ALU_OR;                       // ORI
          default: dec_alu_op = ALU_AND;                     // ANDI
        endcase
      end

      OP_OP: begin
        dec_uses_rs1 = 1'b1;
        dec_uses_rs2 = 1'b1;
        case (id_funct7)
          7'b0000000: begin
            dec_reg_write = 1'b1;
            case (id_funct3)
              3'b000: dec_alu_op = ALU_ADD;
              3'b001: dec_alu_op = ALU_SLL;
              3'b010: dec_alu_op = ALU_SLT;
              3'b011: dec_alu_op = ALU_SLTU;
              3'b100: dec_alu_op = ALU_XOR;
              3'b101: dec_alu_op = ALU_SRL;
              3'b110: dec_alu_op = ALU_OR;
              default: dec_alu_op = ALU_AND;
            endcase
          end
          7'b0100000: begin
            if (id_funct3 == 3'b000) begin
              dec_reg_write = 1'b1;
              dec_alu_op    = ALU_SUB;                       // SUB
            end else if (id_funct3 == 3'b101) begin
              dec_reg_write = 1'b1;
              dec_alu_op    = ALU_SRA;                       // SRA
            end else dec_illegal = 1'b1;
          end
          7'b0000001: begin                                 // RV32M
            dec_reg_write = 1'b1;
            if (id_funct3[2]) dec_is_div = 1'b1;
            else              dec_is_mul = 1'b1;
          end
          default: dec_illegal = 1'b1;
        endcase
      end

      OP_MISCMEM: ;  // FENCE / FENCE.I: execute as NOP (no fences needed)

      OP_SYSTEM: begin
        if (id_funct3 == 3'b000) begin
          if (id_imm12 == 12'h000)      dec_ecall  = 1'b1;
          else if (id_imm12 == 12'h001) dec_ebreak = 1'b1;
          else if (id_imm12 == 12'h302) dec_mret   = 1'b1;
          else dec_illegal = 1'b1;
        end else if (id_funct3 != 3'b100) begin   // CSRRW/S/C + imm forms
          dec_is_csr    = 1'b1;
          dec_reg_write = 1'b1;                   // rd = old CSR value
          dec_uses_rs1  = ~id_funct3[2];          // reg forms read rs1
          if (!id_csr_known)                       dec_illegal = 1'b1;
          else if (id_csr_ro && id_csr_will_write) dec_illegal = 1'b1;
        end else dec_illegal = 1'b1;
      end

      default: dec_illegal = 1'b1;   // includes all C-extension opcodes
    endcase
  end

  // --- register file (2 async reads in ID, 1 sync write from WB) ------
  wire [31:0] id_rs1_data, id_rs2_data;
  wire        wb_we;
  wire [4:0]  wb_waddr;
  wire [31:0] wb_wdata;

  rv32_regs u_regs (
    .clk    (clk),
    .resetn (resetn),
    .raddr1 (id_rs1),
    .raddr2 (id_rs2),
    .rdata1 (id_rs1_data),
    .rdata2 (id_rs2_data),
    .we     (wb_we),
    .waddr  (wb_waddr),
    .wdata  (wb_wdata)
  );

  // ==================================================================
  // ID/EX pipeline register
  // ==================================================================
  logic        id_ex_valid;
  logic [31:0] id_ex_pc;
  logic [31:0] id_ex_rs1_data, id_ex_rs2_data;
  logic [4:0]  id_ex_rs1_addr, id_ex_rs2_addr, id_ex_rd_addr;
  logic [31:0] id_ex_imm;
  logic [3:0]  id_ex_alu_op;
  logic [1:0]  id_ex_a_sel;
  logic        id_ex_b_imm;
  logic        id_ex_reg_write, id_ex_mem_read, id_ex_mem_write;
  logic [2:0]  id_ex_mem_funct3;
  logic        id_ex_is_branch, id_ex_is_jal, id_ex_is_jalr;
  logic [2:0]  id_ex_br_funct3;
  logic        id_ex_is_mul, id_ex_is_div;
  logic [2:0]  id_ex_md_op;
  logic        id_ex_is_csr;
  logic [2:0]  id_ex_csr_funct3;
  logic [11:0] id_ex_csr_addr;
  logic        id_ex_ecall, id_ex_ebreak, id_ex_mret, id_ex_illegal;

  // ==================================================================
  // EX — execute: forwarding, ALU, mul/div, CSR, branches, dmem drive
  // ==================================================================

  // --- EX/MEM pipeline register (declared here; forwarding uses it) ---
  logic        ex_mem_valid;
  logic        ex_mem_reg_write;
  logic [4:0]  ex_mem_rd_addr;
  logic [31:0] ex_mem_result;
  logic        ex_mem_is_load;
  logic [2:0]  ex_mem_load_funct3;
  logic [1:0]  ex_mem_addr_low;

  // --- MEM/WB pipeline register -------------------------------------
  logic        mem_wb_valid;
  logic        mem_wb_reg_write;
  logic [4:0]  mem_wb_rd_addr;
  logic [31:0] mem_wb_value;

  // --- forwarding unit ----------------------------------------------
  // EX/MEM has priority over MEM/WB (it is the newer value). Loads in
  // EX/MEM cannot forward (data arrives in their MEM stage) — the
  // load-use stall guarantees no consumer is in EX in that cycle.
  logic [31:0] fwd_a, fwd_b;
  always_comb begin
    if (ex_mem_valid && ex_mem_reg_write && !ex_mem_is_load &&
        (ex_mem_rd_addr != 5'd0) && (ex_mem_rd_addr == id_ex_rs1_addr))
      fwd_a = ex_mem_result;
    else if (mem_wb_valid && mem_wb_reg_write &&
             (mem_wb_rd_addr != 5'd0) && (mem_wb_rd_addr == id_ex_rs1_addr))
      fwd_a = mem_wb_value;
    else
      fwd_a = id_ex_rs1_data;

    if (ex_mem_valid && ex_mem_reg_write && !ex_mem_is_load &&
        (ex_mem_rd_addr != 5'd0) && (ex_mem_rd_addr == id_ex_rs2_addr))
      fwd_b = ex_mem_result;
    else if (mem_wb_valid && mem_wb_reg_write &&
             (mem_wb_rd_addr != 5'd0) && (mem_wb_rd_addr == id_ex_rs2_addr))
      fwd_b = mem_wb_value;
    else
      fwd_b = id_ex_rs2_data;
  end

  // --- ALU ------------------------------------------------------------
  wire [31:0] alu_a = (id_ex_a_sel == A_PC)   ? id_ex_pc :
                      (id_ex_a_sel == A_ZERO) ? 32'd0    : fwd_a;
  wire [31:0] alu_b = id_ex_b_imm ? id_ex_imm : fwd_b;
  wire [31:0] alu_y;

  rv32_alu u_alu (
    .a  (alu_a),
    .b  (alu_b),
    .op (id_ex_alu_op),
    .y  (alu_y)
  );

  // --- mul/div unit ---------------------------------------------------
  wire        ex_is_mul = id_ex_valid && id_ex_is_mul;
  wire        ex_is_div = id_ex_valid && id_ex_is_div;
  wire        div_busy, div_done;
  wire [31:0] md_result;

  rv32_muldiv u_muldiv (
    .clk    (clk),
    .resetn (resetn),
    .start  (ex_is_div && !div_busy),   // one pulse; busy blocks re-start
    .op     (id_ex_md_op),
    .a      (fwd_a),
    .b      (fwd_b),
    .busy   (div_busy),
    .result (md_result),
    .done   (div_done)
  );

  // --- CSR file + trap control ----------------------------------------
  wire [31:0] csr_rdata, csr_mtvec, csr_mepc;
  wire        csr_we = id_ex_valid && id_ex_is_csr && !id_ex_illegal &&
                       ((id_ex_csr_funct3[1:0] == 2'b01) ||
                        (id_ex_rs1_addr != 5'd0));
  wire [31:0] csr_wdata = id_ex_csr_funct3[2] ? {27'd0, id_ex_rs1_addr}
                                              : fwd_a;

  wire        ex_trap  = id_ex_valid &&
                         (id_ex_ecall || id_ex_ebreak || id_ex_illegal);
  wire [31:0] trap_cause = id_ex_ecall  ? 32'd11 :
                           id_ex_ebreak ? 32'd3  : 32'd2;

  rv32_csr u_csr (
    .clk         (clk),
    .resetn      (resetn),
    .addr        (id_ex_csr_addr),
    .wdata       (csr_wdata),
    .op          (id_ex_csr_funct3[1:0]),
    .we          (csr_we),
    .rdata       (csr_rdata),
    .trap_en     (ex_trap),
    .trap_pc     (id_ex_pc),
    .trap_cause  (trap_cause),
    .mret_en     (id_ex_valid && id_ex_mret),
    .mtvec_o     (csr_mtvec),
    .mepc_o      (csr_mepc),
    .instret_inc (mem_wb_valid)
  );

  assign trap_taken = ex_trap;

  // --- branch / jump resolution (in EX) --------------------------------
  logic br_taken;
  always_comb begin
    case (id_ex_br_funct3)
      3'b000:  br_taken = (fwd_a == fwd_b);                        // BEQ
      3'b001:  br_taken = (fwd_a != fwd_b);                        // BNE
      3'b100:  br_taken = ($signed(fwd_a) <  $signed(fwd_b));      // BLT
      3'b101:  br_taken = ($signed(fwd_a) >= $signed(fwd_b));      // BGE
      3'b110:  br_taken = (fwd_a < fwd_b);                         // BLTU
      3'b111:  br_taken = (fwd_a >= fwd_b);                        // BGEU
      default: br_taken = 1'b0;
    endcase
  end

  // Dedicated target adder (ALU is free for the link/address path)
  wire [31:0] brj_base   = id_ex_is_jalr ? fwd_a : id_ex_pc;
  wire [31:0] brj_target = id_ex_is_jalr ? ((brj_base + id_ex_imm) & 32'hFFFF_FFFE)
                                         :  (brj_base + id_ex_imm);

  wire        ex_redirect = id_ex_valid &&
                            ((id_ex_is_branch && br_taken) ||
                             id_ex_is_jal || id_ex_is_jalr ||
                             ex_trap || id_ex_mret);
  wire [31:0] redirect_target = ex_trap      ? csr_mtvec :
                                id_ex_mret   ? csr_mepc  : brj_target;

  // --- EX result that flows toward WB (non-load cases) -----------------
  logic [31:0] ex_result;
  always_comb begin
    if (id_ex_is_mul || id_ex_is_div)     ex_result = md_result;
    else if (id_ex_is_csr)                ex_result = csr_rdata;
    else if (id_ex_is_jal || id_ex_is_jalr) ex_result = id_ex_pc + 32'd4;
    else                                  ex_result = alu_y;
  end

  // --- data memory drive (from EX; rdata arrives in MEM) ---------------
  // Store data uses the forwarded rs2 (store-data forwarding into EX).
  logic [3:0]  st_wstrb;
  logic [31:0] st_wdata;
  always_comb begin
    case (id_ex_mem_funct3[1:0])
      2'b00: begin                                   // SB
        st_wstrb = 4'b0001 << alu_y[1:0];
        st_wdata = {24'd0, fwd_b[7:0]} << {alu_y[1:0], 3'b000};
      end
      2'b01: begin                                   // SH
        st_wstrb = alu_y[1] ? 4'b1100 : 4'b0011;
        st_wdata = {16'd0, fwd_b[15:0]} << {alu_y[1], 4'b0000};
      end
      default: begin                                 // SW
        st_wstrb = 4'b1111;
        st_wdata = fwd_b;
      end
    endcase
  end

  assign dmem_addr  = alu_y;
  assign dmem_wdata = st_wdata;
  assign dmem_req   = id_ex_valid && !id_ex_illegal &&
                      (id_ex_mem_read || id_ex_mem_write);
  assign dmem_wstrb = (id_ex_valid && !id_ex_illegal && id_ex_mem_write)
                      ? st_wstrb : 4'b0000;

  // ==================================================================
  // Hazard unit
  //   load_use : EX-stage load whose rd is read by the ID-stage insn
  //              -> 1 stall cycle (bubble into EX).
  //   div_freeze: EX-stage divide still running -> hold IF/ID/EX.
  // ==================================================================
  wire load_use = id_ex_valid && id_ex_mem_read && (id_ex_rd_addr != 5'd0) &&
                  id_valid &&
                  ((dec_uses_rs1 && (id_ex_rd_addr == id_rs1)) ||
                   (dec_uses_rs2 && (id_ex_rd_addr == id_rs2)));

  wire div_freeze = ex_is_div && !div_done;

  wire stall = load_use || div_freeze;

  // ==================================================================
  // IF/ID sequential control: PC, fetch-valid tracking, skid register
  // ==================================================================
  always_ff @(posedge clk or negedge resetn) begin
    if (!resetn) begin
      pc_reg     <= 32'd0;
      if_id_pc   <= 32'd0;
      f_valid    <= 1'b0;   // first rdata after reset is not trusted; the
                            // refetch at PC=0 arrives the following cycle
      hold_valid <= 1'b0;
      hold_instr <= 32'd0;
      hold_pc    <= 32'd0;
    end else begin
      if_id_pc <= pc_reg;   // always tracks the PC of the in-flight fetch

      if (ex_redirect) begin
        // Taken branch/jump/trap/mret: restart fetch at the target.
        // Kill the ID-stage insn (ID/EX gets a bubble) and the in-flight
        // fetch that arrives next cycle (f_valid <= 0): 2 bubbles total.
        pc_reg     <= redirect_target;
        f_valid    <= 1'b0;
        hold_valid <= 1'b0;
      end else if (stall) begin
        // Freeze the front of the pipe. Capture the ID-stage instruction
        // into the skid register on the first stall cycle (imem_rdata
        // cannot be held; the fetch for the *next* instruction is already
        // in flight and will be re-presented after the stall because the
        // PC is frozen).
        pc_reg  <= pc_reg;
        f_valid <= f_valid;
        if (!hold_valid) begin
          hold_valid <= 1'b1;
          hold_instr <= imem_rdata;
          hold_pc    <= if_id_pc;
        end
      end else begin
        pc_reg     <= pc_reg + 32'd4;
        f_valid    <= 1'b1;
        hold_valid <= 1'b0;
      end
    end
  end

  // ==================================================================
  // ID/EX sequential control
  // ==================================================================
  always_ff @(posedge clk or negedge resetn) begin
    if (!resetn) begin
      id_ex_valid      <= 1'b0;
      id_ex_reg_write  <= 1'b0;
      id_ex_mem_read   <= 1'b0;
      id_ex_mem_write  <= 1'b0;
      id_ex_is_branch  <= 1'b0;
      id_ex_is_jal     <= 1'b0;
      id_ex_is_jalr    <= 1'b0;
      id_ex_is_mul     <= 1'b0;
      id_ex_is_div     <= 1'b0;
      id_ex_is_csr     <= 1'b0;
      id_ex_ecall      <= 1'b0;
      id_ex_ebreak     <= 1'b0;
      id_ex_mret       <= 1'b0;
      id_ex_illegal    <= 1'b0;
      id_ex_pc         <= 32'd0;
      id_ex_rs1_data   <= 32'd0;
      id_ex_rs2_data   <= 32'd0;
      id_ex_rs1_addr   <= 5'd0;
      id_ex_rs2_addr   <= 5'd0;
      id_ex_rd_addr    <= 5'd0;
      id_ex_imm        <= 32'd0;
      id_ex_alu_op     <= ALU_ADD;
      id_ex_a_sel      <= A_RS1;
      id_ex_b_imm      <= 1'b0;
      id_ex_mem_funct3 <= 3'd0;
      id_ex_br_funct3  <= 3'd0;
      id_ex_md_op      <= 3'd0;
      id_ex_csr_funct3 <= 3'd0;
      id_ex_csr_addr   <= 12'd0;
    end else if (ex_redirect || load_use) begin
      // Bubble: kill all side effects (redirect flushes ID; load_use
      // inserts one empty EX cycle).
      id_ex_valid      <= 1'b0;
      id_ex_reg_write  <= 1'b0;
      id_ex_mem_read   <= 1'b0;
      id_ex_mem_write  <= 1'b0;
      id_ex_is_branch  <= 1'b0;
      id_ex_is_jal     <= 1'b0;
      id_ex_is_jalr    <= 1'b0;
      id_ex_is_mul     <= 1'b0;
      id_ex_is_div     <= 1'b0;
      id_ex_is_csr     <= 1'b0;
      id_ex_ecall      <= 1'b0;
      id_ex_ebreak     <= 1'b0;
      id_ex_mret       <= 1'b0;
      id_ex_illegal    <= 1'b0;
    end else if (div_freeze) begin
      // Hold everything: the divide stays in EX until done.
      id_ex_valid <= id_ex_valid;
    end else begin
      id_ex_valid      <= id_valid;
      id_ex_pc         <= id_pc;
      id_ex_rs1_data   <= id_rs1_data;
      id_ex_rs2_data   <= id_rs2_data;
      id_ex_rs1_addr   <= id_rs1;
      id_ex_rs2_addr   <= id_rs2;
      id_ex_rd_addr    <= id_rd;
      id_ex_imm        <= dec_imm;
      id_ex_alu_op     <= dec_alu_op;
      id_ex_a_sel      <= dec_a_sel;
      id_ex_b_imm      <= dec_b_imm;
      id_ex_mem_funct3 <= id_funct3;
      id_ex_br_funct3  <= id_funct3;
      id_ex_md_op      <= id_funct3;
      id_ex_csr_funct3 <= id_funct3;
      id_ex_csr_addr   <= id_imm12;
      // Side-effect strobes are gated with id_valid so a flushed slot
      // can never become a ghost operation.
      id_ex_reg_write  <= id_valid && dec_reg_write;
      id_ex_mem_read   <= id_valid && dec_mem_read;
      id_ex_mem_write  <= id_valid && dec_mem_write;
      id_ex_is_branch  <= id_valid && dec_is_branch;
      id_ex_is_jal     <= id_valid && dec_is_jal;
      id_ex_is_jalr    <= id_valid && dec_is_jalr;
      id_ex_is_mul     <= id_valid && dec_is_mul;
      id_ex_is_div     <= id_valid && dec_is_div;
      id_ex_is_csr     <= id_valid && dec_is_csr;
      id_ex_ecall      <= id_valid && dec_ecall;
      id_ex_ebreak     <= id_valid && dec_ebreak;
      id_ex_mret       <= id_valid && dec_mret;
      id_ex_illegal    <= id_valid && dec_illegal;
    end
  end

  // ==================================================================
  // EX/MEM sequential control
  //   The trapping instruction itself never advances (killed here);
  //   taken branches/jumps DO advance (JAL/JALR must write rd = PC+4).
  // ==================================================================
  always_ff @(posedge clk or negedge resetn) begin
    if (!resetn) begin
      ex_mem_valid       <= 1'b0;
      ex_mem_reg_write   <= 1'b0;
      ex_mem_rd_addr     <= 5'd0;
      ex_mem_result      <= 32'd0;
      ex_mem_is_load     <= 1'b0;
      ex_mem_load_funct3 <= 3'd0;
      ex_mem_addr_low    <= 2'd0;
    end else if (div_freeze) begin
      ex_mem_valid     <= 1'b0;   // bubbles drain downstream while dividing
      ex_mem_reg_write <= 1'b0;
      ex_mem_is_load   <= 1'b0;
    end else begin
      ex_mem_valid       <= id_ex_valid && !ex_trap;
      ex_mem_reg_write   <= id_ex_reg_write;
      ex_mem_rd_addr     <= id_ex_rd_addr;
      ex_mem_result      <= ex_result;
      ex_mem_is_load     <= id_ex_mem_read;
      ex_mem_load_funct3 <= id_ex_mem_funct3;
      ex_mem_addr_low    <= alu_y[1:0];
    end
  end

  // ==================================================================
  // MEM — load data alignment (dmem_rdata is valid this stage)
  // ==================================================================
  wire [7:0]  ld_byte = dmem_rdata[ex_mem_addr_low[1:0] * 8 +: 8];
  wire [15:0] ld_half = dmem_rdata[ex_mem_addr_low[1]   * 16 +: 16];

  logic [31:0] load_ext;
  always_comb begin
    case (ex_mem_load_funct3)
      3'b000:  load_ext = {{24{ld_byte[7]}}, ld_byte};   // LB
      3'b001:  load_ext = {{16{ld_half[15]}}, ld_half};  // LH
      3'b010:  load_ext = dmem_rdata;                    // LW
      3'b100:  load_ext = {24'd0, ld_byte};              // LBU
      3'b101:  load_ext = {16'd0, ld_half};              // LHU
      default: load_ext = dmem_rdata;
    endcase
  end

  // ==================================================================
  // MEM/WB sequential control (always advances; nothing stalls WB)
  // ==================================================================
  always_ff @(posedge clk or negedge resetn) begin
    if (!resetn) begin
      mem_wb_valid     <= 1'b0;
      mem_wb_reg_write <= 1'b0;
      mem_wb_rd_addr   <= 5'd0;
      mem_wb_value     <= 32'd0;
    end else begin
      mem_wb_valid     <= ex_mem_valid;
      mem_wb_reg_write <= ex_mem_reg_write;
      mem_wb_rd_addr   <= ex_mem_rd_addr;
      mem_wb_value     <= ex_mem_is_load ? load_ext : ex_mem_result;
    end
  end

  // ==================================================================
  // WB — register file write-back
  // ==================================================================
  assign wb_we    = mem_wb_valid && mem_wb_reg_write;
  assign wb_waddr = mem_wb_rd_addr;
  assign wb_wdata = mem_wb_value;
  // mem_wb_valid also pulses minstret inside rv32_csr.

endmodule
