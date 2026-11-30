// Simulates the chip proof harness, chip_ind.sv built with CHIP_SIM, with a
// random host: every kind of frame, cut short or run long, at SCK speeds from
// clk/8 down, CS toggled between and inside bytes, SCK toggled while CS is
// high, and resets. The harts' outputs are random (hart_free.v). The proof
// shows its claims can never fail; this shows the frames really do what the
// claims describe, and checks every assertion once a tick on long runs.
//
// Run by sim_chip_ind.sh. +seed=N picks the random seed (and W and U), +frames=N
// ends the run, +trace=1 prints each frame. A failed assertion prints
// "ERROR:"; the summary line starts "OK".
`timescale 1ns/1ps
module tb_chip_ind;
    reg clk = 0;
    always #5 clk = ~clk;

    reg       sck = 0, mosi = 0, cs = 1, rst_n = 0, ena = 1, U = 0, t_pick = 0, r_pick = 0;
    reg [7:0] uio_in = 0;
    reg [4:0] ui_hi = 0;
    reg [5:0] W = 0;
    integer   seed, seed0, want, trace, i, n, len, op, k;
    integer   ticks = 0, frames = 0, bytes = 0, bits_checked = 0, w_writes = 0, reg_writes = 0;
    integer   tx_taken = 0, tx_seen = 0, rx_read = 0, rx_followed = 0, overflows = 0, resets = 0, lost = 0;
    integer   aborts = 0, races = 0;
    reg [7:0] f [0:31];

    chip_ind dut (.clk(clk), .sck(sck), .mosi(mosi), .cs(cs), .rst_n(rst_n), .ena(ena),
                  .uio_in(uio_in), .ui_hi(ui_hi), .W(W), .U(U), .t_pick(t_pick), .r_pick(r_pick));

    // The program memory's latches power up holding something; X in simulation.
    genvar g;
    generate
        for (g = 0; g < 64; g = g + 1) begin : power_up
            initial dut.chip.word[g].bits = $random;
        end
    endgenerate

    // What the harness saw, counted once a tick.
    always @(negedge clk) begin
        if (dut.rise && dut.m_known && !dut.por) bits_checked = bits_checked + 1;
        if (dut.w_now) w_writes = w_writes + 1;
        if (dut.reg_u) reg_writes = reg_writes + 1;
        if (dut.t_take) tx_taken = tx_taken + 1;
        if (dut.t_trk && dut.t_pop && dut.t_pos == 0 && !dut.u_tx_clear) tx_seen = tx_seen + 1;
        if (dut.r_pop) rx_read = rx_read + 1;
        if (dut.r_trk && dut.r_gone) rx_followed = rx_followed + 1;
        if (dut.d_valid && !dut.r_take && !dut.g_ovf) overflows = overflows + 1;
        if (dut.g_lost) lost = lost + 1;
        // A read of a byte sent as empty, with an entry arrived since.
        if (dut.ev_read && dut.m_cmd[0] == U && !dut.m_shown && dut.rc != 0) begin
            races = races + 1;
            if (trace || races == 1) $display("RACE at %0t: a read of an empty queue, and %0d entries since", $time, dut.rc);
        end
    end

    // Inputs change 1 ns after a rising edge, so each holds for a whole tick.
    task tick;
        begin
            @(posedge clk);
            #1;
            ticks = ticks + 1;
            if ({$random(seed)} % 8 == 0) uio_in = $random(seed);
            ui_hi = $random(seed);
            ena = $random(seed);
            t_pick = {$random(seed)} % 3 == 0;
            r_pick = {$random(seed)} % 3 == 0;
        end
    endtask

    task hold(input integer t);
        begin
            repeat (t) tick;
        end
    endtask

    // A half period: mostly near the fastest allowed, clk/8, sometimes slow.
    function integer half(input integer dummy);
        begin
            case ({$random(seed)} % 8)
                0: half = 4 + {$random(seed)} % 40;
                1, 2: half = 5 + {$random(seed)} % 4;
                default: half = 4;
            endcase
        end
    endfunction

    // One bit: SCK is low on entry and has been for this tick at least.
    // MOSI changes now, while SCK is low; SCK rises after the low half.
    task send_bit(input b);
        begin
            mosi = b;
            hold(half(0));
            sck = 1;
            hold(half(0));
            sck = 0;
        end
    endtask

    // Send len bytes of f, then raise CS. With cut >= 0, CS rises after that
    // many bits instead, on a tick SCK is low.
    task frame(input integer len, input integer cut);
        integer b, j;
        begin
            cs = 0;
            for (b = 0; b < len && cut != 0; b = b + 1) begin
                for (j = 7; j >= 0 && cut != 0; j = j - 1) begin
                    send_bit(f[b][j]);
                    if (cut > 0) cut = cut - 1;
                end
                bytes = bytes + 1;
            end
            hold(1 + {$random(seed)} % 3);
            cs = 1;
            frames = frames + 1;
        end
    endtask

    // Between frames: CS high, SCK still or toggling within its rules.
    task gap;
        integer t;
        begin
            t = 1 + {$random(seed)} % 12;
            if ({$random(seed)} % 6 == 0) begin
                repeat (1 + {$random(seed)} % 3) begin
                    mosi = $random(seed);
                    hold(4);
                    sck = 1;
                    hold(4 + {$random(seed)} % 4);
                    sck = 0;
                end
                hold(4);
            end
            hold(t);
        end
    endtask

    task reset_chip;
        begin
            hold(3);
            rst_n = 0;
            hold(1 + {$random(seed)} % 3);
            rst_n = 1;
            hold(10);
            resets = resets + 1;
        end
    endtask

    initial begin
        if (!$value$plusargs("seed=%d", seed)) seed = 1;
        seed0 = seed;
        if (!$value$plusargs("frames=%d", want)) want = 2000;
        if (!$value$plusargs("trace=%d", trace)) trace = 0;
        // The harts' random outputs draw from $random too; start them apart.
        repeat (seed % 97) i = $random;
        // The first draws from a small seed share their low bits; skip them.
        repeat (8) i = $random(seed);
        W = $random(seed);
        U = $random(seed);
        rst_n = 0;
        hold(2);
        rst_n = 1;
        hold(10);
        while (frames < want) begin
            op = {$random(seed)} % 16;
            f[0] = {4'd0, 3'd0, 1'b0};
            for (i = 1; i < 32; i = i + 1) f[i] = $random(seed);
            // The first byte: a frame type, any middle bits, and a hart.
            case (op)
                0, 1:  begin f[0][7:4] = 4'h1; len = 6;          // program word
                             if ({$random(seed)} % 3 == 0) f[1][5:0] = W; end
                2, 3:  begin f[0][7:4] = 4'h2; len = 4;          // register
                             if ({$random(seed)} % 2) f[1][3:0] = 6 + {$random(seed)} % 5; end
                4:     begin f[0][7:4] = 4'h3; len = 2; end      // control
                5, 6:  begin f[0][7:4] = 4'h4; len = 3; end      // push
                7, 8, 9: begin f[0][7:4] = 4'h5; len = 2 + {$random(seed)} % 20; end   // read
                10:    begin f[0][7:4] = 4'h6; len = 3; end      // status
                11:    begin f[0][7:4] = 4'h7; len = 7; end      // where
                default: begin f[0][7:4] = (op == 12) ? 4'h0 : 8 + {$random(seed)} % 8;
                         len = 1 + {$random(seed)} % 8; end
            endcase
            f[0][3:0] = $random(seed);
            if ({$random(seed)} % 4 == 0) f[0][0] = U;
            // Sometimes longer or shorter than its format.
            if ({$random(seed)} % 12 == 0) len = len + 1 + {$random(seed)} % 4;
            if ({$random(seed)} % 16 == 0 && len > 1) len = 1 + {$random(seed)} % (len - 1);
            k = -1;
            if ({$random(seed)} % 25 == 0) begin
                k = {$random(seed)} % (8 * len);
                aborts = aborts + 1;
            end
            if (trace) $display("%0d: frame %h %h %h %h len %0d cut %0d", ticks, f[0], f[1], f[2], f[3], len, k);
            frame(len, k);
            gap;
            if ({$random(seed)} % 300 == 0) reset_chip;
        end
        hold(20);
        $display("OK seed %0d W %0d U %0d frames %0d bytes %0d bits %0d word_writes %0d reg_writes %0d tx_taken %0d tx_followed %0d rx_read %0d rx_followed %0d overflows %0d resets %0d aborts %0d races %0d ticks %0d lost %0d",
                 seed0, W, U, frames, bytes, bits_checked, w_writes, reg_writes, tx_taken, tx_seen,
                 rx_read, rx_followed, overflows, resets, aborts, races, ticks, lost);
        $finish;
    end
endmodule
