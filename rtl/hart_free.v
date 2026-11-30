// A stand-in for janus_hart in the chip proof (chip_ind.sv): the same ports,
// and outputs free to take any value on every tick, so what the proof shows
// about the rest of the chip holds whatever the harts do. The one thing kept
// is the real hart's contract between its two program-counter outputs: it
// sets them together, to 0 and its one-hot at reset and from the same next
// value after (janus_hart.v), so pc_sel is always 1 << pc.
module janus_hart (
    input             clk,
    input             por,
    input             rst,
    input      [7:0]  wire_in,
    output     [7:0]  oe,
    output     [7:0]  ov,
    input      [7:0]  od_mask,
    input      [1:0]  base_role,
    input      [5:0]  reset_pc,
    input      [7:0]  addr_reg,
    output     [5:0]  pc,
    output     [63:0] pc_sel,
    input      [31:0] ins,
    input             tx_valid,
    input      [1:0]  tx_ctl,
    input      [7:0]  tx_data,
    output            tx_pop,
    output            tx_clear,
    output            rx_push,
    output            seen_push,
    output            seen_push2,
    output     [7:0]  push_data,
    output     [7:0]  push_data2,
    output     [7:0]  violations,
    output            arb_lost,
    output     [3:0]  state,
    output     [1:0]  cur_role,
    input             cfg_we,
    input      [2:0]  cfg_addr,
    input      [15:0] cfg_data,
    // Its inputs, echoed for the proof in rtl/gen_chip_taps.py's order, the first lowest.
    output     [95:0] tap_in
);
`ifdef CHIP_SIM
    // In simulation (tb_chip_ind.v): random outputs, at rates that keep the
    // queues moving.
    reg [7:0] f_oe = 0, f_ov = 0, f_push_data = 0, f_push_data2 = 0, f_viol = 0;
    reg [5:0] f_pc = 0;
    reg       f_tx_pop = 0, f_tx_clear = 0, f_rx_push = 0, f_seen_push = 0, f_seen_push2 = 0;
    reg       f_arb_lost = 0;
    reg [3:0] f_state = 0;
    reg [1:0] f_role = 0;
    integer   busy;                // 0 silent to 3 busy, changed now and then
    initial busy = 1;
    always @(posedge clk) begin
        if ({$random} % 500 == 0) busy = ({$random} % 10 == 0) ? 3 : {$random} % 3;
        if ({$random} % 4 == 0) {f_oe, f_ov} <= $random;
        f_push_data <= $random;
        f_push_data2 <= $random;
        if ({$random} % 300 == 0) f_viol <= ({$random} % 3 == 0) ? 8'd0 : $random;
        if ({$random} % 16 == 0) f_pc <= $random;
        f_state <= $random;
        f_role <= $random;
        f_arb_lost <= {$random} % 200 == 0;
        f_tx_pop <= {$random} % (16 >> busy) == 0;
        f_tx_clear <= {$random} % 400 == 0;
        // A byte every 4 ticks when busy, every 64 or 256, or none. When busy,
        // now and then both lanes on two ticks running, which loses a byte.
        f_rx_push <= busy != 0 && {$random} % (4 << (2 * (3 - busy))) == 0;
        f_seen_push <= busy != 0 && {$random} % (8 << (2 * (3 - busy))) == 0;
        f_seen_push2 <= busy != 0 && {$random} % (8 << (2 * (3 - busy))) == 0;
        if (busy == 3 && {$random} % 64 == 0) {f_seen_push, f_seen_push2} <= 2'b11;
    end
`else
    (* anyseq *) wire [7:0] f_oe, f_ov, f_push_data, f_push_data2, f_viol;
    (* anyseq *) wire [5:0] f_pc;
    (* anyseq *) wire       f_tx_pop, f_tx_clear, f_rx_push, f_seen_push, f_seen_push2, f_arb_lost;
    (* anyseq *) wire [3:0] f_state;
    (* anyseq *) wire [1:0] f_role;
`endif
    assign {oe, ov, push_data, push_data2, violations} = {f_oe, f_ov, f_push_data, f_push_data2, f_viol};
    assign pc = f_pc;
    assign pc_sel = 64'd1 << f_pc;
    assign {tx_pop, tx_clear, rx_push, seen_push, seen_push2, arb_lost} =
           {f_tx_pop, f_tx_clear, f_rx_push, f_seen_push, f_seen_push2, f_arb_lost};
    assign state = f_state;
    assign cur_role = f_role;
    assign tap_in = {cfg_data, cfg_addr, cfg_we, tx_data, tx_ctl, tx_valid, ins, addr_reg,
                     reset_pc, base_role, od_mask, wire_in, rst};
endmodule
