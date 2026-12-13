// Simulates the LIN proof harness, lin_ind.sv built with LIN_SIM, on random
// inputs: every assertion is checked once a tick.
//
// Run by sim_lin.sh. +seed=N is the random seed, +frames=N and +ticks=N end
// the run, and +changes=N prints the first N ticks on which a hart or the
// line moved. A failed assertion prints "ERROR:".
`timescale 1ns/1ps
module tb_lin_ind;
    reg clk = 0;
    always #5 clk = ~clk;

    integer    seed, want_frames, max_ticks, changes, minbit;
    integer    ticks = 0, frames = 0, answered = 0, unanswered = 0, bytes = 0, i, n;
    integer    quiet_c = 0, quiet_t = 0;
    reg [10:0] bit_time;
    reg [5:0]  start;
    reg [31:0] unwritten;
    reg [7:0]  addr_c, addr_t;
    reg [2:0]  other;

    // Both queues as the chip presents them: the head stays until taken.
    reg [7:0]  qc [0:15], qt [0:15];
    reg [1:0]  qtc [0:15];
    integer    nc = 0, nt = 0;
    wire       valid_c = nc != 0, valid_t = nt != 0;
    wire [7:0] data_c = qc[0], data_t = qt[0];
    wire [1:0] ctl_t = qtc[0];

    reg        valid_w = 0;
    reg [7:0]  data_w = 0;
    reg [1:0]  ctl_w = 0;
    lin_ind dut (.clk(clk), .BIT(bit_time), .start(start), .unwritten(unwritten),
        .addr_c(addr_c), .addr_t(addr_t), .other(other), .valid_c(valid_c), .valid_t(valid_t),
        .data_c(data_c), .data_t(data_t), .ctl_c(2'd0), .ctl_t(ctl_t),
        .addr_w(addr_c ^ 8'h5A), .valid_w(valid_w), .data_w(data_w), .ctl_w(ctl_w));

    initial begin
        if (!$value$plusargs("seed=%d", seed)) seed = 1;
        if (!$value$plusargs("frames=%d", want_frames)) want_frames = 40;
        if (!$value$plusargs("ticks=%d", max_ticks)) max_ticks = 2000000;
        if (!$value$plusargs("changes=%d", changes)) changes = 0;
        if (!$value$plusargs("minbit=%d", minbit)) minbit = 9;
        // Short bit times are the hard ones, so most runs use them.
        bit_time = ({$random(seed)} % 3 == 0) ? minbit + {$random(seed)} % (128 - minbit)
                                              : minbit + {$random(seed)} % 8;
        start = {$random(seed)} % 35;
        unwritten = $random(seed);
        addr_c = $random(seed);
        addr_t = $random(seed);
        other = $random(seed);
    end

    reg [63:0] shown = 0;
    wire [63:0] show = {dut.at_c, dut.s_c, dut.at_t, dut.s_t, dut.at_w, dut.s_w, dut.bus[0], dut.in_byte, dut.m_more,
                        dut.oe_c[0], dut.ov_c[0], dut.oe_t[0], dut.ov_t[0], dut.role_t, dut.m_ph};
    always @(negedge clk) if (changes != 0 && show !== shown) begin
        shown = show;
        changes = changes - 1;
        $display("%7d C@%0d s%0d e%0d n%0d | T@%0d s%0d e%0d n%0d r%0d | W@%0d s%0d e%0d | L%b c%b%b t%b%b | held %0d %0d %0d | m%0d c%0d q%0d n%0d more%b | ib%b cl%0d bn%0d tl%b",
                 ticks, dut.at_c, dut.s_c, $signed(dut.edge_c - dut.now_c), dut.count_c,
                 dut.at_t, dut.s_t, $signed(dut.edge_t - dut.now_t), dut.count_t, dut.role_t,
                 dut.at_w, dut.s_w, $signed(dut.edge_w - dut.now_w), dut.bus[0],
                 dut.oe_c[0], dut.ov_c[0], dut.oe_t[0], dut.ov_t[0], dut.held_c[15:0],
                 dut.held_c[31:16], dut.held_t[31:16], dut.m_ph, dut.m_cell, dut.m_q, dut.m_n,
                 dut.m_more, dut.in_byte, dut.cell_l, dut.byte_n, dut.t_leads);
    end

    always @(posedge clk) begin
        #1;
        ticks = ticks + 1;
        if (dut.pop_c) begin
            for (i = 0; i < 15; i = i + 1) qc[i] = qc[i + 1];
            nc = nc - 1;
            frames = frames + 1;
        end
        if (dut.pop_t) begin
            for (i = 0; i < 15; i = i + 1) begin qt[i] = qt[i + 1]; qtc[i] = qtc[i + 1]; end
            nt = nt - 1;
        end
        if (dut.push_c) bytes = bytes + 1;
        if (!dut.rst && dut.c.s == 1 && dut.at_c == 29) unanswered = unanswered + 1;
        if (dut.push_c && !dut.answered) answered = answered + 1;
        {valid_w, data_w, ctl_w} = $random(seed);
        other = $random(seed);
        // The master: identifiers now and then, half of them the slave's.
        if (quiet_c != 0) quiet_c = quiet_c - 1;
        else if (nc < 16) begin
            qc[nc] = ({$random(seed)} % 2) ? addr_t : $random(seed);
            nc = nc + 1;
            quiet_c = ({$random(seed)} % 4 == 0) ? {$random(seed)} % (bit_time * 400)
                                                 : {$random(seed)} % (bit_time * 40);
        end
        // The slave: responses of 1 to 9 bytes, each ended by a STOP, and
        // sometimes nothing queued for a long time.
        if (quiet_t != 0) quiet_t = quiet_t - 1;
        else if (nt < 6) begin
            n = 1 + {$random(seed)} % 9;
            for (i = 0; i < n && nt < 15; i = i + 1) begin
                qt[nt] = $random(seed);
                qtc[nt] = 0;
                nt = nt + 1;
            end
            if ({$random(seed)} % 5 != 0) begin qt[nt] = $random(seed); qtc[nt] = 1; nt = nt + 1; end
            quiet_t = ({$random(seed)} % 4 == 0) ? {$random(seed)} % (bit_time * 600)
                                                 : {$random(seed)} % (bit_time * 30);
        end
        if (frames >= want_frames || ticks >= max_ticks) begin
            $display("OK bit %0d start %0d frames %0d answered %0d unanswered %0d bytes %0d ticks %0d",
                     bit_time, start, frames, answered, unanswered, bytes, ticks);
            $finish;
        end
    end
endmodule
