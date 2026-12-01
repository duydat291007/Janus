// The prescaler only slows a hart down. Proven by k-induction on the hart
// itself, for any program, any prescaler setting and any inputs.
//
// Hart a is the real hart (janus_hart_st.v: janus_hart.v with one more
// FORMAL port carrying every register). Hart b is the same hart with its
// prescaler turned off and a clock enable added (janus_hart_gated.v); both
// copies are made by rtl/gen_hart_prescale.py, which only inserts text and
// checks that nothing of janus_hart.v is lost. b is clocked only on a's
// ticks: the clocks where a's prescaler count reaches its setting, and every
// clock in reset. So b is a hart with no prescaler running in a's slow time.
//
// Free on every clock: every input of the hart, both harts getting the same:
// reset, the wires, the instruction word (so any program, including one that
// sets the prescaler to any value, any number of times), the queue, the trap
// and host register writes. Only the first clock is a power-on reset.
//
// Claims, on every clock:
//   STATE   every register of a equals b's, but the prescaler's own counter:
//           position, timing, received bits, coder, configuration, traps.
//   OUT     every output of a equals b's, but the five one-clock pulses
//           (tx_pop, tx_clear, rx_push, seen_push, seen_push2): a's are b's
//           on the clock after a tick and 0 on the others, so each lasts one
//           clock, as with no prescaler.
//   COUNT   a's prescaler count never passes its setting, and b's stays 0.
// So the prescaler changes nothing but how many clocks a tick lasts.
module prescale_ind (input clk);
    `include "hart_st.vh"

    (* anyseq *) wire        rst, tx_valid, cfg_we;
    (* anyseq *) wire [7:0]  wire_in, od_mask, addr_reg, tx_data;
    (* anyseq *) wire [1:0]  base_role, tx_ctl;
    (* anyseq *) wire [5:0]  reset_pc;
    (* anyseq *) wire [31:0] ins;
    (* anyseq *) wire [2:0]  cfg_addr;
    (* anyseq *) wire [15:0] cfg_data;

    reg f_past = 0;
    always @(posedge clk) f_past <= 1;
    wire por = !f_past;

    wire [7:0]  oe_a, ov_a, pd_a, pd2_a, viol_a, oe_b, ov_b, pd_b, pd2_b, viol_b;
    wire [5:0]  pc_a, pc_b;
    wire [63:0] sel_a, sel_b;
    wire        pop_a, clr_a, push_a, seen_a, seen2_a, lost_a;
    wire        pop_b, clr_b, push_b, seen_b, seen2_b, lost_b;
    wire [3:0]  state_a, state_b;
    wire [1:0]  role_a, role_b;
    wire [47:0] cset_a, cset_b;
    wire [ST_W-1:0] st_a, st_b;

    // a's prescaler: its count and its setting (dbg_cset bits 28:21, 36:29).
    wire [7:0]  div_cnt_a = cset_a[28:21], c_div_a = cset_a[36:29];
    wire [7:0]  div_cnt_b = cset_b[28:21];
    // A tick of a: a clock where its count has reached the setting. In
    // reset a acts on every clock.
    wire        en = rst || div_cnt_a == c_div_a;

`define PORTS(n) \
        .clk(clk), .por(por), .rst(rst), .wire_in(wire_in), .oe(oe_``n), .ov(ov_``n), \
        .od_mask(od_mask), .base_role(base_role), .reset_pc(reset_pc), .addr_reg(addr_reg), \
        .pc(pc_``n), .pc_sel(sel_``n), .ins(ins), .tx_valid(tx_valid), .tx_ctl(tx_ctl), \
        .tx_data(tx_data), .tx_pop(pop_``n), .tx_clear(clr_``n), .rx_push(push_``n), \
        .seen_push(seen_``n), .seen_push2(seen2_``n), .push_data(pd_``n), .push_data2(pd2_``n), \
        .violations(viol_``n), .arb_lost(lost_``n), .state(state_``n), .cur_role(role_``n), \
        .cfg_we(cfg_we), .cfg_addr(cfg_addr), .cfg_data(cfg_data), .dbg_cset(cset_``n), \
        .dbg_st(st_``n)
    janus_hart a (`PORTS(a));
    janus_hart_gated b (`PORTS(b), .en(en));
`undef PORTS

    // Whether the last clock was a tick of a.
    reg was_en = 1;
    always @(posedge clk) was_en <= en;

    always @* begin
        if (!f_past) assume (por);
        if (f_past) begin
            // STATE
            assert (st_a == st_b);
            // OUT
            assert (oe_a == oe_b && ov_a == ov_b && pc_a == pc_b && sel_a == sel_b);
            assert (pd_a == pd_b && pd2_a == pd2_b && viol_a == viol_b && lost_a == lost_b);
            assert (state_a == state_b && role_a == role_b);
            assert (pop_a == (pop_b && was_en) && clr_a == (clr_b && was_en));
            assert (push_a == (push_b && was_en) && seen_a == (seen_b && was_en));
            assert (seen2_a == (seen2_b && was_en));
            // COUNT
            assert (div_cnt_a <= c_div_a && div_cnt_b == 0);
        end
    end

`ifdef COVER
    // The slow case is reached, not ruled out: a program sets the prescaler,
    // the hart waits between ticks, still runs its program, and its pulses
    // and pin drives come on ticks.
    reg [5:0] pc_was = 0;
    always @(posedge clk) pc_was <= pc_a;
    always @* if (f_past && !rst) begin
        cover (c_div_a == 8'd3 && !en);
        cover (c_div_a == 8'd3 && was_en && pc_a != pc_was);
        cover (c_div_a != 8'd0 && pop_a);
        cover (c_div_a != 8'd0 && push_a);
        cover (c_div_a != 8'd0 && oe_a != 0);
    end
`endif
endmodule
