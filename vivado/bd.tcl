# =============================================================================
# bd.tcl -- Block design 'krv32_bd' for the KRV32 soft-core SoC on Kria KV260
# =============================================================================
#
# WHAT THIS SCRIPT BUILDS
# -----------------------
#   +--------------------------------------------------+
#   |  zynq_ps  (Zynq UltraScale+ MPSoC processing     |
#   |            system, used ONLY as clock + reset    |
#   |            source -- no AXI, no interrupts)      |
#   |                                                  |
#   |    pl_clk0 (100 MHz)  -----> soc_top_0.clk       |
#   |    pl_resetn0 (act.lo)-----> soc_top_0.resetn    |
#   +--------------------------------------------------+
#                                        |
#   +--------------------------------------------------+
#   |  soc_top_0 (module reference to rtl/soc/soc_top. |
#   |  sv -- the RV32IM soft-core SoC from SPEC.md)    |
#   |                                                  |
#   |    uart_rxd  <-- external port (PMOD J2 pin 2)   |
#   |    uart_txd  --> external port (PMOD J2 pin 1)   |
#   |    gpio_out[7:0] --> external port               |
#   |    gpio_in [7:0] <-- external port               |
#   |    gpio_oe [7:0] --> external port               |
#   +--------------------------------------------------+
#
# WHY THE PS IS USED AT ALL
# -------------------------
# The K26 SOM has no free-running PL oscillator routed to a user-usable pin
# combination that is convenient here; the standard Kria flow is to let the
# Zynq PS generate PL clocks (FCLK_CLK0 = pl_clk0) and the fabric reset
# (FCLK_RESET0_N = pl_resetn0).
#
# IMPORTANT CAVEAT (read this!): even though we use *zero* AXI and run no
# software on the PS, the PS block still needs its clocks/PLLs initialized at
# runtime before pl_clk0 ticks. Bitstream programming alone does NOT do this.
# When programming over JTAG you must either:
#   (a) let the SOM boot its normal QSPI boot image first (the FSBL inside it
#       runs psu_init, which enables the PLLs and FCLK), or
#   (b) boot in JTAG mode (jumper J20 on carrier rev 2.0) and run psu_init
#       over JTAG from Vitis/XSCT using the psu_init.tcl exported from the
#       hardware (.xsa), BEFORE/AFTER programming the PL.
# See docs/hardware-setup.md for the exact click-by-click flow.
#
# This script is meant to be sourced from create_project.tcl (which first
# creates the project, sets the KV260 board part, and adds the RTL sources).
# Run it with the project open. All paths are relative to the vivado/ dir.
#
# References:
#   - KV260 PS board preset + BD automation flow:
#     https://github.com/ikwzm/Kv260-Pmod-gpio-emio (generated bd tcl example)
#   - KV260 board part naming:
#     https://adaptivesupport.amd.com/s/question/0D54U00008SVpRiSAL/
# =============================================================================

# -----------------------------------------------------------------------------
# 0. Safety checks
# -----------------------------------------------------------------------------
# Module-reference cells (create_bd_cell -type module -reference soc_top)
# require soc_top's RTL to already be part of the project fileset, otherwise
# the cell would be created as an unresolved black box.
if { [llength [get_files -quiet soc_top.sv]] == 0 } {
    puts "WARNING: soc_top.sv not found in project sources yet."
    puts "         bd.tcl normally runs via create_project.tcl which adds"
    puts "         ../rtl/core/*.sv and ../rtl/soc/*.sv first. Continuing;"
    puts "         re-run update_compile_order + regenerate if the module"
    puts "         reference resolves to a black box."
}

set design_name krv32_bd

# If a design with this name already exists (re-run), wipe it and rebuild so
# the script is idempotent.
if { [llength [get_files -quiet ${design_name}.bd]] > 0 } {
    puts "INFO: block design '${design_name}' already exists - recreating it."
    close_bd_design -quiet [get_bd_designs -quiet $design_name]
    file delete -force [get_property DIRECTORY [get_files ${design_name}.bd]]
    remove_files [get_files ${design_name}.bd]
}

# -----------------------------------------------------------------------------
# 1. Create the (empty) block design
# -----------------------------------------------------------------------------
create_bd_design $design_name
current_bd_design $design_name

# -----------------------------------------------------------------------------
# 2. Zynq UltraScale+ MPSoC processing system (clock + reset source only)
# -----------------------------------------------------------------------------
# Unversioned VLNV: Vivado resolves the newest zynq_ultra_ps_e in its catalog
# (3.5.x in 2022.x-2026.x), so this script survives tool version bumps.
set ps [create_bd_cell -type ip -vlnv xilinx.com:ip:zynq_ultra_ps_e zynq_ps]

# Apply the KV260 SOM board preset (MIO muxing, DDR config, clock tree
# defaults). This only works if a KV260 board part is installed and was set on
# the project (create_project.tcl does this). Without a board part the PS
# still works for our purpose - the preset mainly matters for DDR/MIO which
# we do not use - but you must then make sure psu_init (from the exported
# XSA) matches.
if { [get_property BOARD_PART [current_project]] ne "" } {
    if { [catch {
        apply_bd_automation -rule xilinx.com:bd_rule:zynq_ultra_ps_e \
            -config {apply_board_preset "1"} $ps
    } err] } {
        puts "WARNING: board preset automation failed ($err) - continuing with defaults."
    }
} else {
    puts "WARNING: no board part set - skipping KV260 PS board preset."
}

# Now strip the PS down to 'clock + reset generator':
#  - no AXI master/slave interfaces (we never talk to the PS at runtime)
#  - no PL->PS interrupts
#  - FCLK_CLK0 (pl_clk0) enabled at exactly 100 MHz  (SPEC: SoC clock 100 MHz)
#  - fabric reset (pl_resetn0 = FCLK_RESET0_N) enabled, active low
# Property names follow the PSU__CONFIG naming of zynq_ultra_ps_e (same as
# produced by write_bd_tcl on 2022.1+; verified against
# https://github.com/ikwzm/Kv260-Pmod-gpio-emio build tcl).
# We set each property inside a catch so that a renamed/removed CONFIG key in
# a future Vivado only produces a warning instead of aborting the whole build.
set ps_cfg {
    CONFIG.PSU__USE__M_AXI_GP0 {0}
    CONFIG.PSU__USE__M_AXI_GP1 {0}
    CONFIG.PSU__USE__M_AXI_GP2 {0}
    CONFIG.PSU__USE__S_AXI_GP2 {0}
    CONFIG.PSU__USE__S_AXI_GP3 {0}
    CONFIG.PSU__USE__S_AXI_GP4 {0}
    CONFIG.PSU__USE__S_AXI_GP5 {0}
    CONFIG.PSU__USE__S_AXI_ACP {0}
    CONFIG.PSU__USE__S_AXI_ACE {0}
    CONFIG.PSU__USE__S_AXI_HPC0 {0}
    CONFIG.PSU__USE__S_AXI_HPC1 {0}
    CONFIG.PSU__USE__S_AXI_HP0 {0}
    CONFIG.PSU__USE__S_AXI_HP1 {0}
    CONFIG.PSU__USE__S_AXI_HP2 {0}
    CONFIG.PSU__USE__S_AXI_HP3 {0}
    CONFIG.PSU__USE__IRQ0 {0}
    CONFIG.PSU__USE__IRQ1 {0}
    CONFIG.PSU__FPGA_PL0_ENABLE {1}
    CONFIG.PSU__CRL_APB__PL0_REF_CTRL__FREQMHZ {100}
    CONFIG.PSU__USE__FABRIC__RST {1}
    CONFIG.PSU__NUM_FABRIC_RESETS {1}
}
foreach {prop val} $ps_cfg {
    if { [catch {set_property $prop $val $ps} err] } {
        puts "WARNING: could not set PS property $prop ($err) - continuing."
    }
}

# -----------------------------------------------------------------------------
# 3. Add the soft-core SoC as a MODULE REFERENCE
# -----------------------------------------------------------------------------
# 'module reference' = instantiate an RTL module from the project sources
# directly inside the block diagram (no IP packaging needed). The reference
# resolves against the module named 'soc_top' in the added sources.
set soc [create_bd_cell -type module -reference soc_top soc_top_0]

# Bake the boot ROM into the bitstream: the out-of-context synthesis run of a
# module-reference cell cannot resolve a bare "boot_rom.hex" against the
# project fileset (Synth 8-4445 "could not open $readmem data file"), which
# silently leaves the ROM empty. Pass an ABSOLUTE path instead.
set soc_param_err [catch {
    set_property -dict [list CONFIG.BOOT_INIT_FILE [file normalize [file join $script_dir hex boot_rom.hex]]] $soc
} err]
if { $soc_param_err } {
    puts "WARNING: could not set BOOT_INIT_FILE on soc_top_0 ($err)."
    puts "         Boot ROM may be EMPTY in the bitstream - check for Synth 8-4445."
}

# -----------------------------------------------------------------------------
# 4. Wire PS clock + reset into the soft core
# -----------------------------------------------------------------------------
# pl_clk0     = FCLK_CLK0   (100 MHz, enabled above)
# pl_resetn0  = FCLK_RESET0_N (active-low fabric reset)
connect_bd_net [get_bd_pins zynq_ps/pl_clk0]    [get_bd_pins soc_top_0/clk]
connect_bd_net [get_bd_pins zynq_ps/pl_resetn0] [get_bd_pins soc_top_0/resetn]

# -----------------------------------------------------------------------------
# 5. Bring the SoC's UART + GPIO out to FPGA pins (external BD ports)
# -----------------------------------------------------------------------------
# We create the external ports with EXACT names matching kv260.xdc and
# soc_top's port contract (SPEC.md section 2). Using create_bd_port +
# connect_bd_net (instead of make_bd_pins_external) guarantees the port names
# are exactly what the constraints file expects.
#
#   port      dir   connects to soc_top pin
#   uart_rxd   in   uart_rxd   (FPGA receives from USB-TTL adapter TX)
#   uart_txd   out  uart_txd   (FPGA transmits to  USB-TTL adapter RX)
#   gpio_out   out  gpio_out[7:0]
#   gpio_oe    out  gpio_oe[7:0]
#   gpio_in    in   gpio_in [7:0]

create_bd_port -dir I uart_rxd
connect_bd_net [get_bd_ports uart_rxd] [get_bd_pins soc_top_0/uart_rxd]

create_bd_port -dir O uart_txd
connect_bd_net [get_bd_ports uart_txd] [get_bd_pins soc_top_0/uart_txd]

create_bd_port -dir O -from 7 -to 0 gpio_out
connect_bd_net [get_bd_ports gpio_out] [get_bd_pins soc_top_0/gpio_out]

create_bd_port -dir O -from 7 -to 0 gpio_oe
connect_bd_net [get_bd_ports gpio_oe] [get_bd_pins soc_top_0/gpio_oe]

create_bd_port -dir I -from 7 -to 0 gpio_in
connect_bd_net [get_bd_ports gpio_in] [get_bd_pins soc_top_0/gpio_in]

# -----------------------------------------------------------------------------
# 6. Validate + save
# -----------------------------------------------------------------------------
# No AXI anywhere, so the address editor has nothing to assign.
validate_bd_design
save_bd_design

puts "INFO: block design '${design_name}' created and validated."
puts "INFO:   PS pl_clk0 (100 MHz) -> soc_top_0.clk"
puts "INFO:   PS pl_resetn0       -> soc_top_0.resetn"
puts {INFO:   external ports: uart_rxd, uart_txd, gpio_out[7:0], gpio_oe[7:0], gpio_in[7:0]}
