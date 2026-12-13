// PCAE, second generation, on the Tang Nano 9K HDMI connector.
//
// The same design as on the LCD (pcae2_sys: 400 x 240 cells in the PSRAM, the same seeds, the same
// worlds, the same 800 x 480 picture), sent as VESA 848 x 480 @ 60 Hz with DVI signalling. That
// mode has the LCD build's pixel clock, 33.75 MHz, so the core runs on the same 67.5 MHz clock;
// the picture sits in the middle with 24 black pixels on either side.
// Uses pins 68-75, which the LCD FPC also uses: unplug the LCD.
module top_hdmi2 #(
    parameter DEMO = 1              // 0: every seed takes its rule from the v1 seed map
) (
    input  wire        clk27,
    input  wire        btn_prev_n,    // S1
    input  wire        btn_next_n,    // S2
    output wire [5:0]  led_n,
    output wire        tmds_clk_p,
    output wire        tmds_clk_n,
    output wire [2:0]  tmds_d_p,
    output wire [2:0]  tmds_d_n,
    // USB serial port, 115200 8N1 (see pcae2_sys)
    output wire        uart_tx,
    input  wire        uart_rx,
    // the in-package PSRAM: the tools connect these six ports by name, and only if all are there
    output wire [1:0]  O_psram_ck,
    output wire [1:0]  O_psram_ck_n,
    inout  wire [1:0]  IO_psram_rwds,
    inout  wire [15:0] IO_psram_dq,
    output wire [1:0]  O_psram_reset_n,
    output wire [1:0]  O_psram_cs_n
);
    // VESA DMT 848 x 480 @ 60 Hz: 1088 x 517 total, 33.75 MHz, both syncs positive
    wire        clk, rst, pclk, de, hs, vs;
    wire [23:0] rgb;
    pcae2_sys #(
        .DEMO(DEMO),
        .H_ACT(848), .H_FP(16), .H_SYNC(112), .H_BP(112),
        .V_ACT(480), .V_FP(6),  .V_SYNC(8),   .V_BP(23),
        .X_OFF(24), .SYNC_POS(1)
    ) u_sys (
        .clk27(clk27), .btn_prev_n(btn_prev_n), .btn_next_n(btn_next_n), .led_n(led_n),
        .clk(clk), .rst(rst), .pclk(pclk), .rgb(rgb), .de(de), .hs(hs), .vs(vs), .dith(),
        .uart_tx(uart_tx), .uart_rx(uart_rx),
        .O_psram_ck(O_psram_ck), .O_psram_ck_n(O_psram_ck_n), .IO_psram_rwds(IO_psram_rwds),
        .IO_psram_dq(IO_psram_dq), .O_psram_reset_n(O_psram_reset_n), .O_psram_cs_n(O_psram_cs_n)
    );

    // The serialisers need their own pair of clocks: 168.75 MHz (27 * 25 / 4) and a fifth of it
    // from the clock divider. That pixel clock has the frequency of clk / 2 exactly (both come
    // from the 27 MHz crystal) but an unknown phase, so the pixels cross over through pix_xing.
    wire clk_5x, clk_pix, pll2_lock;
    rPLL #(
        .FCLKIN("27"), .IDIV_SEL(3), .FBDIV_SEL(24), .ODIV_SEL(4),
        .DYN_IDIV_SEL("false"), .DYN_FBDIV_SEL("false"), .DYN_ODIV_SEL("false"),
        .PSDA_SEL("0000"), .DYN_DA_EN("false"), .DUTYDA_SEL("1000"),
        .CLKOUT_FT_DIR(1'b1), .CLKOUTP_FT_DIR(1'b1), .CLKOUT_DLY_STEP(0), .CLKOUTP_DLY_STEP(0),
        .CLKFB_SEL("internal"), .CLKOUT_BYPASS("false"), .CLKOUTP_BYPASS("false"),
        .CLKOUTD_BYPASS("false"), .DYN_SDIV_SEL(2), .CLKOUTD_SRC("CLKOUT"), .CLKOUTD3_SRC("CLKOUT"),
        .DEVICE("GW1NR-9C")
    ) u_pll2 (
        .CLKOUT(clk_5x), .LOCK(pll2_lock), .CLKOUTP(), .CLKOUTD(), .CLKOUTD3(),
        .RESET(1'b0), .RESET_P(1'b0), .CLKIN(clk27), .CLKFB(1'b0),
        .FBDSEL(6'b0), .IDSEL(6'b0), .ODSEL(6'b0), .PSDA(4'b0), .DUTYDA(4'b0), .FDLY(4'b0)
    );
    CLKDIV #(.DIV_MODE("5"), .GSREN("false")) u_div (
        .CLKOUT(clk_pix), .HCLKIN(clk_5x), .RESETN(pll2_lock), .CALIB(1'b1)
    );

    reg [7:0] prst_sr = 8'hFF;
    always @(posedge clk_pix or negedge pll2_lock)
        if (!pll2_lock) prst_sr <= 8'hFF; else prst_sr <= {prst_sr[6:0], rst};
    wire prst = prst_sr[7];

    wire [26:0] px;
    pix_xing #(.N(27)) u_x (
        .clk(clk), .pclk(pclk), .d({rgb, de, hs, vs}), .clk_pix(clk_pix), .prst(prst), .q(px)
    );

    hdmi_out u_hdmi (
        .clk_pix(clk_pix), .clk_5x(clk_5x), .rst(prst),
        .rgb(px[26:3]), .de(px[2]), .hs(px[1]), .vs(px[0]),
        .tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n), .tmds_d_p(tmds_d_p), .tmds_d_n(tmds_d_n)
    );
endmodule
