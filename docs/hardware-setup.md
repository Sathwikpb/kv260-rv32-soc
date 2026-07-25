# Hardware Setup — KRV32 soft core on the Kria KV260

This document explains how to wire up the KV260 so the RV32IM soft core's
UART and GPIO are usable, how to build and program the bitstream over JTAG,
and what you should see on the serial console.

> **Critical hardware fact (from SPEC.md §5):** the KV260's onboard USB-UART
> bridge (J4, the micro-USB "UART/JTAG" port) is wired to **PS MIO** pins and
> is **not reachable from the PL fabric**. Our soft core lives in the PL, so
> its UART goes to the carrier-card **Pmod connector J2** and you need a cheap
> USB-TTL adapter to talk to it.

---

## 1. Shopping list

| Item | Why | Approx. cost |
|---|---|---|
| Xilinx Kria KV260 Vision AI Starter Kit | the board | — |
| 12 V / 3 A barrel power supply (2.5 mm ID, 5.5 mm OD, center-positive, e.g. CUI SMI36-12-V-P6) | **not included with the kit** (UG1089) | $15 |
| micro-USB cable | JTAG programming via the onboard FTDI (J4) | $3 |
| USB-TTL serial adapter, **3.3 V logic** (CP2102 or FT232RL; many boards have a 3V3/5V jumper — set it to **3V3**) | talks to the soft core's UART on the Pmod | $2–8 |
| 3× female-female dupont jumper wires (or a Digilent Pmod-to-pin adapter) | Pmod J2 → USB-TTL adapter | $1 |
| (optional) microSD card | only needed for the "boot normally first" psu_init shortcut below | — |

**Do NOT buy a 5 V-only adapter** — the K26 PL I/Os on J2 are 3.3 V LVCMOS33
and are not 5 V tolerant. A bare CP2102/FT232 breakout set to 3V3 is fine.

---

## 2. The Pmod connector J2

J2 is a standard Digilent 12-pin (2×6) Pmod header on the carrier card
(designator confirmed in [UG1089 Interfaces](https://docs.amd.com/r/en-US/ug1089-kv260-starter-kit/Interfaces)),
3.3 V supply, 100 mA max on the VCC pins.

Header pin numbering (pin 1 is the square pad, usually marked):

```
        top row:    1   2   3   4   5   6
        bottom row: 7   8   9  10  11  12
                    sig sig sig sig GND 3V3     <- pins 1-6
                    sig sig sig sig GND 3V3     <- pins 7-12
```

FPGA pin mapping (from the AMD KV260 reference platform XDC, mirrored at
<https://gist.github.com/tonosaman/988461ecfafe712c9b35667a2adf9c72>, and
cross-checked against
<https://www.hackster.io/whitney-knitter/pmod-ip-development-for-kria-kv260-using-vitis-hls-069968>
and <https://tomosoft.jp/design/?p=46053>):

| J2 header pin | Pmod signal | FPGA pin | SOM net | KRV32 signal (default `kv260.xdc`) |
|---|---|---|---|---|
| 1 | 1 | H12 | HDA11 | **uart_txd** (FPGA → adapter) |
| 2 | 2 | B10 | HDA15 | **uart_rxd** (adapter → FPGA) |
| 3 | 3 | E10 | HDA12 | gpio_out[0] |
| 4 | 4 | E12 | HDA16_CC | gpio_out[1] |
| 5 | — | — | GND | GND |
| 6 | — | — | 3V3 | (not connected) |
| 7 | 5 | D10 | HDA13 | gpio_out[2] |
| 8 | 6 | D11 | HDA17 | gpio_out[3] |
| 9 | 7 | C11 | HDA14 | gpio_in[0] |
| 10 | 8 | B11 | HDA18 | gpio_in[1] |
| 11 | — | — | GND | GND (alternative) |
| 12 | — | — | 3V3 | (not connected) |

### Wiring: J2 → USB-TTL adapter (3 wires)

| J2 header pin | KRV32 signal | USB-TTL adapter pin | Notes |
|---|---|---|---|
| 1 | uart_txd | **RXD** | FPGA talks, adapter listens (cross-over!) |
| 2 | uart_rxd | **TXD** | adapter talks, FPGA listens |
| 5 (or 11) | GND | **GND** | mandatory common ground |

Do **not** connect the adapter's VCC/3V3 pin to J2 — both sides are powered
already, and back-feeding is a classic way to cook a rail.

GPIO outputs (pins 3, 4, 7, 8) can drive LEDs (through a ≥330 Ω resistor) at
3.3 V. gpio_in[1:0] (pins 9, 10) accept 3.3 V logic, e.g. a button to GND.

---

## 3. Software install notes (Vivado 2026.1)

1. Download **AMD Vivado ML Enterprise 2026.1** (Windows self-extracting
   installer) from amd.com. The free *Standard* edition license covers the
   Kria K26 part (xck26-sfvc784-2LV-c) — no paid license needed.
2. In the installer, under *Devices → SoC*, tick **Zynq UltraScale+ MPSoC**.
3. The KV260 board files ship in Vivado's board store; `create_project.tcl`
   auto-detects the newest installed `xilinx.com:kv260_som:part0:*`. If none
   is found it prints a warning — grab the board files from
   <https://github.com/Xilinx/XilinxBoardStore> and drop them into
   `<Vivado>/data/xhub/boards/XilinxBoardStore/boards/Xilinx/`.
4. Install the AMD cable drivers (installer offers this; needed for the
   onboard FTDI JTAG on J4).

---

## 4. Build the bitstream

```
cd vivado
vivado -mode batch -source create_project.tcl
```

Result: `build/krv32_soc.runs/impl_1/krv32_bd_wrapper.bit`
(plus `build/reports/` with timing/utilization and `krv32_soc.xsa`).

---

## 5. Programming over JTAG — and the psu_init gotcha

The soft core's 100 MHz clock and reset come from the **Zynq PS**
(FCLK_CLK0 / FCLK_RESET0_N). The PS clock tree is *not* configured by the
bitstream alone — something must run `psu_init` (PLL and clock-register
setup) before `pl_clk0` ticks. Two working flows:

### Flow A (easiest): let the SOM boot, then program the PL

The KV260 ships with boot firmware in its QSPI flash whose FSBL runs
psu_init on every power-up.

1. Power the board (12 V), plug the micro-USB cable into **J4**
   (onboard FTDI JTAG+UART).
2. Wait ~15 s for the SOM to boot (heartbeat LED DS35 blinks).
3. Vivado → *Flow Navigator → Open Hardware Manager → Open Target →
   Auto Connect*.
4. Right-click the `xck26` device → *Program Device* → select
   `krv32_bd_wrapper.bit` → *Program*.
5. Done — FCLK is already running from the FSBL, the core boots, and the
   banner appears on the USB-TTL adapter (see §6).

Equivalent batch Tcl (for scripting):

```tcl
open_hw_manager
connect_hw_server
open_hw_target
current_hw_device [get_hw_devices xck26*]
set_property PROGRAM.FILE {build/krv32_soc.runs/impl_1/krv32_bd_wrapper.bit} [current_hw_device]
program_hw_devices [current_hw_device]
refresh_hw_device [current_hw_device]
```

### Flow B: cold board in JTAG boot mode (no QSPI/SD boot)

Use this if the QSPI is blank or you don't want the SOM to boot Linux.

1. Carrier card rev 2.0: fit a jumper on **J20** (JTAG boot mode). Rev 1.0:
   set the boot-mode pins per UG1089.
2. Export hardware once (`create_project.tcl` already wrote
   `build/reports/krv32_soc.xsa`).
3. Easiest variant: open **Vitis** → *Xilinx Tools → Program Device* (or
   "Program FPGA"), point it at `build/reports/krv32_soc.xsa` **and** the
   `.bit`. Vitis runs psu_init from the XSA automatically, then programs the
   PL — one dialog, done.

   Pure-command-line variant with **XSCT** (from the Vitis install). You need
   a `psu_init.tcl`, which Vitis generates next to any platform built from
   the XSA (or via `hsi`: `open_hw_design krv32_soc.xsa` → the psu_init
   sources are emitted under the hw platform directory):

   ```tcl
   connect                                        ;# attach to local hw_server + JTAG cable
   targets -set -nocase -filter {name =~ "*PSU*"} ;# select the ZynqMP PS unit
   source psu_init.tcl
   psu_init                                       ;# PLLs + clock tree up: FCLK_CLK0 now ticks
   fpga -f build/krv32_soc.runs/impl_1/krv32_bd_wrapper.bit
   ```
4. Remove J20 and power-cycle to return to normal QSPI boot.

**Symptom that you forgot psu_init:** programming "succeeds" but the board is
completely dead — no banner, no GPIO activity — because the soft core has no
clock. The fix is always "run psu_init, then re-program (or just reset)".

---

## 6. Serial terminal

1. Plug the USB-TTL adapter into the PC. It appears as a COM port
   (Windows: check Device Manager → Ports (COM & LPT), e.g. `COM7`).
2. Open **PuTTY** (or TeraTerm):
   - Connection type: **Serial**
   - Serial line: your adapter's COM port (the *adapter*, not the KV260's
     own J4 port — that one belongs to the PS Linux console)
   - Speed: **115200**, Data bits **8**, Stop bits **1**, Parity **None**,
     Flow control **None** (8N1)
3. Press the carrier reset button (**SW2**) or re-program the FPGA. You should
   see the boot banner:

   ```
   KRV32 BOOT
   ```

4. Use `tools/uart_loader.py` to load a compiled C program into RAM and run
   it (see docs/README.md), e.g. `python tools/uart_loader.py --port COM7
   load hello.bin` then `run`.

### Troubleshooting

| Symptom | Likely cause |
|---|---|
| No banner at all | psu_init never ran → no PL clock (see §5); or TX/RX not crossed |
| Garbage characters | adapter not at 3.3 V, wrong baud, or GND missing |
| Banner appears but loader can't write | TXD/RXD swapped (swap J2 pins 1↔2) |
| Vivado can't find the cable | cable drivers not installed, or using the wrong USB port — JTAG is the micro-USB **J4** |
| `Board 49-71` board part error | KV260 board files missing → see §3 step 3; build still works via raw part |

---

## 7. Pinout provenance / how to re-verify

The J2 pinout in `vivado/kv260.xdc` is corroborated by three independent
sources (AMD's own KV260 platform XDC, a hackster KV260 Pmod tutorial, and a
Japanese KV260 blog — URLs in the XDC header and §2 above). To verify against
the primary source yourself:

1. Download the *KV260 Carrier Card Schematic* (XTP610) from the
   [Kria KV260 documents page](https://www.xilinx.com/products/som/kria/kv260-vision-starter-kit.html).
2. Find sheet with connector **J2** ("PMOD") — nets `HDA11`..`HDA18`.
3. Trace each `HDAxx` net to the SOM240_1 connector pin (A17/B20/D20/B21/
   D21/B22/D22/C22), then look that ball up in the K26 SOM schematic or the
   AMD XDC — it resolves to the package pins H12/B10/E10/E12/D10/D11/C11/B11
   used here.
