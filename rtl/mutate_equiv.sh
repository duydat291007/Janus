#!/usr/bin/env bash
# Can the netlist equivalence proof fail? Plant one bug at a time in the
# paired netlist that equiv_netlist.sh left in its folder, and require each to
# break the proof. WSL, from rtl/, after equiv_netlist.sh has passed.
export PATH="$HOME/oss-cad-suite/bin:$PATH"
HERE="$(pwd)"
EQ="${EQUIV_OUT:-$HOME/janus-tools/build/equiv}"
OUT="$EQ/mut"
mkdir -p "$OUT"
[ -f "$EQ/proof/miter.sby" ] || { echo "run equiv_netlist.sh first"; exit 1; }

N=0
mutant() {
    N=$((N + 1))
    while [ "$(jobs -rp | wc -l)" -ge "${MUT_JOBS:-3}" ]; do wait -n; done
    one "$N" "$@" > "$OUT/r$N.txt" &
}
one() {
    D="$OUT/m$1"; name="$2"
    mkdir -p "$D"; cd "$D" || return
    cp "$EQ/gate_c.json" "$EQ/pairs.txt" .
    ln -sf "$EQ/gold_c.json" gold_c.json
    what=$(python3 "$HERE/equiv_mutate.py" "$3" "$4" 2>&1) || { echo "NOT APPLIED $name: $what"; return; }
    python3 "$HERE/equiv_miter.py" > /dev/null || { echo "NO MITER    $name"; return; }
    mkdir -p proof; cp miter_gold.json miter_gate.json miter.sv proof/
    cp "$EQ/proof/miter.sby" proof/
    (cd proof && timeout -k 30 7200 sby -f miter.sby > sby.txt 2>&1); code=$?
    result=$(grep -E "DONE" proof/sby.txt | sed 's/.*DONE (\([A-Z]*\).*/\1/')
    if [ "$code" = 124 ]; then echo "TIMEOUT     $name ($what)"
    elif [ "$result" = "PASS" ]; then echo "SURVIVED    $name ($what)"
    elif [ "$result" = "FAIL" ]; then echo "BROKE PROOF $name ($what)"
    else echo "NO RESULT   $name ($what): $result"; fi
    cd "$OUT" && rm -rf "$D"
}

mutant "host port: command byte"          d     "cmd[4]"
mutant "host port: bit count"             d     "bits[1]"
mutant "CS synchroniser, kept inverted, resets to 0"  reset "cs_s[1]"
mutant "hart 0: program counter"          d     "pc0[2]"
mutant "hart 1: one-hot pc"               d     "sel1[9]"
mutant "hart 1: CRC"                      d     "u1.hart.crc[3]"
mutant "hart 0: lose_to, kept inverted"   d     "u0.hart.c_lose[0]"
mutant "receive queue memory"             d     "u1.rx_fifo.mem[5][3]"
mutant "program memory latch: write enable"  en  "word[17].bits[9]"
mutant "pin output enable"                port  "uio_oe[2]"
mutant "MISO"                             d     "miso[0]"
mutant "run bit resets to 1"              reset "run0[0]"

wait
for i in $(seq 1 $N); do cat "$OUT/r$i.txt"; done
