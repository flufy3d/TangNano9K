`timescale 1ns/1ps
// pcae_core check: boots with SEED, dumps the soup, the grid after GENS
// generations, the video frame that shows that generation, and a forced re-soup.
module tb_core;
    parameter [31:0] SEED = 0;
    parameter GENS = 2;
    parameter W = 266, H = 160, SCALE = 3, X_OFF = 1;
    parameter H_ACT = 800, H_FP = 210, H_SYNC = 20, H_BP = 26;
    parameter V_ACT = 480, V_FP = 22, V_SYNC = 10, V_BP = 13;
    reg clk = 0; always #5 clk = ~clk;
    reg rst = 1; initial #100 rst = 0;
    wire [5:0] led_n; wire [23:0] rgb; wire de, hs, vs; wire [1:0] dith;
    pcae_core #(.W(W), .H(H), .SCALE(SCALE), .X_OFF(X_OFF),
                .H_ACT(H_ACT), .H_FP(H_FP), .H_SYNC(H_SYNC), .H_BP(H_BP),
                .V_ACT(V_ACT), .V_FP(V_FP), .V_SYNC(V_SYNC), .V_BP(V_BP), .BOOT_SEED(SEED))
        dut (.clk(clk), .rst(rst), .btn_prev_n(1'b1), .btn_next_n(1'b1), .led_n(led_n),
             .rgb(rgb), .de(de), .hs(hs), .vs(vs), .dith(dith));

    task dump_grid(input [8*16-1:0] name);
        integer f, k;
        begin
            f = $fopen(name, "w");
            for (k = 0; k < W * H; k = k + 1) $fdisplay(f, "%02x", dut.u_grid.mem[k]);
            $fclose(f);
        end
    endtask

    reg [23:0] fb [0:H_ACT*V_ACT-1];
    integer np = 0, gens = 0, fh, k;
    reg want = 0;
    event frame_done;
    always @(posedge clk) begin
        if (de) begin fb[np] = rgb; np = np + 1; end
        if (dut.frame_tick) begin
            if (want) begin
                fh = $fopen("frame.hex", "w");
                for (k = 0; k < H_ACT * V_ACT; k = k + 1) $fdisplay(fh, "%06x", fb[k]);
                $fclose(fh);
                $display("frame dumped, %0d pixels, frame counter %0d", np, dut.frame);
                want = 0;
                -> frame_done;
            end
            np = 0;
        end
        if (dut.eng_done) begin
            gens = gens + 1;
            if (gens == GENS) begin dump_grid("grid.hex"); want = 1; end
        end
    end

    initial begin
        @(posedge dut.w_busy); @(negedge dut.w_busy);
        dump_grid("soup.hex");
        @(frame_done);
        @(negedge dut.eng_busy);
        @(negedge clk); force dut.resoup = 1; repeat (2) @(negedge clk); release dut.resoup;
        wait (dut.w_busy); @(negedge dut.w_busy);
        dump_grid("resoup.hex");
        $finish;
    end
endmodule
