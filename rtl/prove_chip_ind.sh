#!/usr/bin/env bash
# Prove the chip around the harts (chip_ind.sv). Usage: bash prove_chip_ind.sh [source]
# WSL, from rtl/. The source is src/janus_chip.v unless named.
# sim_chip_ind.sh simulates the same harness, and mutate_chip_ind.sh plants bugs in it.
export PATH="$HOME/oss-cad-suite/bin:$PATH"
OUT="${CHIP_PROVE_OUT:-$HOME/janus-tools/build/chip_prove}"
mkdir -p "$OUT"
(cd .. && python3 rtl/gen_chip_taps.py "$OUT" ${1:+"$1"}) > /dev/null || exit 1
cp chip_ind.sby chip_ind.sv hart_free.v "$OUT/"
cd "$OUT" && sby -f chip_ind.sby prove 2>&1 | grep -E "Assert failed|ERROR|summary: engine|DONE|successful|failed" | cut -c1-150 | tail -8
