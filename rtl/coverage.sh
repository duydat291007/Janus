#!/usr/bin/env bash
# Which lines and branches of the hart do the replays reach? Builds
# tb_replay with Verilator line (branch) coverage, replays the test
# vectors (recorded by run.sh) and the random programs (recorded by
# fuzz_run.sh), and lists the lines of janus_hart.v with a coverage point
# the tests never reach, and which of those the random programs reach.
# Run in WSL from rtl/, after run.sh and fuzz_run.sh.
# Usage: bash coverage.sh [fuzz vector dir ...]
set -uo pipefail
export PATH="$HOME/oss-cad-suite/bin:$PATH"
B="$HOME/janus-tools/build"; OUT="$B/cov"
[ $# -gt 0 ] || set -- "$B/fuzz/vec"
rm -rf "$OUT"; mkdir -p "$OUT"
# Line coverage only: it counts each arm of every if and case. Verilator's
# expression coverage (5.055) reported conditions as never met that a $display
# probe shows are met, such as the coder seeing a change of bit value.
verilator --binary --timing --coverage-line -Wno-fatal -Wno-lint -Wno-style \
    --top-module tb_replay -Mdir "$OUT/obj" -o tb tb_replay.v janus_hart.v > "$OUT/build.log" 2>&1 \
    || { tail -20 "$OUT/build.log"; exit 1; }

replay() {  # set name, vector dirs...
    name="$1"; shift
    mkdir -p "$OUT/$name"
    for dir in "$@"; do ls "$dir"/*.meta; done | sed 's/\.meta$//' | xargs -P "$(nproc)" -I{} sh -c \
        'id=$(echo "$2" | md5sum | cut -c1-12)
         r=$("$1" "+base=$2" "+verilator+coverage+file+$3/$id.dat" | grep -E "^(OK|MISMATCH)" | head -1)
         echo "${r:-NO RESULT $2}"' _ "$OUT/obj/tb" {} "$OUT/$name" > "$OUT/$name.txt"
    echo "$name: $(grep -c '^OK' "$OUT/$name.txt") of $(wc -l < "$OUT/$name.txt") harts replayed OK"
    # Merged in parts of 1000: xargs would split a longer list into several
    # runs of verilator_coverage, each overwriting the one before.
    find "$OUT/$name" -name '*.dat' | split -l 1000 - "$OUT/$name.part."
    for part in "$OUT/$name".part.*; do
        xargs verilator_coverage --write "$part.dat" < "$part"
    done
    verilator_coverage --write "$OUT/$name.dat" "$OUT/$name".part.*.dat
    verilator_coverage --annotate "$OUT/ann_$name" --annotate-min 1 "$OUT/$name.dat" > /dev/null
}
replay tests "$B/vec"
replay fuzz "$@"
verilator_coverage --write "$OUT/both.dat" "$OUT/tests.dat" "$OUT/fuzz.dat"
verilator_coverage --annotate "$OUT/ann_both" --annotate-min 1 "$OUT/both.dat" > /dev/null

# The annotation is the source behind one header line, each line prefixed with
# 8 spaces, or with a count of 6 digits or more and a space. The count starts
# with % when no point on the line was hit, and with ~ when only some were.
for set in tests fuzz both; do
    diff -q <(tail -n +2 "$OUT/ann_$set/janus_hart.v" | head -n "$(wc -l < janus_hart.v)" \
                  | sed -E 's/^([ %~][0-9]{6,} | {8})//') janus_hart.v > /dev/null \
        || { echo "annotation of $set does not line up with janus_hart.v"; exit 1; }
done
missed() { grep -n '^[%~]' "$OUT/ann_$1/janus_hart.v" | cut -d: -f1 | awk '{print $1 - 1}' | sort; }
points=$(grep -cE '^[ %~][0-9]{6}' "$OUT/ann_both/janus_hart.v")
missed tests > "$OUT/miss_tests"; missed fuzz > "$OUT/miss_fuzz"; missed both > "$OUT/miss_both"
echo "janus_hart.v lines with coverage points: $points"
echo "missed by the tests:            $(wc -l < "$OUT/miss_tests")"
echo "missed by the random programs:  $(wc -l < "$OUT/miss_fuzz")"
echo "missed by both:                 $(wc -l < "$OUT/miss_both")"
echo "--- lines the tests miss and the random programs reach: $(comm -23 "$OUT/miss_tests" "$OUT/miss_both" | wc -l)"
echo "--- lines the random programs miss and the tests reach: $(comm -23 "$OUT/miss_fuzz" "$OUT/miss_both" | wc -l)"
echo "--- missed by both (line, then % if none of its points is hit or ~ if some are)"
while read -r n; do
    mark=$(sed -n "$((n + 1))p" "$OUT/ann_both/janus_hart.v" | cut -c1)
    printf '%s %s %s\n' "$n" "$mark" "$(sed -n "${n}p" janus_hart.v | sed 's/^ *//' | cut -c1-90)"
done < <(sort -n "$OUT/miss_both")
