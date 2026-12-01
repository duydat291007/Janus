// Unbounded proof by k-induction of the SWD program from protocols.py, word
// for word as the assembler emits it, on three real harts: c the host (role
// C), t the target (role T) and w a witness, which drives nothing and logs.
//
// The host owns the clock. The target and the witness follow its edges, each
// seen two ticks after it is driven, and run the same instructions in
// between, so each is compared with where the host stood two ticks before.
//
// Free, so the result holds for every choice:
//   HALF        the half period, any value from MINHALF (7) to 2047 ticks
//   start       the address the program is loaded at, 0 to 16
//   valid, data all three queues: any bytes, arriving and leaving at any
//               time (no FIFO is assumed: each claim is about the byte a
//               hart took when it took it); so every request,
//               acknowledgement, read and write, the bytes that are not
//               requests between them, and runs of any length of each
//   unwritten   what the other 16 program words hold
//
// Assumed:
//   - the harts leave reset on the same tick, with no trap, no prescaler
//     and no adversary fault;
//   - SWDIO is open-drain with a pull-up: low if a hart drives it low, high
//     otherwise; SWCLK reads high until the host first drives it (a pull-up).
//
// Claims:
//   PATH   the target and the witness take the host's path through the
//          program: every branch the same way, two ticks after it.
//   BITS   each bit is driven by one hart, its owner in the program, and
//          read by all three as the owner sent it: the bits of the byte it
//          took from its queue (FF from an empty one), least significant
//          first. The other harts let SWDIO go, the witness always, and
//          only the host drives SWCLK.
//   WIRE   a monitor that sees only the two wires reads, as SWCLK rises,
//          the bit the owner put out after it fell, with SWDIO still from
//          before the rise until after it.
//   DECIDE every hart treats a byte as a request exactly when its start bit
//          is 1 and its stop bit 0, takes the read path exactly when RnW
//          is 1, and the data phase exactly when the acknowledgement is OK
//          (1, 0, 0 on the wire).
//   FRAME  a transaction is as long as the specification says: after the
//          request, a turnaround and 3 acknowledgement bits; then on OK and
//          a read, 32 data bits, the parity bit and a turnaround; on OK and
//          a write, a turnaround, 32 data bits and the parity bit; and
//          otherwise a turnaround. The monitor counts the bits.
//   CLEAN  no hart loses arbitration or clears its queue. Every hart counts
//          a violation exactly when the acknowledgement's first bit is 1
//          and it is not OK (up to the count's limit of 255), the same in
//          all three.
//   WITNESS the witness logs every byte the target stores on the same tick,
//          and every byte the host stores two ticks after it, and takes
//          nothing from its queue.
//   LIVE   a hart rests only in the states listed below.
//
// tb_swd_ind.v simulates this module with SWD_SIM defined: the free signals
// become inputs driven at random, and every assertion is checked once a
// tick.
`ifdef SWD_SIM
module swd_ind (input clk, input [10:0] HALF, input [5:0] start, input [31:0] unwritten,
                input valid_c, valid_t, input [7:0] data_c, data_t,
                input valid_w, input [7:0] data_w);
    parameter MINHALF = 7;

    `include "swd_rom.vh"
`else
module swd_ind (input clk);
    parameter MINHALF = 7;

    `include "swd_rom.vh"

    (* anyconst *) wire [10:0] HALF;
    (* anyconst *) wire [5:0]  start;
    (* anyconst *) wire [31:0] unwritten;
    (* anyseq *)   wire        valid_c, valid_t, valid_w;
    (* anyseq *)   wire [7:0]  data_c, data_t, data_w;
`endif

    reg [1:0] step = 0;
    wire por = step == 0;
    wire rst = step < 2;
    always @(posedge clk) if (rst) step <= step + 1'b1;

    wire [7:0]  oe_c, ov_c, oe_t, ov_t, oe_w, ov_w;
    wire [7:0]  count_c, count_t, count_w, rx_c, rx_t, rx_w, pin_c, pin_t, pin_w;
    wire [7:0]  s1_c, s1_t, s1_w, tx_c, tx_t, tx_w, viol_c, viol_t, viol_w;
    wire [7:0]  vout_c, vout_t, vout_w, pdata_c, pdata_t, pdata_w, armed_c, armed_t, armed_w;
    wire [87:0] code_c, code_t, code_w;
    wire [111:0] cfg_c, cfg_t, cfg_w;
    wire [47:0] cset_c, cset_t, cset_w;
    wire [10:0] cnt_c, cnt_t, cnt_w;
    wire [5:0]  pc_c, pc_t, pc_w;
    wire [3:0]  s_c, s_t, s_w, k_c, k_t, k_w, keep_c, keep_t, keep_w;
    wire [4:0]  partial_c, partial_t, partial_w;
    wire [11:0] now_c, now_t, now_w, edge_c, edge_t, edge_w;
    wire [1:0]  role_c, role_t, role_w;
    wire        last_c, last_t, last_w, val_c, val_t, val_w;
    wire        pop_c, pop_t, pop_w, clear_c, clear_t, clear_w, push_c, push_t, push_w;
    wire        seen_c, seen_t, seen_w, seen2_c, seen2_t, seen2_w, lost_c, lost_t, lost_w;

    // SWCLK: the host's drive, or the pull-up. SWDIO: open-drain.
    wire        dio_low = (oe_c[1] && !ov_c[1]) || (oe_t[1] && !ov_t[1]) || (oe_w[1] && !ov_w[1]);
    wire        sck = oe_c[0] ? ov_c[0] : 1'b1;
    wire [7:0]  bus = {6'h3F, !dio_low, sck};

    wire [5:0]  at_c = pc_c - start, at_t = pc_t - start, at_w = pc_w - start;
    wire [31:0] ins_c = swd_word(at_c, HALF, start, unwritten);
    wire [31:0] ins_t = swd_word(at_t, HALF, start, unwritten);
    wire [31:0] ins_w = swd_word(at_w, HALF, start, unwritten);

`define HART(name, role, valid, data) \
    janus_hart name (.clk(clk), .por(por), .rst(rst), .wire_in(bus), .oe(oe_``name), .ov(ov_``name), \
        .od_mask(8'h02), .base_role(role), .reset_pc(start), .addr_reg(8'd0), .pc(pc_``name), \
        .pc_sel(), .ins(ins_``name), .tx_valid(valid), .tx_ctl(2'd0), .tx_data(data), \
        .tx_pop(pop_``name), .tx_clear(clear_``name), .rx_push(push_``name), .seen_push(seen_``name), \
        .seen_push2(seen2_``name), .push_data(pdata_``name), .push_data2(), .violations(vout_``name), \
        .arb_lost(lost_``name), .cfg_we(1'b0), .cfg_addr(3'd0), .cfg_data(16'd0), \
        .dbg_s(s_``name), .dbg_count(count_``name), .dbg_rx(rx_``name), .dbg_last(last_``name), \
        .dbg_now(now_``name), .dbg_edge(edge_``name), .dbg_dwell(), .dbg_k(k_``name), \
        .dbg_partial(partial_``name), .dbg_role(role_``name), .dbg_src(), .dbg_mine(), \
        .dbg_val(val_``name), .dbg_pin(pin_``name), .dbg_s1(s1_``name), .dbg_armed(armed_``name), \
        .dbg_code(code_``name), .dbg_inserted(), .dbg_stuff_bit(), .dbg_width(), \
        .dbg_viol(viol_``name), .dbg_tx(tx_``name), .dbg_cfg(cfg_``name), .dbg_cset(cset_``name), \
        .dbg_cnt(cnt_``name), .dbg_rx1(), .dbg_prev(), .dbg_keep(keep_``name), .dbg_clean());
    `HART(c, 2'd0, valid_c, data_c)
    `HART(t, 2'd1, valid_t, data_t)
    `HART(w, 2'd3, valid_w, data_w)
`undef HART

    localparam S_BOOT = 4'd0, S_EXEC = 4'd1, S_CLAIM = 4'd2, S_ENTER = 4'd8, S_GAP = 4'd9,
               S_TOP = 4'd10, S_AW = 4'd11, S_AS = 4'd12, S_BW = 4'd13, S_BS = 4'd14;

    // The host's state one and two ticks ago.
    reg [5:0]  h1_at = 0, h2_at = 0;
    reg [3:0]  h1_s = 0, h2_s = 0, h1_k = 0, h2_k = 0;
    reg [7:0]  h1_rx = 0, h2_rx = 0, h1_count = 0, h2_count = 0, h1_viol = 0, h2_viol = 0;
    reg        h1_last = 0, h2_last = 0, h1_push = 0, h2_push = 0;
    reg [10:0] h1_cnt = 0, h2_cnt = 0;
    reg        h1_rst = 1, h2_rst = 1;
    always @(posedge clk) begin
        {h2_at, h2_s, h2_k, h2_rx, h2_count, h2_viol, h2_last, h2_push, h2_cnt, h2_rst} <=
            {h1_at, h1_s, h1_k, h1_rx, h1_count, h1_viol, h1_last, h1_push, h1_cnt, h1_rst};
        {h1_at, h1_s, h1_k, h1_rx, h1_count, h1_viol, h1_last, h1_push, h1_cnt, h1_rst} <=
            {at_c, s_c, k_c, rx_c, count_c, viol_c, last_c, push_c, cnt_c, rst};
    end

    // The wires one and two ticks ago.
    reg [7:0]  b1 = 8'hFF, b2 = 8'hFF;
    always @(posedge clk) begin
        b1 <= bus;
        b2 <= b1;
    end

    // A byte from idle: the host leaves its claim and counts to its first
    // falling edge while the target still waits in its claim to see it, and
    // the target then catches up in the two ticks after it does.
    wire        start_wait = (h2_at == PC_LOADREQ || h2_at == PC_REQ) && h2_s == S_EXEC
                             || h2_at == PC_REQ && h2_s == S_AW && h2_k == 0;
    wire        catch1 = h2_at == PC_REQ && h2_s == S_BW && h2_k == 0 && h2_cnt == HALF - 11'd2;
    wire        catch2 = h2_at == PC_REQ && h2_s == S_BW && h2_k == 0 && h2_cnt == HALF - 11'd3;
    // From reset the two run side by side, until the target first catches up
    // with a byte; from then on it is two ticks behind.
    reg         lag2 = 0;
    always @(posedge clk) if (!rst && !h2_rst && catch2) lag2 <= 1'b1;
    wire        c_set_up = at_c == PC_CLK || at_c == PC_OWNER || at_c == PC_CPOL
                           || at_c == PC_CPHA || at_c == PC_IDLE;

    // The queues as the harts see them: each head one tick ago.
    reg        vq_c = 0, vq_t = 0;
    reg [7:0]  dq_c = 0, dq_t = 0;
    always @(posedge clk) begin
        vq_c <= valid_c;
        vq_t <= valid_t;
        dq_c <= data_c;
        dq_t <= data_t;
    end

    // What `nak0` leaves in the coder: width 1, starting at all ones (CRC 1).
    localparam [87:0] CODE_W = (88'd1 << 51) | (88'd1 << 25) | (88'd1 << 8);

    // Who owns each clocked bit: the host the request and the write's data,
    // the target the rest.
    function automatic host_owns(input [5:0] at);
        host_owns = at == PC_REQ || at == PC_WBITS || at == PC_WPAR;
    endfunction

    // How many bits of its byte each side has put out, by where it is in the
    // program: `after` once it has acted on the bit's falling edge. Where
    // two paths meet, either count can hold.
    function automatic [8:0] c_counts(input [5:0] at, input [3:0] s, input [3:0] k);
        reg after;
        begin
            after = s == S_BW || s == S_GAP;
            if (at == PC_REQ || at == PC_WBITS)
                c_counts = 9'd1 << (s == S_EXEC ? 4'd0 : k + after);
            else if (at == PC_WPAR) c_counts = 9'd1 << after;
            else if (at == PC_WPSTORE || at == PC_WJUMP) c_counts = 9'd1 << 1;
            else if (at == PC_IDLE || at == PC_LOADREQ) c_counts = 9'b1_0000_0011;
            else if (at < PC_IDLE) c_counts = 9'd1;                 // the set-up: nothing sent yet
            else c_counts = 9'd1 << 8;
        end
    endfunction
    function automatic [8:0] t_counts(input [5:0] at, input [3:0] s, input [3:0] k);
        reg after;
        begin
            after = s == S_BS || s == S_GAP;
            case (at)
                PC_TA:      t_counts = 9'd1 << after;
                PC_ACK0:    t_counts = 9'd1 << (1 + after);
                PC_BRACK0:  t_counts = 9'd1 << 2;
                PC_ACK1:    t_counts = 9'd1 << (2 + after);
                PC_BRACK1:  t_counts = 9'd1 << 3;
                PC_ACK2:    t_counts = 9'd1 << (3 + after);
                PC_NAK1:    t_counts = 9'd1 << (3 + after);
                PC_NAK2:    t_counts = 9'd1 << (2 + after);
                PC_NAK2B:   t_counts = 9'd1 << (3 + after);
                PC_WRITE:   t_counts = 9'd1 << (4 + after);
                PC_RBYTE:   t_counts = 9'd1 << (s == S_EXEC ? 4'd0 : k + after);
                PC_RSTORE, PC_RLOOP, PC_RPLOAD: t_counts = 9'd1 << 8;
                PC_READ:    t_counts = 9'b1_0001_0000;              // 4 after the request, 8 after a byte
                PC_RPAR:    t_counts = 9'd1 << after;
                PC_RPSTORE, PC_RJUMP: t_counts = 9'd1 << 1;
                PC_TURN:    t_counts = 9'b0_0001_0010 << after;      // after a read, or the acknowledgement
                PC_TJUMP:   t_counts = 9'b0_0010_0100;
                PC_CNTWRITE, PC_WBYTE, PC_WBITS, PC_WSTORE, PC_WLOOP, PC_WPLOAD, PC_WPAR,
                PC_WPSTORE, PC_WJUMP: t_counts = 9'd1 << 5;
                PC_BRACK2, PC_STOREACK, PC_BRRNW, PC_CNTREAD, PC_NAK0, PC_BRBAD, PC_ACK:
                            t_counts = 9'd1 << 4;
                default:    t_counts = 9'b0_0010_0101;              // set-up and requests: 0, 2 or 5
            endcase
        end
    endfunction

    wire [8:0] c_may = c_counts(at_c, s_c, k_c), t_may = t_counts(at_t, s_t, k_t);

    // The target's state one tick ago.
    reg [5:0]  t1_at = 0;
    reg [3:0]  t1_s = 0;
    reg        t1_rst = 1;
    always @(posedge clk) {t1_at, t1_s, t1_rst} <= {at_t, s_t, rst};

    // The bytes each side is sending, and how many of their bits it has put
    // out: what it took from its queue (FF from an empty one) at each load.
    // An event is seen on the tick its result shows, so each count here is
    // the count before this tick's event; the `_now` values include it.
    wire       c_load = !h1_rst && h1_s == S_EXEC
                        && (h1_at == PC_LOADREQ || h1_at == PC_WBYTE || h1_at == PC_WPLOAD);
    wire       t_load = !t1_rst && t1_s == S_EXEC
                        && (t1_at == PC_LOADACK || t1_at == PC_READ || t1_at == PC_RPLOAD);
    wire [7:0] c_took = vq_c ? dq_c : 8'hFF;
    wire [7:0] t_took = vq_t ? dq_t : 8'hFF;
    // A hart puts a bit out as it acts on the falling edge: the host on the
    // tick it drives it, the target on the tick it sees it.
    wire       c_fell = !rst && s_c == S_BW && cnt_c == HALF - 11'd2;
    wire       t_fell = !t1_rst && s_t == S_BS && t1_s == S_AS;
    reg  [7:0] cb = 0, tb = 0;       // the byte in hand
    reg  [3:0] cn = 0, tn = 0;       // its bits put out
    reg        cbit = 1, tbit = 1;   // the last bit put out
    wire [7:0] cb_now = c_load ? c_took : cb;
    wire [7:0] tb_now = t_load ? t_took : tb;
    wire       c_puts = c_fell && host_owns(at_c);
    wire       t_puts = t_fell && !host_owns(at_t);
    wire [3:0] cn_now = c_load ? 4'd0 : cn + c_puts;
    wire [3:0] tn_now = t_load ? 4'd0 : tn + t_puts;
    wire       cbit_now = c_puts ? cb[cn] : cbit;
    wire       tbit_now = t_puts ? tb[tn] : tbit;
    always @(posedge clk) begin
        if (rst) begin
            {cb, tb, cn, tn, cbit, tbit} <= {8'd0, 8'd0, 4'd0, 4'd0, 2'b11};
        end else begin
            {cb, tb, cn, tn, cbit, tbit} <= {cb_now, tb_now, cn_now, tn_now, cbit_now, tbit_now};
        end
    end

    // The host's stores, one and two ticks ago, for the witness's log.
    reg [7:0]  h1_pdata = 0, h2_pdata = 0;
    always @(posedge clk) {h2_pdata, h1_pdata} <= {h1_pdata, pdata_c};

    // DECIDE: the request's RnW bit, and whether the host counted a
    // violation for this acknowledgement.
    wire       c_at = !rst && s_c == S_EXEC;   // the host is about to run the instruction at at_c
    reg        g_rnw = 0, g_bad = 0;
    always @(posedge clk) begin
        if (rst) {g_rnw, g_bad} <= 2'b00;
        else begin
            if (c_at && at_c == PC_CNTRNW) g_rnw <= rx_c[2];
            if (c_at && at_c == PC_LOADACK) g_bad <= 1'b0;
            if (c_at && at_c == PC_BRBAD) g_bad <= 1'b1;
        end
    end

    // FRAME: bits read since the host accepted the request, and whether this
    // transaction is a read with an OK acknowledgement.
    reg  [5:0] m_n = 0;
    reg        g_rd = 0;
    wire       c_sampled = !rst && s_c == S_GAP && h1_s == S_BW;
    always @(posedge clk) begin
        if (rst) {m_n, g_rd} <= 0;
        else begin
            if (c_at && at_c == PC_CNTRNW) {m_n, g_rd} <= 0;
            else if (c_sampled) m_n <= m_n + 1'b1;
            if (c_at && at_c == PC_CNTREAD) g_rd <= 1'b1;
        end
    end
    // How many bits a transaction has read at each instruction: a turnaround
    // and 3 acknowledgement bits; then on a read 32 data bits, the parity
    // bit and a turnaround, on a write a turnaround, 32 data bits and the
    // parity bit, and otherwise a turnaround. `count` is the loop's bytes to go.
    function automatic [5:0] frame_bits(input [5:0] at, input [3:0] s, input [3:0] k,
                                        input [7:0] count, input rd);
        reg [5:0] got;   // the bit under way has been read
        reg [3:0] kk;    // bits of the byte read before it (none before it starts)
        begin
            got = s == S_GAP ? 6'd1 : 6'd0;
            kk = s == S_EXEC ? 4'd0 : k;
            case (at)
                PC_LOADACK: frame_bits = 6'd0;
                PC_TA:      frame_bits = got;
                PC_ACK0:    frame_bits = 6'd1 + got;
                PC_BRACK0, PC_NAK2: frame_bits = 6'd2 + (at == PC_NAK2 ? got : 6'd0);
                PC_ACK1:    frame_bits = 6'd2 + got;
                PC_BRACK1, PC_NAK1, PC_NAK2B: frame_bits = 6'd3 + (at == PC_BRACK1 ? 6'd0 : got);
                PC_ACK2:    frame_bits = 6'd3 + got;
                PC_WRITE:   frame_bits = 6'd4 + got;
                PC_READ:    frame_bits = 6'd4 + {count[2:0] == 0 ? 3'd0 : 3'd4 - count[2:0], 3'd0};
                PC_RBYTE:   frame_bits = 6'd4 + {3'd4 - count[2:0], 3'd0} + kk + got;
                PC_RSTORE, PC_RLOOP: frame_bits = 6'd4 + {3'd5 - count[2:0], 3'd0};
                PC_RPLOAD:  frame_bits = 6'd36;
                PC_RPAR:    frame_bits = 6'd36 + got;
                PC_RPSTORE, PC_RJUMP: frame_bits = 6'd37;
                PC_CNTWRITE: frame_bits = 6'd5;
                PC_WBYTE:   frame_bits = 6'd5 + {3'd4 - count[2:0], 3'd0};
                PC_WBITS:   frame_bits = 6'd5 + {3'd4 - count[2:0], 3'd0} + kk + got;
                PC_WSTORE, PC_WLOOP: frame_bits = 6'd5 + {3'd5 - count[2:0], 3'd0};
                PC_WPLOAD:  frame_bits = 6'd37;
                PC_WPAR:    frame_bits = 6'd37 + got;
                PC_WPSTORE, PC_WJUMP: frame_bits = 6'd38;
                PC_TURN:    frame_bits = (rd ? 6'd37 : 6'd4) + got;
                PC_TJUMP:   frame_bits = rd ? 6'd38 : 6'd5;
                default:    frame_bits = 6'd4;   // the acknowledgement's 3 bits are in
            endcase
        end
    endfunction
    wire       in_frame = at_c >= PC_LOADACK && at_c <= PC_TJUMP;
    wire [5:0] m_now = m_n + c_sampled;   // including a bit read this tick

    // The monitor: SWD as the specification has it, seen on the wires. A
    // bit is read as SWCLK rises; SWDIO holds from the tick before the rise
    // to the tick after it.
    wire       m_rise = b1[0] == 1'b0 && bus[0] == 1'b1;
    reg        m_rose = 0;
    always @(posedge clk) m_rose <= !rst && m_rise;

`ifdef SWD_SIM
    always @(negedge clk) begin                  // once a tick, with everything settled
`else
    always @* begin
`endif
        assume (HALF >= MINHALF);
        assume (start <= MAX_START);

        assert (step <= 2'd2);
        if (!rst) begin
            // CLEAN
            assert (!lost_c && !lost_t && !lost_w && !clear_c && !clear_t && !clear_w);
            // Only the host drives SWCLK; the witness drives nothing.
            assert (!oe_t[0] && !oe_w[0] && oe_w == 0 && oe_c[7:2] == 0 && oe_t[7:2] == 0);
            assert (!pop_w && !push_w && role_c == 2'd0 && role_t == 2'd1 && role_w == 2'd3);

            // Every hart's synchroniser holds the wires of the last two ticks.
            assert (s1_c == b1 && s1_t == b1 && s1_w == b1);
            if (!h1_rst) assert (pin_c == b2 && pin_t == b2 && pin_w == b2);

            // PATH: the witness is where the target is, in every state.
            assert (at_w == at_t && s_w == s_t && k_w == k_t && rx_w == rx_t && last_w == last_t);
            assert (count_w == count_t && viol_w == viol_t && cnt_w == cnt_t && armed_w == armed_t);
            assert (partial_w == partial_t && cfg_w == cfg_t && cset_w == cset_t && code_w == code_t);
            assert (now_w == now_t && edge_w == edge_t);
            // The target is where the host was two ticks before: the host's
            // counts to its clock edges are the target's waits to see them.
            if (!lag2) begin
                // Side by side through the set-up, then the target waits in its
                // claim for the first byte's falling edge and catches up.
                if (c_set_up) assert (at_t == at_c && s_t == s_c && k_t == k_c);
                else if (!h2_rst && catch1) assert (at_t == PC_LOADREQ && s_t == S_EXEC);
                else if (!h2_rst && catch2) assert (at_t == PC_REQ && s_t == S_EXEC);
                else assert (at_t == PC_IDLE && s_t == S_CLAIM);
                assert (rx_t == rx_c && last_t == last_c && count_t == count_c && viol_t == viol_c);
                assert (!h2_rst || c_set_up);
                // The host is still in its set-up or its first byte's first
                // bit, before the target has caught up.
                assert (c_set_up || at_c == PC_LOADREQ && s_c == S_EXEC
                        || at_c == PC_REQ && k_c == 0 && (s_c == S_EXEC || s_c == S_AW
                                                         || s_c == S_BW && cnt_c >= HALF - 11'd5));
                assert (k_t == 0 && k_c == 0 && rx_c == 0 && count_c == 0 && viol_c == 0);
            end else if (!h2_rst) begin
                if (start_wait) assert (at_t == PC_IDLE && s_t == S_CLAIM);
                else if (catch1) assert (at_t == PC_LOADREQ && s_t == S_EXEC);
                else if (catch2) assert (at_t == PC_REQ && s_t == S_EXEC);
                else begin
                    assert (at_t == h2_at && k_t == h2_k);
                    assert (s_t == (h2_s == S_AW ? S_AS : h2_s == S_BW ? S_BS : h2_s));
                end
                if (!catch1 && !catch2) assert (rx_t == h2_rx && last_t == h2_last && count_t == h2_count);
                assert (viol_t == h2_viol);
            end

            // BITS: each side's shift register holds the rest of its byte,
            // and what it drives is the bit it put out last, the host only in
            // its own bits; the target lets go in the host's.
            assert (cn_now <= 4'd8 && tn_now <= 4'd8);
            assert (c_may[cn_now] && t_may[tn_now]);
            assert (tx_c == cb_now >> cn_now && tx_t == tb_now >> tn_now);
            if (cn_now != 0) assert (cbit_now == cb_now[cn_now - 4'd1]);
            if (tn_now != 0) assert (tbit_now == tb_now[tn_now - 4'd1]);
            // A clocked bit counts no further than its own width.
            if (s_c == S_AW || s_c == S_BW || s_c == S_GAP)
                assert (k_c <= (at_c == PC_REQ || at_c == PC_RBYTE || at_c == PC_WBITS ? 4'd7 : 4'd0));
            if (s_t == S_AS || s_t == S_BS || s_t == S_GAP)
                assert (k_t <= (at_t == PC_REQ || at_t == PC_RBYTE || at_t == PC_WBITS ? 4'd7 : 4'd0));
            // After acting on a falling edge, the owner drives its bit and the
            // other lets go.
            if (s_c == S_BW || s_c == S_GAP) assert (oe_c[1] == host_owns(at_c));
            if (s_t == S_BS || s_t == S_GAP) assert (oe_t[1] == !host_owns(at_t));
            // From four ticks after the host's falling edge (six for a byte's
            // first bit, which the target is late to), SWDIO shows the owner's
            // bit, until the next falling edge.
            if (s_c == S_BW && cnt_c <= HALF - (at_c == PC_REQ && k_c == 0 ? 11'd6 : 11'd4))
                assert (bus[1] == (host_owns(at_c) ? cbit_now : tbit_now));
            if (s_c == S_BW && cnt_c <= HALF - (at_c == PC_REQ && k_c == 0 ? 11'd7 : 11'd5))
                assert (b1[1] == (host_owns(at_c) ? cbit_now : tbit_now));
            if (oe_c[1]) assert (ov_c[1] == cbit_now);
            if (oe_t[1]) assert (ov_t[1] == tbit_now);
            if (c_fell && !host_owns(at_c)) assert (!oe_c[1]);
            if (t_fell && host_owns(at_t)) assert (!oe_t[1]);
            // Each hart pops its queue exactly when it loads from it.
            assert (pop_c == (c_load && vq_c) && pop_t == (t_load && vq_t));
            // The host reads each bit as the owner sent it.
            if (!rst && s_c == S_GAP && h1_s == S_BW)
                assert (rx_c[7] == (host_owns(at_c) ? cbit : tbit));

            // WIRE: SWDIO holds across each rise of SWCLK, at the bit the
            // owner put out, the host's or the target's.
            if (m_rise) assert (bus[1] == b1[1] && bus[1] == (host_owns(at_c) ? cbit_now : tbit_now));
            if (m_rose) assert (bus[1] == b1[1]);

            // DECIDE. A byte is a request exactly when its start bit is 1 and
            // its stop bit 0 (bits 0 and 6, least significant first).
            if (c_at && at_c == PC_CNTRNW) assert (rx_c[0] && !rx_c[6]);
            if (c_at && at_c == PC_IDLE && (h1_at == PC_BRSTART || h1_at == PC_BRSTOP))
                assert (!(rx_c[0] && !rx_c[6]));
            // The acknowledgement, first bit in bit 5: OK (1, 0, 0) goes on to
            // the data phase, read when RnW was 1; anything else ends it, and
            // counts a violation when its first bit is 1.
            if (c_at && at_c == PC_STOREACK) assert (rx_c[7:5] == 3'b001);
            if (c_at && at_c == PC_ACK) assert (rx_c[7:5] != 3'b001 && g_bad == rx_c[5]);
            if (c_at && at_c == PC_CNTREAD) assert (g_rnw);
            if (c_at && at_c == PC_WRITE && h1_at == PC_BRRNW) assert (!g_rnw);
            // How the host knows: RnW waits in its counter, and each bit of
            // the acknowledgement, once read, stays in its receive register
            // (the newest in bit 7) along each path through the branches.
            assert (last_c == rx_c[7]);
            if (at_c >= PC_LOADACK && at_c <= PC_BRRNW || at_c >= PC_NAK1 && at_c <= PC_ACK)
                assert (count_c == {5'd0, g_rnw, 2'd0});
            if (at_c > PC_LOADACK && at_c <= PC_BRACK2 || at_c >= PC_NAK1 && at_c <= PC_NAK0
                    || at_c == PC_BRBAD && s_c == S_EXEC || at_c == PC_NAK2 || at_c == PC_NAK2B)
                assert (!g_bad);
            if (at_c == PC_ACK1) assert (s_c == S_GAP ? rx_c[6] : rx_c[7]);
            if (at_c == PC_BRACK1) assert (rx_c[6]);
            if (at_c == PC_ACK2) assert (s_c == S_GAP ? !rx_c[6] && rx_c[5] : !rx_c[7] && rx_c[6]);
            if (at_c == PC_BRACK2) assert (!rx_c[6] && rx_c[5]);
            if (at_c == PC_STOREACK || at_c == PC_BRRNW) assert (rx_c[7:5] == 3'b001);
            if (at_c == PC_NAK1) assert (s_c == S_GAP ? rx_c[6] && rx_c[5] : rx_c[7] && rx_c[6]);
            if (at_c == PC_NAK0 || at_c == PC_BRBAD) assert (rx_c[5] && rx_c[7:6] != 2'b00);
            if (at_c == PC_NAK2) assert (s_c == S_GAP ? !rx_c[6] : !rx_c[7]);
            if (at_c == PC_NAK2B) assert (s_c == S_GAP ? !rx_c[5] : !rx_c[6]);
            // FRAME: the bits read so far in the transaction, everywhere in it;
            // so a read ends after 37 and 38 bits, a write after 38, and a
            // WAIT, FAULT or no answer after 5.
            if (in_frame) assert (m_now == frame_bits(at_c, s_c, k_c, count_c, g_rd));
            if (c_at && at_c == PC_RJUMP) assert (m_n == 6'd37);
            if (c_at && at_c == PC_WJUMP) assert (m_n == 6'd38);
            if (c_at && at_c == PC_TJUMP) assert (m_n == (g_rd ? 6'd38 : 6'd5));
            // The data loops count 4 bytes down to 0, and only a read with an
            // OK acknowledgement reaches them.
            if (at_c >= PC_READ && at_c <= PC_RLOOP || at_c >= PC_WBYTE && at_c <= PC_WLOOP)
                assert (count_c >= 1 && count_c <= 4);
            if (at_c >= PC_RPLOAD && at_c <= PC_RJUMP || at_c >= PC_WPLOAD && at_c <= PC_WJUMP)
                assert (count_c == 0);
            if (at_c >= PC_READ && at_c <= PC_RJUMP) assert (g_rd);
            if (at_c >= PC_LOADACK && at_c <= PC_CNTREAD || at_c >= PC_WRITE && at_c <= PC_ACK)
                assert (!g_rd);
            if (at_c == PC_TURN || at_c == PC_TJUMP) assert (count_c == (g_rd ? 8'd0 : {5'd0, g_rnw, 2'd0}));
            // CLEAN: the host's violations rise only there.
            assert (viol_c == h1_viol + (!h1_rst && h1_at == PC_BRBAD && h1_s == S_EXEC
                                         && h1_viol != 8'hFF));
            assert (vout_c == viol_c && vout_t == viol_t && vout_w == viol_w);

            // WITNESS: it logs what the host stores, two ticks later, and what
            // the target stores, on the same tick.
            assert (!seen_c && !seen_t && !seen2_c && !seen2_t && !seen2_w && !push_w);
            assert (push_c == (!h1_rst && h1_s == S_EXEC && (h1_at == PC_STOREACK
                    || h1_at == PC_RSTORE || h1_at == PC_RPSTORE || h1_at == PC_ACK)));
            assert (push_t == (!t1_rst && t1_s == S_EXEC && (t1_at == PC_WSTORE || t1_at == PC_WPSTORE)));
            if (!h2_rst) assert (seen_w == (h2_push || push_t));
            if (push_t) assert (pdata_w == pdata_t);
            else if (seen_w) assert (pdata_w == h2_pdata);

            // LIVE: the states a hart rests in, and where.
            assert (s_c == S_BOOT || s_c == S_EXEC || s_c == S_CLAIM
                    || s_c == S_AW || s_c == S_BW || s_c == S_GAP);
            assert (s_t == S_BOOT || s_t == S_EXEC || s_t == S_CLAIM
                    || s_t == S_AS || s_t == S_BS || s_t == S_GAP);
            if (s_c == S_BOOT) assert (at_c == PC_CLK);
            if (s_t == S_BOOT) assert (at_t == PC_CLK);
            if (s_c == S_CLAIM) assert (at_c == PC_IDLE);
            if (s_t == S_CLAIM) assert (at_t == PC_IDLE);
            if (s_c == S_AW || s_c == S_BW || s_c == S_GAP) assert (is_clocked(at_c));
            if (s_t == S_AS || s_t == S_BS || s_t == S_GAP) assert (is_clocked(at_t));
            assert (at_c < PROG_LEN && at_t < PROG_LEN);

            // Fixed for the whole run: no traps, no prescaler, no keep. The
            // set-up writes only the clock's polarity and phase (its pin and
            // owner are the reset values, 0), and `nak0` the CRC width and
            // start, which nothing else reads.
            assert (cfg_c == 0 && cfg_t == 0);
            assert (cset_c == {1'b0, 2'd0, 2'd3, 6'd0, 8'd0, 8'd0, 1'b0, 6'd0, 3'd0, 2'd0, 2'd0,
                               at_c > PC_CPOL, at_c > PC_CPHA, 1'b0, 2'd0, 2'd0});
            assert (cset_t == {1'b0, 2'd0, 2'd3, 6'd0, 8'd0, 8'd0, 1'b0, 6'd0, 3'd0, 2'd0, 2'd0,
                               at_t > PC_CPOL, at_t > PC_CPHA, 1'b0, 2'd0, 2'd0});
            assert (code_c == 0 || code_c == CODE_W);
            assert (code_t == 0 || code_t == CODE_W);
            assert (keep_c == 0 && keep_t == 0 && keep_w == 0 && tx_w == 0);
            assert (partial_c == {4'd0, (s_c == S_AW || s_c == S_BW || s_c == S_GAP) && k_c != 0});
            assert (partial_t == {4'd0, (s_t == S_AS || s_t == S_BS || s_t == S_GAP) && k_t != 0});
            // Time: every hart counts every tick; a clocked bit keeps no edge.
            assert (now_t == now_c && edge_c == now_c && edge_t == now_t);
            // The host counts to each clock edge from HALF - 2.
            if (s_c == S_AW || s_c == S_BW) assert (cnt_c <= HALF - 11'd2);
            // The clock: undriven until the host's first falling edge, then
            // low exactly while the host counts to the rising edge.
            if (oe_c[0]) assert (ov_c[0] == (s_c != S_BW));
            else assert (!lag2 && (c_set_up || at_c == PC_LOADREQ || at_c == PC_REQ && k_c == 0
                                   && (s_c == S_EXEC || s_c == S_AW)));
            if (s_c == S_BW) assert (oe_c[0]);
        end
    end
endmodule
