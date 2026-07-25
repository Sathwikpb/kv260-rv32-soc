// ============================================================================
// uart.sv — minimal memory-mapped UART, 8N1, programmable baud
//
// Register map (SPEC section 2), byte offsets from UART base 0x4000_0000:
//   +0x00 TXDATA (W) : write a byte -> transmit it (dropped if TX busy)
//   +0x04 RXDATA (R) : received byte; reading it CLEARS rx_valid
//   +0x08 STATUS (R) : bit0 = rx_valid (sticky until RXDATA read)
//                      bit1 = tx_busy
//   +0x0C BAUDDIV(RW): clocks per bit, reset = 868
//                      (100 MHz / 868 = 115207 bps ~= 115200, 0.02% error)
//
// Bus interface (same simple synchronous style as the whole SoC):
//   cycle N  : req=1, addr/wdata/wstrb valid
//   cycle N+1: rdata valid (registered). wstrb==4'b0000 means "read".
//
// Frame format on the wire: 1 start bit (0), 8 data bits LSB first,
// 1 stop bit (1). Line idles high.
//
// TX: 10-bit shift register {stop, data[7:0], start}, shifted out LSB-first,
//     each bit held for BAUDDIV clocks.
// RX: 2-flop synchronizer on uart_rxd, falling-edge (start bit) detect,
//     start bit re-sampled at its midpoint (BAUDDIV/2), then each data bit
//     sampled at its midpoint every BAUDDIV clocks. Completed byte sets
//     rx_valid, which stays set until software reads RXDATA.
// ============================================================================

module uart (
    input  wire        clk,
    input  wire        resetn,      // active-low

    // Bus interface
    input  wire        req,         // access this cycle; rdata next cycle
    input  wire [3:0]  addr,        // byte address within the 16-byte window
    input  wire [31:0] wdata,
    input  wire [3:0]  wstrb,       // 0000 = read
    output reg  [31:0] rdata,

    // Serial pins
    input  wire        uart_rxd,
    output wire        uart_txd
);

    // ------------------------------------------------------------------------
    // Register addresses (addr[3:2] selects the 32-bit register)
    // ------------------------------------------------------------------------
    localparam REG_TXDATA  = 2'b00; // +0x00
    localparam REG_RXDATA  = 2'b01; // +0x04
    localparam REG_STATUS  = 2'b10; // +0x08
    localparam REG_BAUDDIV = 2'b11; // +0x0C

    // 100 MHz / 115200 = 868.06 -> 868
    localparam [31:0] BAUDDIV_RESET = 32'd868;

    // ------------------------------------------------------------------------
    // Registers
    // ------------------------------------------------------------------------
    reg  [31:0] bauddiv;
    reg  [7:0]  rx_data;     // last received byte
    reg         rx_valid;    // sticky: set on completed byte, cleared on read
    reg         rx_done;     // 1-cycle pulse: full frame received
    reg         tx_busy;

    wire bus_read  = req && (wstrb == 4'b0000);
    wire bus_write = req && (wstrb != 4'b0000);
    wire rxdata_read = bus_read && (addr[3:2] == REG_RXDATA);

    // ------------------------------------------------------------------------
    // Bus interface: writes take effect at the end of cycle N,
    // reads are registered and valid in cycle N+1.
    // ------------------------------------------------------------------------
    always_ff @(posedge clk) begin
        if (!resetn) begin
            bauddiv  <= BAUDDIV_RESET;
            rdata    <= 32'h0;
            rx_valid <= 1'b0;
        end else begin
            // --- writes ---
            if (bus_write && (addr[3:2] == REG_BAUDDIV))
                bauddiv <= wdata;

            // --- registered read data ---
            if (req) begin
                case (addr[3:2])
                    REG_TXDATA:  rdata <= 32'h0;                    // W-only
                    REG_RXDATA:  rdata <= {24'h0, rx_data};
                    REG_STATUS:  rdata <= {30'h0, tx_busy, rx_valid};
                    REG_BAUDDIV: rdata <= bauddiv;
                    default:     rdata <= 32'h0;
                endcase
            end

            // --- rx_valid sticky flag ---
            // Reading RXDATA clears it; a newly completed byte sets it.
            // (If both happen in the same cycle the new byte wins, so no
            // received data is silently lost.)
            if (rxdata_read)
                rx_valid <= 1'b0;
            if (rx_done)
                rx_valid <= 1'b1;
        end
    end

    // ------------------------------------------------------------------------
    // TX engine
    // ------------------------------------------------------------------------
    reg  [9:0]  tx_shift;           // {stop, d7..d0, start}
    reg  [3:0]  tx_bit;             // 0..9 bit index within frame
    reg  [31:0] tx_cnt;             // baud counter, counts down to 0

    wire tx_start = bus_write && (addr[3:2] == REG_TXDATA) && wstrb[0]
                    && !tx_busy;

    assign uart_txd = tx_busy ? tx_shift[0] : 1'b1;   // idle line = high

    always_ff @(posedge clk) begin
        if (!resetn) begin
            tx_busy  <= 1'b0;
            tx_shift <= 10'h3FF;
            tx_bit   <= 4'd0;
            tx_cnt   <= 32'd0;
        end else if (tx_start) begin
            // Load frame: start bit (0) appears on the line immediately.
            tx_shift <= {1'b1, wdata[7:0], 1'b0};     // stop,data,start
            tx_busy  <= 1'b1;
            tx_bit   <= 4'd0;
            tx_cnt   <= bauddiv - 32'd1;
        end else if (tx_busy) begin
            if (tx_cnt == 32'd0) begin
                // Bit time over: shift out next bit (LSB first)
                tx_shift <= {1'b1, tx_shift[9:1]};
                tx_cnt   <= bauddiv - 32'd1;
                if (tx_bit == 4'd9) begin
                    tx_busy <= 1'b0;                  // all 10 bits sent
                end else begin
                    tx_bit  <= tx_bit + 4'd1;
                end
            end else begin
                tx_cnt <= tx_cnt - 32'd1;
            end
        end
    end

    // ------------------------------------------------------------------------
    // RX engine
    // ------------------------------------------------------------------------
    // 2-flop synchronizer: uart_rxd is asynchronous to our clock.
    reg rxd_ff1, rxd_ff2, rxd_prev;
    always_ff @(posedge clk) begin
        if (!resetn) begin
            rxd_ff1  <= 1'b1;
            rxd_ff2  <= 1'b1;
            rxd_prev <= 1'b1;
        end else begin
            rxd_ff1  <= uart_rxd;
            rxd_ff2  <= rxd_ff1;
            rxd_prev <= rxd_ff2;
        end
    end
    wire rxd_s = rxd_ff2;
    wire rxd_fall = rxd_prev && !rxd_s;    // start-bit leading edge

    localparam RX_IDLE  = 2'd0;
    localparam RX_START = 2'd1;
    localparam RX_DATA  = 2'd2;
    localparam RX_STOP  = 2'd3;

    reg  [1:0]  rx_state;
    reg  [31:0] rx_cnt;          // baud counter, counts down to 0
    reg  [2:0]  rx_bit;          // 0..7 data bit index
    reg  [7:0]  rx_shift;        // data bits collected, LSB first


    always_ff @(posedge clk) begin
        if (!resetn) begin
            rx_state <= RX_IDLE;
            rx_cnt   <= 32'd0;
            rx_bit   <= 3'd0;
            rx_shift <= 8'h0;
            rx_data  <= 8'h0;
            rx_done  <= 1'b0;
        end else begin
            rx_done <= 1'b0;     // default: pulse
            case (rx_state)
                // Wait for the falling edge of the start bit, then jump
                // to the middle of the start bit (BAUDDIV/2 clocks).
                RX_IDLE: begin
                    if (rxd_fall) begin
                        rx_state <= RX_START;
                        rx_cnt   <= {1'b0, bauddiv[31:1]};   // BAUDDIV/2
                    end
                end

                // Mid-start-bit: confirm it is still low (not a glitch).
                RX_START: begin
                    if (rx_cnt == 32'd0) begin
                        if (!rxd_s) begin
                            rx_state <= RX_DATA;
                            rx_bit   <= 3'd0;
                            rx_cnt   <= bauddiv - 32'd1;     // next bit mid
                        end else begin
                            rx_state <= RX_IDLE;             // false start
                        end
                    end else begin
                        rx_cnt <= rx_cnt - 32'd1;
                    end
                end

                // Sample each data bit at its midpoint, LSB first.
                RX_DATA: begin
                    if (rx_cnt == 32'd0) begin
                        rx_shift <= {rxd_s, rx_shift[7:1]};  // LSB-first shift
                        rx_cnt   <= bauddiv - 32'd1;
                        if (rx_bit == 3'd7) begin
                            rx_state <= RX_STOP;
                        end else begin
                            rx_bit <= rx_bit + 3'd1;
                        end
                    end else begin
                        rx_cnt <= rx_cnt - 32'd1;
                    end
                end

                // Middle of the stop bit: frame complete, publish the byte.
                RX_STOP: begin
                    if (rx_cnt == 32'd0) begin
                        rx_data  <= rx_shift;
                        rx_done  <= 1'b1;        // sets rx_valid
                        rx_state <= RX_IDLE;
                    end else begin
                        rx_cnt <= rx_cnt - 32'd1;
                    end
                end

                default: rx_state <= RX_IDLE;
            endcase
        end
    end

endmodule
