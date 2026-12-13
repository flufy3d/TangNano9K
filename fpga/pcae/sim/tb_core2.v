`timescale 1ns/1ps
// pcae2_core + psram against two behavioural HyperRAM dies: boots with SEED, dumps the soup,
// the grid after GENS generations and the video frame that shows that generation.
module tb_core2;
    parameter [31:0] SEED = 0;
    parameter GENS = 2;
    parameter OVR = 0;                        // 1: the world's rule is RULE, not the seed's own
    parameter [63:0] RULE = 0;
    parameter W = 400, H = 240;
    parameter H_ACT = 800, H_FP = 210, H_SYNC = 20, H_BP = 26;
    parameter V_ACT = 480, V_FP = 22, V_SYNC = 10, V_BP = 13;
    parameter X_OFF = 0, SYNC_POS = 0;
    reg clk = 0; always #5 clk = ~clk;
    wire #2.5 clk_p = clk;                    // a quarter clock late
    reg rst = 1; initial #100 rst = 0;
    GSR GSR (.GSRI(1'b1));

    wire [1:0]  ck, ck_n, cs_n, rwds;
    wire [15:0] dq;
    wire        m_busy, m_start, m_rw, m_wreq, m_rvalid;
    wire [20:0] m_addr;
    wire [6:0]  m_len;
    wire [31:0] m_wdata, m_rdata;
    psram #(.FREQ(1_000_000)) u_ram (
        .clk(clk), .clk_p(clk_p), .resetn(~rst), .busy(m_busy),
        .start(m_start), .rw(m_rw), .addr(m_addr), .len(m_len),
        .wreq(m_wreq), .wdata(m_wdata), .rdata(m_rdata), .rvalid(m_rvalid),
        .diag_clr(1'b0), .diag_early(), .diag_late(), .diag_timeout(), .diag_split(), .diag_lat1x(),
        .O_psram_ck(ck), .O_psram_ck_n(ck_n), .IO_psram_rwds(rwds), .IO_psram_dq(dq), .O_psram_cs_n(cs_n)
    );
    hyperram_model #(.AB(20), .TCKD(4.0)) die0 (.ck(ck[0]), .cs_n(cs_n[0]), .reset_n(~rst), .dq(dq[7:0]),  .rwds(rwds[0]));
    hyperram_model #(.AB(20), .TCKD(4.0)) die1 (.ck(ck[1]), .cs_n(cs_n[1]), .reset_n(~rst), .dq(dq[15:8]), .rwds(rwds[1]));

    reg boot_wait = 1;
    always @(posedge clk) if (rst) boot_wait <= 1'b1; else if (!m_busy) boot_wait <= 1'b0;
    wire gen_stb; wire [15:0] gen_no; wire [31:0] gen_hash;
    always @(posedge clk) if (gen_stb) $display("hash %0d %08x", gen_no, gen_hash);
    wire [5:0] led_n; wire [23:0] rgb; wire pclk, de, hs, vs; wire [1:0] dith;
    pcae2_core #(.W(W), .H(H), .H_ACT(H_ACT), .H_FP(H_FP), .H_SYNC(H_SYNC), .H_BP(H_BP),
                 .V_ACT(V_ACT), .V_FP(V_FP), .V_SYNC(V_SYNC), .V_BP(V_BP), .X_OFF(X_OFF), .SYNC_POS(SYNC_POS),
                 .BOOT_SEED(SEED)) dut (
        .clk(clk), .rst(rst | boot_wait), .btn_prev_n(1'b1), .btn_next_n(1'b1), .led_n(led_n),
        .pclk(pclk), .rgb(rgb), .de(de), .hs(hs), .vs(vs), .dith(dith),
        .x_prev(1'b0), .x_next(1'b0), .x_again(1'b0), .x_home(1'b0), .x_rand(1'b0), .x_ovr(OVR != 0), .x_rule(RULE), .cur_seed(), .gen_stb(gen_stb), .gen_no(gen_no), .gen_hash(gen_hash),
        .m_busy(m_busy), .m_start(m_start), .m_rw(m_rw), .m_addr(m_addr), .m_len(m_len),
        .m_wreq(m_wreq), .m_wdata(m_wdata), .m_rdata(m_rdata), .m_rvalid(m_rvalid)
    );

    // cell (x, y) of grid copy b is word {b, y, x}; die 1 holds its high half, die 0 its low
    // half, each the first byte first
    task dump_grid(input [8*16-1:0] name, input [1:0] b);
        integer f, x, y;
        reg [19:0] a;
        begin
            f = $fopen(name, "w");
            for (y = 0; y < H; y = y + 1) for (x = 0; x < W; x = x + 1) begin
                a = {b, y[7:0], x[8:0], 1'b0};
                $fdisplay(f, "%02x%02x%02x%02x", die1.mem[a], die1.mem[a + 1], die0.mem[a], die0.mem[a + 1]);
            end
            $fclose(f);
        end
    endtask

    reg [23:0] fb [0:H_ACT*V_ACT-1];
    integer np = 0, gens = 0, fh, k;
    integer want = 0;                         // 2: wait for the swap, 1: this frame is the one
    always @(negedge pclk) if (de) begin fb[np] = rgb; np = np + 1; end
    always @(posedge clk) begin
        if (dut.frame_tick) begin
            if (want == 1) begin
                fh = $fopen("frame.hex", "w");
                for (k = 0; k < H_ACT * V_ACT; k = k + 1) $fdisplay(fh, "%06x", fb[k]);
                $fclose(fh);
                $display("frame dumped, %0d pixels, frame counter %0d", np, dut.frame);
                $finish;
            end
            if (want == 2) want = 1;
            np = 0;
        end
        if (gen_stb) begin                    // its last row is in the memory by now
            gens = gens + 1;
            if (gens == GENS) begin dump_grid("grid.hex", dut.newest); want = 2; end
        end
    end
    initial begin
        @(posedge dut.w_busy); @(negedge dut.w_busy);
        repeat (4) @(posedge clk);
        wait (!dut.out_full);                 // the last row is on its way to the memory
        repeat (4) @(posedge clk);
        dump_grid("soup.hex", dut.front);
    end
endmodule
