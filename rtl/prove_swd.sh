#!/usr/bin/env bash
# Prove the SWD program. Usage: bash prove_swd.sh [task] [depth]. WSL, from rtl/.
# The task is prove unless named (bmc looks for a counterexample only).
# sim_swd.sh simulates the same harness, and mutate_swd.sh plants bugs in it.
export PATH="$HOME/oss-cad-suite/bin:$PATH"
OUT="${SWD_OUT:-$HOME/janus-tools/build/swd}"
mkdir -p "$OUT"
(cd .. && python3 rtl/gen_swd_rom.py "$OUT/swd_rom.vh") > /dev/null || exit 1
cp swd_ind.sby swd_ind.sv janus_hart.v "$OUT/"
[ -n "${2:-}" ] && sed -i "s/^depth .*/depth $2/" "$OUT/swd_ind.sby"
cd "$OUT" && sby -f swd_ind.sby "${1:-prove}" 2>&1 \
    | grep -E "Assert failed|ERROR|summary: engine|DONE|successful|Elapsed clock" | cut -c1-140 | tail -8
