#!/usr/bin/env bash
# Simulate the SWD proof harness on random inputs: the same assertions as the
# proof, over long runs at many half periods. WSL, from rtl/.
# With arguments it runs once and prints a trace: bash sim_swd.sh HALF TICKS [SEED]
set -uo pipefail
export PATH="$HOME/oss-cad-suite/bin:$PATH"
OUT="${SWD_SIM_OUT:-$HOME/janus-tools/build/swd_sim}"
mkdir -p "$OUT"
(cd .. && python3 rtl/gen_swd_rom.py "$OUT/swd_rom.vh") > /dev/null || exit 1
iverilog -g2012 -DFORMAL -DSWD_SIM -I "$OUT" -s tb_swd_ind -o "$OUT/sim.vvp" \
    tb_swd_ind.v swd_ind.sv "${SWD_SIM_HART:-janus_hart.v}" 2> "$OUT/iv.log" \
    || { tail -20 "$OUT/iv.log"; exit 1; }
if [ "$#" -ge 2 ]; then
    vvp "$OUT/sim.vvp" +half=$1 +trace=$2 +ticks=$2 +seed=${3:-1} | cut -c1-200
    exit 0
fi
runs=0; bad=0; reqs=0; reads=0; writes=0; naks=0; badacks=0; ticks=0; seed=0
for half in 7 7 8 9 10 11 13 16 25 50 100 217; do
    for mix in 4 10 15; do
        seed=$((seed + 1))
        out=$(vvp "$OUT/sim.vvp" +half=$half +seed=$seed +reqs=$mix +ticks=$((4000 * half + 40000)) \
              | grep -E "^(OK|ERROR)")
        runs=$((runs + 1))
        if [ "$(echo "$out" | grep -c "^OK")" = 1 ] && [ "$(echo "$out" | grep -c "^ERROR")" = 0 ]; then
            set -- $out
            reqs=$((reqs + $7)); reads=$((reads + $9)); writes=$((writes + ${11}))
            naks=$((naks + ${13})); badacks=$((badacks + ${15})); ticks=$((ticks + ${19}))
        else
            bad=$((bad + 1))
            [ "$bad" -le 4 ] && echo "FAIL half $half mix $mix seed $seed: $(echo "$out" | head -3 | tr '\n' ';' | cut -c1-160)"
        fi
    done
done
echo "swd sim: $runs runs, $bad failed, $reqs requests, $reads reads, $writes writes, $naks WAIT/FAULT-type, $badacks bad acknowledgements, $ticks ticks"
[ "$bad" -eq 0 ] && [ "$reqs" -gt 0 ] || exit 1
