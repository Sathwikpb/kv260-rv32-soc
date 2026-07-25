# KRV32 KV260 Runbook — Step-by-Step Implementation Guide

Follow this document in order. Each step has a checkbox so you can track progress.

---

## Phase 0: Prerequisites Check — SYSTEM AUDIT

### Audit Results (7/24/2026)

| Tool | Required For | Status | Action |
|------|-------------|--------|--------|
| **Vivado 2026.1** | Build bitstream | ✅ D:\XILINX_2026\2026.1\Vivado\bin\vivado.bat | Ready |
| **Vitis 2026.1** | psu_init (JTAG boot) | ✅ D:\XILINX_2026\2026.1\Vitis\bin\vitis.bat | Ready |
| **Python 3** | uart_loader.py host tool | ✅ v3.12.10 (C:\Users\Admin\AppData\Local\Programs\Python\Python312) | Ready |
| **pyserial** | uart_loader.py host tool | ✅ v3.5 | Ready |
| **riscv-none-elf-gcc** | Compile C programs | ✅ v15.2.0 (E:\xpack-riscv-none-elf-gcc-15.2.0-1-win32-x64\xpack-riscv-none-elf-gcc-15.2.0-1\bin) | Ready |
| **GNU make** | Build software (Makefile) | ✅ v3.81 (C:\Program Files (x86)\GnuWin32\bin) | Ready |
| **git** | Version control | ✅ v2.55.0 | OK |
| **cmake** | Build tool | ✅ v4.4.0 | OK |
| **winget** | Package manager | ✅ v1.29.280 | OK — use for installs below |

### Hardware You MUST Buy

- [ ] **12V / 3A barrel power supply** — 2.5mm ID, 5.5mm OD, center-positive
  - The KV260 does NOT ship with a power supply. Without it, nothing works.
  - Example: CUI SMI36-12-V-P6
- [ ] **3.3V USB-TTL serial adapter** — CP2102 or FT232RL (set jumper to 3V3)
  - **WARNING**: Do NOT use a 5V-only adapter. K26 PL I/Os are 3.3V and NOT 5V tolerant.
  - CH340 is OK only if explicitly strapped to 3.3V mode.
- [ ] **3× female-female dupont jumper wires** — to connect PMOD J2 ↔ USB-TTL adapter
- [ ] **micro-USB cable** — for JTAG programming via J4 (the onboard FTDI port)
- [ ] (Optional) LEDs + ≥330Ω resistors — for GPIO blink demo

### Installation Instructions (Run in ORDER)

#### 1. Install Python 3 (5 minutes)

**Option A — winget (fastest):**
```
winget install Python.Python.3.12
```
Close and reopen terminal, then verify:
```
python --version
```

**Option B — Manual:**
1. Download from https://www.python.org/downloads/ (Windows 64-bit installer)
2. Run installer — **CHECK "Add Python to PATH"** before clicking Install
3. Verify: `python --version`

#### 2. Install pyserial (30 seconds)

```
pip install pyserial
```
Verify: `python -c "import serial; print(serial.__version__)"`

#### 3. Install GNU make (1 minute)

**Option A — winget:**
```
winget install GnuWin32.Make
```
(You may need to add `C:\Program Files (x86)\GnuWin32\bin` to PATH manually.)

**Option B — Use Git Bash** (already have git):
Git for Windows includes `make` inside Git Bash. Run `C:\Program Files\Git\bin\bash.exe` and use `make` from there. Or add `C:\Program Files\Git\usr\bin` to PATH.

**Option C — Chocolatey:**
```
choco install make
```

Verify: `make --version`

#### 4. Install riscv-none-elf-gcc (10 minutes)

1. Go to https://github.com/xpack-dev-tools/riscv-none-elf-gcc-xpack/releases
2. Download the latest **`win32-x64.zip`** (not the source archive)
3. Extract to `C:\tools\xpack-riscv` (create the folder first, no spaces in path)
4. Add `C:\tools\xpack-riscv\bin` to PATH:
   - Start → "Environment Variables" → Edit environment variables
   - Under "User variables", find `Path` → Edit → New → `C:\tools\xpack-riscv\bin`
   - OK all dialogs, then **close and reopen all terminals**
5. Verify: `riscv-none-elf-gcc --version`

#### 5. Vivado 2026.1 + Vitis (30–60 minutes install, may already be installing elsewhere)

Download from https://www.xilinx.com/support/download.html (AMD account required).

**During install:**
- Edition: **Vivado ML Standard** (free license covers xck26 part)
- Under **Devices → SoC**, tick **Zynq UltraScale+ MPSoC**
- Tick **Install cable drivers** (for FTDI JTAG on J4)
- If you need Vitis for psu_init flow: tick **Vitis** during install

The RUNBOOK default install path is `D:\XILINX_2026\Vivado\2026.1\`. If you install elsewhere, adjust the `vivado.bat` command path in Phase 2 accordingly.

**KV260 board files** (usually included, but if `Board 49-71` error appears):
1. Download from https://github.com/Xilinx/XilinxBoardStore
2. Copy the `boards/Xilinx/kv260_som` folder into `<Vivado_install>/data/xhub/boards/XilinxBoardStore/boards/Xilinx/`

---

## Phase 1: Hardware Wiring

### 1.1 Power the KV260

- [ ] Connect 12V barrel power supply to the KV260
- [ ] The board powers on (power LED lights up)

### 1.2 Connect USB-TTL adapter to PMOD J2

J2 is the 12-pin (2×6) PMOD connector on the carrier card.

**Pin numbering** (per the KV260 carrier schematic — column-wise pairs, pin 1 = square pad):
```
Row 1:   1    2
Row 2:   3    4
Row 3:   5    6
Row 4:   7    8
Row 5:   9   10   (both GND)
Row 6:  11   12   (both 3V3)
```

**Wire these 3 connections (and ONLY these 3):**

| J2 Pin | Signal      | USB-TTL Adapter Pin |
|--------|-------------|---------------------|
| 1      | uart_txd    | **RXD** (receive)   |
| 2      | uart_rxd    | **TXD** (transmit)  |
| 9 (or 10) | GND      | **GND**             |

**WARNING — KV260 J2 numbering is NOT standard Digilent Pmod numbering.** The carrier
schematic numbers J2 column-wise: signals = pins 1–8, **GND = 9 & 10**, 3V3 = 11 & 12.
Connecting GND to pin 5 (a GPIO output) or pin 11 (3V3 rail) does not work and can
short the adapter's ground to 3.3V. See `DEBUG_LOG.md` E3.

**DO NOT connect the adapter's VCC/3V3 pin to anything** — both sides are already powered, and back-feeding can damage the board.

```
    FPGA (J2 pin 1) uart_txd -----> RXD (adapter)    ← FPGA talks, adapter listens
    FPGA (J2 pin 2) uart_rxd <----- TXD (adapter)    ← adapter talks, FPGA listens
                        GND <-----> GND
```

### 1.3 Connect JTAG

- [ ] Connect micro-USB cable to **J4** (the onboard FTDI JTAG+UART port)
- [ ] Connect the other end to your PC

### 1.4 Connect USB-TTL adapter to PC

- [ ] Plug the USB-TTL adapter into your PC USB port
- [ ] Open Device Manager → Ports (COM & LPT)
- [ ] Note the COM port number (e.g., `COM5`, `COM7`) — **this is the ADAPTER's port, NOT the KV260's J4 port**

---

## Phase 2: Build the FPGA Bitstream (10–20 minutes, once)

This is a single command. Open a **Command Prompt** or **PowerShell** as Administrator.

```
cd "d:\Kimi_Agent_KV260 5-stage RISC-V\kv260-rv32-soc\vivado"
D:\XILINX_2026\2026.1\Vivado\bin\vivado.bat -mode batch -source create_project.tcl
```

(If Vivado's `bin` is on your PATH, just: `vivado -mode batch -source create_project.tcl`)

**What this does:**
1. Creates a Vivado project under `vivado/build/`
2. Adds all RTL sources from `rtl/core/` and `rtl/soc/`
3. Adds the prebuilt `boot_rom.hex` from `vivado/hex/`
4. Builds the block design (Zynq PS clock/reset + soc_top)
5. Synthesizes, implements, generates bitstream
6. Prints timing summary (WNS, WHS must be ≥ 0)

**Expected output:**
```
=============================================================
 BUILD COMPLETE
   WNS (setup slack) = X.XXX ns   (must be >= 0)
   TNS               = X.XXX ns
   WHS (hold slack)  = X.XXX ns   (must be >= 0)
   Timing report     = .../vivado/build/reports/timing_summary.rpt
   Bitstream         = .../vivado/build/krv32_soc.runs/impl_1/krv32_bd_wrapper.bit
=============================================================
```

**Troubleshooting:**
- If WNS or WHS < 0: Timing not met — do not use this bitstream. Check `timing_summary.rpt`.
- **Empty boot ROM (bit us once):** after synthesis, check
  `vivado/build/krv32_soc.runs/krv32_bd_soc_top_0_0_synth_1/runme.log` for
  `CRITICAL WARNING: [Synth 8-4445] could not open $readmem data file`. If present, the
  boot ROM is empty and the board will be 100% dead. `bd.tcl` passes an absolute
  `BOOT_INIT_FILE` to prevent this (see `DEBUG_LOG.md` E8).
- `Board 49-71` / board part not found: Warning only, not fatal. Build still works via raw part `xck26-sfvc784-2LV-c`.
- `No RTL files found`: You're in the wrong directory — must be in the `vivado/` folder.
- No `boot_rom.hex` found: The prebuilt hex was missing from `vivado/hex/`. Run `make -C sw boot PREFIX=riscv-none-elf-` first (requires RISC-V toolchain).

---

## Phase 3: Program the FPGA — CRITICAL: The psu_init Gotcha

**The soft core's 100 MHz clock comes from the Zynq PS (FCLK_CLK0). The PS clock tree must be configured via `psu_init` BEFORE the PL gets a clock.**

If you skip psu_init, programming will "succeed" but the board will be dead — no banner, no GPIO, no sign of life.

### Flow A0: Linux on the SOM + fpgautil (RECOMMENDED — proven on this setup)

If the KV260 boots Ubuntu from QSPI (it does out of the box), the PS — and therefore
`psu_init` — is already done. Deploy straight from Windows over SSH:

```
python tools/deploy.py
```

This SCPs the bitstream to the board and runs `fpgautil -f Full`. Expect
`FPGA successfully programmed!` and `state = operating`. **Volatile:** re-run after
every board power cycle.

### Flow A: Let the SOM Boot First, Then Program PL via JTAG

The KV260 ships with boot firmware in QSPI flash. On every power-up its FSBL runs psu_init.

- [ ] 1. Power the board with 12V (if not already on)
- [ ] 2. Wait ~15 seconds — the SOM boots Linux from QSPI, heartbeat LED (DS35) blinks
  - This means psu_init has already run. FCLK_CLK0 is now ticking.
- [ ] 3. Open Vivado → Flow Navigator → **Open Hardware Manager**
- [ ] 4. **Open Target → Auto Connect** (finds the xck26 device over JTAG)
- [ ] 5. Right-click the `xck26` device → **Program Device**
- [ ] 6. Select `vivado/build/krv32_soc.runs/impl_1/krv32_bd_wrapper.bit`
- [ ] 7. Click **Program**
- [ ] 8. Done — the soft core boots immediately

### Flow B: Cold Board + Vitis (if QSPI is blank or you don't want Linux)

- [ ] 1. Fit jumper on **J20** (JTAG boot mode) — carrier rev 2.0
- [ ] 2. Open **Vitis** → **Xilinx Tools → Program Device** (or "Program FPGA")
- [ ] 3. Point it at `vivado/build/reports/krv32_soc.xsa` AND the `.bit`
- [ ] 4. Vitis auto-runs psu_init from the XSA, then programs PL
- [ ] 5. Remove J20 and power-cycle to return to normal QSPI boot

**Symptom you forgot psu_init:** Programming says "done" but the board is totally dead — no banner, no GPIO activity. The fix is always "run psu_init, then re-program."

---

## Phase 4: Verify the Boot Banner

- [ ] 1. Open **PuTTY** (or TeraTerm):
  - Connection type: **Serial**
  - Serial line: **your adapter's COM port** (e.g., `COM5`)
  - Speed: **115200**
  - Data bits: **8**, Stop bits: **1**, Parity: **None**, Flow control: **None** (8N1)
- [ ] 2. Do **NOT** press SW2 to reset the design — on the KV260, SW2 resets the **PS
  (Linux)**, not the PL (it will drop the board off the network; see `DEBUG_LOG.md` E2).
  The banner fires automatically at FPGA load. To re-see it, reload the bitstream
  (`python tools/deploy.py`).
- [ ] 3. You should see:
  ```
  KRV32 BOOT
  ```

That banner is printed by the bootloader running on YOUR RISC-V CPU. Everything from here is software.

**Troubleshooting:**

| Symptom | Likely cause |
|---------|-------------|
| No banner at all | psu_init never ran (no PL clock), or TX/RX not crossed |
| Garbage characters | Wrong baud (must be 115200), wrong logic level (must be 3.3V), or GND missing |
| Banner appears but loader can't send | TXD/RXD swapped (swap J2 pins 1↔2) |
| Vivado can't find cable | Cable drivers not installed, or using wrong USB port (JTAG is J4, not the USB-TTL adapter) |

---

## Phase 5: Load and Run Prebuilt Examples (No Toolchain Required)

The repo ships ready-to-load binaries in `sim/prebuilt/`.

### 5.1 Hello World (UART echo)

```
python "d:\Kimi_Agent_KV260 5-stage RISC-V\kv260-rv32-soc\tools\uart_loader.py" --port COM5 load "d:\Kimi_Agent_KV260 5-stage RISC-V\kv260-rv32-soc\sim\prebuilt\01_hello.bin"
```

**Close PuTTY first** — only one program can own the COM port at a time.

Expected output:
```
loading .../01_hello.bin: 1236/1236 bytes
load OK: 1236 bytes at 0x10000000, application started
[terminal] relaying stdin/stdout; Ctrl-] or Ctrl-C to exit
Hello from KRV32 on KV260!
Type characters to echo them back...
```

Type characters — they echo back. Press `Ctrl-]` to exit.

### 5.2 GPIO Blink (Knight Rider pattern on OUT[3:0])

```
python "d:\Kimi_Agent_KV260 5-stage RISC-V\kv260-rv32-soc\tools\uart_loader.py" --port COM5 load "d:\Kimi_Agent_KV260 5-stage RISC-V\kv260-rv32-soc\sim\prebuilt\02_blink.bin"
```

GPIO outputs are on J2 pins 3, 4, 5, 6. Connect LEDs (through ≥330Ω resistors) to see the pattern.

### 5.3 Benchmark (cycle/instruction counts + CPI)

```
python "d:\Kimi_Agent_KV260 5-stage RISC-V\kv260-rv32-soc\tools\uart_loader.py" --port COM5 load "d:\Kimi_Agent_KV260 5-stage RISC-V\kv260-rv32-soc\sim\prebuilt\03_benchmark.bin"
```

### Other Loader Commands

```
python tools/uart_loader.py --port COM5 echo   # link self-test
python tools/uart_loader.py --port COM5 run    # re-run what's in RAM
python tools/uart_loader.py --port COM5 term   # terminal mode only
```

Use `--no-term` to load without switching to terminal mode (watch output in PuTTY instead).

---

## Phase 6: Build Software from Source (Requires RISC-V Toolchain)

### 6.1 Verify toolchain

```
riscv-none-elf-gcc --version
make --version
```

### 6.2 Build everything (bootloader + all examples)

```
cd "d:\Kimi_Agent_KV260 5-stage RISC-V\kv260-rv32-soc"
make -C sw all PREFIX=riscv-none-elf-
```

This produces:
- `sw/boot/boot.elf`, `sw/boot/boot.bin`, `sw/boot/boot_rom.hex`
- `sw/examples/01_hello/main.elf`, `main.bin`, `main.hex`
- `sw/examples/02_blink/main.elf`, `main.bin`, `main.hex`
- `sw/examples/03_benchmark/main.elf`, `main.bin`, `main.hex`

### 6.3 Load your freshly-built binary

```
python tools/uart_loader.py --port COM5 load sw/examples/01_hello/main.bin
```

### 6.4 Clean build artifacts

```
make -C sw clean
```

**Note:** If you rebuild the boot ROM (`sw/boot/boot_rom.hex`), copy the new hex over `vivado/hex/boot_rom.hex` and rebuild the bitstream (Phase 2) to bake it into the FPGA.

---

## Phase 7: Write Your Own C Program

### 7.1 Create your program

Create `sw/examples/04_myapp/main.c`:

```c
#include "hal.h"

int main(void)
{
    printf("my first KRV32 program\n");

    gpio_dir(0x0F);                  // OUT[3:0] = outputs
    uint32_t t0 = cycle_count();     // read mcycle CSR

    for (uint32_t i = 0; i < 10; i++) {
        gpio_write((uint8_t)i);
        printf("i=%u  cycles=%u\n", i, cycle_count() - t0);
        delay_cycles(50000000u);     // ~0.5 s at 100 MHz
    }

    printf("done, back to bootloader\n");
    return 0;  // crt0 prints [EXIT] and re-enters the bootloader
}
```

### 7.2 Add it to the Makefile

Edit `sw/Makefile` — add `examples/04_myapp` to the `EXAMPLES` list at the top.

### 7.3 Build and load

```
make -C sw examples PREFIX=riscv-none-elf-
python tools/uart_loader.py --port COM5 load sw/examples/04_myapp/main.bin
```

---

## Memory Map Reference

| Region   | Base Address  | Size  | Notes |
|----------|---------------|-------|-------|
| Boot ROM | `0x0000_0000` | 4 KB  | Bootloader, read-only, PC starts here |
| Main RAM | `0x1000_0000` | 64 KB | Your program + stack (stack top `0x1000_F000`) |
| UART     | `0x4000_0000` | 256 B | TX/RX/STATUS/BAUDDIV registers |
| GPIO     | `0x4000_1000` | 256 B | OUT/IN/DIR registers |

---

## UART Register Map (base `0x4000_0000`)

| Offset | Name    | Access | Description |
|--------|---------|--------|-------------|
| `+0x00` | TXDATA  | W | Write byte to transmit |
| `+0x04` | RXDATA  | R | Read received byte (clears rx_valid) |
| `+0x08` | STATUS  | R | bit0 = rx_valid, bit1 = tx_busy |
| `+0x0C` | BAUDDIV | RW | Reset = 868 (115200 @ 100 MHz) |

---

## GPIO Register Map (base `0x4000_1000`)

| Offset | Name | Access | Description |
|--------|------|--------|-------------|
| `+0x00` | OUT  | RW | Output value (8-bit) |
| `+0x04` | IN   | R  | Pin input value (8-bit) |
| `+0x08` | DIR  | RW | 1=output, 0=input per bit |

---

## PMOD J2 Pinout Reference

**KV260 carrier numbering (per carrier schematic — column-wise, NOT Digilent order):**

| J2 Pin | Signal        | Direction        |
|--------|---------------|------------------|
| 1      | uart_txd      | FPGA → adapter   |
| 2      | uart_rxd      | adapter → FPGA   |
| 3      | gpio_out[0]   | FPGA → external  |
| 4      | gpio_out[1]   | FPGA → external  |
| 5      | gpio_out[2]   | FPGA → external  |
| 6      | gpio_out[3]   | FPGA → external  |
| 7      | gpio_in[0]    | external → FPGA  |
| 8      | gpio_in[1]    | external → FPGA  |
| 9      | GND           | —                |
| 10     | GND           | —                |
| 11     | 3V3 (NC)      | — (don't use)    |
| 12     | 3V3 (NC)      | — (don't use)    |

---

## Quick Reference: All Commands

```bash
# Build bitstream (Phase 2)
cd vivado && vivado -mode batch -source create_project.tcl

# Build software (Phase 6)
make -C sw all PREFIX=riscv-none-elf-

# Load prebuilt example (Phase 5)
python tools/uart_loader.py --port COM5 load sim/prebuilt/01_hello.bin

# Load your own binary (Phase 6)
python tools/uart_loader.py --port COM5 load sw/examples/01_hello/main.bin

# Echo test
python tools/uart_loader.py --port COM5 echo

# Re-run
python tools/uart_loader.py --port COM5 run

# Terminal only
python tools/uart_loader.py --port COM5 term

# Simulation (Linux/WSL, optional)
sim/run_sim.sh --fast
```

---

*End of runbook. For deeper technical details, see `docs/README.md` and `SPEC.md`.*