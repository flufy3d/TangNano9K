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

module tb_lcd;
    reg clk27 = 0;
    always #18.518 clk27 = ~clk27;
    wire btn_prev_n = 1, btn_next_n = 1;
    wire [5:0] led_n;
    wire lcd_clk, lcd_de, lcd_hs, lcd_vs;
    wire [4:0] lcd_r; wire [4:0] lcd_b; wire [5:0] lcd_g;
    wire uart_tx;
    wire [1:0] O_psram_ck, O_psram_ck_n, O_psram_reset_n, O_psram_cs_n;
    wire [1:0] IO_psram_rwds; wire [15:0] IO_psram_dq;
    top_lcd u_dut(
        .clk27(clk27), .btn_prev_n(btn_prev_n), .btn_next_n(btn_next_n), .led_n(led_n),
        .lcd_clk(lcd_clk), .lcd_de(lcd_de), .lcd_hs(lcd_hs), .lcd_vs(lcd_vs),
        .lcd_r(lcd_r), .lcd_g(lcd_g), .lcd_b(lcd_b),
        .uart_tx(uart_tx), .uart_rx(1'b1),
        .O_psram_ck(O_psram_ck), .O_psram_ck_n(O_psram_ck_n), .IO_psram_rwds(IO_psram_rwds),
        .IO_psram_dq(IO_psram_dq), .O_psram_reset_n(O_psram_reset_n), .O_psram_cs_n(O_psram_cs_n));
    integer cyc=0; always @(posedge u_dut.clk) cyc=cyc+1;
    integer push_cnt=0, lw=0, ww=0, sw=0;
    always @(posedge u_dut.clk) begin
        if (u_dut.res_valid && u_dut.res_ready) push_cnt=push_cnt+1;
        if (u_dut.dw_valid && u_dut.dw_ready) begin
            if (u_dut.ps_l) lw=lw+1; else if (u_dut.ps_w) ww=ww+1; else sw=sw+1;
        end
        if (cyc % 250000 == 0)
            $display("STAT cyc=%0d push=%0d lw=%0d ww=%0d sw=%0d rg_st=%0d rg_x=%0d rg_y=%0d land_st=%0d wat_st=%0d sky_st=%0d lcnt=%0d wcnt=%0d scnt=%0d qlreq=%b qwg=%b qsg=%b fs=%0d", cyc, push_cnt, lw, ww, sw,
              u_dut.u_rg.st, u_dut.u_rg.x, u_dut.u_rg.y, u_dut.u_land.st, u_dut.u_water.st, u_dut.u_sky.st,
              u_dut.u_q.l_cnt, u_dut.u_q.w_cnt, u_dut.u_q.s_cnt, u_dut.lnd_q_req, u_dut.wat_q_req, u_dut.sky_q_req, u_dut.fs);
    end
    integer frames=0; integer t0=0; integer tlast=0;
    always @(posedge u_dut.clk) begin
        if (u_dut.hash_done) begin
            $display("t=%0t cyc=%0d hash_done hash=%08x pix_written=%0d fs=%0d", $time, cyc, u_dut.hash_out, u_dut.pix_written, u_dut.fs);
        end
        if (u_dut.swap_stb) begin
            frames=frames+1;
            $display("t=%0t cyc=%0d SWAP frames=%0d gen=%0d l_hash=%08x delta=%0d", $time, cyc, frames, u_dut.u_sys.l_gen, u_dut.u_sys.l_hash, cyc-tlast);
            tlast=cyc;
            if (frames>=1) begin
                if (u_dut.hash_out !== 32'hEBE1F02E) $display("HASH MISMATCH got %08x exp EBE1F02E", u_dut.hash_out);
                else $display("HASH MATCH EBE1F02E");
            end
            if (frames>=2) begin $display("DONE"); $finish; end
        end
    end
    initial begin
        #500000000;
        $display("WATCHDOG cyc=%0d fs=%0d frames=%0d written=%0d dw_st=%0d march_active=%b", cyc, u_dut.fs, frames, u_dut.pix_written, u_dut.u_sys.dw_st, u_dut.u_march.s0[2:0]);
        $finish;
    end
endmodule
