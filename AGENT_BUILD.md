# AGENT_BUILD.md — Machine Instructions: Build & Deploy KRV32 SoC on Kria KV260

**Audience:** an AI agent executing this build. Follow steps in order. Each step has a
**Verify** gate — if it fails, follow the stated fix; if no fix applies, STOP and report
to the user instead of guessing. Human-readable background is in `RUNBOOK.md` (do not
re-derive it; this file is authoritative for execution).

**Environment:** Windows 11, Git Bash (`C:\Program Files\Git\bin\bash.exe`).
Use Unix syntax in bash; use the quoted `cmd`-style paths below where noted.
Never modify files outside the project root.

## Fixed paths (verified — do not re-probe beyond the checks below)

```
PROJECT  = D:/Kimi_Agent_KV260 5-stage RISC-V/kv260-rv32-soc   (this repo root)
VIVADO   = D:/XILINX_2026/2026.1/Vivado/bin/vivado.bat
VITIS    = D:/XILINX_2026/2026.1/Vitis/bin/vitis.bat
RISCV-GCC= E:/xpack-riscv-none-elf-gcc-15.2.0-1-win32-x64/xpack-riscv-none-elf-gcc-15.2.0-1/bin
MAKE     = C:/Program Files (x86)/GnuWin32/bin
```

The project root contains `RUNBOOK.md`, `SPEC.md`, `rtl/`, `sw/`, `sim/`, `tools/`, `vivado/`.
Note there is a nested duplicate `kv260-rv32-soc/kv260-rv32-soc/` — **ignore it**; operate on the top level.

---

## Step 0 — Preflight checks (fast, read-only)

Run in Git Bash. Every line must print OK; on any FAIL, stop and tell the user.

```bash
[ -f "D:/XILINX_2026/2026.1/Vivado/bin/vivado.bat" ] && echo "OK vivado" || echo "FAIL vivado"
[ -f "D:/XILINX_2026/2026.1/Vitis/bin/vitis.bat" ] && echo "OK vitis" || echo "FAIL vitis"
python --version                                        # expect 3.12.x
python -c "import serial; print('OK pyserial', serial.__version__)"   # expect 3.5
"E:/xpack-riscv-none-elf-gcc-15.2.0-1-win32-x64/xpack-riscv-none-elf-gcc-15.2.0-1/bin/riscv-none-elf-gcc" --version | head -1
"C:/Program Files (x86)/GnuWin32/bin/make" --version | head -1        # expect 3.81
ls "$PROJECT/sim/prebuilt"   # expect 01_hello.bin 02_blink.bin 03_benchmark.bin (+ .elf/.hex)
ls "$PROJECT/vivado/hex"     # expect boot_rom.hex
```

**Ask the user (do NOT guess):**
1. The USB-TTL adapter's COM port — on this machine it is **COM8** (Silicon Labs CP210x). COM9/10 are the onboard FTDI JTAG, NOT the Pmod UART. Substitute for `$COM` below.
2. Whether the board is wired: adapter **RXD→J2 pin 1, TXD→J2 pin 2, GND→pin 9 or 10** (KV260 J2 is numbered column-wise: signals 1–8, GND=9/10, 3V3=11/12 — NOT standard Digilent numbering; DEBUG_LOG.md E3). JTAG on J4, 12V power. If not wired, stop — hardware steps cannot be automated.

**Python:** `python` on PATH is the broken Microsoft Store alias. Always use `C:/Users/Admin/AppData/Local/Programs/Python/Python312/python.exe`.

---

## Step 1 — Build the FPGA bitstream (~10–20 min)

```bash
cd "D:/Kimi_Agent_KV260 5-stage RISC-V/kv260-rv32-soc/vivado"
cmd //c "D:\XILINX_2026\2026.1\Vivado\bin\vivado.bat -mode batch -source create_project.tcl"
```

(Run as a background task; poll its log `vivado/build/krv32_soc.runs/...` and stdout.)

**Verify gate:**
- Log contains `BUILD COMPLETE`
- `WNS >= 0` and `WHS >= 0` (printed in the log)
- Bitstream exists: `vivado/build/krv32_soc.runs/impl_1/krv32_bd_wrapper.bit`

**Fixes:**
- `Board 49-71` warning → non-fatal, continue.
- `No RTL files found` → wrong CWD; must run from `vivado/`.
- Negative slack → do NOT program this bitstream; report the timing summary path to the user.

---

## Step 2 — Program the FPGA (psu_init is mandatory)

The 100 MHz PL clock comes from the Zynq PS. If psu_init never ran, programming
"succeeds" but the board is dead. Three flows:

**Flow A0 (PRIMARY — proven on this setup):** the KV260 boots Ubuntu from QSPI, so
psu_init is already done. Deploy over SSH:
```bash
PY="/c/Users/Admin/AppData/Local/Programs/Python/Python312/python.exe"
"$PY" tools/deploy.py     # SCP + fpgautil -f Full; expect "state = operating"
```
Board: 172.18.100.138, user `ubuntu` (set `KV260_PASS` env var or enter the password
when prompted — credentials are NOT stored in the repo).
Volatile — re-run after every board power cycle. NEVER press SW2 (it resets the PS,
not the PL — board drops off the network; DEBUG_LOG.md E2).

**Flow A (JTAG, board already booted):** Vivado Hardware Manager → Auto Connect →
Program Device with the `.bit` above. Batch equivalent:
```bash
cmd //c "D:\XILINX_2026\2026.1\Vivado\bin\vivado.bat -mode batch -source -" <<'EOF'
open_hw_manager
connect_hw_server
open_hw_target
current_hw_device [get_hw_devices xck26*]
set_property PROGRAM.FILE {D:/Kimi_Agent_KV260 5-stage RISC-V/kv260-rv32-soc/vivado/build/krv32_soc.runs/impl_1/krv32_bd_wrapper.bit} [current_hw_device]
program_hw_devices [current_hw_device]
close_hw_manager
EOF
```

**Flow B (cold board / blank QSPI):** Fit J20 jumper (JTAG boot), then use Vitis
"Program Device" with `vivado/build/reports/krv32_soc.xsa` + the `.bit` — Vitis runs
psu_init automatically. Remove J20 and power-cycle afterward.

**Verify gate:** proceed to Step 3; if no banner appears there, check (in order):
1. FPGA state on the board: `cat /sys/class/fpga_manager/fpga0/state` → `operating`
2. PL clock: `grep pl0 /sys/kernel/debug/clk/clk_summary` → ~100000000, `Y`
3. Boot ROM actually baked in: the synth log `krv32_bd_soc_top_0_0_synth_1/runme.log`
   must NOT contain `8-4445` (empty ROM = dead board; DEBUG_LOG.md E8).

---

## Step 3 — Verify boot banner (requires user cooperation)

The agent cannot reliably own an interactive serial terminal. The banner fires
automatically at FPGA load — do NOT have the user press SW2 (it reboots the PS/Linux;
DEBUG_LOG.md E2). Either:
- Ask the user to open PuTTY on `$COM` at **115200 8N1, no flow control**, then reload
  the bitstream (`deploy.py`) and confirm `KRV32 BOOT` appears; or
- Run: `python tools/uart_loader.py --port $COM echo` — a successful echo response
  proves the bootloader is alive (equivalent verification).

**Fixes:** no banner → psu_init (Step 2) or TX/RX not crossed; garbage → wrong baud or
5V adapter; echo works but banner unseen → fine, continue.

---

## Step 4 — Load and run prebuilt examples

Ensure PuTTY/any terminal on `$COM` is **closed** first (one owner per COM port).

```bash
cd "D:/Kimi_Agent_KV260 5-stage RISC-V/kv260-rv32-soc"
python tools/uart_loader.py --port $COM --no-term load sim/prebuilt/01_hello.bin
python tools/uart_loader.py --port $COM --no-term load sim/prebuilt/02_blink.bin
python tools/uart_loader.py --port $COM --no-term load sim/prebuilt/03_benchmark.bin
```

(`--no-term` avoids the loader taking over stdin interactively, which an agent cannot
drive. Without it the loader enters a relay terminal; exit is `Ctrl-]`.)

**Verify gate:** each prints `load OK: N bytes at 0x10000000, application started`.
Expected UART output (visible via `python tools/uart_loader.py --port $COM term` or
user's PuTTY): `Hello from KRV32 on KV260!` for 01; benchmark prints cycle/instruction
counts for 03; 02 drives GPIO OUT[3:0] (J2 pins 3,4,7,8).

---

## Step 5 — Build software from source (optional; prebuilts already cover Step 4)

```bash
cd "D:/Kimi_Agent_KV260 5-stage RISC-V/kv260-rv32-soc"
export PATH="E:/xpack-riscv-none-elf-gcc-15.2.0-1-win32-x64/xpack-riscv-none-elf-gcc-15.2.0-1/bin:$PATH"
"C:/Program Files (x86)/GnuWin32/bin/make" -C sw all PREFIX=riscv-none-elf-
```

**Verify gate:** `sw/boot/boot.bin` and `sw/examples/0*/main.bin` exist, newer than sources.
Load one: `python tools/uart_loader.py --port $COM --no-term load sw/examples/01_hello/main.bin`.

**Note:** rebuilding `sw/boot/boot_rom.hex` does NOT change the FPGA — copy it over
`vivado/hex/boot_rom.hex` and redo Step 1 to bake it in.

---

## Quick reference

| Need | Command (from project root) |
|------|------------------------------|
| Build bitstream | `cd vivado && vivado.bat -mode batch -source create_project.tcl` |
| Build all SW | `make -C sw all PREFIX=riscv-none-elf-` |
| Echo test | `python tools/uart_loader.py --port $COM echo` |
| Load binary | `python tools/uart_loader.py --port $COM --no-term load <file.bin>` |
| Re-run RAM image | `python tools/uart_loader.py --port $COM run` |
| Watch UART | `python tools/uart_loader.py --port $COM term` |
| Clean SW | `make -C sw clean` |

Memory map: Boot ROM `0x0000_0000` (4 KB), RAM `0x1000_0000` (64 KB),
UART `0x4000_0000`, GPIO `0x4000_1000`. UART = 115200 8N1.

## Hard rules for the executing agent
- Never guess the COM port — ask.
- Never program a bitstream with negative timing slack.
- If UART output is dead after programming, redo psu_init before any debugging.
- Do not edit RTL or TCL unless the user asks; this file is for build/deploy only.
