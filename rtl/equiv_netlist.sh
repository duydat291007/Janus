#!/usr/bin/env bash
# Prove a gate-level netlist of the chip equivalent to its Verilog, tick for
# tick. Usage: bash equiv_netlist.sh NETLIST [SRC_DIR] [LIBERTY]
# WSL, from rtl/. NETLIST is the flow's runs/wokwi/final/nl/*.nl.v; SRC_DIR
# holds the janus_chip.v and janus_hart.v it was built from (default ../src);
# LIBERTY is the cell library, read for what each cell computes.
#
# 1. Yosys writes both designs as JSON: the Verilog flattened with every wire
#    name kept, the netlist with each cell built from the library.
# 2. equiv_match.py pairs each netlist flip-flop and latch with its Verilog
#    register by name, through any alias; merges the Verilog registers
#    synthesis merged (same inputs) or removed (constant).
# 3. The two designs run side by side from reset in Icarus, on random host
#    frames, pins and programs, and equiv_match.py pairs the netlist bits left
#    by value: mostly flip-flops that reset to 1, which the netlist keeps
#    inverted.
# 4. equiv_miter.py puts both designs in one miter with every pair compared,
#    and SymbiYosys proves it by k-induction (see equiv_miter.py for the
#    claim and its assumptions). Latches and asynchronous resets become
#    clocked logic the same way on both (async2sync); undefined values in the
#    Verilog are tracked as X (xprop).
# A wrong pairing in steps 2 and 3 cannot pass: the proof would fail.
set -uo pipefail
export PATH="$HOME/oss-cad-suite/bin:$PATH"
HERE="$(cd "$(dirname "$0")" && pwd)"
NL="$(realpath "$1")"; SRC="$(realpath "${2:-../src}")"
PDKV="$HOME/janus-tools/layout/pdk/ciel/ihp-sg13/versions"
LIB="${3:-$(ls "$PDKV"/*/ihp-sg13cmos5l/libs.ref/sg13cmos5l_stdcell/lib/sg13cmos5l_stdcell_typ_1p20V_25C.lib | head -1)}"
OUT="${EQUIV_OUT:-$HOME/janus-tools/build/equiv}"
TOP=tt_um_duydat291007_janus
mkdir -p "$OUT"; cd "$OUT" || exit 1
rm -f hints.txt
step() { echo "== $1"; }

step "1. both designs as JSON"
# The Verilog reads crc[c_width - 1] (janus_hart.v), undefined for a width of
# 0 or 17 to 31, and the hart reads it whenever stuffing is on, so also at
# width 0, the value after reset. Any defined value refines X, so the check
# uses a copy of the hart that reads what the netlist reads there:
#   wrap  bit (c_width - 1) mod 16        zero  0
# A netlist equal to the copy implements the Verilog.
case "${EQUIV_CRC_READ:-wrap}" in
    wrap) rd="crc[c_width[3:0] - 1'b1]" ;;
    zero) rd="((c_width != 5'd0 \&\& c_width <= 5'd16) ? crc[c_width - 1'b1] : 1'b0)" ;;
esac
n=$(grep -c "crc\[c_width - 1'b1\]" "$SRC/janus_hart.v")
[ "$n" = 2 ] || { echo "expected 2 reads of crc[c_width - 1] in janus_hart.v, found $n"; exit 1; }
sed "s/crc\[c_width - 1'b1\]/$rd/g" "$SRC/janus_hart.v" > janus_hart_defined.v
yosys -q -l gold.log -p "read_verilog -sv $SRC/janus_chip.v janus_hart_defined.v; prep -top $TOP;
    setattr -set keep 1 w:*; flatten; memory_map; opt_clean; write_json gold.json" > /dev/null 2>&1 \
    || { tail -5 gold.log; exit 1; }
yosys -q -l gate.log -p "read_liberty -ignore_miss_func $LIB; read_verilog $NL; hierarchy -top $TOP;
    flatten; opt_clean; write_json gate.json" > /dev/null 2>&1 || { tail -5 gate.log; exit 1; }

step "2. pairs by name"
python3 "$HERE/equiv_match.py" names gold.json gate.json || exit 1

step "3. side by side from reset"
for side in gold gate; do
    yosys -q -p "read_json sim_$side.json; rename $TOP ${side}_top; zinit -all;
        write_verilog -noattr sim_$side.v" > /dev/null 2>&1 || { echo "no Verilog for $side"; exit 1; }
done
iverilog -g2012 -o sim.vvp tb_equiv.v sim_gold.v sim_gate.v 2> iv.log || { tail -5 iv.log; exit 1; }
vvp sim.vvp | tail -1
python3 "$HERE/equiv_match.py" pair gold.json gate.json sim.txt || exit 1

step "4. the proof"
python3 "$HERE/equiv_miter.py" || exit 1
mkdir -p proof
cp miter_gold.json miter_gate.json miter.sv proof/
cat > proof/miter.sby <<EOF
[options]
mode prove
depth ${EQUIV_DEPTH:-2}
[engines]
smtbmc bitwuzla
[script]
read_json miter_gold.json
read_json miter_gate.json
read -formal miter.sv
prep -top miter
flatten
async2sync
formalff -clk2ff -ff2anyinit
dffunmap
opt_expr -keepdc -undriven
opt_clean
xprop -formal -split-ports -assume-def-inputs miter
[files]
miter_gold.json
miter_gate.json
miter.sv
EOF
(cd proof && sby -f miter.sby > sby.txt 2>&1)
grep -E "Elapsed clock|DONE|failed assertion" proof/sby.txt | tail -4 | sed 's/.*\] *//'
for l in $(grep -hoE "miter.sv:[0-9]+" proof/miter/engine_0/logfile*.txt 2>/dev/null | cut -d: -f2 | sort -un | head -10); do
    echo "   fails: $(sed -n "${l}p" proof/miter.sv | sed 's/^ *//')"
done
grep -q "DONE (PASS" proof/sby.txt && echo "EQUIVALENT" || { echo "NOT PROVEN; see $OUT/proof"; exit 1; }
