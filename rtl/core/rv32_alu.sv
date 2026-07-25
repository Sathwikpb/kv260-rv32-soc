// =============================================================================
// rv32_alu.sv — Combinational RV32I ALU
//
// Pure combinational logic: operands in, result out in the same cycle.
// Used by the EX stage of the pipeline. Shift amounts use only b[4:0]
// (RV32 shifts are 5-bit). SLT/SLTU produce 0 or 1.
//
// op encoding (must match decoder in rv32_core.sv):
//   0 ADD   1 SUB   2 SLL   3 SLT   4 SLTU
//   5 XOR   6 SRL   7 SRA   8 OR    9 AND
// =============================================================================
module rv32_alu (
  input  wire [31:0] a,
  input  wire [31:0] b,
  input  wire [3:0]  op,
  output reg  [31:0] y
);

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

  always_comb begin
    case (op)
      ALU_ADD:  y = a + b;
      ALU_SUB:  y = a - b;
      ALU_SLL:  y = a << b[4:0];
      ALU_SLT:  y = ($signed(a) < $signed(b)) ? 32'd1 : 32'd0;
      ALU_SLTU: y = (a < b) ? 32'd1 : 32'd0;
      ALU_XOR:  y = a ^ b;
      ALU_SRL:  y = a >> b[4:0];
      ALU_SRA:  y = $signed(a) >>> b[4:0];
      ALU_OR:   y = a | b;
      ALU_AND:  y = a & b;
      default:  y = 32'd0;
    endcase
  end

endmodule
