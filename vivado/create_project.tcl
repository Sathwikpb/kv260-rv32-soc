# =============================================================================
# create_project.tcl -- one-command Vivado build for the KRV32 SoC on KV260
# =============================================================================
#
# TARGET
#   Board : Xilinx Kria KV260 Vision AI Starter Kit
#   SOM   : Kria K26 (Zynq UltraScale+ MPSoC)
#   Part  : xck26-sfvc784-2LV-c
#   Tool  : Vivado 2026.1 (ML Enterprise; Zynq UltraScale+ device support)
#
# HOW TO RUN (Windows or Linux) -- from this vivado/ directory:
#   cd vivado
#   vivado -mode batch -source create_project.tcl
# (GUI equivalent: Tools -> Run Tcl Script... -> create_project.tcl)
#
# WHAT IT DOES
#   1. Creates a fresh project in ./build for part xck26-sfvc784-2LV-c and
#      attaches the KV260 SOM board definition (auto-detects the newest
#      installed version, e.g. xilinx.com:kv260_som:part0:1.4).
#   2. Adds all RTL sources from ../rtl/core and ../rtl/soc plus any
#      $readmemh init files from ./hex (boot_rom.hex, ram_init.hex).
#   3. Sources bd.tcl -> builds block design 'krv32_bd' (Zynq PS as
#      clock/reset source + soc_top module reference + external PMOD ports).
#   4. Generates output products + an HDL wrapper (top: krv32_bd_wrapper).
#   5. Adds kv260.xdc (PMOD pin constraints).
#   6. Runs synthesis -> implementation -> write_bitstream, waiting on each.
#   7. Prints a timing summary + WNS and the bitstream location.
#
# RESULT
#   build/krv32_soc.runs/impl_1/krv32_bd_wrapper.bit
#
# NOTE: all paths below are RELATIVE TO THIS SCRIPT, so it works no matter
# where vivado was launched from (we cd to the script dir first).
# =============================================================================

# -----------------------------------------------------------------------------
# 0. Work out where we are and cd to the vivado/ directory
# -----------------------------------------------------------------------------
set script_dir [file dirname [file normalize [info script]]]
cd $script_dir
puts "INFO: create_project.tcl running from $script_dir"

set proj_name krv32_soc
set proj_dir  [file normalize ./build]
set part      xck26-sfvc784-2LV-c

# -----------------------------------------------------------------------------
# 1. Create the project
# -----------------------------------------------------------------------------
# -force lets you re-run the script to rebuild from scratch.
create_project $proj_name $proj_dir -part $part -force

# --- Board part: KV260 SOM ---------------------------------------------------
# The KV260 board files ship with Vivado's XilinxBoardStore. The version
# suffix (part0:1.2, 1.3, 1.4, ...) changes between Vivado releases, so we
# auto-detect the newest installed one instead of hard-coding it.
# Known values seen in the wild:
#   xilinx.com:kv260_som:part0:1.2  (Vivado 2021.x-2022.x)
#   xilinx.com:kv260_som:part0:1.3  (Vivado 2022.x-2023.x)
#   xilinx.com:kv260_som:part0:1.4  (Vivado 2024.x+)
# Sources:
#   https://github.com/Xilinx/finn/issues/902
#   https://www.mathworks.com/help/hdlcoder/xilinxzynq7000/ug/define-custom-board-and-refernce-design-KV260-Kria-board.html
set kv_boards [lsort -dictionary [get_board_parts -quiet {*kv260_som*}]]
if { [llength $kv_boards] > 0 } {
    set board_part [lindex $kv_boards end]
    set_property BOARD_PART $board_part [current_project]
    puts "INFO: using board part: $board_part"

    # Optional: attach the KV260 carrier-card board file so the tool knows
    # about the SOM<->carrier connectors. Not strictly needed for this design
    # (our PMOD pins are constrained explicitly in kv260.xdc), hence the
    # catch -- older/newer board stores may name the connector differently.
    # Source: Fixstars Kria seminar slide deck (BOARD_CONNECTIONS example)
    #   https://www.docswell.com/s/fixstars/51JNXL-20230628
    set kv_carrier [lsort -dictionary [get_board_parts -quiet {*kv260_carrier*}]]
    if { [llength $kv_carrier] > 0 } {
        if { [catch {
            set_property BOARD_CONNECTIONS \
                [list som240_1_connector [lindex $kv_carrier end]] \
                [current_project]
        } err] } {
            puts "WARNING: could not set carrier BOARD_CONNECTIONS ($err) - continuing without it."
        }
    }
} else {
    puts "WARNING: no KV260 board part found in this Vivado install."
    puts "         The project still targets part $part, but the PS board"
    puts "         preset in bd.tcl will be skipped. Install board files via"
    puts "         Vivado Store / XilinxBoardStore or download from"
    puts "         https://github.com/Xilinx/XilinxBoardStore"
}

# -----------------------------------------------------------------------------
# 2. Add RTL sources (CPU core + SoC) and memory init files
# -----------------------------------------------------------------------------
# soc_top.sv and its children live in ../rtl/{core,soc} (SPEC.md file layout).
# add_files references the files IN PLACE (no copy), so edits by teammates
# are picked up on rebuild.
set rtl_files [concat \
    [glob -nocomplain ../rtl/core/*.sv] \
    [glob -nocomplain ../rtl/soc/*.sv]]
if { [llength $rtl_files] == 0 } {
    error "FATAL: no RTL files found in ../rtl/core or ../rtl/soc -- check out the full repo first."
}
add_files -norecurse $rtl_files
puts "INFO: added [llength $rtl_files] RTL source files"

# $readmemh init data (SPEC: boot_rom.hex prebuilt and committed under
# vivado/hex/, ram_init.hex optional). Adding them to the project makes
# Vivado find them when synthesis elaborates $readmemh("boot_rom.hex").
set hex_files [glob -nocomplain ./hex/*.hex]
if { [llength $hex_files] > 0 } {
    add_files -norecurse $hex_files
    puts "INFO: added memory init files: $hex_files"
} else {
    puts "WARNING: no ./hex/*.hex found. Synthesis of boot_rom will fail"
    puts "         unless vivado/hex/boot_rom.hex exists (see SPEC section 5)."
}

# -----------------------------------------------------------------------------
# 3. Build the block design (PS clock/reset + soc_top module reference)
# -----------------------------------------------------------------------------
source ./bd.tcl

# -----------------------------------------------------------------------------
# 4. Generate BD output products + HDL wrapper
# -----------------------------------------------------------------------------
set bd_file [get_files ${proj_dir}/${proj_name}.srcs/sources_1/bd/krv32_bd/krv32_bd.bd]
if { [llength $bd_file] == 0 } {
    # path fallback: ask the fileset directly
    set bd_file [get_files krv32_bd.bd]
}

# Output products (block-diagram synthesis stubs, constraints for pl_clk0,
# simulation models). The PS IP also emits the create_clock for pl_clk0 here,
# which is why kv260.xdc needs NO clock constraint.
generate_target all $bd_file

# HDL wrapper = the synthesizable top level. Let Vivado manage it.
set wrapper [make_wrapper -files $bd_file -top]
add_files -norecurse $wrapper
set_property top krv32_bd_wrapper [current_fileset]
update_compile_order -fileset sources_1

# -----------------------------------------------------------------------------
# 5. Constraints (PMOD pinout for UART + GPIO on carrier card J2)
# -----------------------------------------------------------------------------
add_files -fileset constrs_1 -norecurse ./kv260.xdc

# -----------------------------------------------------------------------------
# 6. Synthesize
# -----------------------------------------------------------------------------
set n_jobs 8   ;# lower this on a small VM / raise on a workstation
puts "INFO: launching synthesis (jobs=$n_jobs) ..."
reset_run synth_1
launch_runs synth_1 -jobs $n_jobs
wait_on_run synth_1
set synth_status [get_property STATUS   [get_runs synth_1]]
set synth_prog   [get_property PROGRESS [get_runs synth_1]]
puts "INFO: synth_1 status=$synth_status progress=$synth_prog"
if { $synth_prog ne "100%" } {
    error "FATAL: synthesis failed ($synth_status). See $proj_dir/${proj_name}.runs/synth_1/runme.log"
}

# -----------------------------------------------------------------------------
# 7. Implement + write bitstream
# -----------------------------------------------------------------------------
puts "INFO: launching implementation through write_bitstream ..."
launch_runs impl_1 -to_step write_bitstream -jobs $n_jobs
wait_on_run impl_1
set impl_status [get_property STATUS   [get_runs impl_1]]
set impl_prog   [get_property PROGRESS [get_runs impl_1]]
puts "INFO: impl_1 status=$impl_status progress=$impl_prog"
if { $impl_prog ne "100%" } {
    error "FATAL: implementation/bitstream failed ($impl_status). See $proj_dir/${proj_name}.runs/impl_1/runme.log"
}

# -----------------------------------------------------------------------------
# 8. Reports: timing summary + utilization
# -----------------------------------------------------------------------------
open_run impl_1
set rpt_dir $proj_dir/reports
file mkdir $rpt_dir
report_timing_summary -delay_type min_max -report_unconstrained \
    -check_timing_verbose -max_paths 10 -input_pins \
    -file $rpt_dir/timing_summary.rpt
report_utilization -file $rpt_dir/utilization.rpt
report_drc         -file $rpt_dir/post_route_drc.rpt

set wns [get_property STATS.WNS [get_runs impl_1]]
set tns [get_property STATS.TNS [get_runs impl_1]]
set whs [get_property STATS.WHS [get_runs impl_1]]
puts "============================================================="
puts " BUILD COMPLETE"
puts "   WNS (setup slack) = $wns ns   (must be >= 0)"
puts "   TNS               = $tns ns"
puts "   WHS (hold slack)  = $whs ns   (must be >= 0)"
puts "   Timing report     = $rpt_dir/timing_summary.rpt"
puts "   Bitstream         = $proj_dir/${proj_name}.runs/impl_1/krv32_bd_wrapper.bit"
puts "============================================================="
if { $wns < 0 || $whs < 0 } {
    puts "WARNING: TIMING NOT MET - do not trust this bitstream on hardware yet."
}

# Export hardware (XSA) so Vitis/XSCT can produce psu_init.tcl for the
# JTAG clock-bring-up flow described in docs/hardware-setup.md.
write_hw_platform -fixed -force $rpt_dir/krv32_soc.xsa
puts "   Hardware platform = $rpt_dir/krv32_soc.xsa (for psu_init via XSCT)"
