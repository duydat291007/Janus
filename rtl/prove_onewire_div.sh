#!/usr/bin/env bash
# Prove the 1-Wire program as it runs at real timing, protocols.onewire(24):
# `mode div=24` in front of the program prove_onewire.sh proves, on harts
# whose prescaler is turned off. With the prescaler proof (prove_prescale.sh),
# which shows a prescaler only slows a hart down, this covers real harts with
# the prescaler on. Usage: bash prove_onewire_div.sh [hart source]. WSL, from rtl/.
# mutate_onewire_div.sh plants bugs through the hart source, ONEWIRE_DIV_HARNESS
# (another harness) and ONEWIRE_DIV_KEEP=1 (the prescaler left on).
export PATH="$HOME/oss-cad-suite/bin:$PATH"
OUT="${ONEWIRE_DIV_OUT:-$HOME/janus-tools/build/onewire_div}"
mkdir -p "$OUT"
HART="$(realpath "${1:-janus_hart.v}")"
(cd .. && python3 rtl/gen_onewire_rom.py "$OUT/onewire_rom.vh" 24) || exit 1
# gen_hart_prescale.py stops unless the prescaler setting is read only by the
# prescaler line, so a hart whose prescaler line is off has no prescaler.
(cd .. && mkdir -p "$OUT/pre/rtl" && cp "$HART" "$OUT/pre/rtl/janus_hart.v" \
    && cd "$OUT/pre" && python3 "$OLDPWD/rtl/gen_hart_prescale.py" "$OUT/pre") > /dev/null || exit 1
if [ -n "${ONEWIRE_DIV_KEEP:-}" ]; then
    cp "$HART" "$OUT/janus_hart.v"
else
    python3 - "$HART" "$OUT/janus_hart.v" <<'PY' || exit 1
import sys
src, out = sys.argv[1], sys.argv[2]
text = open(src).read()
line = "        end else if (div_cnt != c_div) begin"
assert text.count(line) == 1, "the prescaler line changed"
open(out, "w").write(text.replace(line, "        end else if (1'b0 && div_cnt != c_div) begin"))
PY
fi
cp onewire_ind.sby "$OUT/"
cp "${ONEWIRE_DIV_HARNESS:-onewire_ind.sv}" "$OUT/onewire_ind.sv"
cd "$OUT" && sby -f onewire_ind.sby div 2>&1 \
    | grep -E "Assert failed|ERROR|summary: engine|DONE|successful|Elapsed clock" | cut -c1-140 | tail -8
