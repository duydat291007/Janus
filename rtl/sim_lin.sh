#!/usr/bin/env bash
# Simulate the LIN proof harness on random inputs. WSL, from rtl/.
# With arguments it prints the first changes: bash sim_lin.sh CHANGES [SEED]
set -uo pipefail
export PATH="$HOME/oss-cad-suite/bin:$PATH"
OUT="${LIN_SIM_OUT:-$HOME/janus-tools/build/lin_sim}"
mkdir -p "$OUT"
(cd .. && python3 rtl/gen_lin_rom.py "$OUT/lin_rom.vh") > /dev/null || exit 1
iverilog -g2012 -DFORMAL -DLIN_SIM -I "$OUT" -s tb_lin_ind -o "$OUT/sim.vvp" \
    tb_lin_ind.v lin_ind.sv "${LIN_SIM_HART:-janus_hart.v}" 2> "$OUT/iv.log" \
    || { tail -20 "$OUT/iv.log"; exit 1; }
if [ "$#" -ge 1 ]; then
    vvp "$OUT/sim.vvp" +changes=$1 +seed=${2:-1} +frames=${3:-6} | cut -c1-220
    exit 0
fi
runs=0; bad=0; frames=0; ans=0; unans=0; bytes=0; ticks=0
for seed in $(seq 1 ${LIN_SIM_RUNS:-24}); do
    out=$(vvp "$OUT/sim.vvp" +seed=$seed +frames=60 +ticks=3000000 | grep -E "^(OK|ERROR)|Assertion|assert" | head -4)
    runs=$((runs + 1))
    if [ "$(echo "$out" | grep -c "^OK")" = 1 ] && [ "$(echo "$out" | grep -ciE "error|assert")" = 0 ]; then
        set -- $out
        frames=$((frames + $7)); ans=$((ans + $9)); unans=$((unans + ${11})); bytes=$((bytes + ${13}))
        ticks=$((ticks + ${15}))
    else
        bad=$((bad + 1))
        [ "$bad" -le 4 ] && echo "FAIL seed $seed: $(echo "$out" | tr '\n' ';' | cut -c1-220)"
    fi
done
echo "lin sim: $runs runs, $bad failed, $frames frames, $ans answered, $unans unanswered, $bytes bytes, $ticks ticks"
[ "$bad" -eq 0 ] && [ "$ans" -gt 0 ] && [ "$unans" -gt 0 ] || exit 1
