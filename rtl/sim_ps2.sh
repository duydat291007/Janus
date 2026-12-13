#!/usr/bin/env bash
# Simulate the PS/2 proof harness on random inputs. WSL, from rtl/.
# With arguments it prints the first changes: bash sim_lin.sh CHANGES [SEED]
set -uo pipefail
export PATH="$HOME/oss-cad-suite/bin:$PATH"
OUT="${PS2_SIM_OUT:-$HOME/janus-tools/build/ps2_sim}"
mkdir -p "$OUT"
(cd .. && python3 rtl/gen_ps2_rom.py "$OUT/ps2_rom.vh") > /dev/null || exit 1
iverilog -g2012 -DFORMAL -DPS2_SIM -I "$OUT" -s tb_ps2_ind -o "$OUT/sim.vvp" \
    tb_ps2_ind.v ps2_ind.sv "${PS2_SIM_HART:-janus_hart.v}" 2> "$OUT/iv.log" \
    || { tail -20 "$OUT/iv.log"; exit 1; }
if [ "$#" -ge 1 ]; then
    vvp "$OUT/sim.vvp" +changes=$1 +seed=${2:-1} +frames=${3:-6} | cut -c1-220
    exit 0
fi
runs=0; bad=0; up=0; down=0; ticks=0
for seed in $(seq 1 ${PS2_SIM_RUNS:-24}); do
    out=$(vvp "$OUT/sim.vvp" +seed=$seed +bytes=40 +ticks=3000000 | grep -E "^(OK|ERROR)|Assertion|assert" | head -4)
    runs=$((runs + 1))
    if [ "$(echo "$out" | grep -c "^OK")" = 1 ] && [ "$(echo "$out" | grep -ciE "error|assert")" = 0 ]; then
        set -- $out
        up=$((up + $5)); down=$((down + $7)); ticks=$((ticks + $9))

    else
        bad=$((bad + 1))
        [ "$bad" -le 4 ] && echo "FAIL seed $seed: $(echo "$out" | tr '\n' ';' | cut -c1-220)"
    fi
done
echo "ps2 sim: $runs runs, $bad failed, $up bytes up, $down bytes down, $ticks ticks"
[ "$bad" -eq 0 ] && [ "$up" -gt 0 ] && [ "$down" -gt 0 ] || exit 1
