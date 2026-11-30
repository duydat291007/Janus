#!/usr/bin/env bash
# Simulate the chip proof harness with a random host and random harts: the
# same assertions as the proof, over many seeds, eight at a time. WSL, from rtl/.
# With an argument it runs that seed once and prints each frame:
#   bash sim_chip_ind.sh SEED [FRAMES]
# CHIP_SIM_RUNS and CHIP_SIM_FRAMES set the number of seeds and their length.
set -uo pipefail
export PATH="$HOME/oss-cad-suite/bin:$PATH"
OUT="${CHIP_SIM_OUT:-$HOME/janus-tools/build/chip_sim}"
mkdir -p "$OUT"
(cd .. && python3 rtl/gen_chip_taps.py "$OUT") > /dev/null || exit 1
iverilog -g2012 -DFORMAL -DCHIP_SIM -I "$OUT" -s tb_chip_ind -o "$OUT/sim.vvp" \
    tb_chip_ind.v chip_ind.sv "$OUT/janus_chip_taps.v" hart_free.v 2> "$OUT/iv.log" \
    || { tail -20 "$OUT/iv.log"; exit 1; }
if [ "$#" -ge 1 ]; then
    vvp "$OUT/sim.vvp" +seed=$1 +frames=${2:-200} +trace=1 | cut -c1-200
    exit 0
fi
RUNS=${CHIP_SIM_RUNS:-16}
for seed in $(seq 1 $RUNS); do
    while [ "$(jobs -rp | wc -l)" -ge 8 ]; do wait -n; done
    vvp "$OUT/sim.vvp" +seed=$seed +frames=${CHIP_SIM_FRAMES:-1000} > "$OUT/run$seed.log" &
done
wait
bad=0; races=0; frames=0; bits=0; ticks=0; lost=0
for seed in $(seq 1 $RUNS); do
    L="$OUT/run$seed.log"
    if [ "$(grep -c "^OK" "$L")" = 1 ] && [ "$(grep -c "^ERROR" "$L")" = 0 ]; then
        set -- $(grep "^OK" "$L")
        frames=$((frames + ${9})); bits=$((bits + ${13})); races=$((races + ${33})); ticks=$((ticks + ${35})); lost=$((lost + ${37}))
    else
        bad=$((bad + 1))
        echo "FAIL seed $seed: $(grep -A1 "^ERROR" "$L" | head -4 | tr '\n' ' ' | cut -c1-200)"
    fi
done
echo "chip sim: $RUNS runs, $bad failed, $frames frames, $bits MISO bits checked, $races reads raced by an arriving byte, $lost bytes lost to a full wait, $ticks ticks"
[ "$bad" -eq 0 ] || exit 1
