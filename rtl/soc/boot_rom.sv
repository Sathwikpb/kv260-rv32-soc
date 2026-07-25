// ============================================================================
// boot_rom.sv — 4 KB boot ROM, dual-port, both ports read-only
//
// 1024 words x 32 bits, synchronous (registered) reads on both ports,
// matching Xilinx BRAM behavior so Vivado infers a small BRAM (or LUTRAM
// at this size — either is fine).
//
//   Port A: instruction fetch (reset PC = 0x0000_0000 lives here).
//   Port B: data reads — lets the bootloader keep constants/rodata in ROM.
//
// Contents come from INIT_FILE (default "boot_rom.hex"), one 32-bit hex
// word per line, loaded with $readmemh. In the bitstream flow Vivado uses
// the same initial block to initialize the BRAM; in simulation iverilog
// executes it at time 0. The bootloader itself is prebuilt from
// sw/boot/boot.c (see SPEC section 3).
// ============================================================================

module boot_rom #(
    parameter INIT_FILE = "boot_rom.hex"
) (
    input  wire        clk,

    // Port A — instruction fetch (read-only)
    input  wire [9:0]  addr_a,      // word address = byte_addr[11:2]
    output reg  [31:0] rdata_a,

    // Port B — data reads (read-only)
    input  wire [9:0]  addr_b,      // word address = byte_addr[11:2]
    output reg  [31:0] rdata_b
);

    // 4 KB = 1024 x 32-bit words
    reg [31:0] mem [0:1023];

    initial begin
        if (INIT_FILE != "")
            $readmemh(INIT_FILE, mem);
    end

    // Two independent read-only ports, one simple always_ff each so the
    // tools infer a true dual-port ROM/BRAM.
    always_ff @(posedge clk) begin
        rdata_a <= mem[addr_a];
    end

    always_ff @(posedge clk) begin
        rdata_b <= mem[addr_b];
    end

endmodule
