// Unbounded proof by k-induction that a changed hart does what the real one
// does: two copies side by side, every input shared, and every output the
// chip reads equal on every tick, for all time.
//
// mutate_auto.py plants 497 bugs in janus_hart.v; the tests and the random
// programs catch 459. equiv_hart.py runs this miter on each of the other 38,
// with janus_hart_g the real hart and janus_hart_m the changed one, both
// written from janus_hart.v with output ports q_* added that carry each
// register out (Yosys has no hierarchical references). Every line of the
// source is kept.
//
// Free, on every tick: the wires in, the open-drain mask, the role, the
// start address, the address register, the transmit queue's head, the
// host's configuration writes, and the reset after the first. The program is
// any 64 words, which may change only while the hart is held in reset: the
// chip's rule for loading. The chip powers on, then holds a hart in reset
// until the host sets its run bit: power-on at step 0, reset at step 1.
//
// Claimed on every tick (OUT): oe, ov on the pins oe drives, pc, pc_sel, the
// queue strobes, push_data with a push and push_data2 with a second-lane
// push, violations, arb_lost, state and the role. The chip reads nothing else.
//
// Claimed from step 2, so the induction can hold (ST): every register equal,
// except where a register is dead, that is, written before it is next read:
//   prev, push_data_r and push_data2_r: always;
//   seen: except in SETTLE; val: except in SYNC, and in EDGE, MID and SETTLE
//   for the bit's owner; cur_mine and inserted: outside a timed bit;
//   src_eff: outside SYNC, EDGE and MID; stuff_bit: unless inserted;
//   cnt: outside the clocked states that count; c_rs_pin: while resync is off;
//   ov_r: on a pin not driven; the stuffing run: while stuffing is off, and
//   then a run state that is not valid counts as a run of 0;
//   level: never compared; in each copy it is the clock level the waiting
//   state expects.
// The real hart against itself (equiv_hart.py's first run) shows this list is
// right: a register called dead here but read would fail it.
//
// A bug that is not proven equal is then searched for a difference in OUT
// alone, OUT_ONLY defined: a trace where an output the chip reads differs.
//
// Per bug, by define:
//   KEEP_NEG     the keep counter counts up: its count is the real one negated
//   DEFINED_OPS  assumed: every instruction word has a defined opcode, 0 to 9
module hart_equiv (input clk);
`include "hart_equiv_ports.vh"

    (* anyseq *) wire [7:0]  wire_in, od_mask, addr_reg, tx_data;
    (* anyseq *) wire [1:0]  base_role, tx_ctl;
    (* anyseq *) wire [5:0]  reset_pc, load_at;
    (* anyseq *) wire [31:0] load_word;
    (* anyseq *) wire        tx_valid, cfg_we, rst_free, load;
    (* anyseq *) wire [2:0]  cfg_addr;
    (* anyseq *) wire [15:0] cfg_data;

    reg [1:0] step = 0;
    wire por = step == 2'd0;
    wire rst = step == 2'd1 || (step == 2'd2 && rst_free);
    always @(posedge clk) if (step != 2'd2) step <= step + 1'b1;

    // The program: any 64 words, rewritten only while the hart is held, as
    // the chip's rule is. The hart fetches the word at its pc, as in the chip.
    reg [31:0] prog [0:63];
    always @(posedge clk) if (load && rst) prog[load_at] <= load_word;
    wire [31:0] ins = prog[pc_g];

    wire [7:0]  oe_g, ov_g, oe_m, ov_m, pd_g, pd_m, pd2_g, pd2_m, vi_g, vi_m;
    wire [5:0]  pc_g, pc_m;
    wire [63:0] sel_g, sel_m;
    wire [3:0]  st_g, st_m;
    wire [1:0]  cr_g, cr_m;
    wire        pop_g, pop_m, clr_g, clr_m, rxp_g, rxp_m, sp_g, sp_m, sp2_g, sp2_m;
    wire        al_g, al_m;

`define HART(mod, x) \
    mod hart_``x (.clk(clk), .por(por), .rst(rst), .wire_in(wire_in), .oe(oe_``x), .ov(ov_``x), \
        .od_mask(od_mask), .base_role(base_role), .reset_pc(reset_pc), .addr_reg(addr_reg), \
        .pc(pc_``x), .pc_sel(sel_``x), .ins(ins), .tx_valid(tx_valid), .tx_ctl(tx_ctl), \
        .tx_data(tx_data), .tx_pop(pop_``x), .tx_clear(clr_``x), .rx_push(rxp_``x), \
        .seen_push(sp_``x), .seen_push2(sp2_``x), .push_data(pd_``x), .push_data2(pd2_``x), \
        .violations(vi_``x), .arb_lost(al_``x), .state(st_``x), .cur_role(cr_``x), \
        .cfg_we(cfg_we), .cfg_addr(cfg_addr), .cfg_data(cfg_data), `Q_PORTS(x));
    `HART(janus_hart_g, g)
    `HART(janus_hart_m, m)

`ifdef DEFINED_OPS
    always @(*) assume (ins[31:28] <= 4'd9);
`endif

    localparam S_SYNC = 3, S_EDGE = 4, S_MID = 5, S_SETTLE = 6, S_POST = 7,
               S_CK_TOP = 10, S_CK_AW = 11, S_CK_AS = 12, S_CK_BW = 13, S_CK_BS = 14;
    wire timed = q_s_g == S_SYNC || q_s_g == S_EDGE || q_s_g == S_MID || q_s_g == S_SETTLE;
    wire stuffing = {q_c_ones_g, q_c_stuff_g} != 0;
    wire [3:0] run_g = q_run_valid_g ? q_run_len_g : 4'd0;
    wire [3:0] run_m = q_run_valid_m ? q_run_len_m : 4'd0;

    always @(*) begin
        assert (step != 2'd3);
        // OUT
        assert (oe_g == oe_m);
        assert ((ov_g & oe_g) == (ov_m & oe_m));
        assert (pc_g == pc_m && sel_g == sel_m);
        assert (pop_g == pop_m && clr_g == clr_m);
        assert (rxp_g == rxp_m && sp_g == sp_m && sp2_g == sp2_m);
        if (rxp_g || sp_g) assert (pd_g == pd_m);
        if (sp2_g) assert (pd2_g == pd2_m);
        assert (vi_g == vi_m && al_g == al_m);
        assert (st_g == st_m && cr_g == cr_m);

`ifndef OUT_ONLY
        if (step == 2'd2) begin
            // ST: equal outright
            `ST_EQUAL
            assert (q_oe_r_g == q_oe_r_m);
            assert ((q_ov_r_g & q_oe_r_g) == (q_ov_r_m & q_oe_r_m));
            if (q_c_rs_en_g) assert (q_c_rs_pin_g == q_c_rs_pin_m);
            // ST: dead between their writes and reads
            if (q_s_g == S_SETTLE) assert (q_seen_g == q_seen_m);
            if (q_s_g == S_SYNC || (timed && q_cur_mine_g)) assert (q_val_g == q_val_m);
            if (timed) assert (q_cur_mine_g == q_cur_mine_m && q_inserted_g == q_inserted_m);
            if (timed && q_s_g != S_SETTLE) assert (q_src_eff_g == q_src_eff_m);
            if (timed && q_inserted_g) assert (q_stuff_bit_g == q_stuff_bit_m);
            if (q_s_g == S_CK_AW || q_s_g == S_CK_BW) assert (q_cnt_g == q_cnt_m);
            if (stuffing) begin
                assert (run_g == run_m);
                if (run_g != 0) assert (q_run_val_g == q_run_val_m);
            end
`ifdef KEEP_NEG
            assert (q_keep_n_m == 4'd0 - q_keep_n_g);
`else
            assert (q_keep_n_g == q_keep_n_m);
`endif
        end
`endif
    end

    // Each copy on its own, so the induction starts only from states a hart
    // can stand in between ticks.
`define ONE(x) \
    always @(*) if (step == 2'd2) begin \
        assert (q_s_``x != S_POST && q_s_``x != S_CK_TOP); \
        if (q_s_``x == S_SETTLE) assert (q_cur_mine_``x); \
        if ((q_s_``x == S_MID || q_s_``x == S_SETTLE) && q_cur_mine_``x) \
            assert (q_oe_r_``x[ins[26:25]]); \
        if (q_s_``x == S_SYNC) assert (!q_cur_mine_``x); \
        if (q_s_``x == S_CK_AS) assert (q_level_``x == !q_c_cpol_``x); \
        if (q_s_``x == S_CK_BS) assert (q_level_``x == q_c_cpol_``x); \
        if (q_inserted_``x && (q_s_``x == S_SYNC || q_s_``x == S_EDGE || q_s_``x == S_MID \
                               || q_s_``x == S_SETTLE)) assert (q_run_valid_``x); \
    end
`ifndef OUT_ONLY
    `ONE(g)
    `ONE(m)
`endif
endmodule
