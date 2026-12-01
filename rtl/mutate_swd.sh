#!/usr/bin/env bash
# Can the SWD proof fail? Plant bugs in the program, the hart and the proof's
# own assumptions and monitor, and require each one to break it. Run in WSL
# from rtl/. In the sed expressions a dot stands for a quote in a pattern,
# and \x27 puts one in a replacement.
export PATH="$HOME/oss-cad-suite/bin:$PATH"
OUT="$HOME/janus-tools/build/swd_mut"
rm -rf "$OUT"; mkdir -p "$OUT"
(cd .. && python3 rtl/gen_swd_rom.py "$OUT/rom.vh") > /dev/null || exit 1

# mutant <name> <file to change: rom, hart or proof> <sed expression>
# Each runs in its own folder, eight at a time; the results print in order.
N=0
mutant() {
    N=$((N + 1))
    while [ "$(jobs -rp | wc -l)" -ge 8 ]; do wait -n; done
    one "$N" "$@" > "$OUT/r$N.txt" &
}
# Each bug is first simulated: the proof's harness with the bug in it, on
# random inputs that keep the proof's assumptions, as sim_swd.sh runs it. An
# assertion that fails on a real run means a claim is false, so the proof
# cannot pass. A failed assumption does not count. Bugs the simulation does
# not catch go to the solver; those that only weaken an assumption always do.
SIMS="+half=7,+seed=1,+reqs=10 +half=8,+seed=2,+reqs=15 +half=11,+seed=3,+reqs=4 +half=25,+seed=4,+reqs=12"
one() {
    D="$OUT/m$1"; name="$2"; target="$3"; expr="$4"
    mkdir -p "$D"; cp "$OUT/rom.vh" "$D/swd_rom.vh"; cp janus_hart.v swd_ind.sv swd_ind.sby "$D/"
    case "$target" in
        rom)   file="$D/swd_rom.vh"; orig="$OUT/rom.vh" ;;
        hart)  file="$D/janus_hart.v"; orig=janus_hart.v ;;
        proof) file="$D/swd_ind.sv"; orig=swd_ind.sv ;;
    esac
    sed -i -e "$expr" "$file"
    if cmp -s "$orig" "$file"; then echo "NOT APPLIED $name"; return; fi
    if ! iverilog -g2012 -DFORMAL -DSWD_SIM -I "$D" -s tb_swd_ind -o "$D/sim.vvp" \
            tb_swd_ind.v "$D/swd_ind.sv" "$D/janus_hart.v" 2> "$D/iv.log"; then
        echo "NO COMPILE  $name"; rm -rf "$D"; return
    fi
    assumes=$(grep -n "assume (" "$D/swd_ind.sv" | cut -d: -f1 | paste -sd'|')
    for args in $SIMS; do
        line=$(vvp "$D/sim.vvp" $(echo "$args" | tr ',' ' ') +ticks=60000 2>&1 \
               | grep -oE "^ERROR: [^ ]*swd_ind.sv:[0-9]+" | sed 's/.*sv://' | grep -vxE "$assumes" | head -1)
        if [ -n "$line" ]; then echo "BROKE PROOF (simulation, $args, line $line) $name"; rm -rf "$D"; return; fi
    done
    (cd "$D" && timeout -k 30 3600 sby -f swd_ind.sby prove > sby.txt 2>&1); code=$?
    for p in $(pgrep bitwuzla); do
        case "$(readlink /proc/$p/cwd)" in "$D"*) kill "$p" ;; esac
    done
    result=$(grep -E "DONE" "$D/sby.txt" | sed 's/.*DONE (\([A-Z]*\).*/\1/')
    fail=$(grep -hoE "Assert failed in swd_ind: swd_ind.sv:[0-9]+" "$D"/swd_ind_prove/engine_0/logfile_*.txt 2>/dev/null | head -1 | sed 's/.*sv://')
    if [ "$code" = 124 ]; then echo "TIMEOUT     $name"
    elif [ "$result" = "ERROR" ] || [ -z "$result" ]; then echo "NO COMPILE  $name"
    elif [ "$result" = "PASS" ]; then echo "SURVIVED    $name"
    else echo "BROKE PROOF ($result line ${fail:-?}) $name"; fi
    rm -rf "$D"
}

# The program
mutant "clock polarity never set" rom '/6.d2:/ s/32.h94800001/32\x27h94800000/'
mutant "clock phase never set" rom '/6.d3:/ s/32.h95000001/32\x27h95000000/'
mutant "the target owns the clock" rom '/6.d1:/ s/32.h94000000/32\x27h94000001/'
mutant "a request of seven bits" rom '/6.d6:/ s/32.h120E8000/32\x27h120C8000/'
mutant "the host owns the first turnaround" rom '/6.d12:/ s/32.h12808000/32\x27h12008000/'
mutant "the stop bit not checked" rom '/6.d7:/ s/32.h88414100/32\x27h88010100/'
mutant "RnW read from A2" rom '/6.d10:/ s/32.h88040400/32\x27h88080800/'
mutant "first acknowledgement bit tested the wrong way" rom '/6.d14:/ s/32.h5200002B/32\x27h5400002B/'
mutant "a read of three bytes" rom '/6.d21:/ s/32.h80000004/32\x27h80000003/'
mutant "read data stored by the target" rom '/6.d24:/ s/32.h40000000/32\x27h44000000/'
mutant "write data from the target" rom '/6.d33:/ s/32.h120E8000/32\x27h128E8000/'
mutant "write parity from the target" rom '/6.d37:/ s/32.h12008000/32\x27h12808000/'
mutant "no turnaround before the write data" rom '/6.d30:/ s/32.h12808000 | half/32\x27h80000004/'
mutant "no turnaround after the data phase" rom '/6.d46:/ s/32.h12808000 | half/32\x27h80000000/'
mutant "a bad acknowledgement counts nothing" rom '/6.d42:/ s/32.h5A00002D/32\x27h5000002D/'
# The hart
mutant "data read at the wrong clock edge" hart 's/if (!c_cpha) sample_lanes;/if (c_cpha) sample_lanes;/'
mutant "clock half one tick long" hart 's/cnt = i_dwell - 1.b1;/cnt = i_dwell;/'
mutant "the target does not wait for the clock" hart 's/if (pin\[c_clk\] == level$/if (1 || pin[c_clk] == level/'
mutant "the target drives the clock" hart 's/release_pin(c_clk);/drive(c_clk, level);/'
mutant "pin seen one tick early" hart 's/^ *pin = s1;$/pin = wire_in[3:0];/'
mutant "claim ignores a falling line" hart 's/if ((base_role == i_owner \&\& tx_valid) || !pin\[i_pin\]) begin/if (base_role == i_owner \&\& tx_valid) begin/'
mutant "load takes a wrong byte" hart '/OP_LOAD: begin/,/OP_STORE: begin/ s/tx = tx_data;/tx = tx_data ^ 8\x27h01;/'
mutant "the last bit from the wrong end" hart 's/^ *last = b;$/last = rx0[0];/'
mutant "a loop does not count down" hart 's/if (count != 0) count = count - 1.b1;/;/'
mutant "a released line reading 1 loses" hart 's/if (oe_r\[p\] \&\& ov_r\[p\] \&\& !seen/if (oe_r[p] \&\& ov_r[p] \&\& seen/'
mutant "a bad CRC counts no violation" hart 's/if (taken) violate;/;/'
# The proof's assumptions and monitor, each weakened or wrong
mutant "a half period of 6" proof 's/parameter MINHALF = 7;/parameter MINHALF = 6;/'
mutant "SWCLK reads low until driven" proof 's/wire        sck = oe_c\[0\] ? ov_c\[0\] : 1.b1;/wire        sck = oe_c[0] ? ov_c[0] : 1\x27b0;/'
mutant "the frame expects 31 data bits in a read" proof 's/if (c_at \&\& at_c == PC_RJUMP) assert (m_n == 6.d37);/if (c_at \&\& at_c == PC_RJUMP) assert (m_n == 6\x27d36);/'
mutant "the frame expects no turnaround after a WAIT" proof 's/assert (m_n == (g_rd ? 6.d38 : 6.d5));/assert (m_n == (g_rd ? 6\x27d38 : 6\x27d4));/'
mutant "the monitor reads as SWCLK falls" proof 's/wire       m_rise = b1\[0\] == 1.b0 \&\& bus\[0\] == 1.b1;/wire       m_rise = b1[0] == 1\x27b1 \&\& bus[0] == 1\x27b0;/'
mutant "the decoder takes bit 7 for the stop bit" proof 's/if (c_at \&\& at_c == PC_CNTRNW) assert (rx_c\[0\] \&\& !rx_c\[6\]);/if (c_at \&\& at_c == PC_CNTRNW) assert (rx_c[0] \&\& !rx_c[7]);/'

wait
for i in $(seq 1 $N); do cat "$OUT/r$i.txt"; done
