// ============================================================================
// soc_top.sv — SoC top level: RV32IM core + boot ROM + RAM + UART + GPIO
//
// Memory map (BYTE addresses, SPEC section 2):
//   0x0000_0000 - 0x0000_0FFF   Boot ROM   4 KB  (read-only)
//   0x1000_0000 - 0x1000_FFFF   Main RAM  64 KB  (read/write, byte lanes)
//   0x4000_0000 - 0x4000_00FF   UART
//   0x4000_1000 - 0x4000_10FF   GPIO
//
// Timing model — ALL reads in the system are synchronous (1-cycle latency),
// matching Xilinx BRAM and the rv32_core memory contract:
//
//   cycle N  : core presents imem_addr / (dmem_addr + dmem_req + wdata/wstrb)
//              -> the decoder selects the target region combinationally and
//                 REGISTERS that select; addresses flow straight into the
//                 BRAM/ROM address pins and peripheral req inputs.
//   cycle N+1: BRAM/ROM/peripheral registered read data is valid
//              -> the REGISTERED region select chooses which data word is
//                 routed back to the core.
//
// Registering the select (instead of re-decoding the address in cycle N+1)
// is essential: by then the core has already moved the address bus on to the
// next access, so the cycle-N region would be lost.
//
// Instruction fetch and data each get their own port on both memories
// (true dual port), so fetch + load/store proceed simultaneously with no
// arbitration. Unmapped reads: imem -> NOP (addi x0,x0,0 = 0x00000013),
// dmem -> 0xDEAD_BEEF. Writes to ROM / unmapped regions are dropped.
// ============================================================================

module soc_top #(
    // Boot ROM contents ($readmemh, one 32-bit LE word per line). Overridden
    // by sim/tb_soc.sv (and by the Vivado flow) to point at the prebuilt
    // sw/boot/boot_rom.hex without editing RTL.
    parameter BOOT_INIT_FILE = "boot_rom.hex"
) (
    input  wire       clk,        // 100 MHz from PS FCLK_CLK0
    input  wire       resetn,     // from PS FCLK_RESET0_N (active-low)
    input  wire       uart_rxd,   // from external USB-TTL adapter (PMOD)
    output wire       uart_txd,   // to   external USB-TTL adapter (PMOD)
    output wire [7:0] gpio_out,
    output wire [7:0] gpio_oe,
    input  wire [7:0] gpio_in
);

    // ------------------------------------------------------------------------
    // Region select encoding (shared by imem and dmem decoders)
    // ------------------------------------------------------------------------
    localparam [2:0] SEL_ROM  = 3'd0;
    localparam [2:0] SEL_RAM  = 3'd1;
    localparam [2:0] SEL_UART = 3'd2;
    localparam [2:0] SEL_GPIO = 3'd3;
    localparam [2:0] SEL_NONE = 3'd4;   // unmapped

    localparam [31:0] RISCV_NOP       = 32'h0000_0013;  // addi x0, x0, 0
    localparam [31:0] UNMAPPED_RDATA  = 32'hDEAD_BEEF;

    // ------------------------------------------------------------------------
    // Core <-> SoC wires
    // ------------------------------------------------------------------------
    wire [31:0] imem_addr;
    wire [31:0] imem_rdata;
    wire [31:0] dmem_addr;
    wire [31:0] dmem_wdata;
    wire [3:0]  dmem_wstrb;
    wire        dmem_req;
    wire [31:0] dmem_rdata;
    wire        trap_taken;         // debug only, not pinned out

    // ------------------------------------------------------------------------
    // Address decode (combinational, BYTE addresses)
    //   ROM  : addr[31:12] == 0x00000   (0x0000_0xxx)
    //   RAM  : addr[31:16] == 0x1000    (0x1000_xxxx)
    //   UART : addr[31:8]  == 0x400000  (0x4000_00xx)
    //   GPIO : addr[31:8]  == 0x400010  (0x4000_10xx)
    // ------------------------------------------------------------------------
    // (written as continuous assigns: keeps iverilog happy, no latches)
    wire [2:0] imem_sel =
        (imem_addr[31:12] == 20'h00000)  ? SEL_ROM  :
        (imem_addr[31:16] == 16'h1000)   ? SEL_RAM  :
                                           SEL_NONE;

    wire [2:0] dmem_sel =
        (dmem_addr[31:12] == 20'h00000)   ? SEL_ROM  :
        (dmem_addr[31:16] == 16'h1000)    ? SEL_RAM  :
        (dmem_addr[31:8]  == 24'h400000)  ? SEL_UART :
        (dmem_addr[31:8]  == 24'h400010)  ? SEL_GPIO :
                                            SEL_NONE;

    // ------------------------------------------------------------------------
    // Registered region selects (the 1-cycle read-latency companions)
    //   * imem_sel_r: imem_addr is a valid fetch address EVERY cycle, so
    //     the select is re-registered every cycle.
    //   * dmem_sel_r: only meaningful after dmem_req; HOLD when no request
    //     so the returning data in cycle N+1 is muxed by the cycle-N region
    //     even though dmem_req/dmem_addr may already have changed.
    // ------------------------------------------------------------------------
    reg [2:0] imem_sel_r;
    reg [2:0] dmem_sel_r;
    always_ff @(posedge clk) begin
        if (!resetn) begin
            imem_sel_r <= SEL_NONE;
            dmem_sel_r <= SEL_NONE;
        end else begin
            imem_sel_r <= imem_sel;
            if (dmem_req)
                dmem_sel_r <= dmem_sel;
        end
    end

    // ------------------------------------------------------------------------
    // Peripheral request strobes (combinational, cycle N)
    // ------------------------------------------------------------------------
    wire uart_req = dmem_req && (dmem_sel == SEL_UART);
    wire gpio_req = dmem_req && (dmem_sel == SEL_GPIO);

    // RAM port B byte-write enables: active only on a real data write to RAM
    wire [3:0] ram_we_b = (dmem_req && (dmem_sel == SEL_RAM)) ? dmem_wstrb
                                                              : 4'b0000;

    // ------------------------------------------------------------------------
    // Boot ROM (port A = fetch, port B = data reads of ROM rodata)
    // ------------------------------------------------------------------------
    wire [31:0] rom_rdata_a, rom_rdata_b;
    boot_rom #(.INIT_FILE(BOOT_INIT_FILE)) u_boot_rom (
        .clk     (clk),
        .addr_a  (imem_addr[11:2]),      // 4 KB -> word index [11:2]
        .rdata_a (rom_rdata_a),
        .addr_b  (dmem_addr[11:2]),
        .rdata_b (rom_rdata_b)
    );

    // ------------------------------------------------------------------------
    // Main RAM (port A = fetch, port B = data read/write with byte lanes)
    // ------------------------------------------------------------------------
    wire [31:0] ram_rdata_a, ram_rdata_b;
    bram_ram #(.INIT_FILE("")) u_bram_ram (
        .clk     (clk),
        .addr_a  (imem_addr[15:2]),      // 64 KB -> word index [15:2]
        .rdata_a (ram_rdata_a),
        .addr_b  (dmem_addr[15:2]),
        .wdata_b (dmem_wdata),
        .we_b    (ram_we_b),
        .rdata_b (ram_rdata_b)
    );

    // ------------------------------------------------------------------------
    // UART and GPIO on the data bus
    // ------------------------------------------------------------------------
    wire [31:0] uart_rdata;
    uart u_uart (
        .clk      (clk),
        .resetn   (resetn),
        .req      (uart_req),
        .addr     (dmem_addr[3:0]),
        .wdata    (dmem_wdata),
        .wstrb    (dmem_wstrb),
        .rdata    (uart_rdata),
        .uart_rxd (uart_rxd),
        .uart_txd (uart_txd)
    );

    wire [31:0] gpio_rdata;
    gpio u_gpio (
        .clk      (clk),
        .resetn   (resetn),
        .req      (gpio_req),
        .addr     (dmem_addr[3:0]),
        .wdata    (dmem_wdata),
        .wstrb    (dmem_wstrb),
        .rdata    (gpio_rdata),
        .gpio_out (gpio_out),
        .gpio_oe  (gpio_oe),
        .gpio_in  (gpio_in)
    );

    // ------------------------------------------------------------------------
    // Read-data muxes (cycle N+1): select from the REGISTERED region
    // ------------------------------------------------------------------------
    reg [31:0] imem_rdata_mux;
    always_comb begin
        case (imem_sel_r)
            SEL_ROM:  imem_rdata_mux = rom_rdata_a;
            SEL_RAM:  imem_rdata_mux = ram_rdata_a;
            default:  imem_rdata_mux = RISCV_NOP;   // unmapped fetch -> NOP
        endcase
    end
    assign imem_rdata = imem_rdata_mux;

    reg [31:0] dmem_rdata_mux;
    always_comb begin
        case (dmem_sel_r)
            SEL_ROM:  dmem_rdata_mux = rom_rdata_b;
            SEL_RAM:  dmem_rdata_mux = ram_rdata_b;
            SEL_UART: dmem_rdata_mux = uart_rdata;
            SEL_GPIO: dmem_rdata_mux = gpio_rdata;
            default:  dmem_rdata_mux = UNMAPPED_RDATA;
        endcase
    end
    assign dmem_rdata = dmem_rdata_mux;

    // ------------------------------------------------------------------------
    // CPU core (contract from SPEC section 1)
    // ------------------------------------------------------------------------
    rv32_core u_core (
        .clk        (clk),
        .resetn     (resetn),
        .imem_addr  (imem_addr),
        .imem_rdata (imem_rdata),
        .dmem_addr  (dmem_addr),
        .dmem_wdata (dmem_wdata),
        .dmem_wstrb (dmem_wstrb),
        .dmem_req   (dmem_req),
        .dmem_rdata (dmem_rdata),
        .trap_taken (trap_taken)
    );

endmodule
