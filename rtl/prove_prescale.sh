#!/usr/bin/env bash
# Prove the prescaler only slows a hart down (prescale_ind.sv).
# Usage: bash prove_prescale.sh [hart source]. WSL, from rtl/. PRESCALE_TASK=cover
# shows the slow case is reached. The hart is
# rtl/janus_hart.v unless named; mutate_prescale.sh plants bugs through it.
export PATH="$HOME/oss-cad-suite/bin:$PATH"
OUT="${PRESCALE_OUT:-$HOME/janus-tools/build/prescale}"
mkdir -p "$OUT"
HART="$(realpath "${1:-janus_hart.v}")"
(cd .. && mkdir -p "$OUT/src/rtl" && cp "$HART" "$OUT/src/rtl/janus_hart.v" \
    && cd "$OUT/src" && python3 "$OLDPWD/rtl/gen_hart_prescale.py" "$OUT") > /dev/null || exit 1
cp prescale_ind.sby "$OUT/"
cp "${PRESCALE_HARNESS:-prescale_ind.sv}" "$OUT/prescale_ind.sv"   # a planted bug may name another
cd "$OUT" && sby -f prescale_ind.sby ${PRESCALE_TASK:-prove} 2>&1 \
    | grep -E "Assert failed|ERROR|summary: engine|DONE|successful|Elapsed clock|Reached cover|Unreached" | cut -c1-140 | tail -8
