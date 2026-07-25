// =============================================================================
// rv32_csr.sv — Machine-mode CSR file + trap control
//
// Implemented CSRs (per SPEC.md):
//   0x300 mstatus   (MIE bit3, MPIE bit7, MPP bits12:11 — other bits read 0)
//   0x305 mtvec     (direct mode only, low 2 bits forced 0)
//   0x341 mepc      (low 2 bits forced 0 — no compressed instructions)
//   0x342 mcause    (written by hardware on trap; also CSR-writable)
//   0xB00 mcycle    / 0xB02 minstret   (RW low halves)
//   0xB80 mcycleh   / 0xB82 minstreth  (read-only high halves)
//   0xC00 cycle / 0xC02 instret / 0xC80 cycleh / 0xC82 instreth
//                   (read-only user mirrors of the machine counters)
//
// CSR instructions execute in the EX stage: `rdata` is a combinational read
// used as the instruction result; the write side effect (if any) commits at
// the clock edge ending that same cycle. CSRRW/CSRRWI always write;
// CSRRS/CSRRC (and imm forms) write only when the core asserts `we`
// (source register / uimm non-zero). Read-only CSRs: core's decode raises
// an illegal-instruction trap on any write attempt instead.
//
// Traps (ecall/ebreak/illegal, taken in EX): trap_en records mepc/mcause,
// and updates mstatus (MPIE<=MIE, MIE<=0, MPP<=M). mret_en performs the
// mret side of mstatus (MIE<=MPIE, MPIE<=1, MPP<=M). There are no
// interrupts in v1, so mie/mip are not implemented.
// =============================================================================
module rv32_csr (
  input  wire        clk,
  input  wire        resetn,

  // CSR op interface (EX stage)
  input  wire [11:0] addr,        // CSR address
  input  wire [31:0] wdata,       // rs1 value or zero-extended uimm
  input  wire [1:0]  op,          // funct3[1:0]: 01=CSRRW 10=CSRRS 11=CSRRC
  input  wire        we,          // commit write side effect this cycle
  output reg  [31:0] rdata,       // combinational read (old value)

  // Trap / mret interface (EX stage)
  input  wire        trap_en,     // taking a trap this cycle
  input  wire [31:0] trap_pc,     // PC of the trapping instruction
  input  wire [31:0] trap_cause,  // 11=ecall 3=ebreak 2=illegal
  input  wire        mret_en,     // executing mret this cycle
  output wire [31:0] mtvec_o,
  output wire [31:0] mepc_o,

  // Retired-instruction pulse for minstret (one per WB-retire)
  input  wire        instret_inc
);

  localparam [1:0] CSR_RW = 2'b01;
  localparam [1:0] CSR_RS = 2'b10;

  // --- state ---------------------------------------------------------------
  logic        mie, mpie;
  logic [1:0]  mpp;
  logic [31:0] mtvec, mepc, mcause;
  logic [63:0] mcycle, minstret;

  assign mtvec_o = mtvec;
  assign mepc_o  = mepc;

  // --- combinational read --------------------------------------------------
  always_comb begin
    case (addr)
      12'h300:  rdata = {19'd0, mpp, 3'd0, mpie, 3'd0, mie, 3'd0};
      12'h305:  rdata = mtvec;
      12'h341:  rdata = mepc;
      12'h342:  rdata = mcause;
      12'hB00, 12'hC00: rdata = mcycle[31:0];
      12'hB80, 12'hC80: rdata = mcycle[63:32];
      12'hB02, 12'hC02: rdata = minstret[31:0];
      12'hB82, 12'hC82: rdata = minstret[63:32];
      default:  rdata = 32'd0;
    endcase
  end

  // --- write value: RW replaces, RS sets bits, RC clears bits --------------
  wire [31:0] write_val = (op == CSR_RW) ? wdata          :
                          (op == CSR_RS) ? (rdata | wdata) :
                                           (rdata & ~wdata);

  // --- sequential state ----------------------------------------------------
  // Order matters: free-running counters first, then CSR writes (a CSR write
  // to a counter wins over that cycle's increment), then trap/mret updates
  // (a trap in the same cycle as a CSR write to mepc/mcause/mstatus wins —
  // architecturally the two never coincide in this pipeline anyway).
  always_ff @(posedge clk or negedge resetn) begin
    if (!resetn) begin
      mie      <= 1'b0;
      mpie     <= 1'b0;
      mpp      <= 2'b11;
      mtvec    <= 32'd0;
      mepc     <= 32'd0;
      mcause   <= 32'd0;
      mcycle   <= 64'd0;
      minstret <= 64'd0;
    end else begin
      mcycle <= mcycle + 64'd1;
      if (instret_inc) minstret <= minstret + 64'd1;

      if (we) begin
        case (addr)
          12'h300: begin
            mie  <= write_val[3];
            mpie <= write_val[7];
            mpp  <= write_val[12:11];
          end
          12'h305: mtvec   <= {write_val[31:2], 2'b00};
          12'h341: mepc    <= {write_val[31:2], 2'b00};
          12'h342: mcause  <= write_val;
          12'hB00: mcycle[31:0]   <= write_val;
          12'hB02: minstret[31:0] <= write_val;
          default: ; // high halves and user mirrors are read-only
        endcase
      end

      if (trap_en) begin
        mepc   <= trap_pc;
        mcause <= trap_cause;
        mpie   <= mie;
        mie    <= 1'b0;
        mpp    <= 2'b11;
      end

      if (mret_en) begin
        mie  <= mpie;
        mpie <= 1'b1;
        mpp  <= 2'b11;   // only M-mode exists in this core
      end
    end
  end

endmodule
