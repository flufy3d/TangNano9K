// seed_keys alone, with the frame tick every 8 clocks and the times it has on the board:
//   iverilog -g2012 -o sim_build/tb_keys tb_keys.v ../src/seed_keys.v && vvp sim_build/tb_keys
// Presses, holds through both speed changes, the two buttons together (short overlap, seed 0,
// random seed, letting go one at a time) and the serial stand-ins. Prints PASS or the failures.
`timescale 1ns/1ps
module tb_keys;
    reg clk = 0; always #5 clk = ~clk;
    reg rst = 1, tick = 0, s1 = 0, s2 = 0;          // s1, s2: 1 = pressed
    reg x_prev = 0, x_next = 0, x_again = 0, x_home = 0, x_rand = 0;
    wire [31:0] seed; wire load; wire [7:0] osd;
    seed_keys dut (.clk(clk), .rst(rst), .frame_tick(tick), .btn_prev_n(~s1), .btn_next_n(~s2),
                   .x_prev(x_prev), .x_next(x_next), .x_again(x_again), .x_home(x_home), .x_rand(x_rand),
                   .seed(seed), .load(load), .osd_cnt(osd));

    integer div = 0, loads = 0, fails = 0;
    reg [31:0] lfsr_d = 0, rand_want = 0;
    always @(posedge clk) begin
        div <= (div == 7) ? 0 : div + 1;
        tick <= (div == 7);
        lfsr_d <= dut.lfsr;
        if (load) begin loads = loads + 1; rand_want = lfsr_d; end   // the shift register as it was taken
    end

    task frames(input integer n); integer i; begin
        for (i = 0; i < n; i = i + 1) @(negedge tick);
    end endtask
    task check(input [31:0] want_seed, input integer want_loads, input [255:0] what); begin
        if (seed !== want_seed || loads != want_loads) begin
            fails = fails + 1;
            $display("FAIL %0s: seed %08x (want %08x), loads %0d (want %0d)", what, seed, want_seed, loads, want_loads);
        end
        loads = 0;
    end endtask
    task pulse(input integer which); begin
        @(negedge clk);
        x_prev = which == 0; x_next = which == 1; x_again = which == 2; x_home = which == 3; x_rand = which == 4;
        @(negedge clk);
        x_prev = 0; x_next = 0; x_again = 0; x_home = 0; x_rand = 0;
        frames(2);
    end endtask

    reg [31:0] r1;
    initial begin
        repeat (4) @(negedge clk); rst = 0;
        frames(3);            check(32'd0, 1, "boot");

        // single presses, both ways, through zero
        s2 = 1; frames(5); s2 = 0; frames(6);   check(32'd1, 1, "S2 once");
        s1 = 1; frames(5); s1 = 0; frames(6);   check(32'd0, 1, "S1 once");
        s1 = 1; frames(5); s1 = 0; frames(6);   check(32'hFFFFFFFF, 1, "S1 below zero");
        s2 = 1; frames(5); s2 = 0; frames(6);   check(32'd0, 1, "S2 back to zero");

        // held: the first repeat comes 39 frames after the press, then one every 8
        s2 = 1; frames(39); s2 = 0; frames(6);  check(32'd1, 1, "held 39 frames");
        s2 = 1; frames(40); s2 = 0; frames(6);  check(32'd3, 2, "held 40 frames");
        s2 = 1; frames(48); s2 = 0; frames(6);  check(32'd6, 3, "held 48 frames");
        s1 = 1; frames(48); s1 = 0; frames(6);  check(32'd3, 3, "S1 held 48 frames");
        s1 = 1; frames(48); s1 = 0; frames(6);  check(32'd0, 3, "S1 held 48 frames again");

        // held 300 frames: 34 steps of 1 (frames 0, 39, 47, ... 295); the step at frame 303 is 0x10
        s2 = 1; frames(300); s2 = 0; frames(6); check(32'd34, 34, "held 5 s");
        s1 = 1; frames(300); s1 = 0; frames(6); check(32'd0, 34, "S1 held 5 s");
        s2 = 1; frames(304); s2 = 0; frames(6); check(32'd34 + 32'h10, 35, "held 5 s and one step");
        s1 = 1; frames(304); s1 = 0; frames(6); check(32'd0, 35, "S1 the same");
        // held 600 frames: 38 steps of 0x10 more (frames 303 ... 599); the step at 607 is 0x100
        s2 = 1; frames(600); s2 = 0; frames(6); check(32'd34 + 38 * 16, 72, "held 10 s");
        s2 = 1; frames(608); s2 = 0; frames(6); check(2 * (34 + 38 * 16) + 32'h100, 73, "held 10 s and one step");
        s1 = 1; frames(608); s1 = 0; frames(6); check(32'd34 + 38 * 16, 73, "S1 the same");
        s1 = 1; frames(600); s1 = 0; frames(6); check(32'd0, 72, "S1 held 10 s");
        // held 720 frames: 15 steps of 0x100 (frames 607 ... 719)
        s2 = 1; frames(720); s2 = 0; frames(6); check(32'd34 + 38 * 16 + 15 * 256, 87, "held 12 s");
        // let go and press again: back to steps of 1
        s2 = 1; frames(5); s2 = 0; frames(6);   check(32'd35 + 38 * 16 + 15 * 256, 1, "one press after the long hold");
        s1 = 1; frames(5); s1 = 0; frames(6);   loads = 0;
        s1 = 1; frames(720); s1 = 0; frames(6); check(32'd0, 87, "S1 held 12 s");

        // both down for less than a quarter second: no way home. S2, S1 on top for 10 frames, S1 up.
        s2 = 1; frames(5); s1 = 1; frames(10); s1 = 0; frames(5); s2 = 0; frames(6);
        check(32'd2, 2, "short overlap");          // S2 counted before and after the overlap
        // S2 then S1 quickly, overlapping 3 frames: one on, one back
        s2 = 1; frames(6); s1 = 1; frames(3); s2 = 0; frames(6); s1 = 0; frames(6);
        check(32'd2, 2, "S2 then S1 overlapping");

        // both, one landing 3 frames early: a step, then seed 0 once they have been down 15 frames
        s2 = 1; frames(3); s1 = 1; frames(13); check(32'd3, 1, "both, before the quarter second");
        frames(6);                             check(32'd0, 1, "both: seed 0");
        // S1 up first, S2 stays down a long time: nothing more
        s1 = 0; frames(700);                   check(32'd0, 0, "S2 left down after both");
        s2 = 0; frames(6);
        s2 = 1; frames(5); s2 = 0; frames(6);  check(32'd1, 1, "S2 after both were up");

        // both for 2 s: seed 0, then a random seed, then nothing however long they stay down
        s1 = 1; s2 = 1; frames(100);           check(32'd0, 1, "both again: seed 0");
        frames(15);                            check(32'd0, 0, "both, before 2 s");
        frames(10);                            r1 = seed;
        check(rand_want, 1, "both for 2 s: random seed");
        if (r1 === 32'd0 || r1 === 32'd1) begin fails = fails + 1; $display("FAIL random seed %08x", r1); end
        frames(900);                           check(r1, 0, "both left down");
        s2 = 0; frames(300);                   check(r1, 0, "S1 left down after the random seed");
        s2 = 1; frames(300);                   check(r1, 0, "S2 down again without both having been up");
        s1 = 0; s2 = 0; frames(6);

        // both for seed 0, one up, both again for long: no random seed until both have been up
        s1 = 1; s2 = 1; frames(30);            check(32'd0, 1, "both a third time");
        s1 = 0; frames(10); s1 = 1; frames(300); check(32'd0, 0, "both again without both having been up");
        s1 = 0; s2 = 0; frames(6);
        s1 = 1; frames(5); s1 = 0; frames(6);  check(32'hFFFFFFFF, 1, "S1 after that");

        // the serial stand-ins
        pulse(1); check(32'd0, 1, "x_next");
        pulse(1); pulse(1); check(32'd2, 2, "x_next twice");
        pulse(0); check(32'd1, 1, "x_prev");
        pulse(2); check(32'd1, 1, "x_again");
        pulse(4); r1 = seed; check(rand_want, 1, "x_rand");
        frames(7); pulse(4); check(rand_want, 1, "x_rand again");
        if (r1 === seed) begin fails = fails + 1; $display("FAIL x_rand gave %08x twice", r1); end
        pulse(3); check(32'd0, 1, "x_home");
        // a serial step while a button is held far into the fast range is still a step of one
        s2 = 1; frames(650); loads = 0; r1 = seed;
        @(negedge tick); pulse(1); s2 = 0; frames(6);
        if (seed[7:0] !== r1[7:0] + 8'd1) begin fails = fails + 1; $display("FAIL x_next under a held button: %08x after %08x", seed, r1); end

        if (osd == 0) begin fails = fails + 1; $display("FAIL read-out off right after a change"); end
        frames(240);
        if (osd != 0) begin fails = fails + 1; $display("FAIL read-out still on after 4 s"); end
        if (fails == 0) $display("PASS"); else $display("FAILED: %0d", fails);
        $finish;
    end
endmodule
