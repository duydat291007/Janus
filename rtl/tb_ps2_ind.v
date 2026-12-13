// Simulates the PS/2 proof harness, ps2_ind.sv built with PS2_SIM defined, on
// random inputs: every assertion is checked once a tick.
//
// Run by sim_ps2.sh. +seed=N is the random seed, +bytes=N and +ticks=N end
// the run, +gap=N queues bytes at most N ticks apart (0: gaps of up to 9000),
// and +dump=1 prints every hart's state once a tick. A failed assertion
// prints "ERROR:".
`timescale 1ns/1ps
module tb_ps2_ind;
    reg clk = 0;
    always #5 clk = ~clk;

    integer    seed, want, max_ticks, ticks = 0, up = 0, down = 0, i;
    integer    quiet_h = 0, quiet_d = 0, gap, dump;
    reg [5:0]  start;
    reg [31:0] unwritten;
    reg [7:0]  addr_h, addr_d, b;

    // Both queues as the chip presents them: the head stays until taken.
    reg [7:0]  qh [0:15], qd [0:15];
    integer    nh = 0, nd = 0;
    wire       valid_h = nh != 0, valid_d = nd != 0;
    wire [7:0] data_h = qh[0], data_d = qd[0];

    reg        valid_w = 0;
    reg [7:0]  data_w = 0;
    reg [1:0]  ctl_w = 0, other = 0;
    ps2_ind dut (.clk(clk), .start(start), .unwritten(unwritten), .addr_h(addr_h),
        .addr_d(addr_d), .other(other), .valid_h(valid_h), .valid_d(valid_d),
        .data_h(data_h), .data_d(data_d), .ctl_h(2'd0), .ctl_d(2'd0),
        .addr_w(addr_h ^ 8'h5A), .valid_w(valid_w), .data_w(data_w), .ctl_w(ctl_w));

    initial begin
        if (!$value$plusargs("seed=%d", seed)) seed = 1;
        if (!$value$plusargs("bytes=%d", want)) want = 40;
        if (!$value$plusargs("ticks=%d", max_ticks)) max_ticks = 3000000;
        if (!$value$plusargs("gap=%d", gap)) gap = 0;   // 0: long random gaps
        if (!$value$plusargs("dump=%d", dump)) dump = 0;
        // (The first draw from seeds 1, 2, 3 ... is the same modulo 20.)
        unwritten = $random(seed);
        start = {$random(seed)} % 20;
        addr_h = $random(seed);
        addr_d = $random(seed);
    end

    always @(posedge clk) begin
        #1;
        ticks = ticks + 1;
        if (dut.pop_h) begin for (i = 0; i < 15; i = i + 1) qh[i] = qh[i + 1]; nh = nh - 1; end
        if (dut.pop_d) begin for (i = 0; i < 15; i = i + 1) qd[i] = qd[i + 1]; nd = nd - 1; end
        if (dut.push_h) up = up + 1;
        if (dut.push_d) down = down + 1;
        if (dump && !dut.rst) $display("S %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d", dut.at_h, dut.s_h, (dut.edge_h - dut.now_h) & 12'hFFF, dut.cnt_h, dut.k_h, dut.oe_h[1:0], dut.ov_h[1:0], dut.at_d, dut.s_d, (dut.edge_d - dut.now_d) & 12'hFFF, dut.cnt_d, dut.k_d, dut.oe_d[1:0], dut.ov_d[1:0], dut.at_w, dut.s_w, (dut.edge_w - dut.now_w) & 12'hFFF, dut.cnt_w, dut.k_w, dut.bus[1:0], dut.held_h[15:0], dut.m_ph, dut.m_n, dut.m_pend, dut.m_run, dut.valid_h, dut.valid_d);
        {valid_w, data_w, ctl_w} = $random(seed);
        other = $random(seed);
        // Each side now and then queues a byte and its parity entry; the
        // parity is right or, rarely, wrong: the chip does not check it.
        if (quiet_h != 0) quiet_h = quiet_h - 1;
        else if (nh < 14) begin
            b = $random(seed);
            qh[nh] = b; qh[nh + 1] = {7'd0, ~^b ^ ({$random(seed)} % 20 == 0)};
            nh = nh + 2;
            quiet_h = gap ? {$random(seed)} % gap : ({$random(seed)} % 3 == 0) ? {$random(seed)} % 9000 : {$random(seed)} % 600;
        end
        if (quiet_d != 0) quiet_d = quiet_d - 1;
        else if (nd < 14) begin
            b = $random(seed);
            qd[nd] = b; qd[nd + 1] = {7'd0, ~^b};
            nd = nd + 2;
            quiet_d = gap ? {$random(seed)} % gap : ({$random(seed)} % 3 == 0) ? {$random(seed)} % 9000 : {$random(seed)} % 600;
        end
        if (up + down >= want * 2 || ticks >= max_ticks) begin
            $display("OK start %0d up %0d down %0d ticks %0d", start, up / 2, down / 2, ticks);
            $finish;
        end
    end
endmodule
