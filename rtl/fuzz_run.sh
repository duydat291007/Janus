#!/usr/bin/env bash
# Replay random programs on the RTL: fuzz_vectors.py records harts running
# random programs against random wires on the model, and tb_replay.v demands
# the Verilog match them tick for tick, then once more after the hart is
# stopped and restarted (+twice). Run in WSL from rtl/.
# Usage: bash fuzz_run.sh [count] [seed]   (FUZZ_OUT sets the build folder)
set -uo pipefail
export PATH="$HOME/oss-cad-suite/bin:$PATH"
COUNT="${1:-2000}"; SEED="${2:-1}"
OUT="${FUZZ_OUT:-$HOME/janus-tools/build/fuzz}"
rm -rf "$OUT"; mkdir -p "$OUT"
(cd .. && python3 rtl/fuzz_vectors.py "$OUT/vec" "$COUNT" "$SEED") > "$OUT/index.txt" || exit 1
iverilog -g2012 -Wall -o "$OUT/tb.vvp" tb_replay.v janus_hart.v 2> "$OUT/iverilog.log" \
    || { tail -20 "$OUT/iverilog.log"; exit 1; }
ls "$OUT"/vec/*.meta | sed 's/\.meta$//' \
    | xargs -P "$(nproc)" -I{} sh -c \
      'r=$(vvp "$1" "+base=$2" +twice | grep -E "^(OK|MISMATCH)" | head -1); echo "${r:-NO RESULT $2}"' \
      _ "$OUT/tb.vvp" {} > "$OUT/results.txt"
pass=$(grep -c "^OK" "$OUT/results.txt")
fail=$((COUNT - pass))
ticks=$(grep "^OK" "$OUT/results.txt" | awk '{s += $2} END {print s + 0}')
grep -v "^OK" "$OUT/results.txt" | head -8 | while read -r line; do
    id=$(echo "$line" | grep -oE "/[0-9]{5}" | head -1 | tr -d /)
    echo "$(grep "^$id " "$OUT/index.txt"): $line"
done
echo "fuzz: $pass passed, $fail failed, $ticks ticks run twice, seed $SEED"
[ "$fail" -eq 0 ] || exit 1
