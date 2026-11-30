#!/usr/bin/env bash
# Can the hart's pc_sel proof (hart_seams.sv) fail? Plant bugs in a copy of
# the hart and require each to break it. WSL, from rtl/.
OUT="$HOME/janus-tools/build/hart_seams_mut"
rm -rf "$OUT"; mkdir -p "$OUT"
n=0
mutant() {
    n=$((n + 1)); f="$OUT/hart$n.v"
    sed -e "$2" janus_hart.v > "$f"
    if cmp -s janus_hart.v "$f"; then echo "NOT APPLIED $1"; return; fi
    r=$(SEAMS_OUT="$OUT/m$n" bash prove_hart_seams.sh prove "$f" | grep -oE "DONE \([A-Z]+" | cut -c7-)
    if [ "$r" = FAIL ]; then echo "BROKE PROOF $1"; else echo "SURVIVED ($r) $1"; fi
}
mutant "pc_sel one ahead of pc" 's/pc_sel <= 64.d1 << pc_r;/pc_sel <= 64\x27d1 << (pc_r + 1\x27b1);/'
mutant "pc_sel resets to 0" 's/pc <= 0; pc_sel <= 64.d1;/pc <= 0; pc_sel <= 64\x27d0;/'
mutant "pc held while the hart is held in reset" 's/^        pc <= pc_r;/        if (!rst) pc <= pc_r;/'
