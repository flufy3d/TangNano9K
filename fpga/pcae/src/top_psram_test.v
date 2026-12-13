// PSRAM self-test for the Tang Nano 9K. Nothing but the board is needed; results leave over
// the on-board USB serial port (115200 8N1).
//
// For each of the 16 phase settings of the memory clock it fills 2^AW words with a pattern,
// reads them back and prints one line. Phase 4 (90 degrees, the setting meant for real use)
// also waits 2 s between writing and reading, and prints the 64 words at address 0x80 raw.
//   Sss Pp Eeeeeee Mmmmmmmmm Nnnnnnn Fff
//   ss      sweep number
//   p       phase setting, the memory clock is p * 22.5 degrees late
//   eeeeee  words read back wrong
//   m...    OR of all wrong bits, {die 1 first byte, second byte, die 0 first byte, second byte}
//   nnnnnn  words received (should be 2^AW)
//   ff      flags: bit 7:6 a die did not announce double latency, 5 dies out of step,
//           4 a read burst timed out, 3:2 die 1/0 read strobe on the late sample,
//           1:0 die 1/0 read strobe on the early sample
// LEDs: 0-3 phase being tested, 4 on when the last finished phase had no error, 5 heartbeat.
module top_psram_test #(
    parameter AW       = 21,          // 2^AW words of 32 bits are tested (21 = all 8 MB)
    parameter UART_DIV = 586,         // 67.5 MHz / 115200
    parameter SETTLE   = 16,          // log2 of the clocks to wait after changing the phase
    parameter HOLD     = 27           // log2 of the clocks phase 4 waits between writing and reading (2 s)
) (
    input  wire        clk27,
    output wire [5:0]  led_n,
    output reg         uart_tx = 1'b1,
    // the in-package PSRAM: the tools connect these six ports by name, and only if all are there
    output wire [1:0]  O_psram_ck,
    output wire [1:0]  O_psram_ck_n,
    inout  wire [1:0]  IO_psram_rwds,
    inout  wire [15:0] IO_psram_dq,
    output wire [1:0]  O_psram_reset_n,
    output wire [1:0]  O_psram_cs_n
);
    localparam [6:0] BL = 7'd64;      // words per burst, one whole block
    localparam [3:0] DUMP_PHASE = 4'd4;   // this phase also waits before reading and dumps raw data

    // 27 MHz * 5 / 2 = 67.5 MHz, twice the LCD pixel clock
    reg  [3:0] phase = 0;
    wire clk, clk_p, pll_lock;
    rPLL #(
        .FCLKIN("27"), .IDIV_SEL(1), .FBDIV_SEL(4), .ODIV_SEL(8),
        .DYN_IDIV_SEL("false"), .DYN_FBDIV_SEL("false"), .DYN_ODIV_SEL("false"),
        .PSDA_SEL("0100"), .DYN_DA_EN("true"), .DUTYDA_SEL("1000"),
        .CLKOUT_FT_DIR(1'b1), .CLKOUTP_FT_DIR(1'b1), .CLKOUT_DLY_STEP(0), .CLKOUTP_DLY_STEP(0),
        .CLKFB_SEL("internal"), .CLKOUT_BYPASS("false"), .CLKOUTP_BYPASS("false"),
        .CLKOUTD_BYPASS("false"), .DYN_SDIV_SEL(2), .CLKOUTD_SRC("CLKOUT"), .CLKOUTD3_SRC("CLKOUT"),
        .DEVICE("GW1NR-9C")
    ) u_pll (
        .CLKOUT(clk), .LOCK(pll_lock), .CLKOUTP(clk_p), .CLKOUTD(), .CLKOUTD3(),
        .RESET(1'b0), .RESET_P(1'b0), .CLKIN(clk27), .CLKFB(1'b0),
        .FBDSEL(6'b0), .IDSEL(6'b0), .ODSEL(6'b0),
        // phase in sixteenths of a clock; the falling edge half a clock later; no fine delay
        .PSDA(phase), .DUTYDA(phase + 4'd8), .FDLY(4'b1111)
    );

    reg [7:0] rst_sr = 8'hFF;
    always @(posedge clk or negedge pll_lock)
        if (!pll_lock) rst_sr <= 8'hFF; else rst_sr <= {rst_sr[6:0], 1'b0};
    wire resetn = ~rst_sr[7];

    // ------------------------------------------------------------------ memory
    reg [7:0]  sweep = 0;
    wire        busy, wreq, rvalid;
    wire [31:0] rdata;
    reg         rw = 0;
    reg  [20:0] base = 0;
    wire        start;
    reg         diag_clr = 0;
    reg         ram_rst = 1;          // the dies are reset and configured again for every phase
    wire        ram_resetn = resetn & ~ram_rst;
    assign O_psram_reset_n = {2{ram_resetn}};
    wire [1:0]  diag_early, diag_late, diag_lat1x;
    wire        diag_timeout, diag_split;
    reg  [20:0] ptr = 0;              // word being written or expected next
    wire [31:0] pat;
    psram u_ram (
        .clk(clk), .clk_p(clk_p), .resetn(ram_resetn), .busy(busy),
        .start(start), .rw(rw), .addr(base), .len(BL),
        .wreq(wreq), .wdata(pat), .rdata(rdata), .rvalid(rvalid),
        .diag_clr(diag_clr), .diag_early(diag_early), .diag_late(diag_late),
        .diag_timeout(diag_timeout), .diag_split(diag_split), .diag_lat1x(diag_lat1x),
        .O_psram_ck(O_psram_ck), .O_psram_ck_n(O_psram_ck_n),
        .IO_psram_rwds(IO_psram_rwds), .IO_psram_dq(IO_psram_dq),
        .O_psram_cs_n(O_psram_cs_n)
    );

    // ------------------------------------------------------------------ test sequence
    localparam [2:0] T_SET = 3'd0, T_GO = 3'd1, T_ACK = 3'd2, T_RUN = 3'd3, T_PRINT = 3'd4, T_WAIT = 3'd5,
                     T_HOLD = 3'd6;
    reg [HOLD:0] hold = 0;
    reg [2:0]  t = T_SET;
    reg [SETTLE:0] settle = 0;
    reg [21:0] errs = 0, got = 0;
    reg [31:0] mask = 0;
    reg        last_ok = 0;
    reg        line_go = 0;
    wire       line_busy;
    wire [20:0] top_base = ((21'd1 << AW) - 21'd1) & ~21'd63;    // last burst of the test range

    // every byte of a word changes from one word to the next, the word names its own address,
    // and every phase of every sweep writes something else, so stale data cannot pass
    assign pat = {~ptr[7:0] ^ {3'b0, ptr[20:16]}, ptr[15:8] ^ {ptr[3:0], ptr[7:4]},
                  ptr[7:0], ptr[7:0] ^ ptr[15:8]} ^ {8{phase}} ^ {4{sweep}};

    assign start = (t == T_GO) && !busy;

    always @(posedge clk) begin
        line_go  <= 1'b0;
        diag_clr <= 1'b0;
        if (wreq) ptr <= ptr + 21'd1;
        if (rvalid) begin
            ptr <= ptr + 21'd1;
            got <= got + 22'd1;
            if (rdata != pat) begin errs <= errs + 22'd1; mask <= mask | (rdata ^ pat); end
        end
        case (t)
            T_SET: begin                              // new phase: let the clock settle
                diag_clr <= 1'b1;
                ram_rst <= 1'b1;
                settle <= settle + 1'b1;
                errs <= 0; got <= 0; mask <= 0; base <= 0; rw <= 1'b0;
                if (settle[SETTLE]) begin settle <= 0; ram_rst <= 1'b0; t <= T_GO; end
            end
            T_GO: if (start) begin ptr <= base; t <= T_ACK; end
            T_ACK: t <= T_RUN;
            T_RUN: if (!busy) begin
                base <= base + {14'b0, BL};
                if (base != top_base) t <= T_GO;
                else begin
                    base <= 0;
                    if (rw) t <= T_PRINT; else begin rw <= 1'b1; t <= (phase == DUMP_PHASE) ? T_HOLD : T_GO; end
                end
            end
            T_HOLD: begin                             // the memory must keep its contents by itself
                hold <= hold + 1'b1;
                if (hold[HOLD]) begin hold <= 0; t <= T_GO; end
            end
            T_PRINT: begin
                line_go <= 1'b1;
                last_ok <= (errs == 0) && (got == (22'd1 << AW)) && !diag_timeout;
                t <= T_WAIT;
            end
            T_WAIT: if (!line_go && !line_busy) begin
                phase <= phase + 4'd1;
                if (phase == 4'd15) sweep <= sweep + 8'd1;
                t <= T_SET;
            end
            default: t <= T_SET;
        endcase
        if (!resetn) begin t <= T_SET; settle <= 0; phase <= 0; sweep <= 0; end
    end

    // ------------------------------------------------------------------ report line
    function [7:0] hex(input [3:0] n);
        hex = (n < 10) ? (8'h30 + {4'b0, n}) : (8'h37 + {4'b0, n});
    endfunction
    wire [7:0]  flags = {diag_lat1x, diag_split, diag_timeout, diag_late, diag_early};
    wire [23:0] e24 = {2'b0, errs}, n24 = {2'b0, got};
    localparam integer LEN = 38;
    wire [8*LEN-1:0] line = {
        "S", hex(sweep[7:4]), hex(sweep[3:0]), " P", hex(phase),
        " E", hex(e24[23:20]), hex(e24[19:16]), hex(e24[15:12]), hex(e24[11:8]), hex(e24[7:4]), hex(e24[3:0]),
        " M", hex(mask[31:28]), hex(mask[27:24]), hex(mask[23:20]), hex(mask[19:16]),
              hex(mask[15:12]), hex(mask[11:8]), hex(mask[7:4]), hex(mask[3:0]),
        " N", hex(n24[23:20]), hex(n24[19:16]), hex(n24[15:12]), hex(n24[11:8]), hex(n24[7:4]), hex(n24[3:0]),
        " F", hex(flags[7:4]), hex(flags[3:0]), 8'h0D, 8'h0A };

    // after the line of phase DUMP_PHASE: the 64 words read back from address 0x80, raw
    reg [31:0] cap [0:63];
    always @(posedge clk) if (rvalid && rw && base == 21'h80) cap[ptr[5:0]] <= rdata;
    reg        dumping = 0;
    reg [5:0]  dk = 0;                // word being printed
    reg [3:0]  dpos = 0;              // character within the word
    wire [31:0] dw = cap[dk];
    wire [3:0]  dnib = dw[31 - 4 * dpos[2:0] -: 4];
    wire        row_end = (dk[2:0] == 3'd7);
    wire [7:0]  dch = !dpos[3] ? hex(dnib) : !row_end ? 8'h20 : dpos[0] ? 8'h0A : 8'h0D;
    wire        dword_end = dpos[3] && (dpos[0] || !row_end);

    reg [5:0]  ci = 0;                // character being sent
    reg        sending = 0;
    reg [9:0]  sh = 10'h3FF;          // stop, 8 data, start
    reg [3:0]  bits = 0;
    reg [9:0]  bdiv = 0;
    wire [7:0] ch = dumping ? dch : line[8*(LEN-1-ci) +: 8];
    wire       tx_go = sending && (bits == 0);        // a character starts in this clock
    assign line_busy = sending;
    always @(posedge clk) begin
        if (line_go) begin sending <= 1'b1; ci <= 0; end
        if (bits != 0) begin
            if (bdiv == UART_DIV - 1) begin
                bdiv <= 0; bits <= bits - 4'd1;
                uart_tx <= sh[1]; sh <= {1'b1, sh[9:1]};
            end else bdiv <= bdiv + 10'd1;
        end else if (sending) begin
            sh <= {1'b1, ch, 1'b0}; uart_tx <= 1'b0; bits <= 4'd10; bdiv <= 0;
            if (dumping) begin
                dpos <= dpos + 4'd1;
                if (dword_end) begin
                    dpos <= 0; dk <= dk + 6'd1;
                    if (dk == 6'd63) begin dumping <= 1'b0; sending <= 1'b0; end
                end
            end else if (ci != LEN - 1) ci <= ci + 6'd1;
            else if (phase == DUMP_PHASE) begin dumping <= 1'b1; dk <= 0; dpos <= 0; end
            else sending <= 1'b0;
        end
        if (!resetn) begin sending <= 1'b0; dumping <= 1'b0; bits <= 0; uart_tx <= 1'b1; end
    end

    reg [24:0] beat = 0;
    always @(posedge clk) beat <= beat + 25'd1;
    assign led_n = ~{beat[24], last_ok, phase};
endmodule
