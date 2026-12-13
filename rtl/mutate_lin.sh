#!/usr/bin/env bash
# Can the LIN proof fail? Plant bugs in the program, the hart and the proof's
# own assumptions and monitor, and require each one to break it. Run in WSL
# from rtl/. In the sed expressions a dot stands for a quote in a pattern,
# and \x27 puts one in a replacement.
export PATH="$HOME/oss-cad-suite/bin:$PATH"
OUT="$HOME/janus-tools/build/lin_mut"
rm -rf "$OUT"; mkdir -p "$OUT"
(cd .. && python3 rtl/gen_lin_rom.py "$OUT/rom.vh") > /dev/null || exit 1

# mutant <name> <file to change: rom, hart or proof> <sed expression>
# Each runs in its own folder, eight at a time; the results print in order.
N=0
mutant() {
    N=$((N + 1))
    while [ "$(jobs -rp | wc -l)" -ge 8 ]; do wait -n; done
    one "$N" "$@" > "$OUT/r$N.txt" &
}
# Each bug is first simulated: the proof's harness with the bug in it, on
# random inputs that keep the proof's assumptions, as sim_lin.sh runs it. An
# assertion that fails on a real run means a claim is false, so the proof
# cannot pass. A failed assumption does not count. Bugs the simulation does
# not catch go to the solver; those that only weaken an assumption always do.
SIMS="+seed=1,+frames=12 +seed=2,+frames=12 +seed=3,+frames=12 +seed=4,+frames=12"
one() {
    D="$OUT/m$1"; name="$2"; target="$3"; expr="$4"
    mkdir -p "$D"; cp "$OUT/rom.vh" "$D/lin_rom.vh"; cp janus_hart.v lin_ind.sv lin_ind.sby "$D/"
    case "$target" in
        rom)   file="$D/lin_rom.vh"; orig="$OUT/rom.vh" ;;
        hart)  file="$D/janus_hart.v"; orig=janus_hart.v ;;
        proof) file="$D/lin_ind.sv"; orig=lin_ind.sv ;;
    esac
    sed -i -e "$expr" "$file"
    if cmp -s "$orig" "$file"; then echo "NOT APPLIED $name"; return; fi
    if ! iverilog -g2012 -DFORMAL -DLIN_SIM -I "$D" -s tb_lin_ind -o "$D/sim.vvp" \
            tb_lin_ind.v "$D/lin_ind.sv" "$D/janus_hart.v" 2> "$D/iv.log"; then
        echo "NO COMPILE  $name"; rm -rf "$D"; return
    fi
    assumes=$(grep -n "assume (" "$D/lin_ind.sv" | cut -d: -f1 | paste -sd'|')
    for args in $SIMS; do
        line=$(vvp "$D/sim.vvp" $(echo "$args" | tr ',' ' ') +ticks=400000 2>&1 \
               | grep -oE "^ERROR: [^ ]*lin_ind.sv:[0-9]+" | sed 's/.*sv://' | grep -vxE "$assumes" | head -1)
        if [ -n "$line" ]; then echo "BROKE PROOF (simulation, $args, line $line) $name"; rm -rf "$D"; return; fi
    done
    (cd "$D" && timeout -k 30 3600 sby -f lin_ind.sby prove > sby.txt 2>&1); code=$?
    for p in $(pgrep bitwuzla); do
        case "$(readlink /proc/$p/cwd)" in "$D"*) kill "$p" ;; esac
    done
    result=$(grep -E "DONE" "$D/sby.txt" | sed 's/.*DONE (\([A-Z]*\).*/\1/')
    fail=$(grep -hoE "Assert failed in lin_ind: lin_ind.sv:[0-9]+" "$D"/lin_ind_prove/engine_0/logfile_*.txt 2>/dev/null | head -1 | sed 's/.*sv://')
    if [ "$code" = 124 ]; then echo "TIMEOUT     $name"
    elif [ "$result" = "ERROR" ] || [ -z "$result" ]; then echo "NO COMPILE  $name"
    elif [ "$result" = "PASS" ]; then echo "SURVIVED    $name"
    else echo "BROKE PROOF ($result line ${fail:-?}) $name"; fi
    rm -rf "$D"
}

# The program
mutant "a break of 12 bit times" rom '/6.d5:/ s/bit_time \* 11.d2/bit_time * 11\x27d1/'
mutant "the delimiter held low" rom '/6.d6:/ s/32.h10604000/32\x27h10404000/'
mutant "a sync byte one pair short" rom '/6.d7:/ s/32.h80000005/32\x27h80000004/'
mutant "the identifier sent by the slave" rom '/6.d14:/ s/32.h100E0000/32\x27h108E0000/'
mutant "the identifier stored by the master" rom '/6.d15:/ s/32.h44000000/32\x27h40000000/'
mutant "no address filter" rom '/6.d17:/ s/32.h74000000/32\x27h90000000/'
mutant "a slave never stops" rom '/6.d18:/ s/32.h67000002 + start/32\x27h90000000/'
mutant "the response sent by the master" rom '/6.d21:/ s/32.h108E0000/32\x27h100E0000/'
mutant "the response stored by the slave" rom '/6.d22:/ s/32.h40000000/32\x27h44000000/'
mutant "a missing response not flagged" rom '/6.d11:/ s/32.h80000001/32\x27h80000000/'
mutant "a break known after 8 bit times" rom '/3.d4:/ s/16.d11/16\x27d8/'
mutant "a frame over after 8 quiet bit times" rom '/3.d5:/ s/16.d14/16\x27d8/'
mutant "arbitration left on" rom '/6.d0:/ s/32.h93000002/32\x27h93000003/'
# The hart
mutant "pin seen one tick early" hart 's/^ *pin = s1;$/pin = wire_in[3:0];/'
mutant "claim ignores a falling line" hart 's/if ((base_role == i_owner \&\& tx_valid) || !pin\[i_pin\]) begin/if (base_role == i_owner \&\& tx_valid) begin/'
mutant "load takes a wrong byte" hart '/OP_LOAD: begin/,/OP_STORE: begin/ s/tx = tx_data;/tx = tx_data ^ 8\x27h01;/'
mutant "a loop does not count down" hart 's/if (count != 0) count = count - 1.b1;/;/'
mutant "a bad CRC counts no violation" hart 's/if (taken) violate;/;/'
mutant "a sync edge set a tick late" hart "s/edge_t = now - 12.d2;/edge_t = now - 12\x27d1;/"
mutant "a trap leaves the role" hart '/task fire/,/endtask/ s/role = base_role;/;/'
mutant "match leaves the role" hart 's/role = WITNESS;$/;/'
mutant "choice passes over a STOP" hart "s/else if (tx_ctl == 2.d1 \&\& ins\[24\]) taken = 1.b1;/else if (1\x27b0) taken = 1\x27b1;/"
mutant "a high line counts as held while a hart pulls it low" hart '/tw = cfg3;/,/held1 == cfg5/ s/!(oe_r\[tw\[7:6\]\] \&\& ov_r/!(1\x27b0 \&\& ov_r/'
# The proof's assumptions and monitor, each weakened or wrong
mutant "a bit time of 8" proof 's/parameter MINBIT = 9;/parameter MINBIT = 8;/g'
mutant "the monitor wants a break of 14 bit times" proof "s/m_run >= {1.b0, BIT} \* 12.d13/m_run >= {1\x27b0, BIT} * 12\x27d14/"
mutant "the monitor expects the sync byte 0x56" proof "s/m_n == 4.d1 ? 8.h55/m_n == 4\x27d1 ? 8\x27h56/"
mutant "the monitor takes the identifier from the slave" proof "s/m_n == 4.d2 ? pid : rb/m_n == 4\x27d2 ? rb : rb/"
mutant "the master's queue may change before it is taken" proof 's/if (vq_c \&\& !pop_c) assume (valid_c \&\& data_c == dq_c);/;/'
mutant "the slave's queue may hold RESTART" proof "s/assume (ctl_t == 2.d0 || ctl_t == 2.d1)/assume (ctl_t != 2\x27d3)/"

wait
for i in $(seq 1 $N); do cat "$OUT/r$i.txt"; done
