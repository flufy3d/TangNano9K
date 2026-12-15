// Burst controller for the two in-package PSRAM dies of the GW1NR-9 QN88P (Tang Nano 9K):
// 2 x W955D8MBYA HyperRAM, 8 bit DDR each, 8 MB together.
//
// Both dies get the same command and address, so one clock carries 32 bits:
//   {die 1 first byte, die 1 second byte, die 0 first byte, die 0 second byte}
// and the memory looks like 2^21 words of 32 bits. A burst is `len` consecutive words.
//
//   write: raise `start` with rw=0. A word is taken from `wdata` in every cycle `wreq` is high.
//   read:  raise `start` with rw=1. Each word arrives on `rdata` with `rvalid` high.
// `start` is only looked at while `busy` is low. A burst costs about 17 clocks on top of its
// words.
//
// A BURST MUST STAY INSIDE ONE BLOCK OF 64 WORDS (addr[20:6] the same for all its words).
// Measured on the board: these dies ignore the "linear burst" command bit and the hybrid
// setting and always wrap around at the configured length, 64 words at most. A burst that
// runs past the end of its block continues at the start of the same block.
// (Chip select must also not stay low longer than 4 us, as the dies refresh themselves
// between bursts; 64 words take 1.2 us at 67.5 MHz.)
//
// Clocking is 1:1: the logic clock is the memory clock, `clk_p` is the same clock about 90
// degrees late and makes the memory clock pin. The dies are set to a fixed double latency so
// both always answer in step.
//
// The cycle-level timing (when clock enable, command, data and RWDS change) follows Feng Zhou's
// single-word controller for this board, github.com/zf3/psram-tang-nano-9k (Apache-2.0).
// This file is a new burst / two-die design around that timing.
module psram #(
    parameter FREQ    = 67_500_000,   // clk frequency, for the power-up wait
    parameter LATENCY = 3             // initial latency: 3 up to 83 MHz, 4 up to 104 MHz
) (
    input  wire        clk,
    input  wire        clk_p,
    input  wire        resetn,
    output wire        busy,          // also high during power-up configuration
    input  wire        start,
    input  wire        rw,            // 1 = read
    input  wire [20:0] addr,          // word index
    input  wire [6:0]  len,           // words in the burst, 1..64
    output wire        wreq,
    input  wire [31:0] wdata,
    output reg  [31:0] rdata,
    output reg         rvalid = 0,

    // diagnostics, sticky until `diag_clr`
    input  wire        diag_clr,
    output reg  [1:0]  diag_early = 0,   // per die: read strobe seen on the rising-edge sample
    output reg  [1:0]  diag_late = 0,    // per die: read strobe seen on the falling-edge sample
    output reg         diag_timeout = 0, // a read burst did not deliver all its words
    output reg         diag_split = 0,   // the dies drifted more than one clock apart
    output reg  [1:0]  diag_lat1x = 0,   // per die: RWDS did not announce double latency

    output wire [1:0]  O_psram_ck,
    output wire [1:0]  O_psram_ck_n,
    inout  wire [1:0]  IO_psram_rwds,
    inout  wire [15:0] IO_psram_dq,
    output wire [1:0]  O_psram_cs_n
);
    localparam [3:0] CR_LAT = (LATENCY == 4) ? 4'b1111 : (LATENCY == 5) ? 4'b0000 :
                              (LATENCY == 6) ? 4'b0001 : 4'b1110;
    // configuration register 0: normal power, default drive strength, latency code,
    // fixed double latency, plain wrap, 128-byte wrap length (the longest there is)
    localparam [15:0] CR0    = {8'h8F, CR_LAT, 4'hC};
    localparam [47:0] CR0_CA = 48'h6000_0100_0000;    // write, register space, address of CR0
    // Cycle numbers: the command's three words sit in q0/q1 during cycles 1, 2 and 3. A value
    // in q0/q1 during cycle k is on the pins during cycle k+2.
    localparam integer WR_AT  = 2 + 2 * LATENCY;      // cycle in which the first write word is taken
    localparam integer ARM_AT = 5 + 2 * LATENCY;      // from the next cycle a read strobe can show up
    localparam integer GAP    = 3;                    // clocks chip select stays high between bursts

    localparam [2:0] S_POWER = 3'd0, S_CONFIG = 3'd1, S_IDLE = 3'd2, S_WRITE = 3'd3,
                     S_READ = 3'd4, S_END = 3'd5;
    reg [2:0]  state = S_POWER;
    reg [7:0]  cyc = 0;
    reg [6:0]  left = 0;              // words still to move
    reg [47:0] sr = 0;                // command, 16 bits leave per clock
    reg [15:0] q0 = 0, q1 = 0;        // what each die's DQ pins send: {first byte, second byte}
    reg        cs_n = 1, ck_e = 0, dq_oen = 1, rwds_oen = 1;
    reg        rd_armed = 0;

    // each clock brings two samples per pin: `ris` (taken first) and `fal` (half a clock later)
    wire [1:0]  rwds_ris, rwds_fal;
    wire [15:0] in_ris, in_fal;       // die 1 in the top byte, die 0 in the low byte

    // power-up wait, 160 us
    localparam integer INIT_TICKS = FREQ / 1000 * 160 / 1000;
    reg [15:0] init_cnt = 0;
    wire       init_done = (init_cnt == INIT_TICKS);

    assign busy = (state != S_IDLE);
    assign wreq = (state == S_WRITE) && (cyc >= WR_AT);

    // ---------------------------------------------------------------- read data, per die
    // A die raises RWDS with the first byte of a word and drops it with the second. Depending
    // on the round-trip delay the first byte lands on the `ris` sample (the word is complete
    // in this clock) or on the `fal` sample (its second byte is the next clock's `ris`).
    reg  [1:0]  pend = 0;             // first byte taken from `fal`, waiting for the second
    reg  [15:0] hb = 0;               // that first byte
    wire [1:0]  v;                    // die has a word in this clock
    wire [31:0] w;
    reg  [1:0]  have = 0;             // one word held back while the other die catches up
    reg  [31:0] hold = 0;
    wire [1:0]  avail = have | v;
    wire        both  = avail[0] & avail[1];
    genvar d, i;
    generate for (d = 0; d < 2; d = d + 1) begin : g_asm
        wire early = rd_armed & rwds_ris[d] & ~rwds_fal[d];
        assign v[d] = pend[d] | early;
        assign w[16*d +: 16] = pend[d] ? {hb[8*d +: 8], in_ris[8*d +: 8]}
                                       : {in_ris[8*d +: 8], in_fal[8*d +: 8]};
        always @(posedge clk) begin
            pend[d] <= rd_armed & ~rwds_ris[d] & rwds_fal[d];
            hb[8*d +: 8] <= in_fal[8*d +: 8];
            if (diag_clr) begin diag_early[d] <= 1'b0; diag_late[d] <= 1'b0; end
            else begin
                if (early) diag_early[d] <= 1'b1;
                if (pend[d]) diag_late[d] <= 1'b1;
            end
            if (!rd_armed) have[d] <= 1'b0;
            else if (both) begin
                have[d] <= have[d] & v[d];
                if (v[d]) hold[16*d +: 16] <= w[16*d +: 16];
            end else if (v[d]) begin
                have[d] <= 1'b1;
                hold[16*d +: 16] <= w[16*d +: 16];
            end
        end
    end endgenerate

    // ---------------------------------------------------------------- sequencer
    always @(posedge clk) begin
        rvalid <= 1'b0;
        cyc    <= cyc + 8'd1;
        sr     <= {sr[31:0], 16'b0};
        q0     <= sr[47:32];
        q1     <= sr[47:32];
        if (!init_done) init_cnt <= init_cnt + 16'd1;
        if (diag_clr) begin diag_timeout <= 1'b0; diag_split <= 1'b0; diag_lat1x <= 2'b00; end

        case (state)
            S_POWER: if (init_done) begin
                cs_n <= 1'b0; dq_oen <= 1'b0; sr <= CR0_CA; cyc <= 0; state <= S_CONFIG;
            end
            S_CONFIG: begin                           // one register write, no latency
                if (cyc == 0) begin
                    ck_e <= 1'b1;
                    sr   <= {CR0_CA[31:0], CR0};      // the value follows the command directly
                end
                if (cyc == 3) begin cyc <= 0; state <= S_END; end
            end
            S_IDLE: if (start) begin
                // R/W#, memory space, linear burst (ignored, see above), then the word address
                sr <= {rw, 2'b01, 11'b0, addr[20:19], addr[18:3], 13'b0, addr[2:0]};
                cs_n <= 1'b0; dq_oen <= 1'b0;
                left <= len; cyc <= 0;
                state <= rw ? S_READ : S_WRITE;
            end
            S_WRITE: begin
                if (cyc == 0) ck_e <= 1'b1;
                if (cyc == 5 && !diag_clr) diag_lat1x <= diag_lat1x | ~rwds_fal;
                if (wreq) begin
                    rwds_oen <= 1'b0;                 // RWDS low: no byte masked
                    q0 <= wdata[15:0]; q1 <= wdata[31:16];
                    left <= left - 7'd1;
                    if (left == 7'd1) begin cyc <= 0; state <= S_END; end
                end
            end
            S_READ: begin
                if (cyc == 0) ck_e <= 1'b1;
                if (cyc == 3) dq_oen <= 1'b1;         // command sent, the bus goes to the dies
                if (cyc == 5 && !diag_clr) diag_lat1x <= diag_lat1x | ~rwds_fal;
                if (cyc == ARM_AT) rd_armed <= 1'b1;  // RWDS is low by now, its next rise is data
                if (rd_armed && both) begin
                    rdata  <= {have[1] ? hold[31:16] : w[31:16], have[0] ? hold[15:0] : w[15:0]};
                    rvalid <= 1'b1;
                    left   <= left - 7'd1;
                    if (left == 7'd1) begin cyc <= 0; state <= S_END; end
                end
                if (rd_armed && !both && ((have[0] & v[0]) | (have[1] & v[1])) && !diag_clr)
                    diag_split <= 1'b1;
                if (cyc == 8'd200) begin
                    if (!diag_clr) diag_timeout <= 1'b1;
                    cyc <= 0; state <= S_END;
                end
            end
            S_END: begin                              // the last word is leaving; then rest
                cs_n <= 1'b1; ck_e <= 1'b0; dq_oen <= 1'b1; rwds_oen <= 1'b1; rd_armed <= 1'b0;
                if (cyc == GAP - 1) state <= S_IDLE;
            end
            default: state <= S_POWER;
        endcase

        if (!resetn) begin
            state <= S_POWER; cs_n <= 1'b1; ck_e <= 1'b0; dq_oen <= 1'b1; rwds_oen <= 1'b1;
            rd_armed <= 1'b0; init_cnt <= 0;
        end
    end

    // The clock pin is made from clk_p. Its enable changes half a clock early so that it is
    // steady when clk_p samples it, wherever in the first half of the clock that edge falls.
    reg ck_e_p = 0;
    always @(negedge clk) ck_e_p <= ck_e;

    // ---------------------------------------------------------------- pins, one set per die
    generate for (d = 0; d < 2; d = d + 1) begin : g_die
        wire [15:0] dout = d ? q1 : q0;
        wire cs_q, ck_q, ckn_q, rwds_q, rwds_t;
        ODDR u_cs (.CLK(clk), .D0(cs_n), .D1(cs_n), .TX(1'b0), .Q0(cs_q), .Q1());
        assign O_psram_cs_n[d] = cs_q;
        ODDR u_ck (.CLK(clk_p), .D0(ck_e_p), .D1(1'b0), .TX(1'b0), .Q0(ck_q), .Q1());
        assign O_psram_ck[d] = ck_q;
        ODDR u_ckn (.CLK(clk_p), .D0(~ck_e_p), .D1(1'b1), .TX(1'b0), .Q0(ckn_q), .Q1());
        assign O_psram_ck_n[d] = ckn_q;
        ODDR u_rwds (.CLK(clk), .D0(1'b0), .D1(1'b0), .TX(rwds_oen), .Q0(rwds_q), .Q1(rwds_t));
        assign IO_psram_rwds[d] = rwds_t ? 1'bz : rwds_q;
        IDDR u_rwds_in (.CLK(clk), .D(IO_psram_rwds[d]), .Q0(rwds_ris[d]), .Q1(rwds_fal[d]));
        for (i = 0; i < 8; i = i + 1) begin : g_dq
            wire q, t;
            ODDR u_o (.CLK(clk), .D0(dout[8 + i]), .D1(dout[i]), .TX(dq_oen), .Q0(q), .Q1(t));
            assign IO_psram_dq[8*d + i] = t ? 1'bz : q;
            IDDR u_i (.CLK(clk), .D(IO_psram_dq[8*d + i]), .Q0(in_ris[8*d + i]), .Q1(in_fal[8*d + i]));
        end
    end endgenerate
endmodule
