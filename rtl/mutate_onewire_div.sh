#!/usr/bin/env bash
# Can the 1-Wire proof at real timing (prove_onewire_div.sh) fail? Plant bugs
# in how a hart takes the prescaler setting and in the proof's own claims
# about the extra first word, and require each to break it: FAIL, or UNKNOWN
# (the induction no longer closes). Run in WSL from rtl/. In the sed
# expressions a dot stands for a quote in a pattern, and \x27 puts one in a
# replacement.
OUT="$HOME/janus-tools/build/onewire_div_mut"
rm -rf "$OUT"; mkdir -p "$OUT"
N=0
mutant() {
    N=$((N + 1))
    while [ "$(jobs -rp | wc -l)" -ge 4 ]; do wait -n; done
    one "$N" "$@" > "$OUT/r$N.txt" &
}
one() {
    D="$OUT/m$1"; name="$2"; target="$3"; expr="$4"; keep="$5"
    mkdir -p "$D"
    cp janus_hart.v "$D/janus_hart.v"; cp onewire_ind.sv "$D/onewire_ind.sv"
    case "$target" in
        hart)  file="$D/janus_hart.v"; orig=janus_hart.v ;;
        proof) file="$D/onewire_ind.sv"; orig=onewire_ind.sv ;;
    esac
    [ -n "$expr" ] && sed -i -e "$expr" "$file"
    if [ -z "$keep" ] && cmp -s "$orig" "$file"; then echo "NOT APPLIED $name"; return; fi
    result=$(ONEWIRE_DIV_OUT="$D/run" ONEWIRE_DIV_HARNESS="$D/onewire_ind.sv" ONEWIRE_DIV_KEEP="$keep" \
             timeout -k 30 3600 bash prove_onewire_div.sh "$D/janus_hart.v" | grep -oE "DONE \([A-Z]+" | cut -c7-)
    case "$result" in
        FAIL|UNKNOWN) echo "BROKE PROOF ($result) $name" ;;
        PASS) echo "SURVIVED    $name" ;;
        *) echo "NO RESULT   $name" ;;
    esac
    rm -rf "$D"
}

# The hart: the prescaler is not off, or the setting goes wrong
mutant "the prescaler left on" hart "" 1
mutant "mode writes a wrong prescaler setting" hart 's/^                12: c_div = v\[7:0\];$/                12: c_div = v[7:0] ^ 8\x27d1;/'
mutant "mode ignores the prescaler setting" hart 's/^                12: c_div = v\[7:0\];$/                12: c_div = c_div;/'
# The proof's claims about the first word, wrong
mutant "the setting expected to stay 0" proof 's/at_c == PC_DIV ? 8.d0 : DIV, 29.d0});/8\x27d0, 29\x27d0});/'
mutant "the first word never runs" proof 's/^                PC_DIV:         begin assert (c_boot || c_exec); end$/                PC_DIV:         begin assert (c_boot); end/'

wait
for i in $(seq 1 $N); do cat "$OUT/r$i.txt"; done
