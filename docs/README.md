# KRV32 — a RISC-V soft-core SoC on the Kria KV260

A complete, beginner-friendly System-on-Chip built around a hand-written
**5-stage pipelined RV32IM CPU**, targeting the **Xilinx Kria KV260** FPGA
board. You write C code on your PC, compile it with the RISC-V GCC toolchain,
and upload it to the board **over a serial cable at runtime** — no
re-synthesis, no Vivado in the loop while you develop software.

This guide takes you from zero to running your own C programs, and explains
how the CPU works along the way. It assumes you know microcontrollers
(STM32-class peripherals: UART, GPIO) but are new to FPGAs and RISC-V.

## What this is

- **RV32IM CPU, 5-stage pipeline** (IF/ID/EX/MEM/WB), single issue, in-order,
  running at **100 MHz** — full base integer ISA plus hardware multiply/divide.
- **64 KB main RAM** (block RAM) for your programs, byte-writable.
- **4 KB boot ROM** containing a UART bootloader, so programs are loaded over
  serial every time you press reset — think of it as a tiny ROM monitor.
- **UART peripheral** (115200 8N1, programmable baud divider) — your console.
- **8-bit GPIO peripheral** on the carrier-card Pmod connector — LEDs, buttons.
- **Bare-metal C development** with `riscv-none-elf-gcc`: a small HAL gives
  you `printf`, UART, GPIO and cycle-counter helpers (`sw/hal.h`).
- **Host loader tool** (`tools/uart_loader.py`, Python + pyserial) that sends
  your compiled `.bin` to the bootloader and doubles as a serial terminal.
- **One-command FPGA build**: a Tcl script creates the Vivado project, builds
  the block design, and produces a bitstream.
- **Self-checking simulation** (Icarus Verilog) that proves the whole stack —
  bootloader, UART protocol, CPU, and a test app — end to end.

The Zynq Processing System (PS) on the KV260 is used **only as a clock and
reset source**; everything you interact with lives in the programmable logic
(PL). The CPU, memory, and peripherals are ~1500 lines of readable,
commented SystemVerilog — the point of this project is that you can
understand every line.

## Architecture

### Block diagram

```
                        Kria KV260 board
 +------------------------------------------------------------------+
 |  Zynq UltraScale+ PS          Programmable Logic (PL)            |
 |  (used for clock/reset only)                                     |
 |                                                                  |
 |   FCLK_CLK0 (100 MHz) ----+--> +-----------------------------+   |
 |   FCLK_RESET0_N ----------+--> |         soc_top             |   |
 |                                |                             |   |
 |                                |   +--------------------+    |   |
 |                                |   | rv32_core          |    |   |
 |                                |   | IF/ID/EX/MEM/WB    |    |   |
 |                                |   | RV32IM + CSRs      |    |   |
 |                                |   +--+-------------+---+    |   |
 |                                |      | imem        | dmem   |   |
 |                                |  +---v--+      +---v----+   |   |
 |                                |  | addr |      | addr   |   |   |
 |                                |  |decode|      | decode |   |   |
 |                                |  +--+---+      +--+---+---+   |   |
 |                                |     |            |   |   |    |   |
 |                                |  +--v------+  +--v---v+  |    |   |
 |                                |  | boot_rom|  |bram_ram|  |    |   |
 |                                |  | 4KB     |  | 64KB   |  |    |   |
 |                                |  | 2-port  |  | 2-port |  |    |   |
 |                                |  +---------+  +--------+  |    |   |
 |                                |                     +-----v--+ |   |
 |                                |              +------+ UART   | |   |
 |                                |              |      | 8-bit  | |   |
 |                                |              |      | GPIO   | |   |
 |                                |              |      +--------+ |   |
 |                                +--------------|----------------+   |
 +-----------------------------------------------|--------------------+
                                                 | uart_txd / uart_rxd
                                                 | gpio_out[3:0] / gpio_in[1:0]
                                          Pmod connector J2
                                                 |
                                    3.3V USB-TTL adapter (CP2102/FTDI)
                                                 |
                                              USB to PC
```

Both memories are **true dual-port block RAM**: port A serves instruction
fetch, port B serves data loads/stores, so the CPU fetches the next
instruction and accesses data in the same cycle with no contention.

### Memory map

| Region   | Base address   | Size  | Notes |
|----------|----------------|-------|-------|
| Boot ROM | `0x0000_0000`  | 4 KB  | UART bootloader, read-only, starts at reset (PC = 0) |
| Main RAM | `0x1000_0000`  | 64 KB | Your program lives here; stack top `0x1000_F000` |
| UART     | `0x4000_0000`  | 256 B | registers below |
| GPIO     | `0x4000_1000`  | 256 B | registers below |

All accesses are 32-bit word-aligned. Reads have 1-cycle latency
(synchronous block RAM). Unmapped reads return `0xDEAD_BEEF`; unmapped
fetches return a NOP.

### UART registers (base `0x4000_0000`)

| Offset | Name    | Access | Description |
|--------|---------|--------|-------------|
| `+0x00` | TXDATA  | W | write a byte to transmit |
| `+0x04` | RXDATA  | R | read received byte (clears `rx_valid`) |
| `+0x08` | STATUS  | R | bit0 = `rx_valid`, bit1 = `tx_busy` |
| `+0x0C` | BAUDDIV | RW | clocks per bit; reset **868** = 115200 baud @ 100 MHz. 8N1, no flow control |

### GPIO registers (base `0x4000_1000`)

| Offset | Name | Access | Description |
|--------|------|--------|-------------|
| `+0x00` | OUT | RW | output value (8-bit) |
| `+0x04` | IN  | R  | pin input value (8-bit) |
| `+0x08` | DIR | RW | direction per bit: 1 = output, 0 = input |

On the default pinout (`vivado/kv260.xdc`), `gpio_out[3:0]` and
`gpio_in[1:0]` are wired to Pmod J2; the rest are not pinned out
(`gpio_in[7:2]` read back as 0).

### The boot protocol

On reset the CPU starts at PC 0, inside the boot ROM
(`sw/boot/boot.c`). It prints the banner and then waits for one-byte
commands at 115200 8N1:

```
KRV32 BOOT
```

| Command | Effect |
|---------|--------|
| `'L'`   | **Load**: host sends a uint32 little-endian length N (≤ 65536), then N payload bytes. The bootloader stores them at `0x1000_0000`, replies `'K'`, and jumps to `0x1000_0000`. |
| `'E'`   | **Echo**: echoes the next byte back — a link self-test. |
| `'R'`   | **Run**: jump to `0x1000_0000` (run whatever is already in RAM). |

When your application's `main()` returns, the C runtime (`sw/crt0.S`)
prints `[EXIT]` and jumps back to address 0 — the banner reappears and the
bootloader is ready for the next command. You never need to touch Vivado
again after the bitstream is programmed.

### The pipeline

```
         +--------+   +--------+   +------------------+   +--------+   +--------+
         |   IF   |-->|   ID   |-->|        EX        |-->|  MEM   |-->|   WB   |
         | fetch  |   | decode |   | ALU / mul-div /  |   | dmem   |   | write- |
         | PC->imem|  | + regs |   | branch resolve / |   | read   |   | back   |
         |        |   |        |   | CSR / trap       |   | data   |   |        |
         +--------+   +--------+   +--+-----------+---+   +---+----+   +----+---+
                                      ^           |           |           |
                                      |           |           |           |
            forwarding: EX/MEM ------>+           |           |           |
            forwarding: MEM/WB ------>+-----------+-----------+-----------+
            store data: forwarded rs2 (EX) ---> dmem_wdata
```

- **IF** — present the PC to instruction memory (synchronous read: the
  instruction arrives next cycle).
- **ID** — decode the instruction, read the register file.
- **EX** — ALU, multiply/divide, CSR access, and **branch/jump resolution**.
  Loads and stores also drive the data bus here, so their data arrives in MEM.
- **MEM** — data memory read data arrives; byte/halfword loads are aligned
  and sign/zero-extended.
- **WB** — write the result back to the register file.

Section "How the CPU works" below explains forwarding, stalls, and branches
in plain language.

## Repository layout

```
kv260-rv32-soc/
├── SPEC.md                  # single source of truth: ISA, memory map, protocol
├── rtl/
│   ├── core/                # the CPU
│   │   ├── rv32_core.sv     #   5-stage pipeline: fetch, decode, forwarding, hazards
│   │   ├── rv32_alu.sv      #   combinational ALU (add/sub/shifts/logic/compare)
│   │   ├── rv32_muldiv.sv   #   M extension: pipelined MUL, 32-cycle iterative DIV
│   │   ├── rv32_regs.sv     #   32x32 register file (x0 hardwired to 0)
│   │   └── rv32_csr.sv      #   CSR file + trap logic (mtvec/mepc/mcause/mcycle/...)
│   └── soc/                 # the chip around the CPU
│       ├── soc_top.sv       #   top level: address decoder + everything wired up
│       ├── boot_rom.sv      #   4 KB ROM (dual port) holding the bootloader
│       ├── bram_ram.sv      #   64 KB RAM (dual port, byte-write lanes)
│       ├── uart.sv          #   UART peripheral (TX/RX + baud divider)
│       └── gpio.sv          #   8-bit GPIO peripheral
├── sw/
│   ├── boot/
│   │   ├── boot.c           #   the UART bootloader that lives in the boot ROM
│   │   └── boot.ld          #   its linker script (ROM at 0x0)
│   ├── crt0.S               #   C runtime: stack, .data/.bss, call main, [EXIT]
│   ├── link.ld              #   application linker script (RAM at 0x1000_0000)
│   ├── hal.h / hal.c        #   uart_*, gpio_*, printf, cycle counters, delay
│   ├── Makefile             #   builds boot ROM + all examples (see targets inside)
│   └── examples/
│       ├── 01_hello/main.c  #   UART hello + typed-character echo
│       ├── 02_blink/main.c  #   GPIO knight-rider pattern on OUT[3:0]
│       └── 03_benchmark/main.c  # mul/div mix, prints cycles/instructions/CPI
├── tools/
│   ├── uart_loader.py       #   host tool: load/run/echo/terminal over serial
│   └── bin2hex.py           #   .bin -> $readmemh .hex (for ROM/RAM init)
├── sim/
│   ├── tb_soc.sv            #   end-to-end testbench (UART decoder, self-checking)
│   ├── run_sim.sh           #   one-command simulation run (iverilog + vvp)
│   └── prebuilt/            #   ready-to-load .bin/.elf/.hex of the examples
├── vivado/
│   ├── create_project.tcl   #   one-command Vivado build -> bitstream
│   ├── bd.tcl               #   block design: PS clock/reset + soc_top
│   ├── kv260.xdc            #   Pmod J2 pin constraints (LVCMOS33)
│   └── hex/boot_rom.hex     #   prebuilt bootloader, so the build works out of the box
└── docs/
    ├── README.md            #   this file
    └── hardware-setup.md    #   wiring, power, JTAG programming, psu_init
```

## Prerequisites

You need, on a Windows PC:

1. **Vivado ML 2026.1** (assumed installed at `D:\XILINX_2026`). During
   installation you must tick *Devices → SoC → Zynq UltraScale+ MPSoC*, and
   install the cable drivers. The free Standard license covers the K26 part.
   Only needed to build/program the bitstream — not for day-to-day coding.
2. **RISC-V GCC toolchain (xpack)** — for compiling C:
   - Download the Windows zip of **riscv-none-elf-gcc-xpack** from
     <https://github.com/xpack-dev-tools/riscv-none-elf-gcc-xpack/releases>
     (pick the latest `-win32-x64.zip`).
   - Extract it somewhere without spaces, e.g. `C:\tools\xpack-riscv`.
   - Add its `bin` folder (the one containing `riscv-none-elf-gcc.exe`)
     to your `PATH` (Settings → Environment Variables).
   - Verify in a new terminal:
     ```
     riscv-none-elf-gcc --version
     ```
   - You also need **GNU make**. Easiest: install it via
     [Chocolatey](https://chocolatey.org/) (`choco install make`), use the
     one bundled with MSYS2/Git for Windows, or build inside WSL instead.
3. **Python 3** with pyserial (for the loader):
   ```
   pip install pyserial
   ```
4. **A 3.3 V USB-TTL serial adapter** (CP2102 or FT232RL recommended; CH340
   works but double-check it is strapped for 3.3 V logic — many CH340 boards
   are 5 V only and the K26 I/Os are **not** 5 V tolerant), plus three
   female-female dupont jumper wires.
5. The **KV260 board**, its **12 V power supply** (not included with the
   kit!), and a micro-USB cable for JTAG.

Wiring and the full shopping list (including the Pmod pin table) are in
[docs/hardware-setup.md](hardware-setup.md). The short version: the soft
core's UART and GPIO come out on **Pmod connector J2**; J2 pin 1 is
`uart_txd`, pin 2 is `uart_rxd`, pins 5/11 are GND. Cross TX/RX when
connecting to the adapter (FPGA TXD → adapter RXD, adapter TXD → FPGA RXD,
GND → GND), and never connect the adapter's VCC pin.

## Quickstart: zero to running C in one sitting

### (a) Build the bitstream (~10–20 minutes, once)

Open a terminal (cmd or PowerShell) in the repo and run:

```
cd vivado
D:\XILINX_2026\Vivado\2026.1\bin\vivado.bat -mode batch -source create_project.tcl
```

(or add `D:\XILINX_2026\Vivado\2026.1\bin` to `PATH` and just say
`vivado -mode batch -source create_project.tcl`).

The script creates the project under `vivado/build`, adds all RTL, builds
the block design (Zynq PS as clock/reset source + `soc_top`), synthesizes,
implements, and writes the bitstream. When it finishes it prints a
`BUILD COMPLETE` banner with timing slack (WNS/WHS must be ≥ 0) and the
bitstream path:

```
vivado/build/krv32_soc.runs/impl_1/krv32_bd_wrapper.bit
```

A prebuilt bootloader (`vivado/hex/boot_rom.hex`) is committed, so this
works out of the box with no software toolchain installed.

### (b) Program the FPGA — and the psu_init gotcha

The soft core's 100 MHz clock comes from the Zynq PS, and the PS clock tree
is only configured when `psu_init` runs. The easiest flow: power the board,
wait ~15 s for the SOM to boot its factory QSPI firmware (which runs
psu_init), then use Vivado → *Open Hardware Manager → Auto Connect →
Program Device* with the `.bit` from step (a). If the board is cold-booted
in JTAG mode instead, you must run psu_init yourself via Vitis/XSCT first —
both flows are walked through step by step in
[docs/hardware-setup.md §5](hardware-setup.md). **Symptom of forgetting
psu_init: programming "succeeds" but the board is totally dead (no banner).**

### (c) Wire the serial adapter and see the banner

1. With the board powered, connect three dupont wires between Pmod **J2**
   and the USB-TTL adapter:

   | J2 pin | Signal     | Adapter pin |
   |--------|------------|-------------|
   | 1      | `uart_txd` | **RXD**     |
   | 2      | `uart_rxd` | **TXD**     |
   | 5 (or 11) | GND     | **GND**     |

2. Plug the adapter into the PC and find its COM port in Device Manager
   (e.g. `COM5`). Note: this is the **adapter's** port, not the KV260's own
   micro-USB port — that one belongs to the PS.
3. Open PuTTY or TeraTerm: Serial, your COM port, **115200 8N1**, no flow
   control.
4. Press the carrier reset button (**SW2**). You should see:

   ```
   KRV32 BOOT
   ```

That banner is printed by the bootloader running on *your* CPU. Everything
from here is software.

### (d) Load a prebuilt example

The repo ships ready-to-load binaries of the examples in `sim/prebuilt/`,
so you can try the board before installing any toolchain:

```
python tools/uart_loader.py --port COM5 load sim/prebuilt/01_hello.bin
```

(Use your COM port. Close PuTTY first — only one program can own the port.)

### (e) Expected output

```
loading sim\prebuilt\01_hello.bin: 1236/1236 bytes
load OK: 1236 bytes at 0x10000000, application started
[terminal] relaying stdin/stdout; Ctrl-] or Ctrl-C to exit
Hello from KRV32 on KV260!
Type characters to echo them back...
```

The loader switches to terminal mode after loading, so anything you type is
echoed back by the program running on the soft core. Exit with `Ctrl-]`.

Try the others too: `sim/prebuilt/02_blink.bin` prints a GPIO pattern walk
(wire LEDs to J2 pins 3, 4, 7, 8 through ≥330 Ω resistors to see it), and
`sim/prebuilt/03_benchmark.bin` prints cycle/instruction counts and a CPI
estimate measured with the `mcycle`/`minstret` CSRs.

Other loader commands:

```
python tools/uart_loader.py --port COM5 echo   # link self-test ('E' + 0x55)
python tools/uart_loader.py --port COM5 run    # re-run what's already in RAM
python tools/uart_loader.py --port COM5 term   # terminal only
```

Add `--no-term` to `load`/`run` if you want to watch the output in PuTTY
instead of the built-in terminal. `--baud` exists if you ever change
BAUDDIV; the default 115200 matches the hardware reset value.

### (f) Rebuild the software from source

With the xpack toolchain and make on your PATH:

```
make -C sw all PREFIX=riscv-none-elf-
```

This builds the boot ROM (`sw/boot/boot_rom.hex`) and every example
(`sw/examples/<name>/main.{elf,bin,hex}`). `make -C sw clean` removes the
build products. Then load your fresh binary:

```
python tools/uart_loader.py --port COM5 load sw\examples\01_hello\main.bin
```

Note: rebuilding the boot ROM only changes the file on disk — the copy
inside the FPGA bitstream is fixed until you rebuild the bitstream. In
practice you rarely touch the bootloader; it is just the delivery
mechanism. (If you do change it, copy the new `boot_rom.hex` over
`vivado/hex/boot_rom.hex` and re-run step (a).)

### (g) Write your own C program

The HAL (`sw/hal.h`) gives you blocking UART, a minimal `printf`
(`%d %i %u %x %s %c %%`), GPIO helpers, and cycle counters. A minimal
program:

```c
/* sw/examples/04_myapp/main.c */
#include "hal.h"

int main(void)
{
    printf("my first KRV32 program\n");

    gpio_dir(0x0F);                 /* OUT[3:0] = outputs          */
    uint32_t t0 = cycle_count();    /* mcycle CSR                  */

    for (uint32_t i = 0; i < 10; i++) {
        gpio_write((uint8_t)i);
        printf("i=%u  cycles=%u\n", i, cycle_count() - t0);
        delay_cycles(50000000u);    /* ~0.5 s at 100 MHz           */
    }

    printf("done, back to bootloader\n");
    return 0;   /* crt0 prints [EXIT] and re-enters the bootloader  */
}
```

To build it, follow the same pattern as the other examples:

1. Create the folder `sw/examples/04_myapp/` and put `main.c` in it.
2. Add `examples/04_myapp` to the `EXAMPLES` list at the top of
   `sw/Makefile` (the pattern rules there turn any `<dir>/main.c` into
   `<dir>/main.bin`, linked with `crt0.o` + `hal.o` against `link.ld`).
3. Build and load:
   ```
   make -C sw examples PREFIX=riscv-none-elf-
   python tools/uart_loader.py --port COM5 load sw\examples\04_myapp\main.bin
   ```

Rules of the road: your program is loaded at `0x1000_0000` and must fit in
64 KB total (the linker script's `ASSERT` enforces that `.text + .rodata +
.data + .bss` stay below the stack at `0x1000_F000`). There is no libc
(`-ffreestanding -nostdlib`) — use the HAL, not `stdio.h`.

## How the CPU works (the learning section)

Open `rtl/core/rv32_core.sv` — it is one file, heavily commented, and this
section is a guided tour.

### The five stages in plain language

A pipeline is an assembly line: while one instruction executes, the next is
being decoded and the one after that is being fetched. Each stage takes one
clock cycle (10 ns at 100 MHz), so ideally the CPU *finishes* one
instruction per cycle even though each instruction *takes* five cycles.

- **IF (fetch)** drives `imem_addr = pc`. The block RAM is synchronous, so
  the instruction word arrives one cycle later — the RAM's output register
  *is* the IF/ID pipeline register. A small "skid register" (`hold_*`)
  captures the instruction if the pipeline stalls, because a RAM output
  can't be paused.
- **ID (decode)** is a big combinational `case` on the opcode that produces
  control signals (`dec_*`) and reads the register file (`rv32_regs.sv`).
  `x0` is hardwired to zero.
- **EX (execute)** does the real work: the ALU (`rv32_alu.sv`), the
  mul/div unit (`rv32_muldiv.sv`), CSR reads/writes (`rv32_csr.sv`), and —
  importantly — **branch resolution and the data-memory request**.
- **MEM (memory)** is where load data arrives from the synchronous RAM;
  byte/halfword loads get aligned and extended here.
- **WB (write-back)** writes the final value into the register file. The
  register file has a same-cycle write-through bypass, so an instruction in
  ID can read a value being written in WB in the same cycle.

### Forwarding vs. stalling

A pipeline hazard: an instruction needs a value that the previous
instruction hasn't written back yet. Consider:

```asm
addi x1, x0, 5      # x1 = 5
add  x2, x1, x1     # needs x1 immediately
```

When `add` is in EX, `addi` is in MEM — its result exists (in the EX/MEM
pipeline register) but isn't in the register file yet. Instead of stalling,
the **forwarding unit** (the `fwd_a`/`fwd_b` muxes in EX) routes the value
straight from EX/MEM — or from MEM/WB — into the ALU inputs. Most
back-to-back dependencies therefore cost **zero** penalty cycles.

The one case forwarding can't solve is **load-use**:

```asm
lw   x1, 0(x3)      # data arrives only in MEM
add  x2, x1, x1     # needed it in EX — one cycle too early
```

Load data simply doesn't exist yet when the consumer reaches EX, so the
**hazard unit** (`load_use` signal) freezes IF/ID for exactly one cycle and
inserts a bubble into EX; after that, MEM/WB→EX forwarding delivers the
value. That single cycle is the only data-hazard stall in the design.

### Branches: resolved in EX, 2-cycle penalty

The core **predicts not-taken** (keep fetching PC+4). Branch and jump
targets are computed in EX with a dedicated adder, so by the time a taken
branch is known, two younger instructions are already in flight (one in ID,
one being fetched). Both are flushed — the *2-cycle taken-branch penalty*.
Not-taken branches cost nothing. Jumps (JAL/JALR) always pay the 2 cycles.
`trap_taken`-style redirects (traps, `mret`) flush exactly the same way.
Consequence for your C code: tight loops are cheap, and the compiler's
branch layout matters a little.

### Multiply and divide (the M extension)

`MUL/MULH/MULHSU/MULHU` complete in a single EX cycle (mapped to DSP slices
by the synthesizer). `DIV/DIVU/REM/REMU` use an iterative divider in
`rv32_muldiv.sv` that takes ~32 cycles; while it runs, `div_freeze` holds
IF/ID/EX and lets the younger stages drain. The `03_benchmark` example
prints measured CPI so you can see the cost of division in real numbers.

### CSRs and traps

Implemented CSRs: `mstatus`, `mtvec`, `mepc`, `mcause`, and the 64-bit
counters `mcycle`/`minstret` (with read-only high halves and user mirrors).
`ecall` (mcause=11), `ebreak` (3), and illegal instructions (2) trap to
`mtvec` with `mepc` = the faulting PC; `mret` returns. There are **no
interrupts** in v1 — everything is polled. The HAL's `cycle_count()` reads
`mcycle`, which is how the benchmark times itself.

### What the boot ROM does on reset

Reset drops the PC at `0x0000_0000`, the first word of the boot ROM. The
bootloader (`sw/boot/boot.c`, linked by `boot.ld` to fit 4 KB) sets the
stack pointer to `0x1000_F000`, prints `KRV32 BOOT`, and polls the UART
STATUS register for command bytes (`'L'`/`'E'`/`'R'`). On `'L'` it copies
the payload into RAM word by word, replies `'K'`, and jumps to
`0x1000_0000` — which is where `link.ld` placed `crt0.S`'s `_start` (first,
via `.text.start`). crt0 sets up `sp`/`gp`, zeroes `.bss`, calls `main`,
and on return prints `[EXIT]` and jumps back to 0 so the cycle repeats.

### Suggested reading order in the RTL

1. `rtl/core/rv32_core.sv` — the header comment alone explains the timing
   model; then read the decoder `case`, the forwarding muxes (`fwd_a/b`),
   and the hazard signals (`load_use`, `div_freeze`).
2. `rtl/core/rv32_alu.sv` — 40 lines, a complete combinational ALU.
3. `rtl/core/rv32_muldiv.sv` — see how a multi-cycle unit stalls a pipeline.
4. `rtl/core/rv32_csr.sv` — CSRs and trap sequencing.
5. `rtl/soc/soc_top.sv` — how addresses are decoded and why the region
   select is *registered* (read the header comment — it's the classic
   synchronous-read bus pitfall).
6. `rtl/soc/uart.sv` — a complete, simple UART: sampling, baud divider,
   STATUS flags. Compare it to the STM32 UART you know.

## Simulation (optional, Linux/WSL)

You can watch the entire system run — banner, echo test, UART upload, test
app printing `KRV32-PASS`, clean exit, second banner — without any
hardware. You need Icarus Verilog (`iverilog`, `vvp`) and a RISC-V GCC;
both are apt-installable on Ubuntu/WSL (`sudo apt install iverilog
gcc-riscv64-unknown-elf`).

```
sim/run_sim.sh           # full run: real 115200-baud upload (~1 hour)
sim/run_sim.sh --fast    # debug run: RAM preload + 10x baud (~2 minutes)
```

The script checks the toolchain, builds the boot ROM and test app with
`make`, compiles `sim/tb_soc.sv` plus all RTL with `iverilog -g2012`, runs
`vvp`, and greps for `TB_RESULT: PASS`. The default toolchain prefix is
`riscv64-unknown-elf-`; override with `PREFIX=riscv-none-elf- ./sim/run_sim.sh`
if that's what you have installed.

What it proves: the CPU correctly executes the full RV32IM ISA mix
(ALU ops, byte/half/word loads and stores, branches, JAL/JALR, MUL/DIV,
CSR reads, load-use hazards, store forwarding, calls), the bootloader
speaks the `'L'/'E'/'R'` protocol bit-accurately at 115200 baud, and the
UART peripheral transmits correctly — the same path you use on real
hardware.

## Troubleshooting

| Symptom | Likely cause → fix |
|---|---|
| No `KRV32 BOOT` banner at all | **psu_init never ran → no PL clock.** Program the FPGA after the SOM has booted (~15 s, heartbeat LED), or use the Vitis/XSCT flow — see [hardware-setup.md §5](hardware-setup.md). Also check TX/RX are crossed and you're on the *adapter's* COM port, not the KV260's own USB port. |
| Banner prints garbage characters | Wrong baud (must be **115200 8N1**, matching BAUDDIV=868), missing GND wire, or the adapter is outputting 5 V / wrong logic level. |
| Banner OK, but `load` fails ("timed out waiting for 'K'") | The TX path (PC→FPGA) is broken while RX works: swap J2 pins 1↔2, check the adapter TXD wire. Also: only one program may own the COM port — close PuTTY before running the loader. Run `... echo` as a quick link test. |
| Program loads but prints nothing / crashes | Wrong file loaded (use the `.bin`, not the `.elf`), or binary built with the wrong link address — apps must be linked with `sw/link.ld` (base `0x1000_0000`); use `sw/Makefile`. |
| Weird output after `main()` returns | That's by design: `[EXIT]` then the banner again — crt0 jumped back to the bootloader. |
| Vivado: `Board 49-71` / board part not found | KV260 board files missing. Install from <https://github.com/Xilinx/XilinxBoardStore> into `<Vivado>/data/xhub/boards/XilinxBoardStore/boards/Xilinx/`. The build still works via the raw part (`xck26-sfvc784-2LV-c`) — it's a warning, not fatal. |
| Vivado can't find the JTAG cable | Cable drivers not installed (rerun the installer), or wrong USB port — JTAG is the micro-USB **J4**. |
| Build prints `WARNING: TIMING NOT MET` (WNS or WHS < 0) | Don't trust the bitstream. Check `vivado/build/reports/timing_summary.rpt`; the design easily meets 100 MHz normally, so a failure usually means a local edit broke a path (e.g. added logic in EX) or constraints were lost. |
| GCC ≥ 12 errors about CSR instructions (`csrr` etc.) | Newer binutils split CSR opcodes out of the `i` extension — make sure `-march` includes `_zicsr` (e.g. `-march=rv32im_zicsr`). Current Makefiles already do. |
| `python` not found / pyserial missing | Install Python 3 from python.org (tick "Add to PATH"), then `pip install pyserial`. |

## Extending it

The design is deliberately small so you can grow it. Some directions,
each with its natural starting point:

- **Timer + interrupts (CLINT-style).** Add a memory-mapped `mtime`/`mtimecmp`
  counter block in `rtl/soc/` (copy the register style of `uart.sv`), decode
  it in `soc_top.sv`, and wire a `timer_irq` line into `rv32_core`. In the
  core, add `mie`/`mip` to `rv32_csr.sv` and make the EX-stage trap logic
  take the interrupt between instructions (the flush path for `ecall`
  already does almost exactly what you need). This is the single most
  educational extension.
- **More GPIO / more Pmod pins.** `gpio.sv` is already 8-bit; only four
  outputs and two inputs are constrained. Add `PACKAGE_PIN` entries for the
  remaining J2 pins in `vivado/kv260.xdc` (the header comment lists the
  HDA net mapping and sources), or use the second Pmod… or the 40-pin
  Raspberry Pi header on the carrier (check UG1089 for its pinout).
- **SPI or I2C master.** Write a new `rtl/soc/spi.sv` with the same
  bus-interface shape as `uart.sv` (`req/addr/wdata/wstrb/rdata`), pick an
  unused address window in `soc_top.sv` (e.g. `0x4000_2000`), add a
  `SEL_SPI` decode line, and constrain the pins in the XDC. A bit-banged
  version using the existing GPIO is a zero-RTL way to prototype the
  driver first.
- **More RAM.** `bram_ram.sv` takes its depth from the address width; the
  K26 has ~5 Mb of block RAM, so 256 KB is realistic. Widen the RAM decode
  in `soc_top.sv` (`dmem_addr` compare), bump `LENGTH` in `sw/link.ld` and
  `RAM_SIZE` in `sw/boot/boot.c` **and** `tools/uart_loader.py`, and move
  the stack top in `crt0.S`. Keep all four in sync — they're the classic
  "changed it in three places, forgot the fourth" bug.
- **AXI bridge to PS DDR.** The block design (`vivado/bd.tcl`) already has
  a configured Zynq PS. Add an AXI master port to `soc_top.sv`, route a
  high address window (e.g. `0x8000_0000`) to it in the decoder, and
  connect it to a PS S_AXI_HP slave port through an AXI interconnect in the
  block design. This teaches you AXI handshakes and opens up 512 MB of DDR
  — at the cost of adding wait-state handling to the core's memory
  interface (currently fixed at 1-cycle latency).

---

*Design details not covered here are normative in [SPEC.md](../SPEC.md);
wiring, power, and JTAG flows are in
[docs/hardware-setup.md](hardware-setup.md).*
