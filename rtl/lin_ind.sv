// Unbounded proof by k-induction of an eighth complete protocol: the LIN
// program from protocols.py, word for word as the assembler emits it, on
// three real harts. Hart c is the master (role C), hart t a slave (role T)
// and hart w a witness, which drives nothing and logs.
//
// LIN was a hold-out set on the chip as it stands (KILL_TEST.md). What it
// uses that the other seven proofs do not: two hold traps on one open-drain
// line, one on each level, that bring every hart to the same place at the
// same tick; a master's break that is one long bit cut short by a trap; a
// `match` that turns a slave into a witness for the frame; and a `choice`
// that ends the slave's response.
//
// Free, so the result holds for every choice:
//   BIT         the bit time, any value from MINBIT to 127 ticks
//   start       the address the program is loaded at, 0 to 34
//   addr_t      the identifier the slave answers
//   valid, data the master's and the slave's queues: any entries, arriving
//               at any time (the slave's may hold STOP entries)
//   other       the three pins the program does not use, on every tick
//   unwritten   what the other 34 program words hold
//   the witness's queue, and the master's and witness's address registers
//
// Assumed:
//   - the harts leave reset on the same tick, with the program's two hold
//     traps set, no prescaler and no adversary fault;
//   - an entry stays at the head of the master's and the slave's queue until
//     the hart pops it, as in janus_fifo;
//   - the program's rules for its queues: the master's holds identifiers,
//     never a STOP or RESTART entry, and the slave's only data and STOP;
//   - LIN is open drain with a pull-up: low exactly when a hart drives it low.
//
// Claims:
//   WIRE   a monitor that sees only the wire, and knows only LIN's framing,
//          reads frames: a low of at least 13 bit times (a break), a high of
//          at least one (the delimiter), then bytes of ten cells of exactly
//          BIT ticks, back to back: a start bit low, eight bits least
//          significant first, a stop bit high. The first byte is the sync
//          byte 0x55, the second the identifier the master took, the rest the
//          bytes the slave took. A frame has both header bytes, and nothing
//          else ever pulls the line low.
//   DATA   the master takes one identifier per frame, and only when it has
//          one; the slave stores it. The slave answers exactly when the
//          identifier is its address and it has a byte queued: it sends its
//          queue's bytes in order up to a STOP entry or an empty queue, and
//          the master stores each one. Nothing else is stored or taken.
//   VIOL   every hart counts a violation exactly when a frame ends with no
//          response byte, and nothing else; all three counts are equal.
//   WITNESS  the witness drives nothing, takes nothing from its queue, and
//          logs each identifier and response byte on the tick the hart it
//          is for stores it. A slave the frame is not for does the same.
//   CLEAN  no hart loses arbitration, clears its queue, or touches another pin;
//          only the master drives the header and only the slave its response.
//
// tb_lin_ind.v simulates this same module with LIN_SIM defined: the free
// signals become inputs driven at random, and every assertion is checked once
// a tick. That shows frames do flow under these assumptions.
`ifdef LIN_SIM
module lin_ind (input clk, input [10:0] BIT, input [5:0] start, input [31:0] unwritten,
                input [7:0] addr_c, addr_t, input [2:0] other,
                input valid_c, valid_t, input [7:0] data_c, data_t, input [1:0] ctl_c, ctl_t,
                input [7:0] addr_w, input valid_w, input [7:0] data_w, input [1:0] ctl_w);
    parameter MINBIT = 9;
    `include "lin_rom.vh"
`else
module lin_ind (input clk);
    parameter MINBIT = 9;
    `include "lin_rom.vh"

    (* anyconst *) wire [10:0] BIT;
    (* anyconst *) wire [5:0]  start;
    (* anyconst *) wire [31:0] unwritten;
    (* anyconst *) wire [7:0]  addr_c, addr_t, addr_w;
    (* anyseq *)   wire [2:0]  other;
    (* anyseq *)   wire        valid_c, valid_t, valid_w;
    (* anyseq *)   wire [7:0]  data_c, data_t, data_w;
    (* anyseq *)   wire [1:0]  ctl_c, ctl_t, ctl_w;
`endif

    // Reset: one tick of power-on reset, then four in which the host writes
    // the trap registers 2 to 5 while the harts are held.
    reg [2:0] step = 0;
    wire por = step == 0;
    wire rst = step < 3'd5;
    always @(posedge clk) if (rst) step <= step + 1'b1;
    wire        cfg_we = step >= 3'd1 && step <= 3'd4;
    wire [2:0]  cfg_addr = step + 3'd1;
    wire [15:0] cfg_data = lin_config(cfg_addr, BIT, start);

    wire [7:0]  oe_c, ov_c, oe_t, ov_t, oe_w, ov_w;
    wire [7:0]  count_c, count_t, count_w, rx_c, rx_t, rx_w, pin_c, pin_t, pin_w;
    wire [7:0]  s1_c, s1_t, s1_w, armed_c, armed_t, armed_w, tx_c, tx_t, tx_w;
    wire [7:0]  viol_c, viol_t, viol_w, vout_c, vout_t, vout_w, pdata_c, pdata_t, pdata_w;
    wire [87:0] code_c, code_t, code_w;
    wire [111:0] cfg_c, cfg_t, cfg_w;
    wire [47:0] cset_c, cset_t, cset_w;
    wire [31:0] held_c, held_t, held_w;
    wire [5:0]  pc_c, pc_t, pc_w;
    wire [3:0]  s_c, s_t, s_w, k_c, k_t, k_w, keep_c, keep_t, keep_w;
    wire [4:0]  partial_c, partial_t, partial_w;
    wire [11:0] now_c, now_t, now_w, edge_c, edge_t, edge_w;
    wire [1:0]  role_c, role_t, role_w, src_c, src_t, src_w;
    wire        last_c, last_t, last_w, mine_c, mine_t, mine_w, val_c, val_t, val_w;
    wire        pop_c, pop_t, pop_w, clear_c, clear_t, clear_w, push_c, push_t, push_w;
    wire        seen_c, seen_t, seen_w, seen2_c, seen2_t, seen2_w, lost_c, lost_t, lost_w;

    // LIN is open drain with a pull-up: low exactly when a hart drives it low.
    wire        low_c = oe_c[0] && !ov_c[0], low_t = oe_t[0] && !ov_t[0];
    wire        low_w = oe_w[0] && !ov_w[0];
    wire [7:0]  bus = {4'hF, other, !(low_c || low_t || low_w)};
    wire        w = bus[0];

    wire [5:0]  at_c = pc_c - start, at_t = pc_t - start, at_w = pc_w - start;
    wire [31:0] ins_c = lin_word(at_c, BIT, start, unwritten);
    wire [31:0] ins_t = lin_word(at_t, BIT, start, unwritten);
    wire [31:0] ins_w = lin_word(at_w, BIT, start, unwritten);

    janus_hart c (.clk(clk), .por(por), .rst(rst), .wire_in(bus), .oe(oe_c), .ov(ov_c),
        .od_mask(8'h01), .base_role(2'd0), .reset_pc(start), .addr_reg(addr_c), .pc(pc_c),
        .pc_sel(), .ins(ins_c), .tx_valid(valid_c), .tx_ctl(ctl_c), .tx_data(data_c),
        .tx_pop(pop_c), .tx_clear(clear_c), .rx_push(push_c), .seen_push(seen_c),
        .seen_push2(seen2_c), .push_data(pdata_c), .push_data2(), .violations(vout_c),
        .arb_lost(lost_c), .state(), .cur_role(), .cfg_we(cfg_we), .cfg_addr(cfg_addr),
        .cfg_data(cfg_data),
        .dbg_s(s_c), .dbg_count(count_c), .dbg_rx(rx_c), .dbg_last(last_c),
        .dbg_now(now_c), .dbg_edge(edge_c), .dbg_dwell(), .dbg_k(k_c),
        .dbg_partial(partial_c), .dbg_role(role_c), .dbg_src(src_c), .dbg_mine(mine_c),
        .dbg_val(val_c), .dbg_pin(pin_c), .dbg_s1(s1_c), .dbg_armed(armed_c),
        .dbg_code(code_c), .dbg_inserted(), .dbg_stuff_bit(), .dbg_width(),
        .dbg_viol(viol_c), .dbg_tx(tx_c), .dbg_cfg(cfg_c), .dbg_cset(cset_c),
        .dbg_cnt(), .dbg_rx1(), .dbg_prev(), .dbg_held(held_c), .dbg_keep(keep_c),
        .dbg_last_fall(), .dbg_clean());

    janus_hart t (.clk(clk), .por(por), .rst(rst), .wire_in(bus), .oe(oe_t), .ov(ov_t),
        .od_mask(8'h01), .base_role(2'd1), .reset_pc(start), .addr_reg(addr_t), .pc(pc_t),
        .pc_sel(), .ins(ins_t), .tx_valid(valid_t), .tx_ctl(ctl_t), .tx_data(data_t),
        .tx_pop(pop_t), .tx_clear(clear_t), .rx_push(push_t), .seen_push(seen_t),
        .seen_push2(seen2_t), .push_data(pdata_t), .push_data2(), .violations(vout_t),
        .arb_lost(lost_t), .state(), .cur_role(), .cfg_we(cfg_we), .cfg_addr(cfg_addr),
        .cfg_data(cfg_data),
        .dbg_s(s_t), .dbg_count(count_t), .dbg_rx(rx_t), .dbg_last(last_t),
        .dbg_now(now_t), .dbg_edge(edge_t), .dbg_dwell(), .dbg_k(k_t),
        .dbg_partial(partial_t), .dbg_role(role_t), .dbg_src(src_t), .dbg_mine(mine_t),
        .dbg_val(val_t), .dbg_pin(pin_t), .dbg_s1(s1_t), .dbg_armed(armed_t),
        .dbg_code(code_t), .dbg_inserted(), .dbg_stuff_bit(), .dbg_width(),
        .dbg_viol(viol_t), .dbg_tx(tx_t), .dbg_cfg(cfg_t), .dbg_cset(cset_t),
        .dbg_cnt(), .dbg_rx1(), .dbg_prev(), .dbg_held(held_t), .dbg_keep(keep_t),
        .dbg_last_fall(), .dbg_clean());

    janus_hart wit (.clk(clk), .por(por), .rst(rst), .wire_in(bus), .oe(oe_w), .ov(ov_w),
        .od_mask(8'h01), .base_role(2'd3), .reset_pc(start), .addr_reg(addr_w), .pc(pc_w),
        .pc_sel(), .ins(ins_w), .tx_valid(valid_w), .tx_ctl(ctl_w), .tx_data(data_w),
        .tx_pop(pop_w), .tx_clear(clear_w), .rx_push(push_w), .seen_push(seen_w),
        .seen_push2(seen2_w), .push_data(pdata_w), .push_data2(), .violations(vout_w),
        .arb_lost(lost_w), .state(), .cur_role(), .cfg_we(cfg_we), .cfg_addr(cfg_addr),
        .cfg_data(cfg_data),
        .dbg_s(s_w), .dbg_count(count_w), .dbg_rx(rx_w), .dbg_last(last_w),
        .dbg_now(now_w), .dbg_edge(edge_w), .dbg_dwell(), .dbg_k(k_w),
        .dbg_partial(partial_w), .dbg_role(role_w), .dbg_src(src_w), .dbg_mine(mine_w),
        .dbg_val(val_w), .dbg_pin(pin_w), .dbg_s1(s1_w), .dbg_armed(armed_w),
        .dbg_code(code_w), .dbg_inserted(), .dbg_stuff_bit(), .dbg_width(),
        .dbg_viol(viol_w), .dbg_tx(tx_w), .dbg_cfg(cfg_w), .dbg_cset(cset_w),
        .dbg_cnt(), .dbg_rx1(), .dbg_prev(), .dbg_held(held_w), .dbg_keep(keep_w),
        .dbg_last_fall(), .dbg_clean());

    localparam S_BOOT = 4'd0, S_EXEC = 4'd1, S_CLAIM = 4'd2, S_SYNC = 4'd3, S_EDGE = 4'd4,
               S_MID = 4'd5, S_SETTLE = 4'd6, S_POST = 4'd7;
    localparam [1:0] R_C = 2'd0, R_T = 2'd1, R_W = 2'd3;

    wire        c_exec = s_c == S_EXEC, t_exec = s_t == S_EXEC, w_exec = s_w == S_EXEC;
    wire [11:0] since_c = now_c - edge_c, ahead_c = edge_c - now_c;
    wire [11:0] since_t = now_t - edge_t, ahead_t = edge_t - now_t;

    // The bit time and the two hold counts.
    wire [15:0] HB = {5'd0, BIT} * 16'd11, HQ = {5'd0, BIT} * 16'd14;

    // A hold trap fires on the next tick. The low one is the same for every
    // hart (an open-drain 1 is a release, so no hart pulls the line away from
    // 0); the high one is not counted by a hart that is itself pulling low.
    wire        brk_next = !s1_c[0] && held_c[15:0] + 16'd1 == HB;
    wire        qt_c = s1_c[0] && !low_c && held_c[31:16] + 16'd1 == HQ;
    wire        qt_t = s1_t[0] && !low_t && held_t[31:16] + 16'd1 == HQ;
    wire        qt_w = s1_w[0] && !low_w && held_w[31:16] + 16'd1 == HQ;
    wire        trap_c = brk_next || qt_c, trap_t = brk_next || qt_t, trap_w = brk_next || qt_w;

    // What the harts do this tick, unless a trap fires instead.
    wire        c_loadp = !rst && !trap_c && c_exec && at_c == PC_LOADP;
    wire        t_loadr = !rst && !trap_t && t_exec && at_t == PC_LOADR && role_t == R_T;
    wire        t_choice = !rst && !trap_t && t_exec && at_t == PC_CHOICE && role_t == R_T;
    wire        t_stop = t_choice && valid_t && ctl_t == 2'd1;   // a STOP entry ends the response

    // The bytes in flight, following the harts' own decisions.
    reg [7:0]   pid = 0;        // the identifier the master last took
    reg [7:0]   rb = 0;         // the byte the slave last took
    reg         took_c = 0, took_t = 0;
    reg         vq_c = 0, vq_t = 0;
    reg [7:0]   dq_c = 0, dq_t = 0;
    reg [1:0]   cq_t = 0;
    always @(posedge clk) begin
        took_c <= c_loadp && valid_c;
        took_t <= (t_loadr && valid_t) || t_stop;
        {vq_c, dq_c, vq_t, dq_t, cq_t} <= {valid_c, data_c, valid_t, data_t, ctl_t};
        if (rst) begin
            pid <= 0;
            rb <= 0;
        end else begin
            if (c_loadp) pid <= valid_c ? data_c : 8'hFF;
            if (t_loadr) rb <= valid_t ? data_t : 8'hFF;
        end
    end

    // The monitor. It samples the wire once a tick, as any node on the bus
    // could, and knows only LIN's framing.
    localparam [1:0] M_IDLE = 2'd0, M_BREAK = 2'd1, M_DELIM = 2'd2, M_BYTE = 2'd3;
    reg [1:0]   m_ph = M_IDLE;
    reg         m_prev = 1;
    reg [11:0]  m_run = 0;      // samples in the current low or high, stopping at 4095
    reg [11:0]  m_ended = 0;    // the length of the run that ended with the last change
    reg [3:0]   m_cell = 0;     // in a byte: 0 start, 1 to 8 data, 9 stop
    reg [10:0]  m_q = 0;        // samples of this cell already taken
    reg [3:0]   m_n = 0;        // bytes of this frame begun, stopping at 15
    reg         m_more = 0;     // a stop cell has just ended: the next byte starts now or never
    wire [7:0]  m_byte = m_n == 4'd1 ? 8'h55 : m_n == 4'd2 ? pid : rb;
    wire        m_bit = m_cell == 0 ? 1'b0 : m_cell == 4'd9 ? 1'b1 : m_byte[m_cell[2:0] - 3'd1];
    wire        m_fall = m_prev && !w, m_rise = !m_prev && w;
    wire [11:0] m_run1 = m_run == 12'hFFF ? m_run : m_run + 1'b1;

    always @(posedge clk) begin
        if (rst) begin
            m_ph <= M_IDLE;
            m_prev <= 1'b1;
            // The harts take the line's level in reset, so the high before
            // the first sample has already lasted one tick for them.
            m_run <= 12'd1;
            m_ended <= 0;
            m_cell <= 0;
            m_q <= 0;
            m_n <= 0;
            m_more <= 0;
        end else begin
            m_prev <= w;
            m_run <= (m_fall || m_rise) ? 12'd1 : m_run1;
            if (m_fall || m_rise) m_ended <= m_run;
            m_more <= 0;
            case (m_ph)
                M_IDLE: if (m_fall) begin
                    m_ph <= M_BREAK;
                    m_n <= 0;
                end
                M_BREAK: if (m_rise) m_ph <= M_DELIM;
                M_DELIM: if (m_fall) begin
                    m_ph <= M_BYTE;
                    m_cell <= 0;
                    m_q <= 11'd1;
                    m_n <= 4'd1;
                end
                M_BYTE: begin
                    if (m_more) begin
                        // The next byte's start bit, or the end of the frame.
                        if (!w) begin
                            m_cell <= 0;
                            m_q <= 11'd1;
                            if (m_n != 4'd15) m_n <= m_n + 1'b1;
                        end else m_ph <= M_IDLE;
                    end else if (m_q == BIT - 1'b1) begin
                        m_q <= 0;
                        if (m_cell == 4'd9) m_more <= 1'b1;
                        else m_cell <= m_cell + 1'b1;
                    end else m_q <= m_q + 1'b1;
                end
            endcase
        end
    end
    wire        m_cells = m_ph == M_BYTE && !m_more;   // a sample inside a byte's cells

    // Frames, as the master sees them. `framed`: a header has been sent and
    // its frame has not yet ended. `answered`: that frame has had a whole
    // response byte. The loop counter holds 1 exactly while a frame waits
    // for its first response byte.
    reg         framed = 0, answered = 0, unans = 0;
    reg [7:0]   viol_q = 0;
    reg         bad_q = 0;
    wire        pend = framed && !answered;
    always @(posedge clk) begin
        viol_q <= viol_c;
        bad_q <= !rst && !trap_c && c_exec && at_c == PC_QBAD;
        if (rst) begin
            framed <= 0;
            answered <= 0;
            unans <= 0;
        end else if (!trap_c && c_exec) begin
            if (at_c == PC_COUNT1) begin
                framed <= 1'b1;
                answered <= 0;
            end
            if (at_c == PC_COUNT0) answered <= 1'b1;
            if (at_c == PC_QUIET) begin
                framed <= 0;
                unans <= pend;   // the frame that just ended had no response byte
            end
        end
    end

    // The line one and two ticks ago, as every hart takes it in.
    reg         l_1 = 1, l_2 = 1;
    always @(posedge clk) begin
        l_1 <= w;
        l_2 <= l_1;
    end

    localparam [87:0] CODE_Q = (88'd1 << 51) | (88'd1 << 25) | (88'd1 << 8);  // after `mode width`
    wire [11:0] d = {1'b0, BIT}, h = {2'b00, BIT[10:1]}, dh = d - h, h16 = {BIT[8:0], 3'b000};
    wire        c_boot = s_c == S_BOOT, c_claim = s_c == S_CLAIM, c_sync = s_c == S_SYNC;
    wire        c_edge = s_c == S_EDGE, c_mid = s_c == S_MID;
    wire        t_claim = s_t == S_CLAIM, t_edge = s_t == S_EDGE, t_mid = s_t == S_MID;

    function automatic [27:0] fields(input [5:0] at, input [3:0] k, input [7:0] n, input [7:0] rx,
                                     input last, input armed, input partial);
        fields = {at, k, n, rx, last, armed, partial};
    endfunction
    wire        c_as_w = fields(at_c, k_c, count_c, rx_c, last_c, armed_c[0], partial_c[0])
                         == fields(at_w, k_w, count_w, rx_w, last_w, armed_w[0], partial_w[0])
                         && s_c == s_w && edge_c == edge_w;
    wire        t_as_w = fields(at_t, k_t, count_t, rx_t, last_t, armed_t[0], partial_t[0])
                         == fields(at_w, k_w, count_w, rx_w, last_w, armed_w[0], partial_w[0])
                         && s_t == s_w && edge_t == edge_w;
    wire        rest_cw = {k_c, count_c, rx_c, last_c, partial_c[0]}
                          == {k_w, count_w, rx_w, last_w, partial_w[0]};
    wire        rest_tw = {k_t, count_t, rx_t, last_t, armed_t[0], partial_t[0]}
                          == {k_w, count_w, rx_w, last_w, armed_w[0], partial_w[0]};

    // The level the master last sampled, by where it is: each bit's own
    // level from its middle on, and a trap's from when it fires.
    wire        arm_c = (at_c == PC_HANG || at_c == PC_REST || at_c == PC_DELIM || at_c == PC_SYNC1) ? 1'b0
                        : at_c == PC_PDATA ? (c_exec || k_c == 0 ? 1'b0 : pid[k_c[2:0] - 3'd1])
                        : (at_c == PC_PSTORE || at_c == PC_PSTOP) ? pid[7]
                        : at_c == PC_RDATA ? (c_exec || k_c == 0 ? 1'b0 : rb[k_c[2:0] - 3'd1])
                        : (at_c == PC_RSTORE || at_c == PC_RSTOP) ? rb[7] : 1'b1;

    // The response: the master waits for it from `choice` on, and the slave
    // leads it while it is still on the response path.
    wire        in_resp = at_c >= PC_CHOICE && at_c <= PC_RJUMP;
    wire        t_leads = in_resp && role_t == R_T && at_t >= PC_CHOICE && at_t <= PC_RJUMP;

    // The bit on the wire, from whoever sends it: its word, state and timing.
    wire [5:0]  at_l = t_leads ? at_t : at_c;
    wire [3:0]  k_l = t_leads ? k_t : k_c;
    wire        lmid = t_leads ? t_mid : c_mid;
    wire [11:0] lsince = t_leads ? since_t : since_c, lahead = t_leads ? ahead_t : ahead_c;
    // Which of the ten cells of a byte the wire is in.
    function automatic [3:0] cell_of(input [5:0] at, input mid, input [3:0] k, input [7:0] n);
        case (at)
            PC_SYNC0:  cell_of = mid ? (4'd5 - n[3:0]) << 1 : ((4'd5 - n[3:0]) << 1) - 4'd1;
            PC_SYNC1:  cell_of = mid ? ((4'd5 - n[3:0]) << 1) + 4'd1 : (4'd5 - n[3:0]) << 1;
            PC_SLOOP:  cell_of = ((4'd5 - n[3:0]) << 1) + 4'd1;
            PC_PSTART, PC_RSTART: cell_of = mid ? 4'd0 : 4'd9;
            PC_PDATA, PC_RDATA: cell_of = mid ? k + 4'd1 : k;
            PC_PSTORE, PC_RSTORE: cell_of = 4'd8;
            PC_PSTOP, PC_RSTOP: cell_of = mid ? 4'd9 : 4'd8;
            default:   cell_of = 4'd9;
        endcase
    endfunction
    wire [3:0]  cell_l = cell_of(at_l, lmid, k_l, count_c);
    wire        sync_first = (at_c == PC_COUNT5 || at_c == PC_SYNC0) && count_c == 8'd5
                             && !(c_mid && since_c != 0);
    // Inside a byte's cells: the header from the sync byte's start bit, and
    // the response while a byte is on the wire or its stop bit not yet over.
    wire        in_byte = (at_c >= PC_SYNC0 && at_c <= PC_MATCH && !sync_first
                           && !(at_c == PC_PSTART && c_mid && since_c == 0))
                          || (t_leads && !(at_t == PC_RSTART && t_mid && since_t == 0))
                          || (in_resp && !t_leads && (c_exec || (c_sync && ahead_c != 0)));
    wire        at_byte_start = (at_c == PC_PSTART && c_mid && since_c == 0)
                                || (t_leads && at_t == PC_RSTART && t_mid && since_t == 0);
    // Which byte of the frame: 1 the sync byte, 2 the identifier, 3 on the response.
    wire [3:0]  byte_n = (at_c <= PC_PSTART && !(at_c == PC_PSTART && c_mid && since_c != 0)) ? 4'd1
                         : (count_c == 8'd1 && (at_l == PC_CHOICE || at_l == PC_LOADR
                                                || (at_l == PC_RSTART && !(lmid && lsince != 0))))
                           || !in_resp ? 4'd2 : 4'd3;

`ifdef LIN_SIM
    always @(negedge clk) begin                  // once a tick, with everything settled
`else
    always @* begin
`endif
        assume (BIT >= MINBIT && BIT <= MAXBIT);
        assume (start <= MAX_START);
        // The queues: the entry at the head stays until it is popped.
        if (vq_c && !pop_c) assume (valid_c && data_c == dq_c);
        if (vq_t && !pop_t) assume (valid_t && data_t == dq_t && ctl_t == cq_t);
        // The program's rules: the master's queue holds identifiers, and
        // the slave's holds only data and STOP entries.
        if (valid_c) assume (ctl_c == 2'd0);
        if (valid_t) assume (ctl_t == 2'd0 || ctl_t == 2'd1);

        assert (step <= 3'd5);
        if (!rst) begin
            // WIRE, on what the monitor is about to sample.
            if (m_ph == M_BREAK && m_rise) assert (m_run >= {1'b0, BIT} * 12'd13);
            if (m_ph == M_DELIM && m_fall) assert (m_run >= {1'b0, BIT});
            if (m_cells) assert (w == m_bit);
            if (m_ph == M_BYTE && m_more && w) assert (m_n >= 4'd2);   // a frame has its header

            // DATA
            if (c_loadp) assert (valid_c);
            assert (pop_c == took_c && pop_t == took_t);
            if (push_t) assert (pdata_t == pid);
            if (push_c) assert (pdata_c == rb && pid == addr_t);
            if (t_loadr) assert (valid_t && ctl_t == 2'd0);

            // VIOL
            assert (viol_c == viol_t && viol_t == viol_w);
            assert (vout_c == vout_t && vout_t == vout_w);

            // WITNESS
            assert (oe_w == 0 && !pop_w && !push_w && !seen2_w && role_w == R_W);
            assert (seen_w == (push_t || push_c));
            if (seen_w) assert (pdata_w == (push_t ? pdata_t : pdata_c));
            assert (!seen_c && !seen2_c && !seen2_t);
            if (seen_t) assert (push_c && pdata_t == pdata_c);

            // CLEAN
            assert (!lost_c && !lost_t && !lost_w && !clear_c && !clear_t && !clear_w);
            assert (oe_c[7:1] == 0 && oe_t[7:1] == 0);
            assert (role_c == R_C && (role_t == R_T || role_t == R_W));
            assert (keep_c == 0 && keep_t == 0 && keep_w == 0);

            // The three see the same line, count the same time, and are set alike.
            assert (now_c == now_t && now_t == now_w);
            assert (pin_c == pin_t && pin_t == pin_w && s1_c == s1_t && s1_t == s1_w);
            assert (held_c[15:0] == held_t[15:0] && held_t[15:0] == held_w[15:0]);
            assert (cfg_c == cfg_t && cfg_t == cfg_w);
            assert (at_c < PROG_LEN && at_t < PROG_LEN && at_w < PROG_LEN);

            // ---- What makes the claims inductive ----

            // Set alike for the whole run.
            assert (cfg_c == {16'd0, HQ, HB, lin_config(3'd3, BIT, start),
                              lin_config(3'd2, BIT, start), 32'd0});
            assert (cset_c == {3'd0, at_c == PC_NOARB ? 2'd3 : 2'd2, 43'd0});
            assert (cset_t == {3'd0, at_t == PC_NOARB ? 2'd3 : 2'd2, 43'd0});
            assert (cset_w == {3'd0, at_w == PC_NOARB ? 2'd3 : 2'd2, 43'd0});
            assert (code_c == code_t && code_t == code_w && (code_c == 0 || code_c == CODE_Q));
            if (at_c == PC_QBAD) assert (code_c == CODE_Q);
            assert (tx_w == 0);

            // The hold counters, from the monitor's view of the line: the low
            // count is the same for every hart, and the high count too but for
            // a hart that has just started pulling the line low.
            assert (m_prev == s1_c[0]);
            assert (held_c[15:0] == (pin_c[0] ? 16'd0 : !s1_c[0] ? {4'd0, m_run} - 16'd1
                                                              : {4'd0, m_ended}));
            // (Past 4000 ticks the monitor's count stops; the hart's goes on.)
            if (!pin_c[0]) begin assert (held_w[31:16] == 0); end
            else if (s1_c[0]) begin
                if (m_run < 12'd4000) assert (held_w[31:16] == {4'd0, m_run} - 16'd1);
                else assert (held_w[31:16] >= 16'd3999);
            end else begin
                if (m_ended < 12'd4000) assert (held_w[31:16] == {4'd0, m_ended});
                else assert (held_w[31:16] >= 16'd3999);
            end
            assert (held_c[31:16] == ((low_c && pin_c[0] && !s1_c[0]) ? 16'd0 : held_w[31:16]));
            assert (held_t[31:16] == ((low_t && pin_c[0] && !s1_c[0]) ? 16'd0 : held_w[31:16]));
            // The line follows the drives: one tick later in s1, two in pin.
            assert (s1_c[0] == l_1 && pin_c[0] == l_2);

            // The master, word by word: its state, and where its bit edge is.
            case (at_c)
                PC_NOARB: begin assert ((c_boot && now_c == 0 && edge_c == 0) || (c_exec && ahead_c == 0)); end
                PC_IDLE: begin assert ((c_exec && ahead_c == 0) || (c_mid && since_c < h)); end
                PC_CLAIM: begin assert ((c_exec && (ahead_c == dh || ahead_c == 0)) || (c_claim && ahead_c < dh)); end
                PC_BREAK: begin assert ((c_exec && ahead_c < dh) || (c_edge && ahead_c >= 1 && ahead_c < dh - 1) || (c_mid && since_c < h16)); end
                PC_HANG: begin assert (c_exec && ahead_c >= d * 12'd5 && ahead_c <= h16); end
                PC_REST: begin assert ((c_exec && ahead_c == 0) || (c_mid && since_c < d)); end
                PC_DELIM: begin assert ((c_exec && ahead_c == d) || (c_edge && ahead_c >= 1 && ahead_c < d) || (c_mid && since_c < h)); end
                PC_COUNT5, PC_SLOOP, PC_PSTORE, PC_MATCH, PC_RSTORE, PC_COUNT0: begin assert (c_exec && ahead_c == dh); end
                PC_SYNC0: begin assert ((c_exec && ahead_c == dh - 1) || (c_edge && ahead_c >= 1 && ahead_c < dh - 1) || (c_mid && since_c < h)); end
                PC_SYNC1: begin assert ((c_exec && ahead_c == dh) || (c_edge && ahead_c >= 1 && ahead_c < dh) || (c_mid && since_c < h)); end
                PC_COUNT1, PC_RJUMP: begin assert (c_exec && ahead_c == dh - 1); end
                PC_LOADP: begin assert (c_exec && ahead_c == dh - 2); end
                PC_PSTART: begin assert ((c_exec && ahead_c == dh - 3) || (c_edge && ahead_c >= 1 && ahead_c < dh - 3) || (c_mid && since_c < h)); end
                PC_PDATA, PC_RDATA: begin assert ((c_exec && ahead_c == dh && k_c == 0) || (c_edge && ahead_c >= 1 && ahead_c <= (k_c == 0 ? dh - 1 : dh)) || (c_mid && since_c < h)); end
                PC_PSTOP, PC_RSTOP: begin assert ((c_exec && ahead_c == dh - 1) || (c_edge && ahead_c >= 1 && ahead_c < dh - 1) || (c_mid && since_c < h)); end
                PC_CHOICE: begin assert (c_exec && (ahead_c == dh - 1 || ahead_c == dh - 2)); end
                PC_LOADR: begin assert (c_exec && (ahead_c == dh - 2 || ahead_c == dh - 3)); end
                PC_RSTART: begin assert ((c_exec && (ahead_c == dh - 3 || ahead_c == dh - 4)) || (c_sync && (ahead_c <= dh - 4 || ahead_c == 0)) || (c_mid && since_c >= 2 && since_c < h)); end
                PC_QUIET, PC_QCOUNT0, PC_QMODE, PC_QBAD: begin assert (c_exec && ahead_c == 0); end
                default: begin assert (0); end
            endcase
            // The level a hart last sampled, which a sync bit compares with:
            // the last bit's, set at its middle.
            assert (armed_c[0] == arm_c);
            // A bit in progress, as its instruction describes it: who owns
            // it, where it comes from, and the value an owner sends.
            if (c_edge || c_mid || c_sync) begin
                assert (mine_c == (ins_c[24:23] == 2'd0) && src_c == ins_c[22:21]);
                if (mine_c) assert (val_c == (ins_c[22:21] == 2'd0 ? pid[k_c[2:0]] : ins_c[21]));
                if (c_sync) assert (val_c == 1'b0);
            end
            if (t_edge || t_mid || s_t == S_SYNC) begin
                assert (mine_t == (role_t == R_T && ins_t[24:23] == 2'd1) && src_t == ins_t[22:21]);
                if (mine_t) assert (val_t == (ins_t[22:21] == 2'd0 ? rb[k_t[2:0]] : ins_t[21]));
                if (s_t == S_SYNC) assert (val_t == 1'b0);
            end
            if (s_w == S_EDGE || s_w == S_MID || s_w == S_SYNC) begin
                assert (!mine_w && src_w == ins_w[22:21]);
                if (s_w == S_SYNC) assert (val_w == 1'b0);
            end
            // The slave while it leads its response: as the master in its header.
            if (t_leads)
                case (at_t)
                    PC_CHOICE: begin assert (t_exec && (ahead_t == dh - 1 || ahead_t == dh - 2)); end
                    PC_LOADR:  begin assert (t_exec && (ahead_t == dh - 2 || ahead_t == dh - 3)); end
                    PC_RSTART: begin assert ((t_exec && (ahead_t == dh - 3 || ahead_t == dh - 4))
                                             || (t_edge && ahead_t >= 1 && ahead_t <= dh - 4)
                                             || (t_mid && since_t < h)); end
                    PC_RDATA:  begin assert ((t_exec && ahead_t == dh && k_t == 0)
                                             || (t_edge && ahead_t >= 1 && ahead_t <= (k_t == 0 ? dh - 1 : dh))
                                             || (t_mid && since_t < h)); end
                    PC_RSTORE, PC_COUNT0: begin assert (t_exec && ahead_t == dh); end
                    PC_RSTOP:  begin assert ((t_exec && ahead_t == dh - 1) || (t_edge && ahead_t >= 1 && ahead_t < dh - 1)
                                             || (t_mid && since_t < h)); end
                    PC_RJUMP:  begin assert (t_exec && ahead_t == dh - 1); end
                    default:   begin assert (0); end
                endcase
            // The bit counter and the loop counter.
            assert (k_c == ((at_c == PC_PDATA || at_c == PC_RDATA) ? k_c
                            : ((at_c == PC_PSTORE || at_c == PC_RSTORE
                                || ((at_c == PC_PSTOP || at_c == PC_RSTOP) && c_exec)) ? 4'd7 : 4'd0)));
            assert (k_c <= 4'd7);
            // Inside a byte only between its data bits: a trap never cuts one short.
            assert (partial_c[0] == ((at_c == PC_PDATA || at_c == PC_RDATA) && !c_exec && k_c != 0));
            if (at_c <= PC_COUNT5 || at_c == PC_COUNT1 || at_c == PC_QMODE || at_c == PC_QBAD)
                assert (count_c == 0);
            if (at_c >= PC_SYNC0 && at_c <= PC_SLOOP) assert (count_c >= 8'd1 && count_c <= 8'd5);
            if (at_c >= PC_LOADP && at_c <= PC_RJUMP) assert (framed && count_c == {7'd0, pend});
            if (at_c == PC_RJUMP) assert (answered);
            if (at_c >= PC_LOADP && at_c <= PC_MATCH) assert (!answered);
            if (at_c <= PC_SLOOP && !(at_c == PC_QUIET)) assert (!framed);
            if (at_c == PC_QUIET) assert (count_c == {7'd0, pend});
            if (at_c >= PC_QCOUNT0) assert (!framed && unans);
            if (at_c == PC_QCOUNT0) assert (count_c == 8'd1);
            // VIOL: a violation is counted exactly when a hart takes the end of
            // a frame that had no response byte, the restarted-CRC branch.
            assert (viol_c == ((bad_q && viol_q != 8'hFF) ? viol_q + 8'd1 : viol_q));

            // Who holds the line low. The master: its break and the 0 bits of
            // its header. Each level shows from the tick its bit's edge passes.
            assert (low_c == ((at_c == PC_BREAK && c_mid) || at_c == PC_HANG || at_c == PC_REST
                              || (at_c == PC_DELIM && !c_mid)
                              || (at_c == PC_SYNC0 && c_mid) || (at_c == PC_SYNC1 && !c_mid)
                              || (at_c == PC_PSTART && c_mid)
                              || (at_c == PC_PDATA && (c_mid ? !pid[k_c[2:0]]
                                                       : k_c == 0 || !pid[k_c[2:0] - 3'd1]))
                              || at_c == PC_PSTORE && !pid[7]
                              || (at_c == PC_PSTOP && !c_mid && !pid[7])));
            // The slave: the 0 bits of its response, as it leads it.
            assert (low_t == (t_leads && ((at_t == PC_RSTART && t_mid)
                              || (at_t == PC_RDATA && (t_mid ? !rb[k_t[2:0]]
                                                       : k_t == 0 || !rb[k_t[2:0] - 3'd1]))
                              || (at_t == PC_RSTORE && !rb[7])
                              || (at_t == PC_RSTOP && !t_mid && !rb[7]))));

            // The bytes in flight.
            if (at_c == PC_PSTART) assert (tx_c == pid);
            if (at_c == PC_PDATA) begin
                if (c_exec) begin assert (tx_c == pid); end
                else assert (tx_c == (pid >> (k_c + 4'd1)) && val_c == pid[k_c[2:0]]);
                assert ((rx_c >> (4'd8 - k_c)) == (pid & ~(8'hFF << k_c)));
            end
            if (at_c >= PC_PSTORE && at_c <= PC_MATCH) assert (rx_c == pid);
            if (t_leads && at_t == PC_RSTART) assert (tx_t == rb);
            if (t_leads && at_t == PC_RDATA) begin
                if (t_exec) begin assert (tx_t == rb); end
                else assert (tx_t == (rb >> (k_t + 4'd1)) && val_t == rb[k_t[2:0]]);
                assert ((rx_t >> (4'd8 - k_t)) == (rb & ~(8'hFF << k_t)));
            end
            if (t_leads && at_t == PC_RSTORE) assert (rx_t == rb);
            // The queue entries the harts are about to take stay put.
            if (at_c >= PC_BREAK && at_c <= PC_LOADP && !(at_c == PC_CLAIM))
                assert (vq_c && !took_c);
            if (t_exec && at_t == PC_LOADR && role_t == R_T) assert (vq_t && cq_t == 2'd0 && !took_t);
            if (at_c >= PC_CHOICE && at_c <= PC_RJUMP) assert (role_t == (pid == addr_t ? R_T : R_W));
            else assert (role_t == R_T);

            // The witness listens like the slave in the header, and like the
            // master in the response.
            if (in_resp) assert (c_as_w);
            else assert (t_as_w);
            // In the header the slave and the witness follow the master: the
            // same, but for the two ticks of a sync bit before they see it.
            if (at_c >= PC_REST && at_c <= PC_MATCH) begin
                assert (fields(at_w, k_w, count_w, rx_w, last_w, armed_w[0], partial_w[0])
                        == fields(at_c, k_c, count_c, rx_c, last_c, armed_c[0], partial_c[0]));
                if ((at_c == PC_SYNC0 || at_c == PC_PSTART) && (c_edge || (c_mid && since_c <= 1)))
                    assert (s_w == S_SYNC && edge_w == ((c_mid && since_c == 1) ? now_c : edge_c));
                else assert (s_w == s_c && edge_w == edge_c);
            end
            // Before the header, in step, and in the break one or two ticks behind.
            if (at_c <= PC_CLAIM || at_c >= PC_QUIET) assert (c_as_w);
            // The master has left `idle` with an identifier; the others wait
            // there until they see its break.
            if (at_c == PC_BREAK && !c_mid)
                assert (at_w == PC_CLAIM && s_w == S_CLAIM && edge_w == edge_c && rest_cw && armed_w[0]);
            // While the slave and the witness come into the break they have
            // sampled a high line, until the middle of their own break bit.
            if ((at_c == PC_BREAK && c_mid) || at_c == PC_HANG)
                assert (armed_w[0] == (at_w != PC_HANG));
            if (at_c == PC_BREAK && c_mid) begin
                assert (rest_cw);
                if (since_c <= 1) begin
                    assert ((at_w == PC_CLAIM && s_w == S_CLAIM && edge_w == now_c)
                            || (since_c == 1 && at_w == PC_QUIET && w_exec && edge_w == now_c));
                end else if (since_c == 2) begin
                    assert ((at_w == PC_BREAK && w_exec && edge_w == now_c)
                            || (at_w == PC_CLAIM && w_exec && edge_w == now_c));
                end else if (since_c == 3) begin
                    assert ((at_w == PC_BREAK && s_w == S_MID && edge_w == edge_c + 12'd1)
                            || (at_w == PC_BREAK && w_exec && edge_w == now_c));
                end else
                    assert (at_w == PC_BREAK && s_w == S_MID
                            && (edge_w == edge_c + 12'd1 || edge_w == edge_c + 12'd2));
            end
            if (at_c == PC_HANG) begin
                assert (rest_cw);
                assert ((at_w == PC_HANG && w_exec && (edge_w == edge_c + 12'd1 || edge_w == edge_c + 12'd2))
                        || (at_w == PC_BREAK && s_w == S_MID
                            && (edge_w + h16 + h16 == edge_c + 12'd1 || edge_w + h16 + h16 == edge_c + 12'd2)));
            end
            // In the response the slave leads its bytes, steps aside as a
            // witness, or has gone back to `idle` when it had nothing more.
            if (in_resp && role_t == R_T) begin
                if (at_t == PC_CLAIM) begin
                    assert ((t_exec || t_claim) && edge_t == edge_c && rest_tw);
                    assert ((at_c == PC_LOADR || at_c == PC_RSTART) && (c_exec || c_sync));
                end else begin
                    assert (at_t >= PC_CHOICE && at_t <= PC_RJUMP);
                    assert (fields(at_w, k_w, count_w, rx_w, last_w, armed_w[0], partial_w[0])
                            == fields(at_t, k_t, count_t, rx_t, last_t, armed_t[0], partial_t[0]));
                    if (at_t == PC_RSTART && (t_edge || (t_mid && since_t <= 1)))
                        assert (s_w == S_SYNC && edge_w == ((t_mid && since_t == 1) ? now_c : edge_t));
                    else assert (s_w == s_t && edge_w == edge_t);
                end
            end
            if (in_resp && role_t == R_W) assert (t_as_w);
            // With no slave leading, the master can only wait for a start bit.
            if (in_resp && !t_leads)
                assert ((at_c == PC_CHOICE || at_c == PC_LOADR || at_c == PC_RSTART) && (c_exec || c_sync));

            // The monitor against the bit on the wire.
            assert (m_n <= 4'd15 && m_cell <= 4'd9 && m_q < BIT);
            if (m_ph == M_BYTE && m_more) assert (m_cell == 4'd9 && m_q == 0);
            case (at_c)
                PC_NOARB, PC_IDLE, PC_CLAIM, PC_QUIET, PC_QCOUNT0, PC_QMODE, PC_QBAD: begin assert (m_ph == M_IDLE || (at_c == PC_QUIET && m_ph == M_IDLE)); end
                PC_BREAK: begin assert (c_mid && since_c != 0 ? (m_ph == M_BREAK && m_run == since_c) : m_ph == M_IDLE); end
                PC_HANG: begin assert (m_ph == M_BREAK && m_run == h16 + h16 - ahead_c); end
                PC_REST: begin assert (m_ph == M_BREAK && m_run == (c_exec ? d * 12'd11 + 12'd1 : d * 12'd11 + 12'd2 + since_c)); end
                PC_DELIM: begin assert (c_mid && since_c != 0 ? (m_ph == M_DELIM && m_run == since_c) : (m_ph == M_BREAK && m_run == d * 12'd13 + 12'd2 - (c_mid ? 12'd0 : ahead_c))); end
                default: ;
            endcase
            if ((at_c == PC_COUNT5 || at_c == PC_SYNC0) && count_c == 8'd5 && !(c_mid && since_c != 0))
                assert (m_ph == M_DELIM && m_run == d - (c_mid ? 12'd0 : ahead_c));
            // Inside a byte: which cell the bit on the wire is, and how far in.
            if (in_byte) begin
                assert (m_ph == M_BYTE && m_cell == cell_l && !m_more && (byte_n == 4'd3 ? m_n >= 4'd3 : m_n == byte_n));
                assert (m_q == (lmid ? lsince[10:0] : d[10:0] - lahead[10:0]));
                assert (m_run <= {1'b0, m_cell} * d + {1'b0, m_q} + 12'd1);
            end
            if (at_byte_start) assert (m_ph == M_BYTE && m_more && (byte_n == 4'd3 ? m_n >= 4'd3 : m_n == byte_n));
            if (in_resp && !t_leads && c_sync && ahead_c == 0)
                assert ((m_ph == M_BYTE && m_more && m_n >= 4'd2) || m_ph == M_IDLE);
            if (in_resp) assert (m_ph == M_IDLE || m_n >= 4'd2);
        end
    end
endmodule
