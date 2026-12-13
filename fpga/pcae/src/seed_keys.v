// The two buttons, and the serial port's stand-ins for them, to the seed.
//
//   One button      one seed back (S1) or on (S2); held, it repeats after REP_FIRST frames, every
//                   REP_EVERY frames. Held for T_FAST frames the step becomes 0x10, held for
//                   T_FASTER frames 0x100: the last hex digit, then the last two, stand still.
//   Both buttons    held for T_HOME frames: seed 0. Still held after T_RAND frames: a random seed.
//                   After that nothing happens until both buttons are up again, so the button
//                   that is let go last does not count as a press.
//
// Two buttons down for less than T_HOME frames do nothing, so that S1 and S2 pressed quickly one
// after the other do not send the seed home by accident.
//
// x_prev and x_next step by one, x_again builds the same seed again, x_home and x_rand do what the
// two buttons do. All are pulses of one clock and take effect at the next frame tick.
//
// The random seed is the state of a 32-bit shift register that never stops; when it is taken
// depends on the moment a hand lets go or a byte arrives, counted in clocks.
module seed_keys #(
    parameter [31:0] BOOT_SEED = 32'd0,
    parameter REP_FIRST = 40, REP_EVERY = 8,        // frames (60 a second)
    parameter T_FAST = 300, T_FASTER = 600,
    parameter T_HOME = 15, T_RAND = 120
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        frame_tick,      // one pulse a frame; the buttons are sampled on it
    input  wire        btn_prev_n,
    input  wire        btn_next_n,
    input  wire        x_prev,
    input  wire        x_next,
    input  wire        x_again,
    input  wire        x_home,
    input  wire        x_rand,
    output reg  [31:0] seed = BOOT_SEED,
    output reg         load = 0,        // pulse: build the world of `seed`
    output reg  [7:0]  osd_cnt = 0      // frames the seed read-out stays on
);
    localparam [5:0] REP_TOP = REP_FIRST - 1, REP_BACK = REP_FIRST - REP_EVERY;

    reg [31:0] lfsr = 32'h1;            // x^32 + x^22 + x^2 + x + 1
    always @(posedge clk) lfsr <= {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};

    reg [2:0] bp = 3'b111, bn = 3'b111;             // synchronised, active low
    wire prev = ~bp[2], next = ~bn[2];
    reg  booted = 0;
    reg  xp = 0, xn = 0, xa = 0, xh = 0, xr = 0;

    reg [5:0] rep = 0;                  // frames into the press; runs round the last REP_EVERY
    reg [9:0] held = 0;                 // frames one button has been down, up to T_FASTER
    reg [1:0] gear = 0;                 // 0: step 1, 1: step 0x10, 2: step 0x100
    reg [6:0] both = 0;                 // frames both buttons have been down, up to T_RAND
    reg       lock = 0;                 // the two buttons have acted: wait for both to be up
    reg       gone = 0;                 // ... and the random seed has been taken, or one came up

    wire        remote = xp ^ xn;
    wire        down   = remote ? xp : prev;
    wire [31:0] inc    = (remote || gear == 2'd0) ? 32'h1 : (gear == 2'd1) ? 32'h10 : 32'h100;
    wire [31:0] seed_step = down ? seed - inc : seed + inc;

    always @(posedge clk) begin
        load <= 1'b0;
        if (x_prev)  xp <= 1'b1;
        if (x_next)  xn <= 1'b1;
        if (x_again) xa <= 1'b1;
        if (x_home)  xh <= 1'b1;
        if (x_rand)  xr <= 1'b1;
        if (rst) begin
            booted <= 1'b0;
        end else if (!booted) begin
            booted <= 1'b1; load <= 1'b1; osd_cnt <= 8'd240;
        end else if (frame_tick) begin               // 60 Hz sampling doubles as debounce
            bp <= {bp[1:0], btn_prev_n};
            bn <= {bn[1:0], btn_next_n};
            if (osd_cnt != 0) osd_cnt <= osd_cnt - 8'd1;
            xp <= 1'b0; xn <= 1'b0; xa <= 1'b0; xh <= 1'b0; xr <= 1'b0;

            // the buttons' own state
            if (prev && next) begin
                rep <= 0; held <= 0; gear <= 0;
                if (both != T_RAND) both <= both + 7'd1;
                if (both == T_HOME - 1) lock <= 1'b1;
                if (both == T_RAND - 1) gone <= 1'b1;
            end else begin
                both <= 0;
                if (lock) begin
                    gone <= 1'b1;
                    if (!prev && !next) begin lock <= 1'b0; gone <= 1'b0; end
                end
                if ((prev ^ next) && !lock) begin
                    rep <= (rep == REP_TOP) ? REP_BACK : rep + 6'd1;
                    if (held != T_FASTER) held <= held + 10'd1;
                    if (held == T_FAST - 1)   gear <= 2'd1;
                    if (held == T_FASTER - 1) gear <= 2'd2;
                end else begin
                    rep <= 0; held <= 0; gear <= 0;
                end
            end

            // what happens to the seed this frame
            if (remote) begin
                seed <= seed_step;
                load <= 1'b1; osd_cnt <= 8'd240;
            end else if (xr) begin
                seed <= lfsr;
                load <= 1'b1; osd_cnt <= 8'd240;
            end else if (xh) begin
                seed <= 32'd0;
                load <= 1'b1; osd_cnt <= 8'd240;
            end else if (xa) begin
                load <= 1'b1; osd_cnt <= 8'd240;
            end else if (prev && next) begin
                if (both == T_HOME - 1 && !lock) begin
                    seed <= 32'd0;
                    load <= 1'b1; osd_cnt <= 8'd240;
                end else if (both == T_RAND - 1 && !gone) begin
                    seed <= lfsr;
                    load <= 1'b1; osd_cnt <= 8'd240;
                end
            end else if ((prev ^ next) && !lock && (rep == 0 || rep == REP_TOP)) begin
                seed <= seed_step;
                load <= 1'b1; osd_cnt <= 8'd240;
            end
        end
    end
endmodule
