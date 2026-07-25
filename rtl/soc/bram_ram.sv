// ============================================================================
// bram_ram.sv — 64 KB main RAM, TRUE dual-port inferred BRAM (UltraScale+)
//
// 16384 words x 32 bits. Both ports are synchronous (registered read data,
// 1-cycle latency), which is exactly what Xilinx BRAM provides.
//
//   Port A: instruction fetch — 32-bit, READ-ONLY.
//   Port B: data port         — 32-bit read/write with 4 byte-write lanes.
//
// The two ports are fully independent (true dual port): the core can fetch an
// instruction on port A while a load/store uses port B in the same cycle.
// No arbitration is required — the BRAM hardware does it.
//
// Inference notes (Vivado / UltraScale+):
//   * One simple always_ff per port, no reset on the read data, no logic
//     around the array -> infers RAMB36 (true dual-port mode).
//   * Byte writes on port B map directly onto the BRAM byte-write enables.
//   * Read-during-write on port B returns the OLD data (read-first style
//     as written here: rdata_b <= mem[...] uses the pre-write value because
//     of non-blocking assignment semantics). The core never depends on
//     read-during-write ordering (separate load/store instructions).
//
// INIT_FILE: if non-empty, the array is preloaded with $readmemh (one 32-bit
// hex word per line). Used to preload a program for simulation, or to
// initialize BRAM contents in the bitstream.
// ============================================================================

module bram_ram #(
    parameter INIT_FILE = ""        // e.g. "ram_init.hex"; "" = no preload
) (
    input  wire        clk,

    // Port A — instruction fetch (read-only)
    input  wire [13:0] addr_a,      // word address = byte_addr[15:2]
    output reg  [31:0] rdata_a,

    // Port B — data (read/write, 4 byte lanes)
    input  wire [13:0] addr_b,      // word address = byte_addr[15:2]
    input  wire [31:0] wdata_b,
    input  wire [3:0]  we_b,        // per-byte write enables (0000 = read)
    output reg  [31:0] rdata_b
);

    // 64 KB = 16384 x 32-bit words
    reg [31:0] mem [0:16383];

    // Optional preload (simulation and/or bitstream BRAM init)
    initial begin
        if (INIT_FILE != "")
            $readmemh(INIT_FILE, mem);
    end

    // Port A: read-only, synchronous read
    always_ff @(posedge clk) begin
        rdata_a <= mem[addr_a];
    end

    // Port B: synchronous read + byte-lane writes.
    // Byte lane i selects wdata_b[8*i+7 : 8*i] -> mem[...][8*i+7 : 8*i].
    always_ff @(posedge clk) begin
        if (we_b[0]) mem[addr_b][ 7: 0] <= wdata_b[ 7: 0];
        if (we_b[1]) mem[addr_b][15: 8] <= wdata_b[15: 8];
        if (we_b[2]) mem[addr_b][23:16] <= wdata_b[23:16];
        if (we_b[3]) mem[addr_b][31:24] <= wdata_b[31:24];
        rdata_b <= mem[addr_b];     // registered read (old data if writing)
    end

endmodule
