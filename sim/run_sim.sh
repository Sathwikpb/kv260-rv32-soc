#!/bin/sh
# ============================================================================
# run_sim.sh — reproduce the KRV32 SoC end-to-end simulation proof.
#
# Steps: toolchain check -> build boot ROM + test app -> compile TB with
# iverilog -> run vvp (banner -> echo -> UART app upload -> KRV32-PASS ->
# [EXIT] -> second banner -> "TB_RESULT: PASS").
#
# Usage (from the repo root or from sim/):
#     sim/run_sim.sh                full run (~30M UART cycles; slow, ~1h)
#     sim/run_sim.sh --fast         debug run: RAM preload + 10x baud (~2 min)
#
# Environment overrides:
#     PREFIX=riscv64-unknown-elf-   RISC-V toolchain prefix
#     IVERILOG=iverilog VVP=vvp     simulator binaries
# ============================================================================
set -e

# --- locate repo root (this script lives in sim/) ---------------------------
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
ROOT=$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)
cd "$ROOT"

PREFIX=${PREFIX:-riscv64-unknown-elf-}
IVERILOG=${IVERILOG:-iverilog}
VVP=${VVP:-vvp}

MODE=full
[ "$1" = "--fast" ] && MODE=fast

# --- toolchain check --------------------------------------------------------
echo "== toolchain check =="
command -v "${PREFIX}gcc"      >/dev/null || { echo "missing ${PREFIX}gcc"; exit 1; }
command -v "${PREFIX}objcopy"  >/dev/null || { echo "missing ${PREFIX}objcopy"; exit 1; }
command -v "$IVERILOG"         >/dev/null || { echo "missing iverilog"; exit 1; }
command -v "$VVP"              >/dev/null || { echo "missing vvp"; exit 1; }
"${PREFIX}gcc" -march=rv32im_zicsr -mabi=ilp32 -x c -c /dev/null -o /dev/null
$IVERILOG -V | head -1

# --- build software ---------------------------------------------------------
echo "== build boot ROM =="
make -C sw boot    PREFIX="$PREFIX"
echo "== build test app =="
make -C sw testapp PREFIX="$PREFIX"

# boot ROM must fit 4KB = 1024 words
words=$(wc -l < sw/boot/boot_rom.hex)
echo "boot_rom.hex: $words words"
[ "$words" -le 1024 ] || { echo "boot ROM too big!"; exit 1; }

# --- compile testbench ------------------------------------------------------
echo "== iverilog compile =="
$IVERILOG -g2012 -o sim.vvp sim/tb_soc.sv rtl/core/*.sv rtl/soc/*.sv

# --- run --------------------------------------------------------------------
if [ "$MODE" = fast ]; then
    echo "== vvp run (FAST: +PRELOAD +FASTBAUD) =="
    $VVP sim.vvp +FASTBAUD +PRELOAD | tee sim/sim_fast.log
else
    echo "== vvp run (FULL: 868 clk/bit, real UART upload) =="
    $VVP sim.vvp | tee sim/sim_full.log
fi

grep -q "TB_RESULT: PASS" sim/sim_${MODE}.log \
    && { echo "run_sim: PASS"; exit 0; } \
    || { echo "run_sim: FAIL"; exit 1; }
