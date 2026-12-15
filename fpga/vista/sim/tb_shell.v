// Simulation testbench for the VISTA LCD shell with behavioural stubs for the Gowin rPLL
// and the PSRAM controller.  Captures the active 800x480 pixels that the display emits.
`timescale 1ns/1ps
module rPLL #(
    parameter FCLKIN = "27", parameter IDIV_SEL = 1, parameter FBDIV_SEL = 4, parameter ODIV_SEL = 8,
    parameter DYN_IDIV_SEL = "false", parameter DYN_FBDIV_SEL = "false", parameter DYN_ODIV_SEL = "false",
    parameter PSDA_SEL = "0100", parameter DYN_DA_EN = "true", parameter DUTYDA_SEL = "1000",
    parameter CLKOUT_FT_DIR = 1'b1, parameter CLKOUTP_FT_DIR = 1'b1,
    parameter CLKOUT_DLY_STEP = 0, parameter CLKOUTP_DLY_STEP = 0,
    parameter CLKFB_SEL = "internal", parameter CLKOUT_BYPASS = "false", parameter CLKOUTP_BYPASS = "false",
    parameter CLKOUTD_BYPASS = "false", parameter DYN_SDIV_SEL = 2, parameter CLKOUTD_SRC = "CLKOUT",
    parameter CLKOUTD3_SRC = "CLKOUT", parameter DEVICE = "GW1NR-9C"
) (
    output wire CLKOUT, output wire CLKOUTP, output wire LOCK,
    output wire CLKOUTD, output wire CLKOUTD3,
    input wire CLKIN, input wire CLKFB,
    input wire RESET, input wire RESET_P,
    input wire [5:0] FBDSEL, input wire [5:0] IDSEL, input wire [5:0] ODSEL,
    input wire [3:0] PSDA, input wire [3:0] DUTYDA, input wire [3:0] FDLY
);
    reg c = 0;
    always #7.407 c = ~c;     // 67.5 MHz, period 14.814 ns
    assign CLKOUT = c;
    assign CLKOUTP = c;
    assign CLKOUTD = c;
    assign CLKOUTD3 = c;
    assign LOCK = 1'b1;
endmodule

module psram #(
    parameter FREQ = 67_500_000, parameter LATENCY = 3
) (
    input wire clk, input wire clk_p, input wire resetn,
    output reg busy, input wire start, input wire rw,
    input wire [20:0] addr, input wire [6:0] len,
    output reg wreq, input wire [31:0] wdata,
    output reg [31:0] rdata, output reg rvalid,
    input wire diag_clr, output reg [1:0] diag_early, output reg [1:0] diag_late,
    output reg diag_timeout, output reg diag_split, output reg [1:0] diag_lat1x,
    output wire [1:0] O_psram_ck, output wire [1:0] O_psram_ck_n,
    inout wire [1:0] IO_psram_rwds, inout wire [15:0] IO_psram_dq,
    output wire [1:0] O_psram_reset_n, output wire [1:0] O_psram_cs_n
);
    assign O_psram_ck = 2'b0; assign O_psram_ck_n = 2'b0;
    assign O_psram_reset_n = 2'b11; assign O_psram_cs_n = 2'b11;
    reg [31:0] mem [0:2097151];
    localparam S_IDLE=0, S_WAIT=1, S_RUN=2, S_GAP=3;
    reg [2:0] st = S_IDLE;
    reg [7:0] cnt = 0;
    reg [6:0] left = 0;
    reg [20:0] a = 0;
    reg rw_r = 0;
    integer i;
    initial begin
        for (i = 0; i < 2097152; i = i + 1) mem[i] = 32'h00000000;
        busy = 1; wreq = 0; rvalid = 0; rdata = 0; diag_early = 0; diag_late = 0;
        diag_timeout = 0; diag_split = 0; diag_lat1x = 0;
    end
    // power-up busy for 20 clocks
    reg [5:0] boot = 0;
    always @(posedge clk) begin
        if (!resetn) begin st <= S_IDLE; busy <= 1; wreq <= 0; rvalid <= 0; boot <= 0; end
        else begin
            if (boot < 20) begin boot <= boot + 1; busy <= 1; end
            else case (st)
                S_IDLE: begin
                    busy <= 0; wreq <= 0; rvalid <= 0;
                    if (start) begin
                        busy <= 1; rw_r <= rw; a <= addr; left <= len; cnt <= 8'd8; st <= S_WAIT;
                    end
                end
                S_WAIT: begin
                    if (cnt != 0) cnt <= cnt - 8'd1;
                    else begin
                        if (rw_r) begin
                            st <= S_RUN;
                            rvalid <= 1'b1;
                            rdata <= mem[a];
                        end else begin
                            st <= S_RUN;
                            wreq <= 1'b1;
                        end
                    end
                end
                S_RUN: begin
                    if (rw_r) begin
                        // rvalid is high for this clock with mem[a]; consume one word
                        a <= a + 21'd1;
                        if (left == 7'd1) begin rvalid <= 0; st <= S_GAP; cnt <= 8'd3; end
                        else begin left <= left - 7'd1; rdata <= mem[a + 21'd1]; end
                    end else begin
                        if (left == 7'd0) begin wreq <= 0; st <= S_GAP; cnt <= 8'd3; end
                        else begin
                            mem[a] <= wdata;
                            a <= a + 21'd1;
                            left <= left - 7'd1;
                            if (left == 7'd1) begin wreq <= 0; st <= S_GAP; cnt <= 8'd3; end
                        end
                    end
                end
                S_GAP: begin
                    if (cnt != 0) cnt <= cnt - 8'd1;
                    else st <= S_IDLE;
                end
            endcase
        end
    end
endmodule

module tb_shell;
    reg clk27 = 0;
    wire btn_prev_n = 1, btn_next_n = 1;
    wire [5:0] led_n;
    wire clk, rst, pclk, de, hs, vs;
    wire [23:0] rgb;
    wire [1:0] dith;
    wire uart_tx;
    wire pix_we, pix_ready, swap_stb, frame_tick, load_out;
    wire [23:0] pix_rgb;
    wire [15:0] frame_no;
    wire [31:0] frame_hash, seed_out;
    wire [1:0] O_psram_ck, O_psram_ck_n, O_psram_reset_n, O_psram_cs_n;
    wire [1:0] IO_psram_rwds; wire [15:0] IO_psram_dq;

    vista_sys u_sys (
        .clk27(clk27), .btn_prev_n(btn_prev_n), .btn_next_n(btn_next_n), .led_n(led_n),
        .clk(clk), .rst(rst), .pclk(pclk), .rgb(rgb), .de(de), .hs(hs), .vs(vs), .dith(dith),
        .uart_tx(uart_tx), .uart_rx(1'b1),
        .pix_we(pix_we), .pix_rgb(pix_rgb), .pix_ready(pix_ready),
        .swap_stb(swap_stb), .frame_no(frame_no), .frame_hash(frame_hash),
        .frame_tick(frame_tick), .seed_out(seed_out), .load_out(load_out),
        .ext_frame_seed(32'd0),
        .O_psram_ck(O_psram_ck), .O_psram_ck_n(O_psram_ck_n), .IO_psram_rwds(IO_psram_rwds),
        .IO_psram_dq(IO_psram_dq), .O_psram_reset_n(O_psram_reset_n), .O_psram_cs_n(O_psram_cs_n)
    );
    fbtest_gen u_gen (.clk(clk), .rst(rst), .pix_ready(pix_ready), .swap_stb(swap_stb),
                      .pix_we(pix_we), .pix_rgb(pix_rgb));

    integer fd, x = 0, y = 0, total_pix = 0;
    initial fd = $fopen("sim/display_dump.txt", "w");
    always @(posedge clk) begin
        if (!rst && pclk && de) begin
            $fwrite(fd, "%06x\n", rgb);
            total_pix = total_pix + 1;
            x = x + 1;
            if (x == 800) begin x = 0; y = y + 1; end
        end
        if (total_pix == 800*480*4) begin
            $fdisplay(fd, "END y=%0d frames=%0d", y, frame_no);
            $fclose(fd);
            $finish;
        end
    end
    // progress + swap prints
    always @(posedge clk) begin
        if (swap_stb) $display("t=%0t swap frame_no=%0d hash=%08x front=%0d", $time, frame_no, frame_hash, u_sys.front);
    end
    reg [15:0] hcnt_dbg = 0;
    always @(posedge clk) begin
        if (u_sys.disp_done_r) $display("t=%0t disp_done row=%0d", $time, u_sys.u_disp.fetch_row_r);
    end
endmodule
