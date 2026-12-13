#!/usr/bin/env bash
# Prove the LIN program. Usage: bash prove_lin.sh [task]. WSL, from rtl/.
# sim_lin.sh simulates the same harness, and mutate_lin.sh plants bugs in it.
export PATH="$HOME/oss-cad-suite/bin:$PATH"
OUT="$HOME/janus-tools/build/lin"
mkdir -p "$OUT"
(cd .. && python3 rtl/gen_lin_rom.py "$OUT/lin_rom.vh") || exit 1
cp lin_ind.sby lin_ind.sv janus_hart.v "$OUT/"
cd "$OUT" && sby -f lin_ind.sby ${1:-prove} 2>&1 | grep -E "Assert failed|ERROR|summary: engine|DONE|successful|failed assertion|Checking assertions|induction" | cut -c1-140 | tail -12
