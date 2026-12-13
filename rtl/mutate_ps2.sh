#!/usr/bin/env bash
# Can the PS/2 proof fail? Plant bugs in the program, the hart and the proof's
# own assumptions and monitor, and require each one to break it. Run in WSL
# from rtl/. In the sed expressions a dot stands for a quote in a pattern,
# and \x27 puts one in a replacement.
export PATH="$HOME/oss-cad-suite/bin:$PATH"
OUT="$HOME/janus-tools/build/ps2_mut"
rm -rf "$OUT"; mkdir -p "$OUT"
(cd .. && python3 rtl/gen_ps2_rom.py "$OUT/rom.vh") > /dev/null || exit 1

# mutant <name> <file to change: rom, hart or proof> <sed expression>
# Each runs in its own folder, eight at a time; the results print in order.
N=0
mutant() {
    N=$((N + 1))
    while [ "$(jobs -rp | wc -l)" -ge 8 ]; do wait -n; done
    one "$N" "$@" > "$OUT/r$N.txt" &
}
# Each bug is first simulated: the proof's harness with the bug in it, on
# random inputs that keep the proof's assumptions, as sim_ps2.sh runs it. An
# assertion that fails on a real run means a claim is false, so the proof
# cannot pass. A failed assumption does not count. Bugs the simulation does
# not catch go to the solver; those that only weaken an assumption always do.
SIMS="+seed=1,+gap=0 +seed=2,+gap=1500 +seed=3,+gap=0 +seed=4,+gap=1500"
one() {
    D="$OUT/m$1"; name="$2"; target="$3"; expr="$4"
    mkdir -p "$D"; cp "$OUT/rom.vh" "$D/ps2_rom.vh"; cp janus_hart.v ps2_ind.sv ps2_ind.sby "$D/"
    case "$target" in
        rom)   file="$D/ps2_rom.vh"; orig="$OUT/rom.vh" ;;
        hart)  file="$D/janus_hart.v"; orig=janus_hart.v ;;
        proof) file="$D/ps2_ind.sv"; orig=ps2_ind.sv ;;
    esac
    sed -i -e "$expr" "$file"
    if cmp -s "$orig" "$file"; then echo "NOT APPLIED $name"; return; fi
    if ! iverilog -g2012 -DFORMAL -DPS2_SIM -I "$D" -s tb_ps2_ind -o "$D/sim.vvp" \
            tb_ps2_ind.v "$D/ps2_ind.sv" "$D/janus_hart.v" 2> "$D/iv.log"; then
        echo "NO COMPILE  $name"; rm -rf "$D"; return
    fi
    assumes=$(grep -n "assume (" "$D/ps2_ind.sv" | cut -d: -f1 | paste -sd'|')
    for args in $SIMS; do
        line=$(vvp "$D/sim.vvp" $(echo "$args" | tr ',' ' ') +bytes=12 +ticks=400000 2>&1 \
               | grep -oE "^ERROR: [^ ]*ps2_ind.sv:[0-9]+" | sed 's/.*sv://' | grep -vxE "$assumes" | head -1)
        if [ -n "$line" ]; then echo "BROKE PROOF (simulation, $args, line $line) $name"; rm -rf "$D"; return; fi
    done
    (cd "$D" && timeout -k 30 3600 sby -f ps2_ind.sby prove > sby.txt 2>&1); code=$?
    for p in $(pgrep bitwuzla); do
        case "$(readlink /proc/$p/cwd)" in "$D"*) kill "$p" ;; esac
    done
    result=$(grep -E "DONE" "$D/sby.txt" | sed 's/.*DONE (\([A-Z]*\).*/\1/')
    fail=$(grep -hoE "Assert failed in ps2_ind: ps2_ind.sv:[0-9]+" "$D"/ps2_ind_prove/engine_0/logfile_*.txt 2>/dev/null | head -1 | sed 's/.*sv://')
    if [ "$code" = 124 ]; then echo "TIMEOUT     $name"
    elif [ "$result" = "ERROR" ] || [ -z "$result" ]; then echo "NO COMPILE  $name"
    elif [ "$result" = "PASS" ]; then echo "SURVIVED    $name"
    else echo "BROKE PROOF ($result line ${fail:-?}) $name"; fi
    rm -rf "$D"
}

# The program
mutant "the device starts without looking at CLK" rom '/6.d10:/ s/32.h5200000C + start/32\x27h90000000/'
mutant "the parity bit sent from no entry" rom '/6.d21:/ s/32.h34000000/32\x27h360000FF/'
mutant "the device's byte stored by the device" rom '/6.d20:/ s/32.h40000000/32\x27h44000000/'
mutant "a device byte one bit short" rom '/6.d19:/ s/32.h128E8024/32\x27h128C8024/'
mutant "a device byte sent on clock halves of 24" rom '/6.d19:/ s/32.h128E8024/32\x27h128E8018/'
mutant "the stop bit 0" rom '/6.d24:/ s/32.h360000FF/32\x27h36000000/'
mutant "the ACK 1" rom '/6.d39:/ s/32.h36000000/32\x27h360000FF/'
mutant "a host frame read as CLK falls" rom '/6.d30:/ s/32.h95000001/32\x27h95000000/'
mutant "the host owns the clock" rom '/6.d2:/ s/32.h94000001/32\x27h94000000/'
mutant "an inhibit of 60 ticks" rom '/3.d4:/ s/16.d104/16\x27d60/'
# The hart
mutant "pin seen one tick early" hart 's/^ *pin = s1;$/pin = wire_in[3:0];/'
mutant "load takes a wrong byte" hart '/OP_LOAD: begin/,/OP_STORE: begin/ s/tx = tx_data;/tx = tx_data ^ 8\x27h01;/'
mutant "a clock low half 8 ticks short" hart '/if (s == S_CK_AS) begin/,/s = S_CK_BW;/ s/cnt = i_dwell - 1.b1;/cnt = i_dwell - 11\x27d9;/'
mutant "a rise samples nothing" hart 's/if (c_cpha) sample_lanes;/if (1\x27b0) sample_lanes;/'
mutant "a high line counts as held" hart '/tw = cfg2;/,/held0 == cfg4/ s/if (pin\[tw\[7:6\]\] == tw\[5\] \&\&/if (1\x27b1 \&\&/'
# The proof's assumptions and monitor, each weakened or wrong
mutant "the host's queue may change before it is taken" proof 's/if (vq_h \&\& !pop_h) assume (valid_h \&\& data_h == dq_h);/;/'
mutant "the monitor wants an inhibit of 110" proof "s/assert (m_run >= 12.d100);/assert (m_run >= 12\x27d110);/"
mutant "the monitor expects the parity inverted" proof "s/assert (m_done == {1.b1, took_d\[8\], took_d\[7:0\], 1.b0});/assert (m_done == {1\x27b1, !took_d[8], took_d[7:0], 1\x27b0});/"
mutant "the monitor wants clock halves of 40" proof "s/assert (m_run >= 12.d30 \&\& m_run <= 12.d50);/assert (m_run >= 12\x27d40 \&\& m_run <= 12\x27d50);/"
mutant "the monitor expects a host frame's stop bit 0" proof "s/if (h2d_end) assert (m_done == {1.b0, 1.b1,/if (h2d_end) assert (m_done == {1\x27b0, 1\x27b0,/"
mutant "the monitor expects the ACK 1" proof "s/if (h2d_end) assert (m_done == {1.b0, 1.b1,/if (h2d_end) assert (m_done == {1\x27b1, 1\x27b1,/"

wait
for i in $(seq 1 $N); do cat "$OUT/r$i.txt"; done
