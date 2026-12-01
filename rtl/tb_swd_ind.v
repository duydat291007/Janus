// Simulates the SWD proof harness, swd_ind.sv built with SWD_SIM, on random
// inputs. The proof shows its claims can never fail; this shows that the
// transactions really happen under the same assumptions, and checks every
// assertion on long runs.
//
// Run by sim_swd.sh. +half=N is the half period, +seed=N the random seed,
// +ticks=N ends the run, +trace=N prints the first N ticks, and +reqs=N
// makes about N of every 16 host bytes a well-formed request. A failed
// assertion prints "ERROR:".
`timescale 1ns/1ps
module tb_swd_ind;
    reg clk = 0;
    always #5 clk = ~clk;

    integer    seed, half, max_ticks, trace, reqs;
    integer    ticks = 0, i;
    integer    requests = 0, reads = 0, writes = 0, naks = 0, bad_acks = 0, stores = 0;
    reg [10:0] HALF;
    reg [5:0]  start;
    reg [31:0] unwritten;

    // Both queues as the chip presents them: the head stays until taken.
    reg [7:0]  qc [0:15], qt [0:15];
    integer    nc = 0, nt = 0;
    wire       valid_c = nc != 0, valid_t = nt != 0;
    wire [7:0] data_c = qc[0], data_t = qt[0];
    reg        valid_w = 0;
    reg [7:0]  data_w = 0;

    swd_ind dut (.clk(clk), .HALF(HALF), .start(start), .unwritten(unwritten),
        .valid_c(valid_c), .valid_t(valid_t), .data_c(data_c), .data_t(data_t),
        .valid_w(valid_w), .data_w(data_w));

    // A host byte: a well-formed request (start 1, stop 0, park 1, right
    // parity) about reqs times in 16, otherwise anything.
    function [7:0] host_byte(input [31:0] r);
        reg [3:0] f;
        begin
            f = r[3:0];
            if (r[11:8] < reqs) host_byte = {1'b1, 1'b0, ^f, f, 1'b1};
            else host_byte = r[23:16];
        end
    endfunction

    initial begin
        if (!$value$plusargs("seed=%d", seed)) seed = 1;
        if (!$value$plusargs("half=%d", half)) half = 7;
        if (!$value$plusargs("ticks=%d", max_ticks)) max_ticks = 200000;
        if (!$value$plusargs("trace=%d", trace)) trace = 0;
        if (!$value$plusargs("reqs=%d", reqs)) reqs = 10;
        HALF = half;
        start = {$random(seed)} % 17;
        unwritten = $random(seed);
    end

    always @(negedge clk) if (ticks < trace)
        $display("%5d C@%0d s%0d k%0d cnt%0d | h2@%0d s%0d k%0d | T@%0d s%0d k%0d | W@%0d s%0d | CK%b IO%b | oeC%b ovC%b oeT%b ovT%b | rx %h %h %h v%0d%0d%0d",
                 ticks, dut.at_c, dut.s_c, dut.k_c, dut.cnt_c, dut.h2_at, dut.h2_s, dut.h2_k,
                 dut.at_t, dut.s_t, dut.k_t, dut.at_w, dut.s_w, dut.bus[0], dut.bus[1],
                 dut.oe_c[1:0], dut.ov_c[1:0], dut.oe_t[1:0], dut.ov_t[1:0],
                 dut.rx_c, dut.rx_t, dut.rx_w, dut.viol_c, dut.viol_t, dut.viol_w);

    // Inputs change just after a clock, so the harness sees them settled when
    // it checks at the falling edge and the harts take them at the next clock.
    always @(posedge clk) begin
        #1;
        ticks = ticks + 1;
        if (dut.pop_c) begin
            for (i = 0; i < 15; i = i + 1) qc[i] = qc[i + 1];
            nc = nc - 1;
        end
        if (dut.pop_t) begin
            for (i = 0; i < 15; i = i + 1) qt[i] = qt[i + 1];
            nt = nt - 1;
        end
        if (dut.push_c || dut.push_t) stores = stores + 1;
        if (dut.at_c == dut.PC_REQ && dut.s_c == dut.S_GAP && dut.k_c == 7
                && dut.rx_c[0] && !dut.rx_c[6]) requests = requests + 1;
        if (dut.at_c == dut.PC_RBYTE && dut.s_c == dut.S_EXEC) reads = reads + 1;
        if (dut.at_c == dut.PC_WBITS && dut.s_c == dut.S_EXEC) writes = writes + 1;
        if (dut.at_c == dut.PC_NAK2 && dut.s_c == dut.S_EXEC) naks = naks + 1;
        if (dut.at_c == dut.PC_BRBAD && dut.s_c == dut.S_EXEC) bad_acks = bad_acks + 1;
        // Fill the queues now and then, in bursts, and leave them empty too.
        if (nc < 15 && {$random(seed)} % 8 == 0) begin
            qc[nc] = host_byte($random(seed));
            nc = nc + 1;
        end
        if (nt < 15 && {$random(seed)} % 8 == 0) begin
            qt[nt] = $random(seed);
            nt = nt + 1;
        end
        {valid_w, data_w} = $random(seed);
        if (ticks >= max_ticks) begin
            $display("OK seed %0d half %0d requests %0d reads %0d writes %0d naks %0d bad_acks %0d stores %0d ticks %0d",
                     seed, half, requests, reads / 4, writes / 4, naks, bad_acks, stores, ticks);
            $finish;
        end
    end
endmodule
