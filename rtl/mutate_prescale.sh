#!/usr/bin/env bash
# Can the prescaler proof fail? Plant bugs in the hart, each one a way the
# prescaler could do more than slow it down, and in the proof's own claims,
# and require each to break it: FAIL, or UNKNOWN (the induction no longer
# closes). Run in WSL from rtl/. In the sed expressions a dot stands for a
# quote in a pattern, and \x27 puts one in a replacement.
OUT="$HOME/janus-tools/build/prescale_mut"
rm -rf "$OUT"; mkdir -p "$OUT"
N=0
mutant() {
    N=$((N + 1))
    while [ "$(jobs -rp | wc -l)" -ge 4 ]; do wait -n; done
    one "$N" "$@" > "$OUT/r$N.txt" &
}
one() {
    D="$OUT/m$1"; name="$2"; target="$3"; expr="$4"
    mkdir -p "$D"
    cp janus_hart.v "$D/janus_hart.v"; cp prescale_ind.sv "$D/prescale_ind.sv"
    case "$target" in
        hart)  file="$D/janus_hart.v"; orig=janus_hart.v ;;
        proof) file="$D/prescale_ind.sv"; orig=prescale_ind.sv ;;
    esac
    sed -i -e "$expr" "$file"
    if cmp -s "$orig" "$file"; then echo "NOT APPLIED $name"; return; fi
    result=$(PRESCALE_OUT="$D/run" PRESCALE_HARNESS="$D/prescale_ind.sv" \
             timeout -k 30 1800 bash prove_prescale.sh "$D/janus_hart.v" | grep -oE "DONE \([A-Z]+" | cut -c7-)
    case "$result" in
        FAIL|UNKNOWN) echo "BROKE PROOF ($result) $name" ;;
        PASS) echo "SURVIVED    $name" ;;
        *) echo "NO RESULT   $name" ;;
    esac
    rm -rf "$D"
}

# The hart: something happens between ticks that should wait for one
mutant "the wires are sampled on every clock" hart 's/^            div_cnt = div_cnt + 1.b1;$/            div_cnt = div_cnt + 1\x27b1; s1 = wire_in[3:0];/'
mutant "time is counted on every clock" hart 's/^            div_cnt = div_cnt + 1.b1;$/            div_cnt = div_cnt + 1\x27b1; now = now + 1\x27b1;/'
mutant "the last pin level moves on every clock" hart 's/^            div_cnt = div_cnt + 1.b1;$/            div_cnt = div_cnt + 1\x27b1; prev = pin;/'
mutant "a violation counted between ticks" hart 's/^            div_cnt = div_cnt + 1.b1;$/            div_cnt = div_cnt + 1\x27b1; violations_r = violations_r + 1\x27b1;/'
mutant "the receive pulse is not cleared between ticks" hart 's/^        rx_push_r = 1.b0;$/;/'
# The prescaler's count itself
mutant "the count steps by two" hart 's/^            div_cnt = div_cnt + 1.b1;$/            div_cnt = div_cnt + 2\x27d2;/'
mutant "reset leaves the count" hart 's/held0 = 0; held1 = 0; inserted = 0; div_cnt = 0;/held0 = 0; held1 = 0; inserted = 0;/'
# The proof's claims, wrong
mutant "the slow hart ticks on the wrong clock" proof 's/wire        en = rst || div_cnt_a == c_div_a;/wire        en = rst || div_cnt_a == 8\x27d0;/'
mutant "pulses compared on every clock" proof 's/assert (pop_a == (pop_b \&\& was_en) \&\& clr_a == (clr_b \&\& was_en));/assert (pop_a == pop_b \&\& clr_a == clr_b);/'

wait
for i in $(seq 1 $N); do cat "$OUT/r$i.txt"; done
