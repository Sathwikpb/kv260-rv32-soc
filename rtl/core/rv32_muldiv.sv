// =============================================================================
// rv32_muldiv.sv — RV32M multiply/divide unit
//
// op[2:0] is the funct3 field of the instruction:
//   000 MUL     001 MULH    010 MULHSU  011 MULHU
//   100 DIV     101 DIVU    110 REM     111 REMU
//
// Multiplies (op[2]=0): fully combinational, result valid in the same cycle.
//   busy = 0, done pulses with start. Synthesis maps these to DSP48 slices.
//
// Divides (op[2]=1): iterative restoring divider, 32 iterations.
//   Pulse `start` for one cycle while the unit is idle (busy=0). `busy`
//   stays high until the result is ready; `done` pulses high for one cycle
//   with `result` valid. The pipeline simply freezes while busy.
//
// RISC-V corner cases (handled per the unprivileged spec):
//   - Division by zero:   quotient = -1 (all ones), remainder = dividend.
//   - Signed overflow (-2^31 / -1): quotient = -2^31, remainder = 0.
//     This falls out naturally from doing the division on absolute values.
// =============================================================================
module rv32_muldiv (
  input  wire        clk,
  input  wire        resetn,
  input  wire        start,    // one-cycle pulse to launch a divide
  input  wire [2:0]  op,       // funct3
  input  wire [31:0] a,
  input  wire [31:0] b,
  output wire        busy,
  output wire [31:0] result,
  output wire        done
);

  // ------------------------------------------------------------------
  // Combinational multipliers (single cycle)
  // ------------------------------------------------------------------
  // signed   x signed   (MUL, MULH)
  wire signed [63:0] p_ss = $signed(a) * $signed(b);
  // unsigned x unsigned (MULHU)
  wire        [63:0] p_uu = a * b;
  // signed   x unsigned (MULHSU): sign-extend a, zero-extend b to 33 bits
  wire signed [32:0] a_su  = {a[31], a};
  wire signed [32:0] b_su  = {1'b0, b};
  wire signed [65:0] p_su66 = a_su * b_su;
  wire        [63:0] p_su  = p_su66[63:0];

  reg [31:0] mul_result;
  always_comb begin
    case (op[1:0])
      2'b00:   mul_result = p_ss[31:0];    // MUL  (low half, signedness-agnostic)
      2'b01:   mul_result = p_ss[63:32];   // MULH
      2'b10:   mul_result = p_su[63:32];   // MULHSU
      default: mul_result = p_uu[63:32];   // MULHU
    endcase
  end

  // ------------------------------------------------------------------
  // Iterative restoring divider
  //
  // Each of the 32 RUN cycles produces one quotient bit:
  //   shift {remainder, quotient} left by one;
  //   if remainder >= divisor: remainder -= divisor, quotient bit = 1.
  // Signed divides are done on absolute values; signs are fixed up at the
  // end (quotient negative iff signs differ, remainder takes dividend sign).
  // ------------------------------------------------------------------
  localparam [1:0] S_IDLE = 2'd0;
  localparam [1:0] S_RUN  = 2'd1;
  localparam [1:0] S_FIN  = 2'd2;

  logic [1:0]  state;
  logic [4:0]  cnt;        // iteration counter 0..31
  logic [31:0] divisor;    // |b|
  logic [31:0] quot;       // running quotient (starts as |a|, shifts out)
  logic [32:0] rem;        // running remainder (extra bit for shift compare)
  logic        neg_q;      // quotient must be negated
  logic        neg_r;      // remainder must be negated
  logic        rem_sel;    // 1 = remainder op (REM/REMU), 0 = quotient op
  logic        div_zero;   // b == 0 special case
  logic [31:0] a_save;     // original dividend (for div-by-zero remainder)

  wire        is_signed = ~op[0];   // DIV/REM signed; DIVU/REMU unsigned

  // One restoring-division step, combinational view of the next iteration.
  wire [32:0] rem_sh   = {rem[31:0], quot[31]};
  wire [31:0] quot_sh  = {quot[30:0], 1'b0};
  wire        sub_ge   = rem_sh >= {1'b0, divisor};

  always_ff @(posedge clk or negedge resetn) begin
    if (!resetn) begin
      state    <= S_IDLE;
      cnt      <= 5'd0;
      divisor  <= 32'd0;
      quot     <= 32'd0;
      rem      <= 33'd0;
      neg_q    <= 1'b0;
      neg_r    <= 1'b0;
      rem_sel  <= 1'b0;
      div_zero <= 1'b0;
      a_save   <= 32'd0;
    end else begin
      case (state)
        S_IDLE: begin
          if (start && op[2]) begin
            rem_sel  <= op[1];                       // REM/REMU have funct3[1]=1
            neg_q    <= is_signed & (a[31] ^ b[31]);
            neg_r    <= is_signed & a[31];
            a_save   <= a;
            if (b == 32'd0) begin
              div_zero <= 1'b1;                      // shortcut: result next cycle
              state    <= S_FIN;
            end else begin
              div_zero <= 1'b0;
              quot     <= (is_signed && a[31]) ? (~a + 32'd1) : a;   // |a|
              divisor  <= (is_signed && b[31]) ? (~b + 32'd1) : b;   // |b|
              rem      <= 33'd0;
              cnt      <= 5'd0;
              state    <= S_RUN;
            end
          end
        end

        S_RUN: begin
          if (sub_ge) begin
            rem  <= rem_sh - {1'b0, divisor};
            quot <= {quot_sh[31:1], 1'b1};
          end else begin
            rem  <= rem_sh;
            quot <= quot_sh;
          end
          if (cnt == 5'd31) state <= S_FIN;          // 32nd iteration done
          else              cnt   <= cnt + 5'd1;
        end

        S_FIN: state <= S_IDLE;                      // result held for this cycle

        default: state <= S_IDLE;
      endcase
    end
  end

  // Final divide result with sign fix-up and div-by-zero values.
  reg [31:0] div_result;
  always_comb begin
    if (div_zero)
      div_result = rem_sel ? a_save : 32'hFFFF_FFFF; // q = -1, r = dividend
    else if (rem_sel)
      div_result = neg_r ? (~rem[31:0] + 32'd1) : rem[31:0];
    else
      div_result = neg_q ? (~quot + 32'd1) : quot;
  end

  assign busy   = (state != S_IDLE);
  assign done   = (state == S_FIN) || (start && !op[2]); // mul: same-cycle done
  assign result = op[2] ? div_result : mul_result;

endmodule
