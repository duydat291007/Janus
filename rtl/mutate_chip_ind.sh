#!/usr/bin/env bash
# Can the chip proof fail? Plant bugs in the chip, in the hart stand-in and in
# the proof's own assumptions, and require each one to break it. Run in WSL
# from rtl/. In the sed expressions a dot stands for a quote in a pattern, and
# \x27 puts one in a replacement.
export PATH="$HOME/oss-cad-suite/bin:$PATH"
OUT="$HOME/janus-tools/build/chip_mut"
rm -rf "$OUT"; mkdir -p "$OUT"
ROOT="$(cd .. && pwd)"

# mutant <name> <file to change: chip, stub or proof> <sed expression>
# Each runs in its own folder, eight at a time; the results print in order.
N=0
mutant() {
    N=$((N + 1))
    while [ "$(jobs -rp | wc -l)" -ge 8 ]; do wait -n; done
    one "$N" "$@" > "$OUT/r$N.txt" &
}
# Each bug is first simulated: the proof's harness with the bug in it, on a
# random host and random harts that keep the proof's assumptions, as
# sim_chip_ind.sh runs it. An assertion that fails on a real run means a claim
# is false, so the proof cannot pass. A failed assumption does not count.
# Bugs the simulation does not catch go to the solver; those that only weaken
# an assumption always do, since the simulation never breaks one.
SEEDS="1 2 3"
one() {
    D="$OUT/m$1"; name="$2"; target="$3"; expr="$4"
    mkdir -p "$D"; cp "$ROOT/src/janus_chip.v" chip_ind.sv chip_ind.sby hart_free.v "$D/"
    case "$target" in
        chip)  file="$D/janus_chip.v"; orig="$ROOT/src/janus_chip.v" ;;
        stub)  file="$D/hart_free.v"; orig=hart_free.v ;;
        proof) file="$D/chip_ind.sv"; orig=chip_ind.sv ;;
    esac
    sed -i -e "$expr" "$file"
    if cmp -s "$orig" "$file"; then echo "NOT APPLIED $name"; rm -rf "$D"; return; fi
    if ! (cd "$ROOT" && python3 rtl/gen_chip_taps.py "$D" "$D/janus_chip.v") > "$D/gen.log" 2>&1 \
       || ! iverilog -g2012 -DFORMAL -DCHIP_SIM -I "$D" -s tb_chip_ind -o "$D/sim.vvp" \
            tb_chip_ind.v "$D/chip_ind.sv" "$D/janus_chip_taps.v" "$D/hart_free.v" 2> "$D/iv.log"; then
        echo "NO COMPILE  $name"; rm -rf "$D"; return
    fi
    assumes=$(grep -n "assume (" "$D/chip_ind.sv" | cut -d: -f1 | paste -sd'|')
    for s in $SEEDS; do
        line=$(vvp "$D/sim.vvp" +seed=$s +frames=300 2>&1 \
               | grep -oE "^ERROR: [^ ]*chip_ind.sv:[0-9]+" | sed 's/.*sv://' | grep -vxE "$assumes" | head -1)
        if [ -n "$line" ]; then echo "BROKE PROOF (simulation, seed $s, line $line) $name"; rm -rf "$D"; return; fi
    done
    (cd "$D" && timeout -k 30 3600 sby -f chip_ind.sby prove > sby.txt 2>&1); code=$?
    for p in $(pgrep bitwuzla); do
        case "$(readlink /proc/$p/cwd)" in "$D"*) kill "$p" ;; esac
    done
    result=$(grep -E "DONE" "$D/sby.txt" | sed 's/.*DONE (\([A-Z]*\).*/\1/')
    fail=$(grep -hoE "Assert failed in chip_ind: chip_ind.sv:[0-9]+" "$D"/chip_ind_prove/engine_0/logfile_*.txt 2>/dev/null | head -1 | sed 's/.*sv://')
    if [ "$code" = 124 ]; then echo "TIMEOUT     $name"
    elif [ "$result" = "ERROR" ] || [ -z "$result" ]; then echo "NO COMPILE  $name"
    elif [ "$result" = "PASS" ]; then echo "SURVIVED    $name"
    else echo "BROKE PROOF ($result line ${fail:-?}) $name"; fi
    rm -rf "$D"
}

# The host port
mutant "MISO sends the low bit first" chip 's/miso <= miso_sr\[7\];/miso <= miso_sr[0];/'
mutant "MISO changes as SCK rises" chip 's/if (sck_fall) begin/if (sck_rise) begin/'
mutant "SCK seen a stage early" chip 's/wire sck_rise = sck_s\[1\] && !sck_s\[2\];/wire sck_rise = sck_s[0] \&\& !sck_s[1];/'
# Expected to survive, as is "monitor reads MOSI a tick late" below: MOSI holds
# from the tick before SCK rises until SCK falls, so a tick either way reads
# the same bit.
mutant "MOSI sampled a tick early" chip 's/wire \[7:0\] in_byte = {shift\[6:0\], mosi_s\[1\]};/wire [7:0] in_byte = {shift[6:0], mosi_s[0]};/'
mutant "CS ignored" chip 's/wire selected = !cs_s\[1\];/wire selected = 1\x27b1;/'
mutant "bit count kept across frames" chip '/if (!selected) begin/,+1 s/bits <= 0;/;/'
mutant "shift register moves on the fall" chip 's/if (sck_rise) begin/if (sck_fall) begin/'
mutant "register written on its third byte" chip 's/wire reg_we = byte_done && index == 3.d3/wire reg_we = byte_done \&\& index == 3\x27d2/'
mutant "register's high byte from the wrong byte" chip 's/.reg_data({b0, in_byte})/.reg_data({a0, in_byte})/g'
mutant "control frame needs a low nibble of 0" chip 's/if (cmd\[7:4\] == 4.h3 && index == 1) begin/if (cmd == 8\x27h30 \&\& index == 1) begin/'
mutant "loopback from bit 3" chip 's/loopback <= in_byte\[2\];/loopback <= in_byte[3];/'
# The program memory
mutant "program word from the wrong bytes" chip 's/wire \[31:0\]  wdata = {b0, b1, b2, shift};/wire [31:0]  wdata = {b1, b0, b2, shift};/'
mutant "program address a bit short" chip 's/wire \[5:0\]   waddr = a0\[5:0\];/wire [5:0]   waddr = {1\x27b0, a0[4:0]};/'
mutant "write pulse a tick early" chip 's/wire en = wpulse && waddr == w;/wire en = we_d \&\& waddr == w;/'
mutant "hart 0 fetches with hart 1's pc" chip 's/ins0 = ins0 | (words\[32 \* f +: 32\] & {32{sel0\[f\]}});/ins0 = ins0 | (words[32 * f +: 32] \& {32{sel1[f]}});/'
# The hart registers
mutant "register 11 handed over as 3" chip 's/reg_addr == 4.d11 ? 3.d6/reg_addr == 4\x27d11 ? 3\x27d3/'
mutant "register 12 handed over as 4" chip 's/.cfg_we(reg_we && (reg_addr < 4.d6/.cfg_we(reg_we \&\& (reg_addr[2:0] < 3\x27d6/'
mutant "start address from the high byte" chip 's/start <= reg_data\[5:0\];/start <= reg_data[13:8];/'
mutant "stopped hart not held in reset" chip 's/.rst(!run)/.rst(1\x27b0)/'
# The queues
mutant "push to hart 0 also goes to hart 1" chip 's/.tx_push(tx_we \&\& cmd\[0\])/.tx_push(tx_we)/'
mutant "push control from the wrong byte" chip 's/.tx_din({a0\[1:0\], in_byte})/.tx_din({b0[1:0], in_byte})/g'
mutant "full queue takes a push" chip 's/wire        take = push && (!full || pop);/wire        take = push;/'
mutant "queue shows a popped entry" chip 's/assign dout = mem\[rp_next\[LOG-1:0\]\];/assign dout = mem[rp[LOG-1:0]];/'
mutant "clear does nothing" chip 's/end else if (clear) begin/end else if (1\x27b0) begin/'
mutant "overflow never flagged" chip 's/if (rx_in && rx_full && !rx_pop) overflow <= 1.b1;/;/'
mutant "overflow flagged on a pop" chip 's/if (rx_in && rx_full && !rx_pop) overflow/if (rx_in \&\& rx_full) overflow/'
mutant "second lane lost" chip 's/pending_valid <= 1.b1;/;/'
mutant "waiting byte goes in after a newer one (the bug the hart proof found)" chip 's/wire \[7:0\] rx_din = pending_valid ? pending : push_data;/wire [7:0] rx_din = direct ? push_data : pending;/'
mutant "newer byte not kept while one waits" chip 's/^                pending <= push_data;/                ;/'
mutant "waiting byte dropped when a newer one comes" chip 's/if (pending_valid && direct) begin/if (1\x27b0) begin/'
mutant "lost byte not flagged" chip 's/if (seen_push2) overflow <= 1.b1;/;/'
# Reading back
mutant "read of an empty queue pops (the bug this proof found)" chip 's/cmd\[7:4\] == 4.h5 && rd_full;/cmd[7:4] == 4\x27h5;/'
mutant "read takes the head before the pop" chip 's/else reload <= 1.b1;   \/\/ the FIFO moves on this tick/else miso_sr <= rd_head;/'
mutant "empty queue reads its memory" chip 's/wire \[7:0\] rd_head = h ? (empty1 ? 8.d0 : head1) : (empty0 ? 8.d0 : head0);/wire [7:0] rd_head = h ? head1 : head0;/'
mutant "entry flag from hart 0 always" chip 's/rd_full <= h ? !empty1 : !empty0;/rd_full <= !empty0;/g'
mutant "status flags of the other hart" chip 's/miso_sr <= h ? flags1 : flags0;/miso_sr <= h ? flags0 : flags1;/'
mutant "where: state read live, not held" chip 's/3.d1: miso_sr <= {snap\[37:36\], 2.b00, snap\[35:32\]};/3\x27d1: miso_sr <= {h ? role1 : role0, 2\x27b00, h ? state1 : state0};/'
mutant "where: instruction of the other hart" chip 's/snap <= h ? {role1, state1, ins1} : {role0, state0, ins0};/snap <= h ? {role1, state1, ins0} : {role0, state0, ins1};/'
# The pins and outputs
mutant "drives not turned back" chip 's/wire \[3:0\] back = 4.d8 - rot;/wire [3:0] back = 4\x27d0;/'
mutant "inputs not turned" chip 's/wire \[7:0\] in = line2\[rot +: 8\];/wire [7:0] in = line2[0 +: 8];/'
mutant "open-drain mask ignored" chip 's/assign high = oe_c & ov_c & ~od_c;/assign high = oe_c \& ov_c;/'
mutant "open-drain mask not turned" chip 's/wire \[7:0\] od_c = od2\[back +: 8\];/wire [7:0] od_c = od_mask;/'
mutant "loopback reads uio_in" chip 's/assign line = loopback ? ~low : uio_in;/assign line = uio_in;/'
mutant "driven pins output the high set" chip 's/assign uio_out = ~low;/assign uio_out = ~high;/'
mutant "data waiting shows hart 0 only" chip 's/!empty0 || !empty1, miso};/!empty0, miso};/'
mutant "run bits swapped on uo_out" chip 's/assign uo_out = {2.b00, run1, run0,/assign uo_out = {2\x27b00, run0, run1,/'

# The hart stand-in: the one hart behaviour the proof relies on
mutant "pc_sel not the one-hot of pc" stub 's/assign pc_sel = 64.d1 << f_pc;/assign pc_sel = 64\x27d1 << (f_pc ^ 6\x27d1);/'

# The proof's assumptions, each weakened
mutant "SCK may hold a level 2 ticks" proof 's/if (sck != sh\[1\]) assume (sh\[1\] == sh\[2\] && sh\[2\] == sh\[3\] && sh\[3\] == sh\[4\]);/if (sck != sh[1]) assume (sh[1] == sh[2]);/'
mutant "MOSI may change while SCK is high" proof 's/if (sck) assume (mosi == mh\[1\] && cs == ch\[1\]);/if (sck) assume (cs == ch[1]);/'
mutant "CS may change while SCK is high" proof 's/if (sck) assume (mosi == mh\[1\] && cs == ch\[1\]);/if (sck) assume (mosi == mh[1]);/'
mutant "reset may come while CS is low" proof 's/if (por) assume (cs && ch\[1\] && ch\[2\]);/;/'
mutant "CS may fall right after reset" proof 's/if (!cs) assume (since_por >= 4.d8 && !por);/if (!cs) assume (!por);/'
# And the monitor, wrong
mutant "monitor lets a new byte pass the one waiting" proof 's/wire \[7:0\] d_val = g_pv ? g_pend : tu\[T_U_PUSH_DATA +: 8\];/wire [7:0] d_val = u_direct ? tu[T_U_PUSH_DATA +: 8] : g_pend;/'
mutant "monitor reads MOSI a tick late" proof 's/wire v_sck = sh\[2\], v_prev = sh\[3\], v_mosi = mh\[2\];/wire v_sck = sh[2], v_prev = sh[3], v_mosi = mh[3];/'
mutant "monitor expects the run bits from bits 1-3" proof 's/if (ev_ctrl) {g_loop, g_run1, g_run0} <= m_v\[2:0\];/if (ev_ctrl) {g_loop, g_run1, g_run0} <= m_v[3:1];/'

wait
for i in $(seq 1 $N); do cat "$OUT/r$i.txt"; done
