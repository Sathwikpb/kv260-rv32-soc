// ============================================================================
// tb_soc.sv — end-to-end testbench for the KRV32 SoC (iverilog -g2012)
//
// Scenario (all over the UART pins at 868 clk/bit, 8N1):
//   1. Wait for the boot banner "KRV32 BOOT".
//   2. Send 'E' + 0x55, expect 0x55 echoed back (link test).
//   3. Send 'L' + uint32 LE length + payload (test app binary read from a
//      byte-per-line hex file), expect 'K' ack -> boot jumps to 0x1000_0000.
//   4. Capture UART output: require the printf check string ("abcd:str:Z"
//      tail), GPIO pins (oe[3:0]=4'hF, out[3:0]=4'h5), then "KRV32-PASS"
//      (or "KRV32-FAIL" -> immediate fail).
//   5. After PASS the app returns; crt0 prints "[EXIT]" and jumps to 0x0,
//      so a second banner must appear (proves return-to-bootloader).
//
// Files (plusargs with sane defaults, run from the repo root):
//   +BOOT=<hex>   boot ROM image  (default sw/boot/boot_rom.hex)
//   +APP=<hex>    app payload, one byte per line (default sim/test_app.bytes.hex)
//   +APPLEN=<f>   file holding decimal payload length (default sim/test_app.len)
//   +DUMP         enable FST/VCD waveform dump (off by default: long runs)
//
// Final line printed:  "TB_RESULT: PASS" or "TB_RESULT: FAIL <reason>"
// ============================================================================
`timescale 1ns/1ps

module tb_soc;

    // ------------------------------------------------------------------
    // Timing
    // ------------------------------------------------------------------
    localparam integer CLK_HALF_NS = 5;             // 100 MHz
    localparam integer CLKS_PER_BIT = 868;          // matches UART reset BAUDDIV
    localparam integer CLKS_PER_BIT_FAST = 87;      // +FASTBAUD debug mode (10x)
    integer bit_ns = CLKS_PER_BIT * 2 * CLK_HALF_NS;  // 8680 ns (set in scenario)
    localparam integer RESET_CYCLES = 20;
    // Global watchdog in clocks. UART load of ~3.3KB costs ~30M cycles;
    // allow generous headroom for the whole scenario.
    localparam integer TIMEOUT_CYCLES = 150_000_000;

    // ------------------------------------------------------------------
    // DUT I/O
    // ------------------------------------------------------------------
    reg         clk = 1'b0;
    reg         resetn = 1'b0;
    reg         uart_rxd = 1'b1;        // idle high
    wire        uart_txd;
    wire [7:0]  gpio_out;
    wire [7:0]  gpio_oe;
    reg  [7:0]  gpio_in = 8'hA5;        // constant stimulus per scenario

    always #CLK_HALF_NS clk = ~clk;

    // Boot ROM image path: parameter default (relative to repo root), plus
    // an optional runtime reload via +BOOT= (see initial block below).
    soc_top #(.BOOT_INIT_FILE("sw/boot/boot_rom.hex")) dut (
        .clk      (clk),
        .resetn   (resetn),
        .uart_rxd (uart_rxd),
        .uart_txd (uart_txd),
        .gpio_out (gpio_out),
        .gpio_oe  (gpio_oe),
        .gpio_in  (gpio_in)
    );

    // ------------------------------------------------------------------
    // Plusarg file names
    // ------------------------------------------------------------------
    reg [8*256-1:0] boot_file;
    reg [8*256-1:0] app_file;
    reg [8*256-1:0] appw_file;
    reg [8*256-1:0] len_file;
    reg fastbaud;
    reg preload;

    // ------------------------------------------------------------------
    // UART RX (DUT -> TB) decoder and byte log
    // ------------------------------------------------------------------
    localparam integer RXLOG_MAX = 65536;
    reg [7:0]  rxlog [0:RXLOG_MAX-1];
    integer    rx_count = 0;
    reg [7:0]  rxb;
    integer    bi;

    // Sliding 10-byte window for string matching
    reg [79:0] win = 80'h0;
    integer banner_count = 0;
    reg seen_exit   = 1'b0;
    reg seen_pass   = 1'b0;
    reg seen_fail   = 1'b0;
    reg seen_printf = 1'b0;
    reg seen_banner2 = 1'b0;

    // Match constants (10-byte packed windows)
    localparam [79:0] M_BANNER = {"K","R","V","3","2"," ","B","O","O","T"};
    localparam [79:0] M_PASS   = {"K","R","V","3","2","-","P","A","S","S"};
    localparam [79:0] M_FAIL   = {"K","R","V","3","2","-","F","A","I","L"};
    localparam [79:0] M_PRINTF = {"a","b","c","d",":","s","t","r",":","Z"};

    task rx_got_byte;                   // called with the decoded byte in rxb
        begin
            if (rx_count < RXLOG_MAX) begin
                rxlog[rx_count] = rxb;
            end
            rx_count = rx_count + 1;
            win = {win[71:0], rxb};
            if (win == M_BANNER) begin
                banner_count = banner_count + 1;
                if (seen_exit) seen_banner2 = 1'b1;
            end
            if (win == M_PASS)   seen_pass   = 1'b1;
            if (win == M_FAIL)   seen_fail   = 1'b1;
            if (win == M_PRINTF) seen_printf = 1'b1;
            if (win[47:0] == {"[","E","X","I","T","]"}) seen_exit = 1'b1;
            if (rxb >= 8'h20 && rxb < 8'h7F)
                $display("%0t TB-RX 0x%02x '%c'", $time/1000, rxb, rxb);
            else
                $display("%0t TB-RX 0x%02x", $time/1000, rxb);
        end
    endtask

    // Continuous TX-pin decoder: start edge -> mid-start -> 8 data bits.
    initial begin : uart_decode
        forever begin
            @(negedge uart_txd);
            #(bit_ns/2);                // middle of start bit
            if (uart_txd !== 1'b0) begin
                $display("%0t TB-WARN false start bit", $time/1000);
            end
            for (bi = 0; bi < 8; bi = bi + 1) begin
                #bit_ns;
                rxb[bi] = uart_txd;     // LSB first
            end
            #bit_ns;                    // middle of stop bit
            if (uart_txd !== 1'b1) begin
                $display("%0t TB-WARN bad stop bit for 0x%02x", $time/1000, rxb);
            end
            rx_got_byte;
        end
    end

    // ------------------------------------------------------------------
    // UART TX (TB -> DUT) sender
    // ------------------------------------------------------------------
    task uart_send(input [7:0] b);
        integer i;
        begin
            uart_rxd <= 1'b0;           // start
            #bit_ns;
            for (i = 0; i < 8; i = i + 1) begin
                uart_rxd <= b[i];       // LSB first
                #bit_ns;
            end
            uart_rxd <= 1'b1;           // stop
            #bit_ns;
            #(bit_ns/2);                // inter-byte idle
        end
    endtask

    // ------------------------------------------------------------------
    // GPIO pin monitor: app must drive oe[3:0]=4'hF and out[3:0]=4'h5
    // ------------------------------------------------------------------
    reg gpio_seen = 1'b0;
    always @(posedge clk) begin
        if (gpio_oe[3:0] == 4'hF && gpio_out[3:0] == 4'h5)
            gpio_seen <= 1'b1;
    end

    // ------------------------------------------------------------------
    // Cycle counter + global watchdog
    // ------------------------------------------------------------------
    integer cycles = 0;
    always @(posedge clk) cycles = cycles + 1;

    task tb_fail(input [8*128-1:0] reason);
        begin
            $display("TB_RESULT: FAIL %0s (at cycle %0d)", reason, cycles);
            $finish;
        end
    endtask

    initial begin
        #(TIMEOUT_CYCLES * 2 * CLK_HALF_NS);
        tb_fail("global timeout");
    end

    // ------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------
    task wait_rx_count(input integer target, input integer max_cycles,
                       input [8*64-1:0] what);
        integer c0;
        begin
            c0 = cycles;
            while (rx_count < target) begin
                @(posedge clk);
                if (cycles - c0 > max_cycles)
                    tb_fail({"timeout waiting for ", what});
            end
        end
    endtask

    // ------------------------------------------------------------------
    // App payload buffer
    // ------------------------------------------------------------------
    localparam integer APP_MAX = 65536;
    reg [7:0] app_bytes [0:APP_MAX-1];
    integer   app_len = 0;
    integer   lf, rc, i;

    // ------------------------------------------------------------------
    // Main scenario
    // ------------------------------------------------------------------
    integer base;
    initial begin : scenario
        // Resolve plusargs (defaults assume vvp runs from the repo root).
        if (!$value$plusargs("BOOT=%s", boot_file))
            boot_file = "sw/boot/boot_rom.hex";
        if (!$value$plusargs("APP=%s", app_file))
            app_file = "sim/test_app.bytes.hex";
        if (!$value$plusargs("APPW=%s", appw_file))
            appw_file = "sim/test_app.hex";
        if (!$value$plusargs("APPLEN=%s", len_file))
            len_file = "sim/test_app.len";

        // +FASTBAUD: debug speed-up. Force the UART BAUDDIV register to
        // 87 clk/bit and match the TB bit rate (10x faster). The default
        // run leaves the hardware reset value 868 untouched.
        fastbaud = $test$plusargs("FASTBAUD");
        if (fastbaud) begin
            bit_ns = CLKS_PER_BIT_FAST * 2 * CLK_HALF_NS;
            force dut.u_uart.bauddiv = CLKS_PER_BIT_FAST;
            $display("TB: FASTBAUD debug mode (87 clk/bit)");
        end

        // +PRELOAD: debug speed-up. Load the app image straight into RAM
        // and use the 'R' command instead of the UART 'L' upload.
        preload = $test$plusargs("PRELOAD");
        if (preload) begin
            $readmemh(appw_file, dut.u_bram_ram.mem);
            $display("TB: PRELOAD debug mode, RAM loaded from %0s", appw_file);
        end

        // Runtime (re)load of the boot ROM contents from boot_file. This
        // happens at time 0, long before reset is released.
        $readmemh(boot_file, dut.u_boot_rom.mem);
        $display("TB: boot ROM loaded from %0s", boot_file);

        $readmemh(app_file, app_bytes);
        lf = $fopen(len_file, "r");
        if (lf == 0) tb_fail("cannot open app length file");
        rc = $fscanf(lf, "%d\n", app_len);
        $fclose(lf);
        if (rc != 1 || app_len <= 0 || app_len > APP_MAX)
            tb_fail("bad app length");
        $display("TB: app payload %0d bytes from %0s", app_len, app_file);

`ifdef DUMP
        $dumpfile("tb_soc.fst");
        $dumpvars(0, tb_soc);
`endif

        // ---- reset ----
        resetn = 1'b0;
        repeat (RESET_CYCLES) @(posedge clk);
        resetn <= 1'b1;
        $display("%0t TB: reset released", $time/1000);

        // ---- 1. banner ("KRV32 BOOT\r\n" = 12 bytes) ----
        base = rx_count;
        wait_rx_count(base + 12, 5_000_000, "banner");
        if (banner_count < 1) tb_fail("banner not received");
        $display("%0t TB: banner OK", $time/1000);

        // ---- 2. echo test ----
        base = rx_count;
        uart_send(8'h45);               // 'E'
        uart_send(8'h55);
        wait_rx_count(base + 1, 5_000_000, "echo");
        if (rxlog[base] !== 8'h55)
            tb_fail("echo mismatch");
        $display("%0t TB: echo OK", $time/1000);

        // ---- 3. load app ----
        if (preload) begin
            uart_send(8'h52);           // 'R': run preloaded RAM image
            $display("%0t TB: 'R' sent, app running", $time/1000);
        end else begin
            base = rx_count;
            uart_send(8'h4C);           // 'L'
            uart_send(app_len[7:0]);    // uint32 LE length
            uart_send(app_len[15:8]);
            uart_send(app_len[23:16]);
            uart_send(app_len[31:24]);
            for (i = 0; i < app_len; i = i + 1)
                uart_send(app_bytes[i]);
            wait_rx_count(base + 1, 60_000_000, "load ack");
            if (rxlog[base] !== 8'h4B)  // 'K'
                tb_fail("load ack mismatch");
            $display("%0t TB: app loaded and acked, app running", $time/1000);
        end

        // ---- 4. app output ----
        while (!seen_pass && !seen_fail) @(posedge clk);
        if (seen_fail) begin
            // grab the failure-code bytes that follow "KRV32-FAIL"
            repeat (6) begin
                base = rx_count;
                wait_rx_count(base + 1, 2_000_000, "fail code");
            end
            tb_fail("app reported KRV32-FAIL");
        end
        if (!seen_printf) tb_fail("printf check string not seen");
        if (!gpio_seen) begin
            // give the pins a few more cycles (PASS may race the monitor)
            repeat (1000) @(posedge clk);
            if (!gpio_seen) tb_fail("GPIO pins never showed OUT=5,OE=F");
        end
        $display("%0t TB: app PASS, GPIO + printf verified", $time/1000);

        // ---- 5. exit + second banner ----
        while (!seen_exit) @(posedge clk);
        $display("%0t TB: [EXIT] seen", $time/1000);
        while (!seen_banner2) @(posedge clk);
        $display("%0t TB: second banner seen (return to bootloader)", $time/1000);

        $display("TB_RESULT: PASS (cycles=%0d)", cycles);
        $finish;
    end

endmodule
