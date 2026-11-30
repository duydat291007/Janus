#!/usr/bin/env bash
# Prove what the chip proof takes from the real hart (hart_seams.sv).
# Usage: bash prove_hart_seams.sh [task] [hart source]. WSL, from rtl/.
# The task is prove unless named; lane shows the second-lane rule failing
# (expect FAIL). The hart is rtl/janus_hart.v unless named.
export PATH="$HOME/oss-cad-suite/bin:$PATH"
OUT="${SEAMS_OUT:-$HOME/janus-tools/build/hart_seams}"
mkdir -p "$OUT"
cp hart_seams.sby hart_seams.sv "$OUT/"
cp "${2:-janus_hart.v}" "$OUT/janus_hart.v"
cd "$OUT" && sby -f hart_seams.sby "${1:-prove}" 2>&1 | grep -E "Assert failed|ERROR|summary: engine|DONE|successful|failed" | cut -c1-150 | tail -8
