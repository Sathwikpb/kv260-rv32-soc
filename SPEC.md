# SPEC.md — kv260-rv32-soc (Single Source of Truth)

A 5-stage pipelined RV32IM soft-core SoC for the Xilinx Kria KV260 (Zynq UltraScale+ MPSoC).
Users write C code, compile with riscv-none-elf-gcc, and load/run programs over UART at runtime.

## 1. CPU Core (`rtl/core/`)
- ISA: RV32IM (I base + M mul/div), `-march=rv32im -mabi=ilp32`. No compressed instructions.
- Pipeline: IF → ID → EX → MEM → WB, 5 stages, single issue, in-order.
- Branch/jump: predict NOT taken; JAL/JALR/branch resolved in EX; taken branch flushes IF and ID (2-cycle penalty).
- Forwarding: EX/MEM → EX and MEM/WB → EX on both ALU operand inputs; MEM/WB → MEM store-data forwarding.
- Hazard: 1-cycle load-use stall (freeze IF/ID, bubble into EX).
- Multiplier: single-cycle or DSP-pipelined MUL/MULH/MULHSU/MULHU. Divider: iterative, 32-cycle DIV/DIVU/REM/REMU (stall pipeline while busy).
- CSRs: mstatus(0x300), mtvec(0x305), mepc(0x341), mcause(0x342), mcycle(0xB00), minstret(0xB02) + read-only high halves. CSRRW/CSRRS/CSRRC + immediate forms.
- Traps: ecall (mcause=11), ebreak (mcause=3), illegal instruction (mcause=2) → jump mtvec, mepc=faulting PC. mret returns from mepc. No interrupts in v1 (mie/mip optional stubs).
- Reset PC = 0x0000_0000.
- Language: SystemVerilog, synthesizable, iverilog-compatible (iverilog -g2012).

### Core file list
- `rtl/core/rv32_core.sv` — pipeline top: 5 stages, forwarding unit, hazard unit. Port contract:
  ```
  module rv32_core(
    input  wire        clk, resetn,
    output wire [31:0] imem_addr,  input wire [31:0] imem_rdata,   // instr fetch, 1-cycle sync read OK
    output wire [31:0] dmem_addr,  output wire [31:0] dmem_wdata,
    output wire [3:0]  dmem_wstrb, output wire dmem_req, input wire [31:0] dmem_rdata,
    output wire        trap_taken  // debug
  );
  ```
  Memory interfaces are simple synchronous: address presented in cycle N, rdata valid cycle N+1 (matches Xilinx BRAM). dmem_req asserted for any load/store; dmem_wstrb byte enables (0 for loads).
- `rtl/core/rv32_alu.sv` — combinational ALU (add/sub/sll/slt/sltu/xor/srl/sra/or/and).
- `rtl/core/rv32_muldiv.sv` — M-extension unit. Port: `start, op[2:0], a[31:0], b[31:0], busy, result[31:0], done`.
- `rtl/core/rv32_regs.sv` — 32×32 register file, 2 async read ports, 1 sync write, x0 hardwired 0.
- `rtl/core/rv32_csr.sv` — CSR file + trap logic.

## 2. SoC (`rtl/soc/`)
Clock 100 MHz. Reset active-low `resetn` (synchronize internally if needed).

### Memory map (BYTE addresses, 32-bit word-aligned accesses)
| Region    | Base         | Size  | Notes |
|-----------|--------------|-------|-------|
| Boot ROM  | 0x0000_0000  | 4 KB  | prebuilt UART bootloader, read-only, `$readmemh("boot_rom.hex")` |
| Main RAM  | 0x1000_0000  | 64 KB | R/W, byte-writable, `$readmemh("ram_init.hex")` optional init |
| UART      | 0x4000_0000  | 256 B | regs below |
| GPIO      | 0x4000_1000  | 256 B | regs below |

### UART registers (base 0x4000_0000)
- +0x00 TXDATA (W): write byte → transmit. +0x04 RXDATA (R): read received byte, clears rx_valid.
- +0x08 STATUS (R): bit0 = rx_valid, bit1 = tx_busy.
- +0x0C BAUDDIV (RW, reset 868): clk_per_bit = BAUDDIV (868 → 115200 @ 100 MHz). 8N1.
- Module: `rtl/soc/uart.sv`. Ports: clk, resetn, bus interface (addr[3:0], wdata, wstrb, req, rdata), uart_rxd (in), uart_txd (out). Include rx double-flop synchronizer + 16×... no — direct mid-bit sampling with BAUDDIV counter is fine.

### GPIO registers (base 0x4000_1000), 8-bit
- +0x00 OUT (RW), +0x04 IN (R), +0x08 DIR (RW, 1=output).
- Module: `rtl/soc/gpio.sv`. Ports: clk, resetn, bus iface, gpio_out[7:0], gpio_in[7:0], gpio_oe[7:0].

### RAM/ROM
- `rtl/soc/bram_ram.sv` — 64KB, 16384×32, TRUE DUAL-PORT inferred BRAM, synchronous reads: port A = instruction fetch (read-only, 32-bit), port B = data (RW, 4 byte-write lanes). Generic `INIT_FILE` param, `$readmemh` if non-empty.
- `rtl/soc/boot_rom.sv` — 4KB, 1024×32, dual-port, synchronous reads, both ports read-only: port A = instruction fetch, port B = data reads (bootloader rodata). `$readmemh` via INIT_FILE param.

### SoC top — EXACT port contract
```
module soc_top(
  input  wire       clk,        // 100 MHz from PS FCLK_CLK0
  input  wire       resetn,     // from PS FCLK_RESET0_N
  input  wire       uart_rxd,   // from PS UART1_TXD (EMIO)
  output wire       uart_txd,   // to   PS UART1_RXD (EMIO)
  output wire [7:0] gpio_out, gpio_oe,
  input  wire [7:0] gpio_in
);
```
`rtl/soc/soc_top.sv`: instantiates rv32_core + address decoder (combinational dmem read mux with 1-cycle registered select for the sync-read peripherals), bram_ram, boot_rom, uart, gpio.
Instruction fetch: ROM at 0x0..., RAM at 0x1...; data bus: ROM/RAM/UART/GPIO. Misaligned access: ignore (GCC won't emit).

## 3. Bootloader protocol (in Boot ROM, prebuilt `boot_rom.hex`)
Reset → PC 0. Bootloader polls UART and accepts commands at 115200 8N1:
- `'L'` (0x4C): host sends uint32 LE length N (≤ 65536), then N payload bytes → written to RAM at 0x1000_0000; boot sends back 'K' then jumps to 0x1000_0000.
- `'E'`: echo next byte back (link test).
- `'R'`: jump to 0x1000_0000 (run whatever is already in RAM).
- Also send banner "KRV32 BOOT\r\n" right after reset.
Bootloader source: `sw/boot/boot.c` + `sw/boot/boot.ld` (ROM at 0x0, uses only first 4KB, small .data/.bss in RAM OK but must be self-initializing; simplest: no .data, stack at 0x1000_F000).

## 4. Software (`sw/`)
- `sw/link.ld` — app linker script: .text/.rodata/.data/.bss at 0x1000_0000, stack top 0x1000_F000, `_start` entry.
- `sw/crt0.S` — set sp, copy .data (ROM-less so mostly zero-init .bss), call main, on return write UART "EXIT" marker or loop.
- `sw/hal.h/.c` — uart_putc/getc/puts, gpio helpers, putchar-backed minimal printf (or tiny embedded printf).
- `sw/Makefile` — PREFIX ?= riscv-none-elf-, CFLAGS `-march=rv32im -mabi=ilp32 -O2 -ffreestanding -nostdlib`, targets: build ELF → `llvm-objcopy`/`riscv objcopy` binary → `tools/bin2hex.py` → `.hex` (32-bit words, one hex word per line, for $readmemh).
- Examples: `sw/examples/01_hello` (UART hello + echo), `sw/examples/02_blink` (GPIO toggle), `sw/examples/03_coremark_lite` or fibonacci/benchmark printing cycle counts via mcycle.
- `tools/uart_loader.py` — pyserial host tool: `--port COMx --baud 115200 load program.bin` (sends 'L' protocol, waits 'K'), `run`, `echo` self-test, then interactive terminal mode (relay stdin/stdout).
- `tools/bin2hex.py` — binary → $readmemh hex (little-endian bytes packed into 32-bit words).

## 5. Vivado integration (`vivado/`) — target Vivado 2026.1, part/board: KV260 (xck26-sfvc784-2LV-c)
CRITICAL HARDWARE FACT: the KV260's onboard USB-UART bridge is wired to PS MIO and is NOT reachable from PL fabric. Therefore the soft core's UART and GPIO go to the carrier card PMOD connector (3.3V LVCMOS) and the user connects a cheap USB-TTL adapter (CP2102/FTDI). The Zynq PS is used ONLY as clock+reset source (FCLK_CLK0=100MHz, FCLK_RESET0_N). PS UART/EMIO bridging is documented as an advanced option only.
- `vivado/create_project.tcl` — project, adds rtl/ sources, runs bd.tcl, generates wrapper, synth/impl/bitstream.
- `vivado/bd.tcl` — block design: Zynq UltraScale+ PS (KV260 board preset), FCLK_CLK0=100MHz, FCLK_RESET0_N enabled; instantiate soc_top as module reference; connect FCLK_CLK0→clk, FCLK_RESET0_N→resetn; make uart_rxd, uart_txd, gpio_out[7:0], gpio_oe[7:0], gpio_in[7:0] external.
- `vivado/kv260.xdc` — PMOD constraints (research exact KV260 carrier PMOD pin numbers + connector name; cite source in comment; LVCMOS33). Suggested mapping: PMOD pin1=uart_txd, pin2=uart_rxd, pins3-6=gpio_out[0:3], pins7-8=gpio_in[0:1].
- Prebuilt `vivado/hex/boot_rom.hex` committed so bitstream builds out-of-the-box.

## 6. Verification (gate, sandbox)
- Sim: `sim/tb_soc.sv` drives clk/reset, preloads boot_rom.hex + test program into RAM model, captures uart_txd bytes (bit-level decoder in TB at 115200), asserts expected output string.
- Test program: compiled in sandbox with clang --target=riscv32 (or prebuilt riscv gcc), must print "KRV32-PASS" via UART MMIO after exercising: ALU ops, loads/stores (byte/half/word), branches, JAL/JALR, MUL/DIV, CSR mcycle read, load-use hazard cases, store-forwarding cases, call/ret, .data/.bss.
- Sim must print exact banner + PASS string. iverilog -g2012.

## 7. Docs
- `docs/README.md`: full 0→100 guide — install Vivado 2026.1 + xpack riscv-none-elf-gcc on Windows, build bitstream (one command), program via JTAG, open serial, load C app with uart_loader.py, expected output, architecture explanation, how the pipeline works (for learning), troubleshooting.

## File layout (repo root = /mnt/agents/output/kv260-rv32-soc)
```
rtl/core/*.sv  rtl/soc/*.sv  sim/tb_soc.sv  sim/run_sim.sh
sw/boot/  sw/examples/  sw/crt0.S sw/link.ld sw/Makefile sw/hal.*
tools/uart_loader.py tools/bin2hex.py
vivado/create_project.tcl vivado/bd.tcl vivado/kv260.xdc vivado/hex/
docs/README.md  SPEC.md (copy at repo root)
```
