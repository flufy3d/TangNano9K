// PCAE, second generation: everything of a build except the video output stage. The 67.5 MHz
// clock, the in-package PSRAM, the serial port, the rule tables and the core (pcae2_core). The
// LCD and the HDMI top levels (top_lcd2, top_hdmi2) both sit on this, so they show the same worlds.
//
// 400 x 240 cells; the grid lives in the PSRAM. S1 = previous seed, S2 = next seed (hold to
// auto-repeat, longer to go faster), both = seed 0, then a random seed (seed_keys). The last two bits of the seed say what kind of world it is (DEMO): 0 a world of
// the v1 seed map, 1 one of the newer discrete rule families, 2 Gray-Scott, 3 Lenia. The board
// starts with seed 0.
module pcae2_sys #(
    parameter DEMO = 1,             // 0: every seed takes its rule from the v1 seed map
    // the raster, in pixels of clk / 2 = 33.75 MHz; the 800 x 480 picture starts X_OFF pixels in
    parameter H_ACT = 800, H_FP = 210, H_SYNC = 20, H_BP = 26,
    parameter V_ACT = 480, V_FP = 22,  V_SYNC = 10, V_BP = 13,
    parameter X_OFF = 0,
    parameter SYNC_POS = 0          // 1: active-high sync
) (
    input  wire        clk27,
    input  wire        btn_prev_n,    // S1
    input  wire        btn_next_n,    // S2
    output wire [5:0]  led_n,
    output wire        clk,           // 67.5 MHz, twice the pixel clock
    output wire        rst,
    output wire        pclk,          // pixel clock as a signal of clk; the video outputs change as it rises
    output wire [23:0] rgb,
    output wire        de,
    output wire        hs,
    output wire        vs,
    output wire [1:0]  dith,          // 2x2 ordered-dither index of the pixel on rgb
    // USB serial port, 115200 8N1. Out: one line "seed generation checksum" per generation
    // (hex), as far as they fit. In: '+' next seed, '-' previous seed; hex digits (0-9, A-F)
    // shift into a 64-bit rule word, 'R' builds the current seed's world again with that rule
    // in place of its own (and so does every seed after it), 'X' goes back to the seeds' own rules.
    output reg         uart_tx = 1'b1,
    input  wire        uart_rx,
    // the in-package PSRAM: the tools connect these six ports by name, and only if the top
    // level has all of them
    output wire [1:0]  O_psram_ck,
    output wire [1:0]  O_psram_ck_n,
    inout  wire [1:0]  IO_psram_rwds,
    inout  wire [15:0] IO_psram_dq,
    output wire [1:0]  O_psram_reset_n,
    output wire [1:0]  O_psram_cs_n
);
    // 27 MHz * 5 / 2 = 67.5 MHz memory clock = 2 x the 33.75 MHz pixel clock
    // (1056 x 525 total = 60.9 Hz). The second output makes the memory clock pin and runs a
    // quarter clock late: setting 4 of 16, the middle of the settings 1..7 that pass
    // top_psram_test on the board. The settings go in through the dynamic inputs exactly as
    // in that test.
    wire clk_p, pll_lock;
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
        .PSDA(4'd4), .DUTYDA(4'd12), .FDLY(4'b1111)
    );

    reg [7:0] rst_sr = 8'hFF;
    always @(posedge clk or negedge pll_lock)
        if (!pll_lock) rst_sr <= 8'hFF; else rst_sr <= {rst_sr[6:0], 1'b0};
    assign rst = rst_sr[7];
    assign O_psram_reset_n = {2{~rst}};

    wire        m_busy, m_start, m_rw, m_wreq, m_rvalid;
    wire [20:0] m_addr;
    wire [6:0]  m_len;
    wire [31:0] m_wdata, m_rdata;
    psram u_ram (
        .clk(clk), .clk_p(clk_p), .resetn(~rst), .busy(m_busy),
        .start(m_start), .rw(m_rw), .addr(m_addr), .len(m_len),
        .wreq(m_wreq), .wdata(m_wdata), .rdata(m_rdata), .rvalid(m_rvalid),
        .diag_clr(1'b0), .diag_early(), .diag_late(), .diag_timeout(), .diag_split(), .diag_lat1x(),
        .O_psram_ck(O_psram_ck), .O_psram_ck_n(O_psram_ck_n),
        .IO_psram_rwds(IO_psram_rwds), .IO_psram_dq(IO_psram_dq), .O_psram_cs_n(O_psram_cs_n)
    );

    reg boot_wait = 1;
    always @(posedge clk) if (rst) boot_wait <= 1'b1; else if (!m_busy) boot_wait <= 1'b0;

    // ------------------------------------------------------------ serial port
    localparam integer UART_DIV = 586;        // 67.5 MHz / 115200
    wire [31:0] cur_seed, gen_hash;
    wire [15:0] gen_no;
    wire        gen_stb;

    reg  [2:0]  rxs = 3'b111;
    reg  [9:0]  rdiv = 0;
    reg  [3:0]  rbits = 0;
    reg  [7:0]  rx_byte = 0;
    reg         rx_stb = 0;
    always @(posedge clk) begin
        rxs <= {rxs[1:0], uart_rx};
        rx_stb <= 1'b0;
        if (rbits == 0) begin
            if (!rxs[2]) begin rbits <= 4'd9; rdiv <= UART_DIV + UART_DIV / 2 - 1; end   // to the middle of bit 0
        end else if (rdiv != 0) rdiv <= rdiv - 10'd1;
        else begin
            rdiv <= UART_DIV - 1; rbits <= rbits - 4'd1;
            if (rbits == 4'd1) rx_stb <= rxs[2];          // stop bit
            else rx_byte <= {rxs[2], rx_byte[7:1]};
        end
    end

    function [7:0] hex(input [3:0] n);
        hex = (n < 10) ? (8'h30 + {4'b0, n}) : (8'h37 + {4'b0, n});
    endfunction
    localparam integer LEN = 24;
    reg  [31:0] l_seed = 0, l_hash = 0;
    reg  [15:0] l_gen = 0;
    wire [8*LEN-1:0] line = {
        hex(l_seed[31:28]), hex(l_seed[27:24]), hex(l_seed[23:20]), hex(l_seed[19:16]),
        hex(l_seed[15:12]), hex(l_seed[11:8]), hex(l_seed[7:4]), hex(l_seed[3:0]), 8'h20,
        hex(l_gen[15:12]), hex(l_gen[11:8]), hex(l_gen[7:4]), hex(l_gen[3:0]), 8'h20,
        hex(l_hash[31:28]), hex(l_hash[27:24]), hex(l_hash[23:20]), hex(l_hash[19:16]),
        hex(l_hash[15:12]), hex(l_hash[11:8]), hex(l_hash[7:4]), hex(l_hash[3:0]), 8'h0D, 8'h0A };
    reg  [4:0]  ci = 0;
    reg         sending = 0;
    reg  [9:0]  sh = 10'h3FF, bdiv = 0;
    reg  [3:0]  bits = 0;
    always @(posedge clk) begin
        if (gen_stb && !sending && bits == 0) begin
            l_seed <= cur_seed; l_gen <= gen_no; l_hash <= gen_hash; sending <= 1'b1; ci <= 0;
        end
        if (bits != 0) begin
            if (bdiv == UART_DIV - 1) begin
                bdiv <= 0; bits <= bits - 4'd1; uart_tx <= sh[1]; sh <= {1'b1, sh[9:1]};
            end else bdiv <= bdiv + 10'd1;
        end else if (sending) begin
            sh <= {1'b1, line[8*(LEN-1-ci) +: 8], 1'b0}; uart_tx <= 1'b0; bits <= 4'd10; bdiv <= 0;
            if (ci == LEN - 1) sending <= 1'b0; else ci <= ci + 5'd1;
        end
    end

    reg  [63:0] x_rule = 0;
    reg         x_ovr = 0, x_again = 0;
    wire        rx_dig = (rx_byte >= 8'h30 && rx_byte <= 8'h39);
    wire        rx_let = (rx_byte >= 8'h41 && rx_byte <= 8'h46);
    always @(posedge clk) begin
        x_again <= 1'b0;
        if (rx_stb) begin
            if (rx_dig | rx_let) x_rule <= {x_rule[59:0], rx_byte[3:0] + (rx_let ? 4'd9 : 4'd0)};
            if (rx_byte == 8'h52) begin x_ovr <= 1'b1; x_again <= 1'b1; end     // R
            if (rx_byte == 8'h58) begin x_ovr <= 1'b0; x_again <= 1'b1; end     // X
        end
    end

    // The seed map in seed_ctrl is still the v1 one and reaches only the four original families.
    // Until the v2 map is in hardware, three seeds in four take their rule from a table of 32, by
    // seed[6:2]: seeds 1, 5, 9, ... one of the newer discrete kinds (model/v2/demo_rules.py picks
    // them; the soup covers the whole grid, bit 62 of the table's words), seeds 2, 6, 10, ... a
    // Gray-Scott rule (model/v2/gs_rules.py) and seeds 3, 7, 11, ... a Lenia rule
    // (model/v2/lenia_rules.py). The seed still decides the palette and the layout of the start.
    // A rule sent over the serial port goes before the tables.
    wire [62:0] t_rule;
    wire [43:0] g_rule;
    wire [37:0] l_rule;
    demo_rules  u_demo (.i(cur_seed[6:2]), .rule(t_rule));
    gs_rules    u_gsr  (.i(cur_seed[6:2]), .rule(g_rule));
    lenia_rules u_lnr  (.i(cur_seed[6:2]), .rule(l_rule));
    wire        t_on = (DEMO != 0) && (cur_seed[1:0] != 2'b00);
    // Registered, to keep the tables out of the paths into seed_ctrl: it looks at the rule some
    // 200 clocks after the seed has changed or a serial command has asked for a rebuild.
    reg  [63:0] rule_r = 0;
    reg         ovr_r = 0;
    reg  [62:0] t_rule_r = 0;
    reg  [43:0] g_rule_r = 0;
    reg  [37:0] l_rule_r = 0;
    always @(posedge clk) begin
        t_rule_r <= t_rule; g_rule_r <= g_rule; l_rule_r <= l_rule;
        rule_r <= (x_ovr || DEMO == 0) ? x_rule : (cur_seed[1:0] == 2'b10) ? {20'b0, g_rule_r} :
                  (cur_seed[1:0] == 2'b11) ? {26'b0, l_rule_r} : {1'b0, t_rule_r};
        ovr_r  <= x_ovr | t_on;
    end

    // the world is built only once the memory has been configured
    pcae2_core #(.H_ACT(H_ACT), .H_FP(H_FP), .H_SYNC(H_SYNC), .H_BP(H_BP),
                 .V_ACT(V_ACT), .V_FP(V_FP), .V_SYNC(V_SYNC), .V_BP(V_BP), .X_OFF(X_OFF), .SYNC_POS(SYNC_POS),
                 .BOOT_SEED(32'd0)) u_core (
        .clk(clk), .rst(rst | boot_wait), .btn_prev_n(btn_prev_n), .btn_next_n(btn_next_n), .led_n(led_n),
        .pclk(pclk), .rgb(rgb), .de(de), .hs(hs), .vs(vs), .dith(dith),
        .x_prev(rx_stb && rx_byte == 8'h2D), .x_next(rx_stb && rx_byte == 8'h2B),
        .x_again(x_again), .x_home(rx_stb && rx_byte == 8'h5A), .x_rand(rx_stb && rx_byte == 8'h3F),   // Z, ?
        .x_ovr(ovr_r), .x_rule(rule_r),
        .cur_seed(cur_seed), .gen_stb(gen_stb), .gen_no(gen_no), .gen_hash(gen_hash),
        .m_busy(m_busy), .m_start(m_start), .m_rw(m_rw), .m_addr(m_addr), .m_len(m_len),
        .m_wreq(m_wreq), .m_wdata(m_wdata), .m_rdata(m_rdata), .m_rvalid(m_rvalid)
    );
endmodule
