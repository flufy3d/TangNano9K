// PCAE on the Tang Nano 9K with the 5-inch 800x480 RGB LCD (40-pin FPC).
//
// 266 x 160 cells shown 3x (798 x 480, one black pixel left and right).
// S1 = previous seed, S2 = next seed (hold to auto-repeat).
// The LCD shares pins 68-75 with the HDMI connector: build top_hdmi instead
// to use HDMI, never both.
module top_lcd (
    input  wire       clk27,
    input  wire       btn_prev_n,    // S1
    input  wire       btn_next_n,    // S2
    output wire [5:0] led_n,
    output wire       lcd_clk,
    output wire       lcd_de,
    output wire       lcd_hs,
    output wire       lcd_vs,
    output reg  [4:0] lcd_r,
    output reg  [5:0] lcd_g,
    output reg  [4:0] lcd_b
);
    // 27 MHz * 5 / 4 = 33.75 MHz pixel clock -> 1056 x 525 total = 60.9 Hz
    wire clk, pll_lock;
    rPLL #(
        .FCLKIN("27"), .IDIV_SEL(3), .FBDIV_SEL(4), .ODIV_SEL(16),
        .DYN_IDIV_SEL("false"), .DYN_FBDIV_SEL("false"), .DYN_ODIV_SEL("false"),
        .PSDA_SEL("0000"), .DYN_DA_EN("false"), .DUTYDA_SEL("1000"),
        .CLKOUT_FT_DIR(1'b1), .CLKOUTP_FT_DIR(1'b1), .CLKOUT_DLY_STEP(0), .CLKOUTP_DLY_STEP(0),
        .CLKFB_SEL("internal"), .CLKOUT_BYPASS("false"), .CLKOUTP_BYPASS("false"),
        .CLKOUTD_BYPASS("false"), .DYN_SDIV_SEL(2), .CLKOUTD_SRC("CLKOUT"), .CLKOUTD3_SRC("CLKOUT"),
        .DEVICE("GW1NR-9C")
    ) u_pll (
        .CLKOUT(clk), .LOCK(pll_lock), .CLKOUTP(), .CLKOUTD(), .CLKOUTD3(),
        .RESET(1'b0), .RESET_P(1'b0), .CLKIN(clk27), .CLKFB(1'b0),
        .FBDSEL(6'b0), .IDSEL(6'b0), .ODSEL(6'b0), .PSDA(4'b0), .DUTYDA(4'b0), .FDLY(4'b0)
    );

    reg [7:0] rst_sr = 8'hFF;
    always @(posedge clk or negedge pll_lock)
        if (!pll_lock) rst_sr <= 8'hFF; else rst_sr <= {rst_sr[6:0], 1'b0};

    wire [23:0] rgb;
    wire        de, hs, vs;
    wire [1:0]  dith;
    pcae_core #(
        .W(266), .H(160), .SCALE(3), .X_OFF(1),
        .H_ACT(800), .H_FP(210), .H_SYNC(20), .H_BP(26),
        .V_ACT(480), .V_FP(22),  .V_SYNC(10), .V_BP(13),
        .SYNC_POS(0)
    ) u_core (
        .clk(clk), .rst(rst_sr[7]), .btn_prev_n(btn_prev_n), .btn_next_n(btn_next_n), .led_n(led_n),
        .rgb(rgb), .de(de), .hs(hs), .vs(vs), .dith(dith)
    );

    // RGB888 -> RGB565 with 2x2 ordered dither so the 64-step ramps stay smooth
    wire [8:0] r9 = {1'b0, rgb[23:16]} + {6'b0, dith, 1'b0};
    wire [8:0] g9 = {1'b0, rgb[15:8]}  + {7'b0, dith};
    wire [8:0] b9 = {1'b0, rgb[7:0]}   + {6'b0, dith, 1'b0};
    reg de_r, hs_r, vs_r;
    always @(posedge clk) begin
        lcd_r <= r9[8] ? 5'h1F : r9[7:3];
        lcd_g <= g9[8] ? 6'h3F : g9[7:2];
        lcd_b <= b9[8] ? 5'h1F : b9[7:3];
        de_r <= de; hs_r <= hs; vs_r <= vs;
    end
    assign lcd_de = de_r;
    assign lcd_hs = hs_r;
    assign lcd_vs = vs_r;
    assign lcd_clk = clk;              // as in the Sipeed lcd_led example
endmodule
