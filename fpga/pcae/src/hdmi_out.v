// RGB888 + sync -> 3 TMDS data lanes + clock lane (DVI signalling over the HDMI connector).
// Gowin primitives: OSER10 (10:1 serialiser) and ELVDS_OBUF (emulated LVDS pair).
module hdmi_out (
    input  wire        clk_pix,     // pixel clock (74.25 MHz for 720p)
    input  wire        clk_5x,      // five times that
    input  wire        rst,
    input  wire [23:0] rgb,
    input  wire        de,
    input  wire        hs,
    input  wire        vs,
    output wire        tmds_clk_p,
    output wire        tmds_clk_n,
    output wire [2:0]  tmds_d_p,
    output wire [2:0]  tmds_d_n
);
    wire [9:0] ch [0:2];
    tmds_enc enc_b (.clk(clk_pix), .de(de), .ctl({vs, hs}), .d(rgb[7:0]),   .q(ch[0]));
    tmds_enc enc_g (.clk(clk_pix), .de(de), .ctl(2'b00),    .d(rgb[15:8]),  .q(ch[1]));
    tmds_enc enc_r (.clk(clk_pix), .de(de), .ctl(2'b00),    .d(rgb[23:16]), .q(ch[2]));

    wire [2:0] ser;
    genvar i;
    generate
        for (i = 0; i < 3; i = i + 1) begin : lane
            OSER10 #(.GSREN("false"), .LSREN("true")) u_ser (
                .Q(ser[i]),
                .D0(ch[i][0]), .D1(ch[i][1]), .D2(ch[i][2]), .D3(ch[i][3]), .D4(ch[i][4]),
                .D5(ch[i][5]), .D6(ch[i][6]), .D7(ch[i][7]), .D8(ch[i][8]), .D9(ch[i][9]),
                .PCLK(clk_pix), .FCLK(clk_5x), .RESET(rst)
            );
            ELVDS_OBUF u_buf (.I(ser[i]), .O(tmds_d_p[i]), .OB(tmds_d_n[i]));
        end
    endgenerate

    // clock lane through a serialiser too, so it is phase-matched to the data lanes
    wire ser_clk;
    OSER10 #(.GSREN("false"), .LSREN("true")) u_ser_clk (
        .Q(ser_clk),
        .D0(1'b1), .D1(1'b1), .D2(1'b1), .D3(1'b1), .D4(1'b1),
        .D5(1'b0), .D6(1'b0), .D7(1'b0), .D8(1'b0), .D9(1'b0),
        .PCLK(clk_pix), .FCLK(clk_5x), .RESET(rst)
    );
    ELVDS_OBUF u_buf_clk (.I(ser_clk), .O(tmds_clk_p), .OB(tmds_clk_n));
endmodule
