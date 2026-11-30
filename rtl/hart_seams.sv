// What the chip proof (chip_ind.sv) takes from the real hart, proven on
// rtl/janus_hart.v itself. rtl/hart_free.v stands in for the hart there, with
// every output free but one; this closes that seam.
//
// Free on every tick: every input of the hart, including the instruction
// word, so the claim holds for any program, any host writes, any pins and
// resets. Only the first tick is a power-on reset.
//
// Claim:
//   SEL   pc_sel is the one-hot of pc, as hart_free.v builds it.
//
// With LANE defined (task lane), it also checks a rule the chip proof once
// assumed: the tick after the hart hands over a byte on its second lane
// (seen_push2), it hands over nothing. That rule is false: a witness that a
// program makes an owner can hand over a byte every tick (the solver finds
// one in 8 ticks). The chip now keeps any order of hand-overs (janus_chip.v),
// and the chip proof assumes nothing of the sort; the task stays to show why.
module hart_seams (input clk);
    (* anyseq *) wire        por, rst, tx_valid, cfg_we;
    (* anyseq *) wire [7:0]  wire_in, od_mask, addr_reg, tx_data;
    (* anyseq *) wire [1:0]  base_role, tx_ctl;
    (* anyseq *) wire [5:0]  reset_pc;
    (* anyseq *) wire [31:0] ins;
    (* anyseq *) wire [2:0]  cfg_addr;
    (* anyseq *) wire [15:0] cfg_data;

    wire [7:0]  oe, ov, push_data, push_data2, violations;
    wire [5:0]  pc;
    wire [63:0] pc_sel;
    wire        tx_pop, tx_clear, rx_push, seen_push, seen_push2, arb_lost;
    wire [3:0]  state;
    wire [1:0]  cur_role;

    janus_hart dut (
        .clk(clk), .por(por), .rst(rst), .wire_in(wire_in), .oe(oe), .ov(ov),
        .od_mask(od_mask), .base_role(base_role), .reset_pc(reset_pc), .addr_reg(addr_reg),
        .pc(pc), .pc_sel(pc_sel), .ins(ins), .tx_valid(tx_valid), .tx_ctl(tx_ctl),
        .tx_data(tx_data), .tx_pop(tx_pop), .tx_clear(tx_clear), .rx_push(rx_push),
        .seen_push(seen_push), .seen_push2(seen_push2), .push_data(push_data),
        .push_data2(push_data2), .violations(violations), .arb_lost(arb_lost),
        .state(state), .cur_role(cur_role), .cfg_we(cfg_we), .cfg_addr(cfg_addr),
        .cfg_data(cfg_data));

    reg f_past = 0, p_push2 = 0;
    always @(posedge clk) begin
        f_past <= 1;
        p_push2 <= seen_push2;
    end

    always @* begin
        if (!f_past) assume (por);
        if (f_past) begin
            assert (pc_sel == 64'd1 << pc);                                    // SEL
`ifdef LANE
            if (p_push2) assert (!(rx_push || seen_push || seen_push2));       // LANE
`endif
        end
    end
endmodule
