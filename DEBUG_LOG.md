# DEBUG_LOG.md — KRV32 KV260 Bring-Up: Errors Faced & Solutions

Chronological log of the first hardware bring-up (2026-07-25). Each entry: symptom →
diagnosis → solution. The root cause was found last; everything before it was a
valid-but-elminated suspect. Keep this file updated if new issues appear.

---

## E1. Board unreachable — 100% ping loss to 172.18.100.138

- **Symptom:** `ping` total loss; UART silent.
- **Cause:** KV260 powered off / rebooted. `fpgautil` bitstream loads are **volatile** —
  after any power cycle the PL is empty and the soft core no longer exists.
- **Fix:** Power the board, wait for Linux, re-run `python tools/deploy.py`.
- **Lesson:** After ANY board power cycle, redeploy the bitstream before debugging UART.

## E2. SW2 resets the PS (Linux), NOT the PL

- **Symptom:** After pressing SW2, board dropped off the network.
- **Cause:** On the KV260 carrier, SW2 is a system/PS reset — it reboots Linux. It does
  not reset just the PL design.
- **Fix:** Never use SW2 to "restart" the soft core. Reload via `deploy.py`/`fpgautil`
  instead. The boot banner fires automatically at FPGA load.

## E3. Wrong J2 GND pins documented (Digilent numbering assumed)

- **Symptom:** Total UART silence both directions; GND wire possibly landed on a GPIO
  output or the 3.3V rail.
- **Cause:** Docs assumed standard Digilent Pmod numbering (GND=5&11, VCC=6&12). The
  KV260 carrier schematic shows J2 numbered **column-wise**: signals on pins 1–8,
  **GND = pins 9 & 10, 3V3 = pins 11 & 12**.
- **Fix:** Correct wiring: adapter RXD→pin 1, TXD→pin 2, GND→pin 9 or 10.
  Docs updated (`RUNBOOK.md`, `AGENT_BUILD.md`).
- **Verified by:** user with the carrier schematic + multimeter (pin 1 = 3.3V idle-high
  `uart_txd`, pin 2 ≈ 0V floating input).

## E4. xsim compile error: `rx_done` used before declaration

- **Symptom:** `ERROR: [VRFC 10-3380] identifier 'rx_done' is used before its
  declaration [rtl/soc/uart.sv:97]`.
- **Cause:** Legal for iverilog and Vivado synthesis (warning only), but xsim errors.
- **Fix:** Moved `reg rx_done;` declaration up next to `rx_valid`/`rx_data`
  (`rtl/soc/uart.sv`). Behaviorally identical; no bitstream impact.

## E5. xsim Windows CLI quirks

- **Symptoms:** `Expected a switch but found .` / `found b`; "too many positional options".
- **Causes:** (a) `-R` must be `-runall` on this build; (b) plusarg values containing
  `../..`, spaces (`Kimi_Agent_KV260 5-stage RISC-V`), or `=` get mangled by `xsim.bat`.
- **Fix:** Use an options file: `xsim.bat -f opts.f` with one argument per line and
  simple local filenames (`sim/xsim_work/opts.f`).

## E6. Sim FAIL: global timeout after second banner

- **Symptom:** `TB_RESULT: FAIL global timeout` — banner OK, echo OK, then a second
  banner instead of the app's `KRV32-PASS`.
- **Cause:** Operator error — APP/APPW plusargs swapped, so the byte-format hex was
  preloaded into RAM as if it were word-format. CPU jumped into garbage and fell back
  to the bootloader.
- **Fix:** Correct mapping (APPW = `sim/test_app.hex` → RAM preload; APP =
  `sim/test_app.bytes.hex` → UART payload). Rebuilt test app from source.
  Result: **`TB_RESULT: PASS (cycles=110146)`** — RTL + bootloader + UART fully proven.

## E7. PL-reset red herring (GPIO95/EMIO95 = pl_resetn0)

- **Symptom:** Suspected core held in reset after `fpgautil` load (no DTBO).
- **Investigation:** `pl0_ref` clock confirmed 99.999999 MHz enabled. Per AMD AR 68962,
  `pl_resetn0` maps to EMIO GPIO 95 → Linux global GPIO 429 (gpiochip base 334 + 95).
  First release attempt silently failed: `sudo echo 1 > /sys/...` runs the redirect as
  the unprivileged user — must use `sudo sh -c 'echo 1 > ...'`.
- **Result:** gpio429 = out/1 held across loads; banner still absent → reset was NOT
  the blocker. Left as-is (harmless).

## E8. ★ ROOT CAUSE — empty boot ROM in the bitstream ★

- **Symptom:** Everything proven good (sim PASS, clock 100 MHz, FPGA `operating`,
  pin 1 driven 3.3V, adapter loopback OK, wiring verified) yet zero UART bytes ever.
- **Cause:** `vivado/build/krv32_soc.runs/krv32_bd_soc_top_0_0_synth_1/runme.log`:
  ```
  CRITICAL WARNING: [Synth 8-4445] could not open $readmem data file 'boot_rom.hex'; ... ignoring
  WARNING: Net mem in module boot_rom does not have driver
  ```
  `soc_top` is a BD **module-reference** cell, synthesized out-of-context in its own
  run directory; the bare `"boot_rom.hex"` default cannot be resolved there even
  though the file was added to the top-level project. Result: boot ROM = all zeros,
  CPU executes nothing. (A prior report of "0 critical warnings" was incorrect.)
- **Fix:** `vivado/bd.tcl` now passes an absolute path:
  `CONFIG.BOOT_INIT_FILE -> <repo>/vivado/hex/boot_rom.hex` on the `soc_top_0` cell,
  with a loud fallback warning. Rebuild bitstream afterward.
- **Verification step (for all future builds):** after synthesis, check
  `vivado/build/krv32_soc.runs/krv32_bd_soc_top_0_0_synth_1/runme.log` contains
  **no** `8-4445`.

## E9. Environment gotchas (Windows host)

- `python` / `python3` resolve to the Microsoft Store alias → use the full path
  `C:\Users\Admin\AppData\Local\Programs\Python\Python312\python.exe`. `make -C sw
  testapp` fails at the hex step for the same reason (run `tools/bin2hex.py` manually).
- USB-TTL adapter = **COM8** (Silicon Labs CP210x). COM9/10 are the onboard FTDI
  (JTAG), NOT the Pmod UART.
- Vivado `8-6901`-style strictness differs per tool; keep declaration-before-use style.

---

## Diagnostic evidence chain (what proved what)

| Test | Result | Proved |
|------|--------|--------|
| `fpgautil` load | "BIN FILE loaded", state `operating` | Bitstream programs fine |
| `clk_summary` pl0_ref | 99.999999 MHz, enabled | PL clock present |
| Adapter loopback | 24/24 bytes echo | PC + driver + CP210x good |
| J2 pin 1 vs GND | 3.3V | FPGA I/O configured, TX idles high |
| J2 pin 2 | ~0V | Input, floating (normal) |
| xsim full TB | `TB_RESULT: PASS` | RTL + boot ROM + UART + app logic correct |
| synth runme.log | `8-4445` critical warning | **Boot ROM empty = root cause** |

*Log closed 2026-07-25 16:55. E8 fix verified: rebuilt bitstream (0× `8-4445` in synth
log, WNS +0.551 ns), deployed via `deploy.py` → **`KRV32 BOOT` received on COM8**,
echo OK, `01_hello.bin` loaded (1860 bytes) and echoing. System fully operational.*
