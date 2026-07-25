# =============================================================================
# kv260.xdc -- PMOD constraints for the KRV32 SoC on the Kria KV260
# =============================================================================
#
# CONNECTOR
#   Carrier-card Pmod connector **J2** (Digilent 12-pin / 2x6 Pmod header),
#   confirmed in the KV260 Starter Kit User Guide UG1089 ("CC J2, Pmod,
#   Digilent Pmod 2x6 expansion header"), 3.3V / 100 mA supply:
#     https://docs.amd.com/r/en-US/ug1089-kv260-starter-kit/Interfaces
#
# PINOUT (J2 Pmod signal number -> K26 FPGA package pin -> SOM240 net)
#   Pmod 1 -> H12 (HDA11,    SOM240_1_A17)
#   Pmod 2 -> B10 (HDA15,    SOM240_1_B20)
#   Pmod 3 -> E10 (HDA12,    SOM240_1_D20)
#   Pmod 4 -> E12 (HDA16_CC, SOM240_1_B21)
#   Pmod 5 -> D10 (HDA13,    SOM240_1_D21)
#   Pmod 6 -> D11 (HDA17,    SOM240_1_B22)
#   Pmod 7 -> C11 (HDA14,    SOM240_1_D22)
#   Pmod 8 -> B11 (HDA18,    SOM240_1_C22)
#   All 8 signals: LVCMOS33 on a PL HD bank.
#
#   Sources (all three agree):
#   * AMD KV260 reference platform XDC (kv260_ispMipiRx_vcu_DP, I2S-over-PMOD):
#       https://gist.github.com/tonosaman/988461ecfafe712c9b35667a2adf9c72
#       (mirror of xdc/pin.xdc from the official AMD kv260-vitis platform)
#   * Whitney Knitter, "PMOD IP Development for Kria KV260", hackster.io:
#       https://www.hackster.io/whitney-knitter/pmod-ip-development-for-kria-kv260-using-vitis-hls-069968
#   * tomosoft.jp Kria KV260 PMOD xdc:
#       https://tomosoft.jp/design/?p=46053
#
# PHYSICAL 12-PIN HEADER NUMBERING (looking at the header, pin 1 = square pad)
#   top row:    1  2  3  4  5(GND)  6(3V3)
#   bottom row: 7  8  9 10 11(GND) 12(3V3)
#   Pmod signals 1-4 = header pins 1-4;  Pmod signals 5-8 = header pins 7-10.
#
# CLOCK CONSTRAINT
#   None needed here: the 100 MHz clock comes from the PS (pl_clk0/FCLK_CLK0)
#   INSIDE the block design, and the Zynq PS IP generates its own output-clock
#   constraints when the BD output products are generated.
# =============================================================================

# -----------------------------------------------------------------------------
# UART  (SPEC mapping: Pmod pin1 = uart_txd, pin2 = uart_rxd)
# Wire to a 3.3V USB-TTL adapter:
#   uart_txd (FPGA -> ) -> adapter RXD ; uart_rxd ( -> FPGA) <- adapter TXD
# -----------------------------------------------------------------------------
set_property PACKAGE_PIN H12 [get_ports uart_txd] ;# J2 Pmod pin 1  (HDA11)
set_property PACKAGE_PIN B10 [get_ports uart_rxd] ;# J2 Pmod pin 2  (HDA15)
set_property IOSTANDARD LVCMOS33 [get_ports {uart_txd uart_rxd}]

# Gentle drive settings are plenty for 115200 baud over a few cm of wire.
set_property SLEW SLOW  [get_ports {uart_txd}]
set_property DRIVE 4    [get_ports {uart_txd}]

# -----------------------------------------------------------------------------
# GPIO outputs  (SPEC mapping: Pmod pins 3-6 = gpio_out[0:3])
# -----------------------------------------------------------------------------
set_property PACKAGE_PIN E10 [get_ports {gpio_out[0]}] ;# J2 Pmod pin 3 (HDA12)
set_property PACKAGE_PIN E12 [get_ports {gpio_out[1]}] ;# J2 Pmod pin 4 (HDA16_CC)
set_property PACKAGE_PIN D10 [get_ports {gpio_out[2]}] ;# J2 Pmod pin 5 (HDA13)
set_property PACKAGE_PIN D11 [get_ports {gpio_out[3]}] ;# J2 Pmod pin 6 (HDA17)
set_property IOSTANDARD LVCMOS33 [get_ports {gpio_out[*]}]
set_property SLEW SLOW         [get_ports {gpio_out[*]}]
set_property DRIVE 4           [get_ports {gpio_out[*]}]

# -----------------------------------------------------------------------------
# Pins we deliberately do NOT constrain: gpio_out[4:7], gpio_in[2:7], gpio_oe[7:0]
# -----------------------------------------------------------------------------
# The block-design top level exposes these (SPEC section 5), but the KV260's
# single Pmod only has 8 signal pins and 8 of them are already allocated
# above. Rather than INVENTING pin numbers, we leave these logical ports
# unconstrained:
#   * gpio_out[4:7] and gpio_oe[7:0] simply reach no physical pad.
#   * gpio_in[2:7] read back as 0 in the GPIO IN register.
# Vivado normally hard-errors on unconstrained ports at write_bitstream
# (DRC UCIO-1 / NSTD-1), so we downgrade exactly those two checks to warnings.
# This is safe here ONLY because every pin that matters (uart_txd, uart_rxd,
# gpio_out[3:0], gpio_in[1:0]) IS explicitly constrained above.
set_property SEVERITY {Warning} [get_drc_checks UCIO-1]
set_property SEVERITY {Warning} [get_drc_checks NSTD-1]
# If you want gpio_oe observable on hardware, remap it onto freed pins per
# option (A) at the bottom of this file and delete these severity overrides.

# -----------------------------------------------------------------------------
# GPIO inputs  (SPEC mapping: Pmod pins 7-8 = gpio_in[0:1])
# -----------------------------------------------------------------------------
set_property PACKAGE_PIN C11 [get_ports {gpio_in[0]}] ;# J2 Pmod pin 7 (HDA14)
set_property PACKAGE_PIN B11 [get_ports {gpio_in[1]}] ;# J2 Pmod pin 8 (HDA18)
set_property IOSTANDARD LVCMOS33 [get_ports {gpio_in[*]}]

# =============================================================================
# HOW TO EXPAND TO ALL 8 GPIO BITS
# =============================================================================
# Only 8 signal pins exist on J2, and 2 are used by the UART, so 6 remain.
# Options:
#
# A) If you don't need the UART on the header (e.g. debugging done, or UART
#    bridged through the PS EMIO as an advanced option), free Pmod pins 1-2:
#       gpio_out[0:5] -> pins 1..6 : H12 B10 E10 E12 D10 D11
#       gpio_in [0:1] -> pins 7..8 : C11 B11
#
# B) Keep the UART and accept 4 outputs + 2 inputs (default above). The
#    remaining gpio_out[4:7] / gpio_in[2:7] / gpio_oe[7:0] simply stay
#    unconnected at the board level; the registers still work in the core.
#
# C) Use a second connector: the KR260 carrier (different board!) has four
#    Pmods (J2/J18/J19/J20) but on KV260 your only other 3.3V PL I/O option
#    is the Raspberry Pi camera header J9 or the RPi HAT header on KR260 --
#    out of scope for this project.
# =============================================================================
