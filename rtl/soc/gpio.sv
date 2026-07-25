// ============================================================================
// gpio.sv — 8-bit memory-mapped GPIO
//
// Register map (SPEC section 2), byte offsets from GPIO base 0x4000_1000:
//   +0x00 OUT (RW) : values driven onto gpio_out
//   +0x04 IN  (R)  : sampled gpio_in (2-flop synchronized)
//   +0x08 DIR (RW) : per-bit direction, 1 = output (drives gpio_oe)
//
// Bus interface: same simple synchronous style as the rest of the SoC —
// req + addr/wdata/wstrb in cycle N, registered rdata valid in cycle N+1.
// wstrb==4'b0000 means "read".
// ============================================================================

module gpio (
    input  wire        clk,
    input  wire        resetn,      // active-low

    // Bus interface
    input  wire        req,
    input  wire [3:0]  addr,        // byte address within the 16-byte window
    input  wire [31:0] wdata,
    input  wire [3:0]  wstrb,
    output reg  [31:0] rdata,

    // Pins
    output wire [7:0]  gpio_out,    // = OUT register
    output wire [7:0]  gpio_oe,     // = DIR register (1 = output enabled)
    input  wire [7:0]  gpio_in
);

    localparam REG_OUT = 2'b00;     // +0x00
    localparam REG_IN  = 2'b01;     // +0x04
    localparam REG_DIR = 2'b10;     // +0x08

    reg [7:0] out_reg;
    reg [7:0] dir_reg;

    assign gpio_out = out_reg;
    assign gpio_oe  = dir_reg;

    // 2-flop synchronizer on the asynchronous inputs
    reg [7:0] in_ff1, in_ff2;
    always_ff @(posedge clk) begin
        if (!resetn) begin
            in_ff1 <= 8'h00;
            in_ff2 <= 8'h00;
        end else begin
            in_ff1 <= gpio_in;
            in_ff2 <= in_ff1;
        end
    end

    // Bus: writes at end of cycle N, registered read data in cycle N+1
    always_ff @(posedge clk) begin
        if (!resetn) begin
            out_reg <= 8'h00;       // all pins output 0 ...
            dir_reg <= 8'h00;       // ... but as inputs (safe) after reset
            rdata   <= 32'h0;
        end else begin
            if (req && (wstrb != 4'b0000)) begin
                case (addr[3:2])
                    REG_OUT: out_reg <= wdata[7:0];
                    REG_DIR: dir_reg <= wdata[7:0];
                    default: ;                              // IN is read-only
                endcase
            end

            if (req) begin
                case (addr[3:2])
                    REG_OUT: rdata <= {24'h0, out_reg};
                    REG_IN:  rdata <= {24'h0, in_ff2};
                    REG_DIR: rdata <= {24'h0, dir_reg};
                    default: rdata <= 32'h0;
                endcase
            end
        end
    end

endmodule
