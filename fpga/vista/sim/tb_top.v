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

// Full-system testbench of top_lcd (shading processor renderer): prints one line per shown
// frame "FRAME seed frame hash" (compare with model/check_frames.py) and performance counters.
module tb_top;
    parameter integer NFRAMES = 2;
    parameter integer ANIM0 = 0;            // animation step of the first frame
    reg clk27 = 0;
    always #18.518 clk27 = ~clk27;
    reg btn_prev_n = 1, btn_next_n = 1;
    wire [5:0] led_n;
    wire lcd_clk, lcd_de, lcd_hs, lcd_vs;
    wire [4:0] lcd_r; wire [4:0] lcd_b; wire [5:0] lcd_g;
    wire uart_tx;
    wire [1:0] O_psram_ck, O_psram_ck_n, O_psram_reset_n, O_psram_cs_n;
    wire [1:0] IO_psram_rwds; wire [15:0] IO_psram_dq;
    top_lcd #(.ANIM_START(ANIM0)) u_dut(
        .clk27(clk27), .btn_prev_n(btn_prev_n), .btn_next_n(btn_next_n), .led_n(led_n),
        .lcd_clk(lcd_clk), .lcd_de(lcd_de), .lcd_hs(lcd_hs), .lcd_vs(lcd_vs),
        .lcd_r(lcd_r), .lcd_g(lcd_g), .lcd_b(lcd_b),
        .uart_tx(uart_tx), .uart_rx(1'b1),
        .O_psram_ck(O_psram_ck), .O_psram_ck_n(O_psram_ck_n), .IO_psram_rwds(IO_psram_rwds),
        .IO_psram_dq(IO_psram_dq), .O_psram_reset_n(O_psram_reset_n), .O_psram_cs_n(O_psram_cs_n));
    wire clk = u_dut.clk;
    integer cyc = 0; always @(posedge clk) cyc = cyc + 1;
    // per-frame counters
    integer n_commit = 0, n_retry = 0, n_idle = 0, n_hreq = 0, n_hden = 0, n_march = 0, n_rays = 0;
    integer t_setup = 0, t_render = 0, t_hash = 0, t_take = 0, t_swap = 0, frames = 0;
    integer n_sreq = 0, n_sstep = 0, n_swait = 0, n_sbusy = 0, n_sidle = 0;
    integer n_gp_starve = 0, n_gp_hand = 0, t_rays = 0;
    reg ray_busy_d = 0;
    // instruction profile (+PROF): commits and retries per PC, one file per frame
    integer hist_c [0:2047];
    integer hist_r [0:2047];
    integer hi, hf;
    reg [8*40-1:0] hname;
    reg prof_on;
    initial begin
        prof_on = $test$plusargs("PROF");
        for (hi = 0; hi < 2048; hi = hi + 1) begin hist_c[hi] = 0; hist_r[hi] = 0; end
    end
    always @(posedge clk) if (prof_on && u_dut.u_core.v_7) begin
        if (u_dut.u_core.retry_7) hist_r[u_dut.u_core.pc_7] = hist_r[u_dut.u_core.pc_7] + 1;
        else hist_c[u_dut.u_core.pc_7] = hist_c[u_dut.u_core.pc_7] + 1;
    end
    always @(posedge clk) begin
        if (u_dut.u_core.v_7) begin
            if (!u_dut.u_core.retry_7) n_commit = n_commit + 1;
            else if (u_dut.u_core.op_7 == 5'd26) n_idle = n_idle + 1;
            else n_retry = n_retry + 1;
        end
        if (u_dut.core_h_req_valid) begin
            if (u_dut.core_h_req_ready) n_hreq = n_hreq + 1; else n_hden = n_hden + 1;
        end
        if (u_dut.march_h_req_valid) n_march = n_march + 1;
        if (u_dut.ray_valid && u_dut.ray_ready) n_rays = n_rays + 1;
        if (u_dut.ray_start) t_render = cyc;
        // GETPIX turns that wait: no march result there (starved) / hand-off in progress
        if (u_dut.u_core.req_getpix_2 && u_dut.u_core.retry_2) begin
            if (u_dut.u_core.hb_valid) n_gp_hand = n_gp_hand + 1; else n_gp_starve = n_gp_starve + 1;
        end
        ray_busy_d <= u_dut.ray_busy;
        if (ray_busy_d && !u_dut.ray_busy) t_rays = cyc;
        if (u_dut.ext_taken) begin
            $display("  GETPIX waits: %0d starved, %0d during a hand-over; last ray left the generator %0d clocks after the start",
                     n_gp_starve, n_gp_hand, t_rays - t_render);
            n_gp_starve = 0; n_gp_hand = 0;
        end
        // shadow unit: marches, steps, clocks a height request waits, march-clocks in flight
        if (u_dut.s_req_valid && u_dut.s_req_ready) n_sreq = n_sreq + 1;
        if (u_dut.sh_h_req_valid && u_dut.sh_h_req_ready) n_sstep = n_sstep + 1;
        if (u_dut.sh_h_req_valid && !u_dut.sh_h_req_ready) n_swait = n_swait + 1;
        n_sbusy = n_sbusy + u_dut.u_shadow.busy[0] + u_dut.u_shadow.busy[1] + u_dut.u_shadow.busy[2] +
                  u_dut.u_shadow.busy[3] + u_dut.u_shadow.busy[4] + u_dut.u_shadow.busy[5] +
                  u_dut.u_shadow.busy[6] + u_dut.u_shadow.busy[7];
        if (u_dut.u_shadow.state == 4'd0) n_sidle = n_sidle + 1;
        if (u_dut.ext_taken)
            $display("  shadow: %0d marches, %0d steps, %0d clocks waiting for the height unit, %0d march-clocks, unit idle %0d clocks",
                     n_sreq, n_sstep, n_swait, n_sbusy, n_sidle);
        if (u_dut.ext_taken) begin n_sreq = 0; n_sstep = 0; n_swait = 0; n_sbusy = 0; n_sidle = 0; end
        if (u_dut.ext_taken && prof_on) begin
            $sformat(hname, "sim_build/pchist_%04x.txt", u_dut.frame_cur);
            hf = $fopen(hname, "w");
            for (hi = 0; hi < 2048; hi = hi + 1) begin
                if (hist_c[hi] != 0 || hist_r[hi] != 0) $fdisplay(hf, "%0d %0d %0d", hi, hist_c[hi], hist_r[hi]);
                hist_c[hi] = 0; hist_r[hi] = 0;
            end
            $fclose(hf);
        end
        if (u_dut.ext_taken) begin
            $display("  frame %04x: %0d clocks from the last hand-over (setup %0d, render %0d): instr %0d, retried %0d, idle %0d, shader heights %0d (+%0d refused), march heights %0d, rays %0d",
                     u_dut.frame_cur, cyc - t_take, t_render - t_setup, cyc - t_render,
                     n_commit, n_retry, n_idle, n_hreq, n_hden, n_march, n_rays);
            t_take = cyc; t_setup = cyc; t_hash = cyc;
            n_commit = 0; n_retry = 0; n_idle = 0; n_hreq = 0; n_hden = 0; n_march = 0; n_rays = 0;
        end
        if (u_dut.swap_stb) begin
            $display("  swap at %0d (%0d clocks after the last)", cyc, cyc - t_swap);
            t_swap = cyc;
        end
        if (u_dut.hash_done) begin
            frames = frames + 1;
            $display("FRAME %08x %04x %08x   (hash read back in %0d clocks)",
                     u_dut.loaded_seed, u_dut.rep_frame, u_dut.hash_out, cyc - t_hash);
            if (frames >= NFRAMES) begin $display("DONE"); $finish; end
        end
        if (cyc % 1000000 == 0)
            $display("  .. cyc %0d fs %0d pixels %0d rays %0d", cyc, u_dut.fs, u_dut.pix_written, n_rays);
    end
    // +SEEDKEY: hold the "next seed" button for a few frame ticks early in the run
    initial if ($test$plusargs("SEEDKEY")) begin
        repeat (300000) @(posedge clk);
        btn_next_n = 0;
        repeat (4500000) @(posedge clk);
        btn_next_n = 1;
    end
    initial begin
        #2000000000;
        $display("WATCHDOG cyc=%0d fs=%0d frames=%0d written=%0d", cyc, u_dut.fs, frames, u_dut.pix_written);
        $finish;
    end
endmodule
