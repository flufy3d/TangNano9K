// PCAE, second generation, on the Tang Nano 9K with the 5-inch 800x480 RGB LCD (40-pin FPC).
//
// 400 x 240 cells shown 2x; the grid lives in the in-package PSRAM. The design is pcae2_sys
// (clock, PSRAM, serial port, rule tables, core); this file adds the panel's pins.
module top_lcd2 #(
    parameter DEMO = 1              // 0: every seed takes its rule from the v1 seed map
) (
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
    wire        clk, rst, pclk, de, hs, vs;
    wire [23:0] rgb;
    wire [1:0]  dith;
    pcae2_sys #(.DEMO(DEMO)) u_sys (
        .clk27(clk27), .btn_prev_n(btn_prev_n), .btn_next_n(btn_next_n), .led_n(led_n),
        .clk(clk), .rst(rst), .pclk(pclk), .rgb(rgb), .de(de), .hs(hs), .vs(vs), .dith(dith),
        .uart_tx(uart_tx), .uart_rx(uart_rx),
        .O_psram_ck(O_psram_ck), .O_psram_ck_n(O_psram_ck_n), .IO_psram_rwds(IO_psram_rwds),
        .IO_psram_dq(IO_psram_dq), .O_psram_reset_n(O_psram_reset_n), .O_psram_cs_n(O_psram_cs_n)
    );

    // RGB888 -> RGB565 with 2x2 ordered dither so the 64-step ramps stay smooth
    wire [8:0] r9 = {1'b0, rgb[23:16]} + {6'b0, dith, 1'b0};
    wire [8:0] g9 = {1'b0, rgb[15:8]}  + {7'b0, dith};
    wire [8:0] b9 = {1'b0, rgb[7:0]}   + {6'b0, dith, 1'b0};
    reg de_r, hs_r, vs_r;
    always @(posedge clk) begin
        if (!pclk) begin                       // together with the rising pixel clock
            lcd_r <= r9[8] ? 5'h1F : r9[7:3];
            lcd_g <= g9[8] ? 6'h3F : g9[7:2];
            lcd_b <= b9[8] ? 5'h1F : b9[7:3];
            de_r <= de; hs_r <= hs; vs_r <= vs;
        end
    end
    assign lcd_de = de_r;
    assign lcd_hs = hs_r;
    assign lcd_vs = vs_r;
    // The pixel clock pin rises half a memory clock (a quarter pixel) before the data change,
    // so the panel finds settled data on either of its edges. That register has only half a
    // clock to take its input, so it gets a copy of pclk of its own that can sit next to the pin
    // (pclk toggles, so last clock's inverse is this clock's value).
    reg pclk_pin = 0 /* synthesis syn_preserve = 1 */;
    always @(posedge clk) pclk_pin <= ~pclk;
    reg lcd_clk_r = 0;
    always @(negedge clk) lcd_clk_r <= ~pclk_pin;
    assign lcd_clk = lcd_clk_r;
endmodule
