// =============================================================================
// rv32_regs.sv — RV32 integer register file
//
// 32 x 32-bit registers, 2 asynchronous (combinational) read ports,
// 1 synchronous write port. x0 is hardwired to zero: writes to x0 are
// ignored and reads of x0 return 0.
//
// Write-through bypass: a read in the same cycle as a write to the same
// address returns the NEW data. This is what allows the pipeline's WB stage
// (register write) and ID stage (register read) to overlap in one cycle
// without an extra stall — the classic "write in first half, read in second
// half" trick, done combinationally instead.
// =============================================================================
module rv32_regs (
  input  wire        clk,
  input  wire        resetn,
  input  wire [4:0]  raddr1,
  input  wire [4:0]  raddr2,
  output wire [31:0] rdata1,
  output wire [31:0] rdata2,
  input  wire        we,
  input  wire [4:0]  waddr,
  input  wire [31:0] wdata
);

  // x1..x31 stored; x0 is not stored (hardwired).
  logic [31:0] rf [1:31];

  integer i;
  always_ff @(posedge clk or negedge resetn) begin
    if (!resetn) begin
      for (i = 1; i < 32; i = i + 1) rf[i] <= 32'd0;   // deterministic sim start
    end else if (we && (waddr != 5'd0)) begin
      rf[waddr] <= wdata;
    end
  end

  // Asynchronous reads with x0 tie-off and same-cycle write bypass.
  assign rdata1 = (raddr1 == 5'd0)            ? 32'd0 :
                  (we && (waddr == raddr1))   ? wdata : rf[raddr1];
  assign rdata2 = (raddr2 == 5'd0)            ? 32'd0 :
                  (we && (waddr == raddr2))   ? wdata : rf[raddr2];

endmodule
