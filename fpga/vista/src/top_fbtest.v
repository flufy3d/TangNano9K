// VISTA Step 2 shell test: framebuffer + LCD scanout + PSRAM + keys/serial, with a moving
// colour-bar test pattern as the pixel source.  Same pins as PCAE's top_lcd2 (without HDMI).
module top_fbtest (
    input  wire        clk27,
    input  wire        btn_prev_n,    // S1
    input  wire        btn_next_n,    // S2
    output wire [5:0]  led_n,
    output wire        lcd_clk,
    output wire        lcd_de,
    output wire        lcd_hs,
    output wire        lcd_vs,
    output reg  [4:0]  lcd_r,
    output reg  [5:0]  lcd_g,
    output reg  [4:0]  lcd_b,
    output wire        uart_tx,
    input  wire        uart_rx,
    output wire [1:0]  O_psram_ck,
    output wire [1:0]  O_psram_ck_n,
    inout  wire [1:0]  IO_psram_rwds,
    inout  wire [15:0] IO_psram_dq,
    output wire [1:0]  O_psram_reset_n,
    output wire [1:0]  O_psram_cs_n
);
    wire        clk, rst, pclk, de, hs, vs;
    wire [23:0] rgb;
    wire [1:0]  dith;
    wire        pix_we, pix_ready;
    wire [23:0] pix_rgb;
    wire        swap_stb, frame_tick, load_out;
    wire [15:0] frame_no;
    wire [31:0] frame_hash, seed_out;

    vista_sys #(.EXT(0)) u_sys (
        .clk27(clk27), .btn_prev_n(btn_prev_n), .btn_next_n(btn_next_n), .led_n(led_n),
        .clk(clk), .rst(rst), .pclk(pclk), .rgb(rgb), .de(de), .hs(hs), .vs(vs), .dith(dith),
        .uart_tx(uart_tx), .uart_rx(uart_rx),
        .pix_we(pix_we), .pix_rgb(pix_rgb), .pix_ready(pix_ready),
        .swap_stb(swap_stb), .frame_no(frame_no), .frame_hash(frame_hash),
        .frame_tick(frame_tick), .seed_out(seed_out), .load_out(load_out),
        .dw_valid(1'b0), .dw_addr(21'd0), .dw_data(32'd0), .dw_ready(), .dw_idle(),
        .hr_req(1'b0), .hr_row(12'd0), .hr_done(), .hr_rvalid(), .hr_x(), .hr_data(),
        .ext_frame_ready(1'b0), .ext_taken(), .ext_line_stb(1'b0), .ext_frame_hash(32'd0), .ext_frame_no(16'd0), .dbg_stb(1'b0), .dbg_a(32'd0), .dbg_b(16'd0), .dbg_c(32'd0), .ext_frame_seed(32'd0), .line_busy(), .back_buf(),
        .O_psram_ck(O_psram_ck), .O_psram_ck_n(O_psram_ck_n), .IO_psram_rwds(IO_psram_rwds),
        .IO_psram_dq(IO_psram_dq), .O_psram_reset_n(O_psram_reset_n), .O_psram_cs_n(O_psram_cs_n)
    );

    fbtest_gen u_gen (
        .clk(clk), .rst(rst), .pix_ready(pix_ready), .swap_stb(swap_stb),
        .pix_we(pix_we), .pix_rgb(pix_rgb)
    );

    // RGB888 -> RGB565 with 2x2 ordered dither (identical to top_lcd2)
    wire [8:0] r9 = {1'b0, rgb[23:16]} + {6'b0, dith, 1'b0};
    wire [8:0] g9 = {1'b0, rgb[15:8]}  + {7'b0, dith};
    wire [8:0] b9 = {1'b0, rgb[7:0]}   + {6'b0, dith, 1'b0};
    reg de_r, hs_r, vs_r;
    always @(posedge clk) begin
        if (!pclk) begin
            lcd_r <= r9[8] ? 5'h1F : r9[7:3];
            lcd_g <= g9[8] ? 6'h3F : g9[7:2];
            lcd_b <= b9[8] ? 5'h1F : b9[7:3];
            de_r <= de; hs_r <= hs; vs_r <= vs;
        end
    end
    assign lcd_de = de_r;
    assign lcd_hs = hs_r;
    assign lcd_vs = vs_r;
    reg pclk_pin = 0 /* synthesis syn_preserve = 1 */;
    always @(posedge clk) pclk_pin <= ~pclk;
    reg lcd_clk_r = 0;
    always @(negedge clk) lcd_clk_r <= ~pclk_pin;
    assign lcd_clk = lcd_clk_r;
endmodule
