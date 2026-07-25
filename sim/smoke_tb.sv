// ============================================================================
// smoke_tb.sv — quick generic "load and watch" bench for example programs.
//
// Preloads a word-hex image into RAM (+APPW=<file>, default sim/test_app.hex),
// forces UART BAUDDIV=87 (10x), sends 'R' after the banner, then prints every
// decoded UART byte for +CYCLES=n clocks (default 3M) and dumps gpio_out
// changes. For human/scripted eyeballing of the examples — the rigorous
// proof is tb_soc.sv.
// ============================================================================
`timescale 1ns/1ps

module smoke_tb;

    reg         clk = 1'b0;
    reg         resetn = 1'b0;
    reg         uart_rxd = 1'b1;
    wire        uart_txd;
    wire [7:0]  gpio_out;
    wire [7:0]  gpio_oe;
    reg  [7:0]  gpio_in = 8'hA5;

    always #5 clk = ~clk;

    soc_top #(.BOOT_INIT_FILE("sw/boot/boot_rom.hex")) dut (
        .clk(clk), .resetn(resetn), .uart_rxd(uart_rxd), .uart_txd(uart_txd),
        .gpio_out(gpio_out), .gpio_oe(gpio_oe), .gpio_in(gpio_in)
    );

    localparam integer BIT_NS = 870;    // 87 clk/bit (forced below)

    integer cycles = 0;
    always @(posedge clk) cycles = cycles + 1;

    reg [7:0] last_gpio = 8'hxx;
    always @(posedge clk) begin
        if (gpio_out !== last_gpio) begin
            last_gpio <= gpio_out;
            $display("%0t GPIO out=%02x oe=%02x", $time/1000, gpio_out, gpio_oe);
        end
    end

    // UART TX-pin decoder
    reg [7:0] rxb;
    integer bi;
    initial begin : dec
        forever begin
            @(negedge uart_txd);
            #(BIT_NS/2);
            for (bi = 0; bi < 8; bi = bi + 1) begin #BIT_NS; rxb[bi] = uart_txd; end
            #BIT_NS;
            if (rxb >= 8'h20 && rxb < 8'h7F) $write("%c", rxb);
            else if (rxb == 8'h0d) ;
            else $write("\n");
        end
    end

    task uart_send(input [7:0] b);
        integer i;
        begin
            uart_rxd <= 1'b0; #BIT_NS;
            for (i = 0; i < 8; i = i + 1) begin uart_rxd <= b[i]; #BIT_NS; end
            uart_rxd <= 1'b1; #BIT_NS;
        end
    endtask

    reg [8*256-1:0] appw_file;
    integer max_cycles;
    initial begin
        if (!$value$plusargs("APPW=%s", appw_file))
            appw_file = "sim/test_app.hex";
        if (!$value$plusargs("CYCLES=%d", max_cycles))
            max_cycles = 3_000_000;
        force dut.u_uart.bauddiv = 87;
        $readmemh(appw_file, dut.u_bram_ram.mem);
        $display("SMOKE: preloaded %0s, running %0d cycles", appw_file, max_cycles);

        repeat (20) @(posedge clk);
        resetn <= 1'b1;
        repeat (2000) @(posedge clk);   // banner is on its way
        uart_send(8'h52);               // 'R'
        wait (cycles >= max_cycles);
        $display("\nSMOKE: done");
        $finish;
    end

endmodule
