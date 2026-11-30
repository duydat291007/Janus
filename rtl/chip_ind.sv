// Unbounded proof by k-induction of the chip around the harts: the SPI host
// port, the program memory, the hart registers, both queues, the pin rotation
// and the chip's outputs, on the real src/janus_chip.v.
//
// The six protocol proofs show what the harts do with their pins and queues.
// This one shows the rest of the chip delivers what the datasheet says, for
// any hart behaviour: each janus_hart is replaced by rtl/hart_free.v, whose
// outputs are free on every tick. The one thing it keeps is the real hart's
// pc_sel, which is always 1 << pc (janus_hart.v sets both from the same
// register).
//
// The chip is the copy rtl/gen_chip_taps.py writes: src/janus_chip.v with
// output ports added that carry internal signals out (Yosys has no
// hierarchical references), every line of the source kept.
//
// A textbook monitor watches the host's three pins. It reads them through two
// flops, as any receiver clocked by clk must, so it sees each SCK rise on the
// same tick as the chip. It knows only SPI mode 0 and the frame formats in
// the header of src/janus_chip.v, and from those it predicts what each
// frame must do and what the chip must send back.
//
// Free, so the result holds for every choice:
//   the host's pins SCK, MOSI and CS, within the rules below; ui_in[7:3],
//   uio_in and ena on every tick; when reset comes, within the rules below;
//   all of both harts' outputs on every tick;
//   W   the program word watched, any of the 64
//   U   the hart whose registers and queues are watched, either
//   which entry of each of U's queues is followed through it (t_pick, r_pick)
//
// Assumed, the host's rules from the datasheet:
//   - SCK holds each level 4 ticks at least: it runs at clk/8 or slower;
//   - MOSI and CS change only while SCK is low, never on the tick it rises;
//   - the chip leaves reset at the start, and is reset again only while CS
//     has been high 3 ticks; CS falls 8 ticks after reset at the soonest.
// Of the harts, only that pc_sel is the one-hot of pc, as hart_free.v builds
// it; hart_seams.sv proves that of the real hart.
//
// Claims (W and U free, so for every word and both harts):
//   PROG   a program word changes only through a 10 frame addressed to it, on
//          the second tick after its last byte, and then holds d3 d2 d1 d0.
//          The address is taken modulo 64.
//   REGS   a 2h frame for register 6-10 sets hart h's role, address,
//          open-drain mask, rotation or start address from its low byte, and
//          for 0-5 and 11 hands the hart one configuration write, register 11
//          as 6, of the whole 16 bits, on the tick its last byte ends. No
//          other frame changes them, and 12-15 do nothing.
//   CTRL   a 30 frame sets run 0, run 1 and loopback; nothing else does. A
//          stopped hart is held in reset.
//   TX     a 4h frame queues {ctl, data} for hart h, unless the queue is full
//          and the hart does not pop that tick, or the hart clears it that
//          tick. The hart sees the queue as a 16-entry FIFO: entries in order,
//          tx_valid when one is waiting, its pops and clears taking effect on
//          the tick it makes them.
//   RX     every byte hart h hands over enters its receive queue in order,
//          one a tick, oldest first. The second lane's byte waits a tick, and
//          so does a main-lane byte that finds a byte waiting; a second-lane
//          byte that comes with it has no room and is lost. A full queue or a
//          lost byte sets the sticky overflow flag. A 5h frame reads the queue:
//          each byte after the first returns the next entry, or 0 if there is
//          none, and an entry leaves the queue only when it has been sent.
//   READ   each byte after the first of a 6h frame returns hart h's violation
//          count and then its flags {0, 0, overflow, arbitration lost, tx
//          full, tx empty, rx full, rx empty}; of a 7h frame, its pc and then
//          {role, 00, state} and the program word at its pc, all taken on the
//          tick the first byte ends; of any other frame, 0. MISO holds each
//          bit across the host's SCK rise.
//   PINS   hart pin i is chip pin i + rotation, modulo 8, both ways: a pin is
//          pulled low when a hart drives it 0, driven high when a hart drives
//          it 1 and its open-drain bit is clear, and released otherwise.
//          With loopback the harts read what they drive, else uio_in. Each
//          hart fetches the program word at its pc.
//   OUT    uo_out is {0, 0, run 1, run 0, either hart lost arbitration, either
//          counted a violation, either has received data waiting, MISO}.
//
// The monitor's frame registers, the queues' pointers and memories and the
// host port's registers are tied to the monitor and the ghosts by further
// assertions, which make the claims provable by induction.
//
// tb_chip_ind.v simulates this same module with CHIP_SIM defined: the free
// signals become inputs driven at random, the harts' outputs random too, and
// every assertion is checked once a tick.
`ifdef CHIP_SIM
module chip_ind (input clk, input sck, input mosi, input cs, input rst_n, input ena,
                 input [7:0] uio_in, input [4:0] ui_hi, input [5:0] W, input U,
                 input t_pick, input r_pick);
`define CHECK always @(negedge clk)
`else
module chip_ind (input clk);
    (* anyseq *)   wire       sck, mosi, cs, rst_n, ena, t_pick, r_pick;
    (* anyseq *)   wire [7:0] uio_in;
    (* anyseq *)   wire [4:0] ui_hi;
    (* anyconst *) wire [5:0] W;
    (* anyconst *) wire       U;
`define CHECK always @*
`endif
    `include "chip_taps.vh"

    wire [7:0] uo_out, uio_out, uio_oe;
    wire [T_UNIT_W - 1:0] tap0, tap1;
    wire [2047:0] words;
    wire [2:0] tap_run;
    wire [T_TOP_W - 1:0] tt;
    tt_um_duydat291007_janus chip (
        .tap0(tap0), .tap1(tap1), .tap_words(words), .tap_run(tap_run), .tap_top(tt),
        .ui_in({ui_hi, cs, mosi, sck}), .uo_out(uo_out), .uio_in(uio_in), .uio_out(uio_out),
        .uio_oe(uio_oe), .ena(ena), .clk(clk), .rst_n(rst_n));
    wire por = !rst_n;

    // Hart U's side of the chip, and the hart a frame names.
    wire [T_UNIT_W - 1:0] tu = U ? tap1 : tap0;

    // ------------------------------------------------------------------
    // The host's pins, as they were on the last ticks. Pure delays, so the
    // monitor sees the pins two ticks late, as the chip does.
    reg [8:1] sh = 0;              // SCK
    reg [3:1] mh = 0, ch = 3'b111; // MOSI, CS
    reg [1:0] mo = 0;              // MISO: mo[1] is uo_out[0] two ticks ago
    reg [3:0] since_por = 0;       // ticks since reset ended, up to 15
    reg       f_past = 0;
    always @(posedge clk) begin
        sh <= {sh[7:1], sck};
        mh <= {mh[2:1], mosi};
        ch <= {ch[2:1], cs};
        mo <= {mo[0], uo_out[0]};
        since_por <= por ? 4'd0 : (since_por == 4'd15 ? 4'd15 : since_por + 1'b1);
        f_past <= 1'b1;
    end

    `CHECK begin
        if (!f_past) assume (por);
        if (sck != sh[1]) assume (sh[1] == sh[2] && sh[2] == sh[3] && sh[3] == sh[4]);
        if (sck) assume (mosi == mh[1] && cs == ch[1]);
        if (por) assume (cs && ch[1] && ch[2]);
        if (!cs) assume (since_por >= 4'd8 && !por);
    end

    // ------------------------------------------------------------------
    // The monitor: an SPI mode 0 receiver, most significant bit first.
    wire v_sck = sh[2], v_prev = sh[3], v_mosi = mh[2];
    wire m_sel = !ch[2];
    wire rise = m_sel && v_sck && !v_prev;
    wire fall = m_sel && !v_sck && v_prev;

    reg [2:0] m_bits, m_k;         // bits of this byte so far; bytes of this frame, up to 7
    reg [7:0] m_sh;                // the last eight bits
    reg [7:0] m_cmd, m_b1, m_b2, m_b3, m_b4;   // bytes 0-4 of the frame
    wire [7:0] m_v = {m_sh[6:0], v_mosi};       // the byte that ends on this rise
    wire       E = rise && m_bits == 3'd7;
    wire [3:0] m_op = (m_k == 0) ? m_v[7:4] : m_cmd[7:4];
    wire       m_h = (m_k == 0) ? m_v[0] : m_cmd[0];

    // What the frames do, on the tick their last byte ends.
    wire ev_prog = E && m_k == 3'd5 && m_cmd[7:4] == 4'h1;
    wire ev_reg  = E && m_k == 3'd3 && m_cmd[7:4] == 4'h2;
    wire ev_ctrl = E && m_k == 3'd1 && m_cmd[7:4] == 4'h3;
    wire ev_push = E && m_k == 3'd2 && m_cmd[7:4] == 4'h4;
    wire ev_read = E && m_k != 3'd0 && m_cmd[7:4] == 4'h5;

    always @(posedge clk or posedge por) begin
        if (por) begin
            m_bits <= 0; m_k <= 0; m_sh <= 0;
            m_cmd <= 0; m_b1 <= 0; m_b2 <= 0; m_b3 <= 0; m_b4 <= 0;
        end else if (!m_sel) begin
            m_bits <= 0;
            m_k <= 0;
        end else if (rise) begin
            m_sh <= m_v;
            m_bits <= m_bits + 1'b1;
            if (E) begin
                if (m_k != 3'd7) m_k <= m_k + 1'b1;
                case (m_k)
                    3'd0: m_cmd <= m_v;
                    3'd1: m_b1 <= m_v;
                    3'd2: m_b2 <= m_v;
                    3'd3: m_b3 <= m_v;
                    3'd4: m_b4 <= m_v;
                    default: ;
                endcase
            end
        end
    end

    // ------------------------------------------------------------------
    // PROG: one program word, W, and what it must hold.
    reg        p0, p1;             // a program frame ended one, two ticks ago
    reg        gw_valid = 0;
    reg [31:0] gw;
    wire [31:0] m_word = {m_b2, m_b3, m_b4, m_sh};
    wire       w_now = p1 && m_b1[5:0] == W;
    always @(posedge clk or posedge por)
        if (por) {p0, p1} <= 2'b00;
        else {p0, p1} <= {ev_prog, p0};
    always @(posedge clk)
        if (w_now) begin
            gw <= m_word;
            gw_valid <= 1'b1;
        end

    // ------------------------------------------------------------------
    // CTRL and REGS: the run bits, and hart U's registers.
    reg       g_run0, g_run1, g_loop;
    reg [1:0] g_role;
    reg [7:0] g_addr, g_od;
    reg [2:0] g_rot;
    reg [5:0] g_start;
    wire      reg_u = ev_reg && m_cmd[0] == U;
    wire [3:0] m_reg = m_b1[3:0];
    always @(posedge clk or posedge por) begin
        if (por) begin
            {g_run0, g_run1, g_loop} <= 3'b000;
            g_role <= 0; g_addr <= 0; g_od <= 0; g_rot <= 0; g_start <= 0;
        end else begin
            if (ev_ctrl) {g_loop, g_run1, g_run0} <= m_v[2:0];
            if (reg_u)
                case (m_reg)
                    4'd6:  g_role <= m_v[1:0];
                    4'd7:  g_addr <= m_v;
                    4'd8:  g_od <= m_v;
                    4'd9:  g_rot <= m_v[2:0];
                    4'd10: g_start <= m_v[5:0];
                    default: ;
                endcase
        end
    end

    // ------------------------------------------------------------------
    // TX: hart U's transmit queue. The host pushes; the hart pops and clears.
    wire       u_tx_pop = tu[T_U_TX_POP], u_tx_clear = tu[T_U_TX_CLEAR];
    wire       tpush = ev_push && m_cmd[0] == U;
    wire [9:0] tdin = {m_b1[1:0], m_v};
    reg  [4:0] tc;                 // entries queued, 0 to 16
    reg        t_trk;              // following one entry
    reg  [3:0] t_pos;              // how many entries are ahead of it
    reg  [9:0] t_val;
    wire       t_pop = u_tx_pop && tc != 0;
    wire [4:0] tc_after = u_tx_clear ? 5'd0 : tc - t_pop;
    wire       t_take = tpush && !u_tx_clear && (tc != 5'd16 || u_tx_pop);
    wire       t_gone = u_tx_clear || (t_pop && t_pos == 0);
    wire [3:0] t_pos_after = t_pos - t_pop;
    always @(posedge clk or posedge por) begin
        if (por) begin
            tc <= 0; t_trk <= 0; t_pos <= 0; t_val <= 0;
        end else begin
            tc <= tc_after + t_take;
            if (t_trk) begin
                if (t_gone) t_trk <= 1'b0;
                else t_pos <= t_pos_after;
            end else if (t_take && t_pick) begin
                t_trk <= 1'b1;
                t_pos <= tc_after[3:0];
                t_val <= tdin;
            end
        end
    end

    // ------------------------------------------------------------------
    // RX: hart U's receive queue. The hart pushes; the host's reads pop.
    wire       u_direct = tu[T_U_RX_PUSH] || tu[T_U_SEEN_PUSH];
    // Bytes handed over in a tick, oldest first: the one waiting, the main
    // lane's, the second lane's. The queue is offered the first, the next
    // waits a tick, and a third is lost and counts as an overflow.
    wire       u_push2 = tu[T_U_SEEN_PUSH2];
    reg        g_pv;               // a byte waits a tick
    reg  [7:0] g_pend;
    wire       d_valid = g_pv || u_direct;
    wire [7:0] d_val = g_pv ? g_pend : tu[T_U_PUSH_DATA +: 8];
    wire       g_lost = g_pv && u_direct && u_push2;
    reg  [4:0] rc;
    reg        r_trk;
    reg  [3:0] r_pos;
    reg  [7:0] r_val;
    reg        g_ovf;
    reg        m_shown;            // the byte being sent is an entry of U's queue
    wire       r_pop = ev_read && m_cmd[0] == U && m_shown;
    wire [4:0] rc_after = rc - r_pop;
    wire       r_take = d_valid && (rc != 5'd16 || r_pop);
    wire       r_gone = r_pop && r_pos == 0;
    always @(posedge clk or posedge por) begin
        if (por) begin
            g_pv <= 0; g_pend <= 0; rc <= 0; r_trk <= 0; r_pos <= 0; r_val <= 0; g_ovf <= 0;
        end else begin
            g_pv <= (g_pv && u_direct) || u_push2;
            if (g_pv && u_direct) g_pend <= tu[T_U_PUSH_DATA +: 8];
            else if (u_push2) g_pend <= tu[T_U_PUSH_DATA2 +: 8];
            rc <= rc_after + r_take;
            if ((d_valid && !r_take) || g_lost) g_ovf <= 1'b1;
            if (r_trk) begin
                if (r_gone) r_trk <= 1'b0;
                else r_pos <= r_pos - r_pop;
            end else if (r_take && r_pick) begin
                r_trk <= 1'b1;
                r_pos <= rc_after[3:0];
                r_val <= d_val;
            end
        end
    end

    // ------------------------------------------------------------------
    // READ: what the chip must send back. m_exp is the byte now going out
    // when m_known; m_nf counts the SCK falls since it was taken.
    wire [T_UNIT_W - 1:0] th = m_h ? tap1 : tap0;        // the hart this frame names
    wire [5:0]  h_pc = th[T_U_PC +: 6];
    wire [37:0] h_snap = {th[T_U_CUR_ROLE +: 2], th[T_U_STATE +: 4], words[{h_pc, 5'd0} +: 32]};
    wire [7:0]  u_flags = {2'b00, g_ovf, tu[T_U_ARB_LOST], tc == 5'd16, tc_after == 5'd0,
                           rc == 5'd16, rc == 5'd0};
    reg  [7:0]  m_exp;
    reg         m_known, m_rl;
    reg  [3:0]  m_nf;
    reg  [37:0] m_snap;
    // A read takes the head of the queue: hart U's, if this frame names it.
    wire        cap_u = m_h == U;
    wire        cap_known = cap_u && (rc == 0 || (r_trk && r_pos == 0));
    wire [7:0]  cap_val = (rc == 0) ? 8'd0 : r_val;
    always @(posedge clk or posedge por) begin
        if (por) begin
            m_exp <= 0; m_known <= 0; m_rl <= 0; m_nf <= 0; m_snap <= 0; m_shown <= 0;
        end else if (!m_sel) begin
            m_known <= 0;
            m_rl <= 0;
            m_nf <= 0;
        end else begin
            if (fall && m_nf != 4'd15) m_nf <= m_nf + 1'b1;
            if (m_rl) begin                       // a read, one tick after the byte ended
                m_rl <= 0;
                m_exp <= cap_val;
                m_known <= cap_known;
                if (cap_u) m_shown <= rc != 0;
            end
            if (E) begin
                m_nf <= 0;
                m_exp <= 0;
                m_known <= 1'b1;
                case (m_op)
                    4'h5:
                        if (m_k == 0) begin
                            m_exp <= cap_val;
                            m_known <= cap_known;
                            if (cap_u) m_shown <= rc != 0;
                        end else begin
                            m_known <= 0;
                            m_rl <= 1'b1;
                        end
                    4'h6:
                        if (m_k == 0) m_exp <= th[T_U_VIOLATIONS +: 8];
                        else if (m_k == 1) begin
                            m_exp <= u_flags;
                            m_known <= cap_u;
                        end
                    4'h7:
                        case (m_k)
                            3'd0: begin
                                m_exp <= {2'b00, h_pc};
                                m_snap <= h_snap;
                            end
                            3'd1: m_exp <= {m_snap[37:36], 2'b00, m_snap[35:32]};
                            3'd2: m_exp <= m_snap[31:24];
                            3'd3: m_exp <= m_snap[23:16];
                            3'd4: m_exp <= m_snap[15:8];
                            3'd5: m_exp <= m_snap[7:0];
                            default: ;
                        endcase
                    default: ;
                endcase
            end
        end
    end

    // ------------------------------------------------------------------
    // PINS: each hart's pins, from its outputs and registers.
    wire [7:0] low0, high0, low1, high1;
    wire [7:0] low_s = low0 | low1;
    wire [7:0] line_s = g_loop ? ~low_s : uio_in;
    chip_unit_check #(.UW(T_UNIT_W)) c0 (.clk(clk), .on(f_past), .tap(tap0), .line(line_s), .run(g_run0),
                        .words(words), .low(low0), .high(high0));
    chip_unit_check #(.UW(T_UNIT_W)) c1 (.clk(clk), .on(f_past), .tap(tap1), .line(line_s), .run(g_run1),
                        .words(words), .low(low1), .high(high1));

    // ------------------------------------------------------------------
    // The chip's registers, as the taps show them.
    wire [2:0] c_sck_s = tt[T_T_SCK_S +: 3], c_cs_s = tt[T_T_CS_S +: 3];
    wire [1:0] c_mosi_s = tt[T_T_MOSI_S +: 2];
    wire [7:0] c_miso_sr = tt[T_T_MISO_SR +: 8];
    wire       c_miso = tt[T_T_MISO];
    wire [4:0] u_tx_wp = tu[T_U_TX_WP +: 5], u_tx_rp = tu[T_U_TX_RP +: 5];
    wire [4:0] u_rx_wp = tu[T_U_RX_WP +: 5], u_rx_rp = tu[T_U_RX_RP +: 5];
    wire [3:0] t_at = u_tx_rp[3:0] + t_pos, r_at = u_rx_rp[3:0] + r_pos;

    `CHECK if (f_past) begin
        // -- PROG
        if (w_now) assert (words[{W, 5'd0} +: 32] == m_word);
        else if (gw_valid) assert (words[{W, 5'd0} +: 32] == gw);

        // -- CTRL and REGS
        assert (tap_run == {g_loop, g_run1, g_run0});
        assert (tu[T_U_ROLE +: 2] == g_role && tu[T_U_ADDR +: 8] == g_addr
                && tu[T_U_OD_MASK +: 8] == g_od && tu[T_U_ROT +: 3] == g_rot
                && tu[T_U_START +: 6] == g_start);
        assert (tu[T_H_CFG_WE] == (reg_u && (m_reg < 4'd6 || m_reg == 4'd11)));
        if (tu[T_H_CFG_WE])
            assert (tu[T_H_CFG_ADDR +: 3] == (m_reg == 4'd11 ? 3'd6 : m_reg[2:0])
                    && tu[T_H_CFG_DATA +: 16] == {m_b2, m_v});

        // -- TX: what hart U sees of its queue
        assert (tu[T_H_TX_VALID] == (tc_after != 0));
        if (t_trk && !t_gone && t_pos_after == 0)
            assert ({tu[T_H_TX_CTL +: 2], tu[T_H_TX_DATA +: 8]} == t_val);
        assert (tu[T_U_TX_FULL] == (tc == 5'd16));

        // -- RX: what goes into hart U's queue, and its flags
        assert (tu[T_U_RX_IN] == d_valid);
        if (d_valid) assert (tu[T_U_RX_DIN +: 8] == d_val);
        assert (tu[T_U_RX_EMPTY] == (rc_after == 0));
        assert (tu[T_U_RX_FULL] == (rc == 5'd16));
        assert (tu[T_U_OVERFLOW] == g_ovf);
        if (r_pop) assert (rc != 0);

        // -- READ: every bit the host samples
        if (rise && m_known) assert (mo[1] == m_exp[3'd7 - m_bits]);

        // -- PINS and OUT
        assert (uio_oe == (low0 | high0 | low1 | high1));
        // On the pins it drives; elsewhere uio_out does not reach the pin.
        assert ((uio_out & uio_oe) == (~low_s & uio_oe));
        assert (uo_out[7:1] == {2'b00, g_run1, g_run0, tap0[T_U_ARB_LOST] | tap1[T_U_ARB_LOST],
                                tap0[T_U_VIOLATIONS +: 8] != 0 || tap1[T_U_VIOLATIONS +: 8] != 0,
                                !(tap0[T_U_RX_EMPTY] && tap1[T_U_RX_EMPTY])});

        // -- Ties, for the induction. The pins' history obeys the rules.
        if (sh[1] != sh[2]) assert (sh[2] == sh[3] && sh[3] == sh[4] && sh[4] == sh[5]);
        if (sh[2] != sh[3]) assert (sh[3] == sh[4] && sh[4] == sh[5] && sh[5] == sh[6]);
        if (sh[3] != sh[4]) assert (sh[4] == sh[5] && sh[5] == sh[6] && sh[6] == sh[7]);
        if (sh[4] != sh[5]) assert (sh[5] == sh[6] && sh[6] == sh[7] && sh[7] == sh[8]);
        if (sh[1]) assert (mh[1] == mh[2] && ch[1] == ch[2]);
        if (sh[2]) assert (mh[2] == mh[3] && ch[2] == ch[3]);
        if (!ch[1]) assert (since_por >= 4'd9);
        if (!ch[2]) assert (since_por >= 4'd10);
        if (!ch[3]) assert (since_por >= 4'd11);
        // The synchronisers hold the pins' history, once reset has passed.
        if (!por) assert (c_cs_s == ch);
        if (!por && since_por >= 4'd3) assert (c_sck_s == sh[3:1] && c_mosi_s == mh[2:1]);
        // The frame registers are the monitor's.
        assert (tt[T_T_BITS +: 3] == m_bits && tt[T_T_INDEX +: 3] == m_k
                && tt[T_T_SHIFT +: 8] == m_sh && tt[T_T_CMD +: 8] == m_cmd
                && tt[T_T_A0 +: 8] == m_b1 && tt[T_T_B0 +: 8] == m_b2
                && tt[T_T_B1 +: 8] == m_b3 && tt[T_T_B2 +: 8] == m_b4);
        assert (tt[T_T_WE_D] == p0 && tt[T_T_WPULSE] == p1);
        assert (tt[T_T_SNAP +: 38] == m_snap);
        assert (tt[T_T_RELOAD] == m_rl);
        if (m_sel && m_rl) assert (c_miso_sr == 8'd0 && m_nf == 0);
        if (m_sel && m_known) begin
            assert (m_nf <= 4'd8);
            // One fall before each bit: the last edge was a rise or a fall.
            assert (m_nf == {1'b0, m_bits} + (v_prev ? 4'd0 : 4'd1));
            assert (c_miso_sr == m_exp << m_nf);
            if (m_nf != 0) assert (c_miso == m_exp[4'd8 - m_nf]);
        end
        // MISO changes only on a fall, so the host's sample is still on the pin.
        if (rise) assert (mo[1] == c_miso && mo[0] == c_miso);
        // The queues are the ghosts'.
        assert (tc <= 5'd16 && tc == u_tx_wp - u_tx_rp);
        if (t_trk) assert (t_pos < tc && tu[T_U_TX_MEM + 10 * t_at +: 10] == t_val);
        assert (rc <= 5'd16 && rc == u_rx_wp - u_rx_rp);
        if (r_trk) assert (r_pos < rc && tu[T_U_RX_MEM + 8 * r_at +: 8] == r_val);
        assert (tu[T_U_PENDING_VALID] == g_pv && tu[T_U_PENDING +: 8] == g_pend);
        // Between a read's byte ends, the entry shown is still queued.
        if (m_shown && m_sel && !m_rl && m_cmd[7:4] == 4'h5 && m_cmd[0] == U && m_k != 0)
            assert (rc != 0);
        if (m_sel && !m_rl && m_cmd[7:4] == 4'h5 && m_cmd[0] == U && m_k != 0)
            assert (tt[T_T_RD_FULL] == m_shown);
        if (m_known && m_sel && m_cmd[7:4] == 4'h5 && m_cmd[0] == U && m_k != 0 && m_shown)
            assert (r_trk && r_pos == 0 && m_exp == r_val);
    end
endmodule

// PINS for one hart: its inputs are its unit's registers and the chip's pins
// turned by its rotation, its instruction is the program word at its pc, and
// low and high are the chip pins it pulls low and drives high.
module chip_unit_check #(parameter UW = 1) (input clk, input on, input [UW - 1:0] tap, input [7:0] line,
                        input run, input [2047:0] words, output reg [7:0] low,
                        output reg [7:0] high);
    `include "chip_taps.vh"
    wire [2:0] rot = tap[T_U_ROT +: 3];
    wire [7:0] oe = tap[T_U_OE +: 8], ov = tap[T_U_OV +: 8], od = tap[T_U_OD_MASK +: 8];
    wire [5:0] pc = tap[T_U_PC +: 6];
    reg  [7:0] wire_in;
    integer p;
    always @* begin
        for (p = 0; p < 8; p = p + 1) begin
            // chip pin p is hart pin p - rot, and hart pin p is chip pin p + rot
            low[p] = oe[(p + 8 - rot) % 8] && !ov[(p + 8 - rot) % 8];
            high[p] = oe[(p + 8 - rot) % 8] && ov[(p + 8 - rot) % 8] && !od[(p + 8 - rot) % 8];
            wire_in[p] = line[(p + rot) % 8];
        end
    end
    `CHECK if (on) begin
        assert (tap[T_H_RST] == !run);
        assert (tap[T_H_WIRE_IN +: 8] == wire_in);
        assert (tap[T_H_OD_MASK +: 8] == od && tap[T_H_BASE_ROLE +: 2] == tap[T_U_ROLE +: 2]
                && tap[T_H_RESET_PC +: 6] == tap[T_U_START +: 6]
                && tap[T_H_ADDR_REG +: 8] == tap[T_U_ADDR +: 8]);
        // === so that a word never written, X in simulation, still compares.
        assert (tap[T_H_INS +: 32] === words[{pc, 5'd0} +: 32]);
        assert (tap[T_H_TX_VALID] == !tap[T_U_TX_EMPTY]);
    end
endmodule
