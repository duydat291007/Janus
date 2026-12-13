#!/usr/bin/env bash
# Prove the PS/2 program. Usage: bash prove_ps2.sh [task]. WSL, from rtl/.
# sim_ps2.sh simulates the same harness, and mutate_ps2.sh plants bugs in it.
export PATH="$HOME/oss-cad-suite/bin:$PATH"
OUT="$HOME/janus-tools/build/ps2"
mkdir -p "$OUT"
(cd .. && python3 rtl/gen_ps2_rom.py "$OUT/ps2_rom.vh") || exit 1
cp ps2_ind.sby ps2_ind.sv janus_hart.v "$OUT/"
cd "$OUT" && sby -f ps2_ind.sby ${1:-prove} 2>&1 | grep -E "Assert failed|ERROR|summary: engine|DONE|successful|failed assertion|Checking assertions|induction" | cut -c1-140 | tail -12
