// PCAE on the Tang Nano 9K HDMI connector: 320 x 180 cells shown 4x at 1280x720@60.
// Uses pins 68-75, which the LCD FPC also uses: unplug the LCD or build top_lcd.
module top_hdmi (
    input  wire       clk27,
    input  wire       btn_prev_n,    // S1
    input  wire       btn_next_n,    // S2
    output wire [5:0] led_n,
    output wire       tmds_clk_p,
    output wire       tmds_clk_n,
    output wire [2:0] tmds_d_p,
    output wire [2:0] tmds_d_n
);
    wire clk_5x, clk, pll_lock;
    rPLL #(
        .FCLKIN("27"), .IDIV_SEL(3), .FBDIV_SEL(54), .ODIV_SEL(2),   // 27 * 55 / 4 = 371.25 MHz
        .DYN_IDIV_SEL("false"), .DYN_FBDIV_SEL("false"), .DYN_ODIV_SEL("false"),
        .PSDA_SEL("0000"), .DYN_DA_EN("false"), .DUTYDA_SEL("1000"),
        .CLKOUT_FT_DIR(1'b1), .CLKOUTP_FT_DIR(1'b1), .CLKOUT_DLY_STEP(0), .CLKOUTP_DLY_STEP(0),
        .CLKFB_SEL("internal"), .CLKOUT_BYPASS("false"), .CLKOUTP_BYPASS("false"),
        .CLKOUTD_BYPASS("false"), .DYN_SDIV_SEL(2), .CLKOUTD_SRC("CLKOUT"), .CLKOUTD3_SRC("CLKOUT"),
        .DEVICE("GW1NR-9C")
    ) u_pll (
        .CLKOUT(clk_5x), .LOCK(pll_lock), .CLKOUTP(), .CLKOUTD(), .CLKOUTD3(),
        .RESET(1'b0), .RESET_P(1'b0), .CLKIN(clk27), .CLKFB(1'b0),
        .FBDSEL(6'b0), .IDSEL(6'b0), .ODSEL(6'b0), .PSDA(4'b0), .DUTYDA(4'b0), .FDLY(4'b0)
    );
    CLKDIV #(.DIV_MODE("5"), .GSREN("false")) u_div (
        .CLKOUT(clk), .HCLKIN(clk_5x), .RESETN(pll_lock), .CALIB(1'b1)
    );

    reg [7:0] rst_sr = 8'hFF;
    always @(posedge clk or negedge pll_lock)
        if (!pll_lock) rst_sr <= 8'hFF; else rst_sr <= {rst_sr[6:0], 1'b0};
    wire rst = rst_sr[7];

    wire [23:0] rgb;
    wire        de, hs, vs;
    pcae_core #(
        .W(320), .H(180), .SCALE(4), .X_OFF(0),
        .H_ACT(1280), .H_FP(110), .H_SYNC(40), .H_BP(220),
        .V_ACT(720),  .V_FP(5),   .V_SYNC(5),  .V_BP(20),
        .SYNC_POS(1)
    ) u_core (
        .clk(clk), .rst(rst), .btn_prev_n(btn_prev_n), .btn_next_n(btn_next_n), .led_n(led_n),
        .rgb(rgb), .de(de), .hs(hs), .vs(vs), .dith()
    );

    hdmi_out u_hdmi (
        .clk_pix(clk), .clk_5x(clk_5x), .rst(rst),
        .rgb(rgb), .de(de), .hs(hs), .vs(vs),
        .tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n), .tmds_d_p(tmds_d_p), .tmds_d_n(tmds_d_n)
    );
endmodule
