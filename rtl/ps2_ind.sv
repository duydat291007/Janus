// Unbounded proof by k-induction of a ninth complete protocol: the PS/2
// program from protocols.py, word for word as the assembler emits it, on
// three real harts. Hart h is the host (role A), hart d the device (role B)
// and hart w a witness, which drives nothing and logs.
//
// PS/2 was a hold-out set on the chip as it stands (KILL_TEST.md). What it
// uses that the other proofs do not: a clock that the device drives in both
// directions, either side starting a byte from one polling loop, and the
// two clock phases chosen by `mode cpha` on the fly. One tick is 1 us; the
// program's timings are fixed numbers of ticks.
//
// Free, so the result holds for every choice:
//   start       the address the program is loaded at, 0 to 19
//   valid, data the host's and the device's queues: any entries, arriving at
//               any time
//   other       the two pins the program does not use, on every tick
//   unwritten   what the other 19 program words hold
//   the witness's queue, and all three address registers
//
// Assumed:
//   - the harts leave reset on the same tick, with the program's hold trap
//     set, no prescaler and no adversary fault;
//   - an entry stays at the head of the host's queue until the hart pops it,
//     as in janus_fifo (the device's queue may change at any time: the
//     device reads it only on the tick it takes an entry);
//   - the program's rule for its queues: data entries only;
//   - CLK and DATA are open drain with pull-ups: low exactly when a hart
//     drives them low.
//
// Claims:
//   WIRE   a monitor that sees only the two wires, and knows only PS/2's
//          framing, reads frames. A device-to-host frame is 11 bits read as
//          CLK falls: a start bit (0), the byte the device took, the parity
//          bit it took, a stop bit (1). A host-to-device frame follows a CLK
//          low of at least 100 ticks with DATA low as CLK rises: 10 bits read
//          as CLK rises, the byte and parity bit the host took and a stop bit
//          (1), then the device's ACK (0) on the 11th. Every clock half in a
//          frame lasts 30 to 50 ticks.
//   DATA   each side stores the byte the other took, then an entry carrying
//          the parity bit it read in bit 7; each takes from its queue only
//          what it sends.
//   CLEAN  no hart counts a violation, loses arbitration, clears its queue
//          or touches another pin.
//   WITNESS  the witness drives nothing and logs each stored entry on the
//          tick it is stored.
//
// tb_ps2_ind.v simulates this same module with PS2_SIM defined: the free
// signals become inputs driven at random, and every assertion is checked once
// a tick.
`ifdef PS2_SIM
module ps2_ind (input clk, input [5:0] start, input [31:0] unwritten,
                input [7:0] addr_h, addr_d, input [1:0] other,
                input valid_h, valid_d, input [7:0] data_h, data_d, input [1:0] ctl_h, ctl_d,
                input [7:0] addr_w, input valid_w, input [7:0] data_w, input [1:0] ctl_w);
    `include "ps2_rom.vh"
`else
module ps2_ind (input clk);
    `include "ps2_rom.vh"

    (* anyconst *) wire [5:0]  start;
    (* anyconst *) wire [31:0] unwritten;
    (* anyconst *) wire [7:0]  addr_h, addr_d, addr_w;
    (* anyseq *)   wire [1:0]  other;
    (* anyseq *)   wire        valid_h, valid_d, valid_w;
    (* anyseq *)   wire [7:0]  data_h, data_d, data_w;
    (* anyseq *)   wire [1:0]  ctl_h, ctl_d, ctl_w;
`endif

    // Reset: one tick of power-on reset, then four in which the host writes
    // the trap registers 2 to 5 while the harts are held.
    reg [2:0] step = 0;
    wire por = step == 0;
    wire rst = step < 3'd5;
    always @(posedge clk) if (rst) step <= step + 1'b1;
    wire        cfg_we = step >= 3'd1 && step <= 3'd4;
    wire [2:0]  cfg_addr = step + 3'd1;
    wire [15:0] cfg_data = ps2_config(cfg_addr, start);

    wire [7:0]  oe_h, ov_h, oe_d, ov_d, oe_w, ov_w, pdata_h, pdata_d, pdata_w;
    wire [7:0]  viol_h, viol_d, viol_w, vout_h, vout_d, vout_w;
    wire [5:0]  pc_h, pc_d, pc_w;
    wire        pop_h, pop_d, pop_w, clear_h, clear_d, clear_w, push_h, push_d, push_w;
    wire        seen_h, seen_d, seen_w, seen2_h, seen2_d, seen2_w, lost_h, lost_d, lost_w;
    wire [1:0]  role_h, role_d, role_w;
    wire [3:0]  s_h, s_d, s_w, k_h, k_d, k_w, keep_h, keep_d, keep_w;
    wire [7:0]  count_h, count_d, count_w, rx_h, rx_d, rx_w, tx_h, tx_d, tx_w;
    wire [7:0]  pin_h, pin_d, pin_w, s1_h, s1_d, s1_w, armed_h, armed_d, armed_w;
    wire [4:0]  partial_h, partial_d, partial_w;
    wire [11:0] now_h, now_d, now_w, edge_h, edge_d, edge_w;
    wire [10:0] cnt_h, cnt_d, cnt_w;
    wire [1:0]  src_h, src_d, src_w;
    wire        last_h, last_d, last_w, mine_h, mine_d, mine_w, val_h, val_d, val_w;
    wire [87:0] code_h, code_d, code_w;
    wire [111:0] cfg_h, cfg_d, cfg_w;
    wire [47:0] cset_h, cset_d, cset_w;
    wire [31:0] held_h, held_d, held_w;

    // CLK (pin 0) and DATA (pin 1) are open drain with pull-ups.
    wire        clk_low = (oe_h[0] && !ov_h[0]) || (oe_d[0] && !ov_d[0]) || (oe_w[0] && !ov_w[0]);
    wire        dat_low = (oe_h[1] && !ov_h[1]) || (oe_d[1] && !ov_d[1]) || (oe_w[1] && !ov_w[1]);
    wire [7:0]  bus = {4'hF, other, !dat_low, !clk_low};
    wire        sck = bus[0], sda = bus[1];

    wire [5:0]  at_h = pc_h - start, at_d = pc_d - start, at_w = pc_w - start;
    wire [31:0] ins_h = ps2_word(at_h, start, unwritten);
    wire [31:0] ins_d = ps2_word(at_d, start, unwritten);
    wire [31:0] ins_w = ps2_word(at_w, start, unwritten);

`define HART(name, role, valid, data, ctl, addr) \
    janus_hart name (.clk(clk), .por(por), .rst(rst), .wire_in(bus), .oe(oe_``name), .ov(ov_``name), \
        .od_mask(8'h03), .base_role(role), .reset_pc(start), .addr_reg(addr), .pc(pc_``name), \
        .pc_sel(), .ins(ins_``name), .tx_valid(valid), .tx_ctl(ctl), .tx_data(data), \
        .tx_pop(pop_``name), .tx_clear(clear_``name), .rx_push(push_``name), .seen_push(seen_``name), \
        .seen_push2(seen2_``name), .push_data(pdata_``name), .push_data2(), .violations(vout_``name), \
        .arb_lost(lost_``name), .state(), .cur_role(), .cfg_we(cfg_we), .cfg_addr(cfg_addr), \
        .cfg_data(cfg_data), \
        .dbg_s(s_``name), .dbg_count(count_``name), .dbg_rx(rx_``name), .dbg_last(last_``name), \
        .dbg_now(now_``name), .dbg_edge(edge_``name), .dbg_dwell(), .dbg_k(k_``name), \
        .dbg_partial(partial_``name), .dbg_role(role_``name), .dbg_src(src_``name), .dbg_mine(mine_``name), \
        .dbg_val(val_``name), .dbg_pin(pin_``name), .dbg_s1(s1_``name), .dbg_armed(armed_``name), \
        .dbg_code(code_``name), .dbg_inserted(), .dbg_stuff_bit(), .dbg_width(), \
        .dbg_viol(viol_``name), .dbg_tx(tx_``name), .dbg_cfg(cfg_``name), .dbg_cset(cset_``name), \
        .dbg_cnt(cnt_``name), .dbg_rx1(), .dbg_prev(), .dbg_held(held_``name), .dbg_keep(keep_``name), \
        .dbg_last_fall(), .dbg_clean());
    `HART(h, 2'd0, valid_h, data_h, ctl_h, addr_h)
    `HART(d, 2'd1, valid_d, data_d, ctl_d, addr_d)
    `HART(w, 2'd3, valid_w, data_w, ctl_w, addr_w)
`undef HART

    // What each side takes from its queue: a byte, then its parity entry.
    reg         vq_h = 0;
    reg [7:0]   dq_h = 0;
    reg [8:0]   took_h = 0, took_d = 0;   // the byte and the parity bit last taken
    reg         popq_h = 0, popq_d = 0;
    wire        h_exec = !rst && s_h == 4'd1, d_exec = !rst && s_d == 4'd1;
    always @(posedge clk) begin
        {vq_h, dq_h} <= {valid_h, data_h};
        popq_h <= h_exec && (at_h == PC_HLOAD || at_h == PC_HPLOAD) && valid_h;
        popq_d <= d_exec && (at_d == PC_DLOAD || at_d == PC_DPLOAD) && valid_d;
        if (h_exec && at_h == PC_HLOAD) took_h[7:0] <= valid_h ? data_h : 8'hFF;
        if (h_exec && at_h == PC_HPLOAD) took_h[8] <= valid_h ? data_h[0] : 1'b1;
        if (d_exec && at_d == PC_DLOAD) took_d[7:0] <= valid_d ? data_d : 8'hFF;
        if (d_exec && at_d == PC_DPLOAD) took_d[8] <= valid_d ? data_d[0] : 1'b1;
    end

    // The monitor: it samples the two wires once a tick, as any device on
    // the bus could, and knows only PS/2's framing.
    reg         m_ck = 1, m_da = 1;      // the wires one tick ago
    reg [11:0]  m_run = 0;               // ticks CLK has held its level, stopping at 4095
    reg [1:0]   m_ph = 0;                // 0 idle, 1 device-to-host, 2 host-to-device
    reg [3:0]   m_n = 0;                 // bits read in this frame
    reg [10:0]  m_bits = 0;
    reg         m_s0 = 1;                // DATA as CLK last fell in idle
    reg         m_pend = 0;              // CLK fell in idle: the rise will tell what it was
    reg [11:0]  m_ended = 0;             // how long CLK's level before this one lasted
    wire        m_fall = m_ck && !sck, m_rise = !m_ck && sck;
    always @(posedge clk)
        if (rst) begin
            {m_ck, m_da, m_run, m_ph, m_n, m_bits, m_pend, m_ended} <= {1'b1, 1'b1, 12'd0, 2'd0, 4'd0, 11'd0, 1'b0, 12'd0};
        end else begin
            m_ck <= sck;
            m_da <= sda;
            m_run <= (m_fall || m_rise) ? 12'd1 : m_run == 12'hFFF ? m_run : m_run + 1'b1;
            if (m_fall || m_rise) m_ended <= m_run;
            case (m_ph)
                // A fall begins either a device's first clock or a host's
                // inhibit; the rise tells which: a clock half is under 60.
                2'd0: if (m_fall) begin
                          m_s0 <= sda;
                          m_pend <= 1'b1;
                      end else if (m_rise && m_pend) begin
                          m_pend <= 0;
                          if (m_run >= 12'd60) begin
                              if (!sda) begin m_ph <= 2'd2; m_n <= 0; m_bits <= 0; end
                          end else begin
                              m_ph <= 2'd1; m_n <= 4'd1; m_bits <= {10'd0, m_s0};
                          end
                      end
                2'd1: if (m_fall) begin
                          m_bits <= m_bits | ({10'd0, sda} << m_n);
                          if (m_n == 4'd10) m_ph <= 2'd0;
                          m_n <= m_n + 1'b1;
                      end
                2'd2: if (m_rise) begin
                          m_bits <= m_bits | ({10'd0, sda} << m_n);
                          if (m_n == 4'd10) m_ph <= 2'd0;
                          m_n <= m_n + 1'b1;
                      end
                default: ;
            endcase
        end
    // The bit the monitor reads on this tick, and the frame it completes.
    wire [10:0] m_done = m_bits | ({10'd0, sda} << m_n);
    wire        d2h_end = m_ph == 2'd1 && m_fall && m_n == 4'd10;
    wire        h2d_end = m_ph == 2'd2 && m_rise && m_n == 4'd10;
    wire        in_frame = m_ph != 2'd0;

    // ---- What makes the claims inductive ----

    localparam S_BOOT = 4'd0, S_EXEC = 4'd1, S_SYNC = 4'd3, S_EDGE = 4'd4, S_MID = 4'd5,
               S_SETTLE = 4'd6, S_POST = 4'd7, S_ENTER = 4'd8, S_GAP = 4'd9, S_TOP = 4'd10,
               S_AW = 4'd11, S_AS = 4'd12, S_BW = 4'd13, S_BS = 4'd14;

    // The wires one and two ticks ago, as every hart takes them in.
    reg [1:0]   b1 = 2'b11, b2 = 2'b11;
    always @(posedge clk) begin
        b1 <= bus[1:0];
        b2 <= b1;
    end

    // How far each hart's bit edge is ahead of its clock, or behind it.
    wire [11:0] ah_h = edge_h - now_h, ah_d = edge_d - now_d, ah_w = edge_w - now_w;
    wire [11:0] sn_h = now_h - edge_h, sn_d = now_d - edge_d, sn_w = now_w - edge_w;

    // The polling loop. Each hart's place in it is the number of ticks since
    // its last DATA poll bit began. The host's way round depends on whether
    // it loaded its inhibit (`dp`: a 0 to send); the device and the witness
    // go round the same way as each other, a tick slower to their CLK poll.
    function automatic [4:0] phase(input [5:0] at, input [3:0] s, input [11:0] ah,
                                   input dp, input dlike);
        reg [11:0] sn;
        begin
            sn = -ah;
            case (at)
                PC_IDLE:    phase = 5'd6;
                PC_HCHOICE: phase = 5'd7;
                PC_HLOAD0:  phase = 5'd8;
                PC_HPOLL:   phase = (s == S_MID ? 5'd1 + sn[4:0] : 5'd0) + (dlike ? 5'd9 : 5'd8 + dp);
                PC_DLOAD1:  phase = dlike ? 5'd14 : 5'd13 + dp;
                PC_DCHOICE: phase = dlike ? 5'd15 : 5'd14 + dp;
                PC_DHELD:   phase = dlike ? 5'd16 : 5'd15 + dp;
                PC_DLOAD0:  phase = dlike ? 5'd17 : 5'd16;
                PC_DPOLL:   phase = s == S_MID ? sn[4:0] : dlike ? 5'd18 - ah[4:0] : 5'd17;
                PC_DBRANCH: phase = 5'd4;
                PC_DJUMP:   phase = 5'd5;
                default:    phase = 5'd0;
            endcase
        end
    endfunction
    wire        loop_h = at_h >= PC_IDLE && at_h <= PC_DJUMP;
    wire        loop_d = at_d >= PC_IDLE && at_d <= PC_DJUMP;
    wire        loop_w = at_w >= PC_IDLE && at_w <= PC_DJUMP;
    // After a host frame the three wait together for the edge its last bit set.
    function automatic waits(input [5:0] at, input [3:0] s, input [11:0] ah);
        waits = !ah[11] && s != S_MID && (at == PC_IDLE && ah > 12'd2 || at == PC_HCHOICE && ah > 12'd1
                                          || (at == PC_HLOAD0 || at == PC_HPOLL) && ah != 0);
    endfunction
    wire        wt_h = waits(at_h, s_h, ah_h), wt_d = waits(at_d, s_d, ah_d), wt_w = waits(at_w, s_w, ah_w);
    wire        dp_h = !tx_h[0];
    wire [4:0]  ph_h = phase(at_h, s_h, ah_h, dp_h, 1'b0);
    wire [4:0]  ph_d = phase(at_d, s_d, ah_d, 1'b0, 1'b1);
    wire [4:0]  ph_w = phase(at_w, s_w, ah_w, 1'b0, 1'b1);
    wire [5:0]  dl = {1'b0, ph_d} - {1'b0, ph_h};
    wire        h_inh = oe_h[0] && !ov_h[0];               // the host holds CLK low
    wire        d_start = at_d == PC_DPOLL && s_d == S_MID && oe_d[1] && !ov_d[1];

    // A hart's place in the loop, outside the wait after a host frame.
    function automatic in_loop(input [5:0] at, input [3:0] s, input [11:0] ah, input dp,
                               input host, input wit);
        reg [11:0] sn;
        begin
            sn = -ah;
            case (at)
                PC_IDLE:    in_loop = s == S_EXEC && (ah == 12'd2 || ah == 0);
                PC_HCHOICE: in_loop = s == S_EXEC && (ah == 12'd1 || ah == 0);
                PC_HLOAD0:  in_loop = s == S_EXEC && ah == 0;
                PC_HPOLL:   in_loop = s == S_EXEC && ah == 0 || s == S_MID && sn <= 12'd3;
                PC_DLOAD1:  in_loop = s == S_EXEC && ah == 12'd4;
                PC_DCHOICE: in_loop = s == S_EXEC && ah == 12'd3;
                PC_DHELD:   in_loop = s == S_EXEC && ah == 12'd2;
                PC_DLOAD0:  in_loop = s == S_EXEC && ah == 12'd1 && !(host && dp);
                PC_DPOLL:   in_loop = s == S_MID && sn <= 12'd3
                                      || s == S_EXEC && (host ? ah == {11'd0, dp} : wit ? ah <= 12'd1 : ah <= 12'd2)
                                      || s == S_EDGE && ah == 12'd1 && !host && !wit;
                PC_DBRANCH: in_loop = s == S_EXEC && ah == 12'd4;
                PC_DJUMP:   in_loop = s == S_EXEC && ah == 12'd3;
                default:    in_loop = 0;
            endcase
        end
    endfunction
    // The wait: each hart's word by how far off the edge is.
    function automatic in_wait(input [5:0] at, input [3:0] s, input [11:0] ah, input dp, input host);
        case (at)
            PC_IDLE:    in_wait = s == S_EXEC && ah == 12'd31;
            PC_HCHOICE: in_wait = s == S_EXEC && ah == 12'd30;
            PC_HLOAD0:  in_wait = s == S_EXEC && ah == 12'd29;
            PC_HPOLL:   in_wait = s == S_EXEC && ah == (host && !dp ? 12'd29 : 12'd28)
                                  || s == S_EDGE && ah >= 12'd1 && ah <= (host ? 12'd28 : 12'd27);
            default:    in_wait = 0;
        endcase
    endfunction

    // Frames. The device drives the clock: CLK's high half runs from the
    // rise to the device's next fall, and its length is fixed for each word.
    wire        df_h = at_h >= PC_DFRAME && at_h <= PC_DEND, df_d = at_d >= PC_DFRAME && at_d <= PC_DEND;
    wire        df_w = at_w >= PC_DFRAME && at_w <= PC_DEND;
    wire        hf_h = at_h >= PC_REQUEST && at_h <= PC_ABRANCH, hf_d = at_d >= PC_REQUEST && at_d <= PC_ABRANCH;
    wire        hf_w = at_w >= PC_REQUEST && at_w <= PC_ABRANCH;
    // (Written as chains of tests: Yosys misreads a case item that lists
    // several labels inside these functions.)
    function automatic [11:0] high(input [5:0] at, input [3:0] k);
        high = at == PC_DDATA ? (k == 0 ? 12'd39 : 12'd37)
             : at == PC_HDATA ? (k == 0 ? 12'd44 : 12'd37)
             : at == PC_ACK ? 12'd39
             : at == PC_DPAR || at == PC_DSTOP || at == PC_HPAR || at == PC_HSTOP ? 12'd40 : 12'd0;
    endfunction
    // Ticks since CLK rose, at a word between clocked bits.
    function automatic [11:0] after(input [5:0] at);
        after = at == PC_DLOAD || at == PC_DSTORE || at == PC_DPSTORE || at == PC_DEND
                || at == PC_HSTORE || at == PC_HPSTORE || at == PC_ALOAD || at == PC_AWAIT ? 12'd3
              : at == PC_DDATA || at == PC_DPLOAD || at == PC_DELOAD || at == PC_HPLOAD
                || at == PC_HELOAD || at == PC_ACK ? 12'd4
              : at == PC_DPAR || at == PC_DSTOP || at == PC_HPAR || at == PC_HSTOP || at == PC_HCPHA ? 12'd5
              : at == PC_HLOAD ? 12'd6 : at == PC_HDATA ? 12'd7 : 12'd0;
    endfunction
    // A non-owner of the clock waits to see each edge the device makes.
    function automatic [3:0] follow(input [3:0] s);
        follow = s == S_AW || s == S_ENTER ? S_AS : s == S_BW ? S_BS : s;
    endfunction
    // How far into a device frame's start each is: the host may be a tick ahead.
    function automatic [2:0] entry(input [5:0] at, input [3:0] s);
        case (at)
            PC_DBRANCH: entry = 3'd0;
            PC_DFRAME:  entry = 3'd1;
            PC_DSLOAD:  entry = 3'd2;
            PC_DSTART:  entry = s == S_EXEC ? 3'd3 : 3'd4;
            default:    entry = 3'd7;
        endcase
    endfunction
    wire [2:0]  en_h = at_h == PC_DBRANCH && last_h ? 3'd7 : entry(at_h, s_h);
    wire [2:0]  en_d = at_d == PC_DBRANCH && last_d ? 3'd7 : entry(at_d, s_d);
    wire        d_entry = at_d == PC_DBRANCH && !last_d || at_d >= PC_DFRAME && at_d <= PC_DSLOAD
                          || at_d == PC_DSTART && (s_d == S_EXEC || s_d == S_AW);

    // The states a hart can be in at each word: timed bits wait for edges,
    // clocked bits for counts and edges, and anything else only executes.
    function automatic fits(input [5:0] at, input [3:0] s);
        fits = at == PC_HPOLL || at == PC_DPOLL ? s == S_EXEC || s == S_EDGE || s == S_MID
             : at == PC_HRELEASE ? s == S_EXEC || s == S_SYNC || s == S_MID
             : at == PC_AWAIT ? s == S_EXEC || s == S_MID
             : at == PC_DSTART || at == PC_DDATA || at == PC_DPAR || at == PC_DSTOP || at == PC_HDATA
               || at == PC_HPAR || at == PC_HSTOP || at == PC_ACK
               ? s == S_EXEC || s == S_ENTER || s == S_GAP || s == S_AW || s == S_AS || s == S_BW || s == S_BS
             : s == S_EXEC || s == S_BOOT && at == PC_NOARB;
    endfunction
    // A device frame before its first fall, and how long since the device's
    // start bit began.
    wire        d_pre = d_start || d_entry || at_d == PC_DSTART && s_d == S_AS;
    wire [5:0]  tau = d_start ? sn_d[5:0] : at_d == PC_DBRANCH ? 6'd4 : at_d == PC_DFRAME ? 6'd5
                    : at_d == PC_DSLOAD ? 6'd6 : at_d == PC_DSTART && s_d == S_EXEC ? 6'd7
                    : at_d == PC_DSTART && s_d == S_AW ? 6'd42 - cnt_d[5:0]
                    : m_ck ? 6'd43 : 6'd44;
    wire [2:0]  en_w = at_w == PC_DBRANCH && last_w ? 3'd7 : entry(at_w, s_w);
    // The bits of each frame, first bit in bit 0.
    wire [10:0] fb_d = {1'b1, took_d[8], took_d[7:0], 1'b0};      // start, byte, parity, stop
    wire [10:0] fb_h = {1'b0, 1'b1, took_h[8], took_h[7:0]};      // byte, parity, stop, ACK
    wire        after_fall = s_d == S_BW || s_d == S_BS || s_d == S_GAP;
    wire        after_rise = s_d == S_GAP;
    // Device frames: the falls the device has made so far.
    wire [3:0]  fm = at_d < PC_DSTART ? 4'd0 : at_d == PC_DSTART ? (s_d == S_AW || s_d == S_EXEC ? 4'd0 : 4'd1)
                   : at_d == PC_DLOAD || at_d == PC_DDATA && s_d == S_EXEC ? 4'd1
                   : at_d == PC_DDATA ? k_d + (s_d == S_AW ? 4'd1 : 4'd2)
                   : at_d == PC_DSTORE || at_d == PC_DPLOAD || at_d == PC_DPAR && (s_d == S_EXEC || s_d == S_AW) ? 4'd9
                   : at_d == PC_DPAR || at_d == PC_DPSTORE || at_d == PC_DELOAD
                     || at_d == PC_DSTOP && (s_d == S_EXEC || s_d == S_AW) ? 4'd10 : 4'd11;
    wire [3:0]  fs = fm - {3'd0, s_d == S_AS && m_ck};             // as the monitor has seen them
    wire [3:0]  ns_d = fm - {3'd0, s_d == S_AS};                   // as the harts have sampled them
    // Host frames: the rises the device has made for the frame's bits.
    wire [3:0]  rm = at_d <= PC_HDATA && s_d == S_EXEC || at_d < PC_HDATA || s_d == S_ENTER ? 4'd0
                   : at_d == PC_HDATA ? k_d + {3'd0, s_d == S_BS || s_d == S_GAP}
                   : at_d == PC_HSTORE || at_d == PC_HPLOAD || at_d == PC_HPAR && !(s_d == S_BS || s_d == S_GAP) ? 4'd8
                   : at_d == PC_HPAR || at_d == PC_HPSTORE || at_d == PC_HELOAD
                     || at_d == PC_HSTOP && !(s_d == S_BS || s_d == S_GAP) ? 4'd9
                   : at_d == PC_HSTOP || at_d == PC_ALOAD || at_d == PC_ACK && !(s_d == S_BS || s_d == S_GAP) ? 4'd10
                   : 4'd11;
    wire [3:0]  rs = rm - {3'd0, s_d == S_BS && !m_ck};
    wire [3:0]  ns_h = rm - {3'd0, s_d == S_BS};
    function automatic [7:0] newest(input [10:0] fb, input [3:0] n);   // the last n bits, newest on top
        newest = ({fb, 8'd0} >> n);
    endfunction
    function automatic [7:0] top(input [3:0] n);
        top = n >= 4'd8 ? 8'hFF : ~(8'hFF >> n);
    endfunction
    function automatic [10:0] low(input [3:0] n);
        low = ~(11'h7FF << n);
    endfunction
    // The bit each sender drives on DATA.
    wire        cb_d = at_d == PC_DDATA && s_d != S_EXEC ? took_d[k_d[2:0]]
                     : at_d >= PC_DSTORE && at_d <= PC_DPLOAD || at_d == PC_DPAR && s_d == S_EXEC ? took_d[7]
                     : at_d >= PC_DPAR && at_d <= PC_DSTOP && !(at_d == PC_DSTOP && s_d != S_EXEC) ? took_d[8]
                     : at_d == PC_DSTOP || at_d == PC_DEND;
    wire        cb_h = at_h == PC_HDATA && (s_h == S_BS || s_h == S_GAP) ? took_h[k_h[2:0]]
                     : at_h == PC_HDATA && s_h == S_AS && k_h != 0 ? took_h[k_h[2:0] - 3'd1]
                     : at_h >= PC_HSTORE && at_h <= PC_HPLOAD || at_h == PC_HPAR && !(s_h == S_BS || s_h == S_GAP) ? took_h[7]
                     : at_h >= PC_HPAR && at_h <= PC_HSTOP && !(at_h == PC_HSTOP && (s_h == S_BS || s_h == S_GAP)) ? took_h[8]
                     : at_h >= PC_HSTOP && at_h <= PC_ACK;
`ifdef PS2_SIM
    always @(negedge clk) begin                  // once a tick, with everything settled
`else
    always @* begin
`endif
        assume (start <= MAX_START);
        if (vq_h && !pop_h) assume (valid_h && data_h == dq_h);
        if (valid_h) assume (ctl_h == 2'd0);
        if (valid_d) assume (ctl_d == 2'd0);

        assert (step <= 3'd5);
        if (!rst) begin
            // WIRE
            if (m_ph == 2'd0 && m_rise && m_run >= 12'd60) assert (m_run >= 12'd100);
            if (d2h_end) assert (m_done == {1'b1, took_d[8], took_d[7:0], 1'b0});
            if (h2d_end) assert (m_done == {1'b0, 1'b1, took_h[8], took_h[7:0]});
            if (in_frame && (m_fall || m_rise)) assert (m_run >= 12'd30 && m_run <= 12'd50);

            // DATA
            assert (pop_h == popq_h && pop_d == popq_d);
            if (push_h) assert (at_h == PC_DPLOAD && pdata_h == took_d[7:0] || at_h == PC_DELOAD && pdata_h[7] == took_d[8]);
            if (push_d) assert (at_d == PC_HPLOAD && pdata_d == took_h[7:0] || at_d == PC_HELOAD && pdata_d[7] == took_h[8]);

            // CLEAN
            assert (viol_h == 0 && viol_d == 0 && viol_w == 0);
            assert (!lost_h && !lost_d && !lost_w && !clear_h && !clear_d && !clear_w);
            assert (oe_h[7:2] == 0 && oe_d[7:2] == 0);
            assert (role_h == 2'd0 && role_d == 2'd1 && role_w == 2'd3);

            // WITNESS
            assert (oe_w == 0 && !pop_w && !push_w && !seen2_w);
            assert (seen_w == (push_h || push_d));
            if (seen_w) assert (pdata_w == (push_h ? pdata_h : pdata_d));
            assert (!(push_h && push_d) && !seen_h && !seen_d);

            // ---- What makes the claims inductive ----

            // The three count the same time, see the same wires, and are set alike.
            assert (now_h == now_d && now_d == now_w);
            assert (s1_h[1:0] == b1 && s1_d[1:0] == b1 && s1_w[1:0] == b1);
            assert (pin_h[1:0] == b2 && pin_d[1:0] == b2 && pin_w[1:0] == b2);
            assert (at_h < PROG_LEN && at_d < PROG_LEN && at_w < PROG_LEN);
            assert (fits(at_h, s_h) && fits(at_d, s_d) && fits(at_w, s_w));
            // A timed bit in progress, as its word describes it: who owns it,
            // where its value comes from, and the value an owner sends.
            if (s_h == S_EDGE || s_h == S_MID || s_h == S_SYNC) begin
                assert (mine_h == (ins_h[24:23] == 2'd0) && src_h == ins_h[22:21]);
                if (mine_h || s_h == S_SYNC) assert (val_h == (src_h[1] ? src_h[0] : tx_h[0]));
            end
            if (s_d == S_EDGE || s_d == S_MID || s_d == S_SYNC) begin
                assert (mine_d == (ins_d[24:23] == 2'd1) && src_d == ins_d[22:21]);
                if (mine_d || s_d == S_SYNC) assert (val_d == (src_d[1] ? src_d[0] : tx_d[0]));
            end
            if (s_w == S_EDGE || s_w == S_MID || s_w == S_SYNC) begin
                assert (!mine_w && src_w == ins_w[22:21]);
                if (s_w == S_SYNC) assert (val_w == src_w[0]);
            end
            assert (at_h != PC_AMODE && at_h != PC_ABAD && at_d != PC_AMODE && at_d != PC_ABAD
                    && at_w != PC_AMODE && at_w != PC_ABAD);
            assert (cfg_h == {48'd0, HOLD_REQUEST, 16'd0, ps2_config(3'd2, start), 32'd0});
            assert (cfg_d == cfg_h && cfg_w == cfg_h);
            assert ((cset_h & ~48'h20) == {3'd0, at_h == PC_NOARB ? 2'd3 : 2'd2, 34'd0,
                                           at_h <= PC_CLKOWN ? 2'd0 : 2'd1, at_h > PC_CPOL, 6'd0});
            assert ((cset_d & ~48'h20) == {3'd0, at_d == PC_NOARB ? 2'd3 : 2'd2, 34'd0,
                                           at_d <= PC_CLKOWN ? 2'd0 : 2'd1, at_d > PC_CPOL, 6'd0});
            assert ((cset_w & ~48'h20) == {3'd0, at_w == PC_NOARB ? 2'd3 : 2'd2, 34'd0,
                                           at_w <= PC_CLKOWN ? 2'd0 : 2'd1, at_w > PC_CPOL, 6'd0});
            assert (code_h == 0 && code_d == 0 && code_w == 0);
            // The clock phase: 0 through a device frame, 1 through a host frame.
            if (at_h > PC_DFRAME && at_h <= PC_DEND) assert (!cset_h[5]);
            if (at_d > PC_DFRAME && at_d <= PC_DEND) assert (!cset_d[5]);
            if (at_w > PC_DFRAME && at_w <= PC_DEND) assert (!cset_w[5]);
            if (at_h > PC_HCPHA && at_h <= PC_ABRANCH) assert (cset_h[5]);
            if (at_d > PC_HCPHA && at_d <= PC_ABRANCH) assert (cset_d[5]);
            if (at_w > PC_HCPHA && at_w <= PC_ABRANCH) assert (cset_w[5]);
            assert (keep_h == 0 && keep_d == 0 && keep_w == 0);
            // The hold counter: CLK low, as the monitor saw it two ticks ago.
            assert (held_h == held_d && held_d == held_w && held_h[31:16] == 0);
            assert (m_ck == b1[0]);
            assert (held_h[15:0] == (b2[0] ? 16'd0 : b1[0] == b2[0] ? {4'd0, m_run} - 16'd1
                                                                    : {4'd0, m_ended}));

            // The loop, hart by hart.
            if (loop_h) assert (wt_h ? in_wait(at_h, s_h, ah_h, dp_h, 1'b1) : in_loop(at_h, s_h, ah_h, dp_h, 1'b1, 1'b0));
            if (loop_d) assert (wt_d ? in_wait(at_d, s_d, ah_d, 1'b0, 1'b0) : in_loop(at_d, s_d, ah_d, 1'b0, 1'b0, 1'b0));
            if (loop_w) assert (wt_w ? in_wait(at_w, s_w, ah_w, 1'b0, 1'b0) : in_loop(at_w, s_w, ah_w, 1'b0, 1'b0, 1'b1));
            if (loop_h || loop_d || loop_w) begin
                assert (k_h == 0 || !loop_h);
                assert (k_d == 0 || !loop_d);
                assert (k_w == 0 || !loop_w);
            end
            // The wait after a host frame: all three, to one edge.
            if (wt_h || wt_d || wt_w) assert (wt_h && wt_d && wt_w && edge_h == edge_d && edge_d == edge_w);
            // The host and the device go round together: the device's DATA poll
            // starts the tick the host's does or the tick before, but a tick
            // later when it sends a start bit.
            if (loop_h && loop_d && !wt_h)
                assert (dl == 6'd0 || dl == 6'd1 || dl == 6'd18 || dl == -6'd17
                        || (dl == -6'd1 || dl == 6'd17) && d_start);

            // The device in a frame: its state and its count, by how long CLK
            // has held its level.
            assert (held_h[15:0] <= 16'd108);
            if (df_d || hf_d) begin
                if (at_d == PC_DSTART && s_d == S_AW) begin assert (ah_d == 0 && cnt_d <= 11'd34 && sck && m_ck && k_d == 0); end
                else if (at_d == PC_DSTART && s_d == S_AS) begin assert (ah_d == 0 && cnt_d == 0 && !sck && (m_ck || m_run == 12'd1)); end
                else if (s_d == S_AW) begin assert (ah_d == 0 && cnt_d <= 11'd34 && m_run <= 12'd64 && sck && m_ck && {1'b0, cnt_d} + m_run == high(at_d, k_d)); end
                else if (s_d == S_AS) begin assert (ah_d == 0 && cnt_d == 0 && !sck && (m_ck ? m_run == high(at_d, k_d) + 12'd1 : m_run == 12'd1)); end
                else if (s_d == S_BW) begin assert (ah_d == 0 && cnt_d <= 11'd34 && m_run <= 12'd36 && !sck && !m_ck && {1'b0, cnt_d} + m_run == 12'd36); end
                else if (s_d == S_BS) begin assert (ah_d == 0 && cnt_d == 0 && sck && (m_ck ? m_run == 12'd1 : m_run == 12'd37)); end
                else if (s_d == S_GAP) begin assert (ah_d == 0 && cnt_d == 0 && sck && m_ck && m_run == 12'd2); end
                else if (s_d == S_ENTER) begin assert (at_d == PC_HDATA && k_d == 0 && (ah_d == 12'd1 || ah_d == 12'd2) && sck && m_ck && m_run + ah_d == 12'd10); end
                else if (at_d == PC_DFRAME || at_d == PC_DSLOAD || at_d == PC_DSTART) begin
                    assert (s_d == S_EXEC && ah_d == 12'd8 - {9'd0, at_d - PC_DFRAME + 6'd5} && sck);
                end else if (at_d == PC_REQUEST || at_d == PC_HDATA0) begin
                    assert (s_d == S_EXEC && ah_d == 0 && !sck && held_h[15:0] == 16'd104 + (at_d - PC_REQUEST));
                end else if (at_d == PC_HRELEASE) begin
                    assert (s_d == S_EXEC && ah_d == 0 && held_h[15:0] == 16'd106 && !sck
                            || s_d == S_SYNC && ah_d == 0 && (!b2[0] || held_h[15:0] == 0)
                            || s_d == S_MID && sn_d >= 12'd2 && sn_d <= 12'd4 && sck && m_ck && m_run == sn_d);
                end else if (at_d == PC_AWAIT) begin
                    assert (s_d == S_EXEC && ah_d == 0 && sck && m_ck && m_run == 12'd3
                            || s_d == S_MID && sn_d <= 12'd31 && sck && m_ck && m_run == sn_d + 12'd4);
                end else if (at_d == PC_ABRANCH) begin
                    assert (s_d == S_EXEC && ah_d == 12'd32 && sck && m_ck && m_run == 12'd36);
                end else if (at_d == PC_HCPHA || at_d == PC_HLOAD || at_d == PC_HDATA) begin
                    assert (s_d == S_EXEC && ah_d == 12'd10 - after(at_d) && sck && m_ck && m_run == after(at_d));
                end else begin
                    assert (s_d == S_EXEC && ah_d == 0 && cnt_d == 0 && sck && m_ck && m_run == after(at_d));
                end
                // How many bits a word's clocked bits have counted.
                if (at_d == PC_DDATA || at_d == PC_HDATA) assert (k_d <= 4'd7);
                else if (at_d == PC_DSTORE || at_d == PC_DPLOAD || at_d == PC_HSTORE || at_d == PC_HPLOAD
                         || (at_d == PC_DPAR || at_d == PC_HPAR) && s_d == S_EXEC) assert (k_d == 4'd7);
                else assert (k_d == 0);
            end
            // The host follows the device word for word, but where it waits
            // to see each edge the device makes; in the request's release bit
            // the device waits for the host's rise; and the host may be a tick
            // ahead into a device frame.
            if (d_entry || en_h <= 3'd3) begin
                assert (en_h <= 3'd4 && (en_h == en_d || en_d <= 3'd4 && en_h == en_d + 3'd1
                                         || en_h == 3'd0 && d_start));
                if (en_h == 3'd4) assert (s_h == S_AS && k_h == 0);
            end else if (at_d == PC_HRELEASE) begin
                assert (at_h == PC_HRELEASE);
                assert (s_d == S_EXEC && s_h == S_EXEC && ah_h == 0
                        || s_d == S_SYNC && s_h == S_MID && sn_h <= 12'd1
                        || s_d == S_MID && s_h == S_MID && edge_h == edge_d);
            end else if (df_d || hf_d) begin
                assert (at_h == at_d && k_h == k_d && s_h == follow(s_d) && ah_h == ah_d);
            end
            if (df_h || hf_h) assert (df_d || hf_d || d_entry);
            assert (cnt_h == 0 || cnt_h == 11'd35);
            assert (cnt_w == cnt_h || d_pre);
            if (d_pre && en_h == 3'd4) assert (cnt_h == 11'd35);
            if (en_h <= 3'd4) assert (ah_h == (en_h == 3'd4 ? 12'd0 : 12'd4 - {9'd0, en_h}));
            if (en_w <= 3'd4) assert (ah_w == (en_w == 3'd4 ? 12'd0 : 12'd4 - {9'd0, en_w}));
            if (d_pre && en_w == 3'd4) assert (cnt_w == 11'd35);
            assert (cnt_w == 0 || cnt_w == 11'd35);
            if ((df_h || hf_h) && !(at_h <= PC_DSTART || at_h <= PC_HDATA && at_h >= PC_REQUEST) || s_h == S_BS || s_h == S_GAP)
                assert (cnt_h == 11'd35);

            // The witness. Before a device frame's first fall it either has
            // seen the start bit and is on its way in, or missed it in its
            // last DATA poll and will see it in the next: in time either way.
            if (d_pre) begin
                if (en_w <= 3'd3) begin assert (tau >= {3'd0, en_w} + 6'd2); end
                else if (en_w == 3'd4) begin assert (s_w == S_AS && k_w == 0); end
                else if (at_w == PC_DPOLL && s_w == S_MID) begin assert (tau <= 6'd36 && sn_w <= 12'd3); end
                else begin assert (loop_w && !wt_w && {1'b0, ph_w} > tau + 6'd2); end
            end else if (df_d && at_d != PC_DFRAME || hf_d && at_d != PC_HRELEASE) begin
                assert (at_w == at_h && s_w == s_h && k_w == k_h && ah_w == ah_h && cnt_w == cnt_h);
            end else if (at_d == PC_HRELEASE) begin
                assert (at_w == PC_HRELEASE && s_w == s_d && edge_w == edge_d);
            end
            if (df_w || hf_w) assert (df_d || hf_d || d_pre);
            if (df_d || hf_d) assert (!loop_w || d_pre);

            // The set-up: the three side by side from reset, driving nothing.
            if (at_h < PC_IDLE || at_d < PC_IDLE || at_w < PC_IDLE) begin
                assert (at_d == at_h && at_w == at_h && s_d == s_h && s_w == s_h);
                assert (s_h == S_EXEC || s_h == S_BOOT && at_h == PC_NOARB);
                assert (oe_h == 0 && oe_d == 0 && b1 == 2'b11 && b2 == 2'b11 && sck && sda);
                assert (now_h == {6'd0, at_h} + (s_h == S_EXEC) && ah_h == 0 && ah_d == 0 && ah_w == 0);
                assert (cnt_h == 0 && cnt_w == 0 && cnt_d == 0 && k_h == 0 && k_d == 0 && k_w == 0);
                assert (m_ph == 0 && !m_pend && m_run <= 12'd6);
            end
            // Who holds CLK low: the host while it inhibits, from its CLK poll
            // to its release in the request; the device in each low half.
            if (h_inh) begin
                assert (valid_h);
                assert (loop_h && !wt_h || at_h == PC_REQUEST || at_h == PC_HDATA0
                        || at_h == PC_HRELEASE && s_h == S_EXEC);
            end
            if (loop_h && !wt_h && (at_h == PC_IDLE && ah_h == 12'd2 || at_h > PC_HPOLL || at_h == PC_HPOLL && s_h == S_MID))
                assert (h_inh == dp_h);
            assert ((oe_d[0] && !ov_d[0]) == ((df_d || hf_d) && (s_d == S_AS || s_d == S_BW)));
            if (loop_h) assert (held_h[15:0] <= 16'd103);
            if (!h_inh && at_d != PC_HRELEASE) assert (held_h[15:0] <= 16'd37);

            // BITS. Each hart's receive register holds the bits it last
            // sampled, the newest on top; in a frame, the frame's bits.
            assert (last_h == rx_h[7] && last_d == rx_d[7] && last_w == rx_w[7]);
            if (df_d && !d_pre || at_d == PC_DSTART && s_d == S_AS) begin
                assert ((rx_h & top(ns_d)) == (newest(fb_d, ns_d) & top(ns_d)));
                assert ((rx_d & top(ns_d)) == (newest(fb_d, ns_d) & top(ns_d)));
                assert ((rx_w & top(ns_d)) == (newest(fb_d, ns_d) & top(ns_d)));
            end
            if (hf_d) begin
                assert ((rx_h & top(ns_h)) == (newest(fb_h, ns_h) & top(ns_h)));
                assert ((rx_d & top(ns_h)) == (newest(fb_h, ns_h) & top(ns_h)));
                assert ((rx_w & top(ns_h)) == (newest(fb_h, ns_h) & top(ns_h)));
            end
            // What each drives on DATA, and what is left to send.
            if (df_d && !d_pre) begin
                assert (oe_d[1] && ov_d[1] == cb_d && !oe_h[1]);
                if (at_d == PC_DSTART || at_d == PC_DLOAD) assert (tx_d == 0);
                if (at_d == PC_DDATA) assert (tx_d == (s_d == S_EXEC ? took_d[7:0] : took_d[7:0] >> (k_d + 4'd1)));
                if (at_d == PC_DSTORE || at_d == PC_DPLOAD) assert (tx_d == 0);
                if (at_d == PC_DPAR && s_d == S_EXEC) assert (tx_d[0] == took_d[8]);
                if (at_d == PC_DSTOP && s_d != S_EXEC || at_d == PC_DEND) assert (tx_d == 8'h7F);
                if (at_d == PC_DSTOP && s_d == S_EXEC) assert (tx_d == 8'hFF);
            end
            if (d_pre) assert (oe_d[1] && !ov_d[1] && !oe_h[1] && (at_d != PC_DSTART || s_d == S_EXEC || tx_d == 0));
            // CLK has been high since before the device sampled it in its CLK poll.
            if (d_pre && !(at_d == PC_DSTART && s_d == S_AS)) assert (sck && m_ck && m_run >= {6'd0, tau} + 12'd6);
            if (d_pre && at_d >= PC_DSLOAD) assert (tx_d == 0 || at_d == PC_DSLOAD);
            if (hf_d && at_d > PC_REQUEST) begin
                assert ((oe_d[1] && !ov_d[1]) == (at_d == PC_ACK && after_fall || at_d == PC_AWAIT && s_d == S_EXEC));
                assert (!oe_d[1] || !ov_d[1] || at_d == PC_AWAIT || at_d == PC_ABRANCH);
                if (at_d >= PC_ACK) assert (tx_d == 0);
            end
            if (hf_h && at_h > PC_HDATA0) begin
                if (at_h <= PC_ACK && !(at_h == PC_ACK && (s_h == S_BS || s_h == S_GAP))) begin
                    assert (oe_h[1] && ov_h[1] == cb_h);
                end else begin
                    assert (!oe_h[1]);
                end
                if (at_h == PC_HDATA) assert (tx_h == (s_h == S_EXEC ? took_h[7:0]
                                                     : took_h[7:0] >> (k_h + {3'd0, s_h == S_BS || s_h == S_GAP})));
                if (at_h > PC_HLOAD && at_h < PC_HDATA) assert (tx_h == took_h[7:0]);
                if (at_h == PC_HSTORE || at_h == PC_HPLOAD) assert (tx_h == 0);
                if (at_h == PC_HPAR && !(s_h == S_BS || s_h == S_GAP)) assert (tx_h[0] == took_h[8]);
                if (at_h == PC_HSTOP && !(s_h == S_BS || s_h == S_GAP)) assert (tx_h == 8'hFF);
            end
            if (df_h || loop_h) assert (!oe_h[1] || ov_h[1]);
            if (loop_d && !d_pre) assert (!oe_d[1] || ov_d[1]);
            // The host loads its inhibit only with a byte queued, and the byte
            // stays until the request takes it.
            if (loop_h && (at_h == PC_HLOAD0 || at_h > PC_HLOAD0 && dp_h)) assert (valid_h);

            // The monitor, by how many edges of the frame it has seen.
            if (loop_d && !d_pre) begin
                assert (m_ph == 0 && m_pend == !m_ck);
            end else if (df_d || d_pre) begin
                if (fs == 0) begin assert (m_ph == 0 && !m_pend); end
                else if (fs == 4'd1 && !m_ck) begin assert (m_ph == 0 && m_pend && !m_s0); end
                else if (fs == 4'd11) begin assert (m_ph == 0 && m_n == 4'd11 && !m_pend); end
                else begin assert (m_ph == 2'd1 && m_n == fs && m_bits == (fb_d & low(fs)) && !m_pend); end
            end else if (hf_d) begin
                if (at_d == PC_REQUEST || at_d == PC_HDATA0 || at_d == PC_HRELEASE && !m_ck) begin
                    assert (m_ph == 0 && m_pend && m_run >= 12'd104);
                end else if (rs == 4'd11) begin assert (m_ph == 0 && m_n == 4'd11 && !m_pend); end
                else begin assert (m_ph == 2'd2 && m_n == rs && m_bits == (fb_h & low(rs)) && !m_pend); end
            end
        end
    end
endmodule
