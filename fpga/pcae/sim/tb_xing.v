`timescale 1ps/1ps
// pix_xing: every pixel must arrive once, in order, with the slot it is read from steady for at
// least MARGIN before and after the reading edge. Runs every phase of the pixel clock against
// clk (in steps of STEP) and every clock in which the reset can end.
module tb_xing;
    parameter integer T = 14814;              // clk period, ps (67.5 MHz)
    parameter integer STEP = 247;
    parameter integer MARGIN = 2 * T - 1000;  // one pixel, less a little
    reg clk = 0; always #(T / 2) clk = ~clk;
    reg pclk = 0; always @(posedge clk) pclk <= ~pclk;
    reg [26:0] d = 0;
    always @(posedge clk) if (!pclk) d <= d + 27'd1;      // changes as pclk rises
    reg clk_pix = 0;
    reg prst = 1;
    wire [26:0] q;
    pix_xing dut (.clk(clk), .pclk(pclk), .d(d), .clk_pix(clk_pix), .prst(prst), .q(q));

    // when each slot was last written
    time wr [0:3];
    always @(posedge clk) if (pclk) wr[dut.wp] = $time;
    integer bad = 0, runs = 0, got = 0;
    reg [26:0] last;
    reg have = 0;
    time min_before, min_after, rd_t [0:3];
    reg [3:0] rd_v = 0;
    always @(posedge clk) if (pclk && rd_v[dut.wp]) begin             // a slot is written again
        if ($time - rd_t[dut.wp] < min_after) min_after = $time - rd_t[dut.wp];
    end
    always @(posedge clk_pix) if (dut.aligned && !prst) begin
        if ($time - wr[dut.rp] < min_before) min_before = $time - wr[dut.rp];
        rd_t[dut.rp] = $time; rd_v[dut.rp] = 1;
    end
    reg live = 0;                             // q comes from a read of this run
    always @(posedge clk_pix) live <= dut.aligned && !prst;
    always @(posedge clk_pix) #1 if (live && !prst) begin
        if (have && q !== last + 27'd1) begin bad = bad + 1; if (bad < 10) $display("order: %0d after %0d", q, last); end
        last = q; have = 1; got = got + 1;
    end

    integer ph, rel;
    time worst_before = 1000000, worst_after = 1000000;
    initial begin
        for (ph = 0; ph < 2 * T; ph = ph + STEP) for (rel = 0; rel < 6; rel = rel + 1) begin
            prst = 1; have = 0; rd_v = 0; min_before = 1000000; min_after = 1000000;
            @(posedge clk); #(ph + 1);
            repeat (12 + rel) begin clk_pix = 1; #(T); clk_pix = 0; #(T); end
            prst = 0;
            repeat (200) begin clk_pix = 1; #(T); clk_pix = 0; #(T); end
            if (min_before < MARGIN || min_after < MARGIN) begin
                bad = bad + 1;
                if (bad < 10) $display("phase %0d reset %0d: steady %0d ps before, %0d ps after", ph, rel, min_before, min_after);
            end
            if (min_before < worst_before) worst_before = min_before;
            if (min_after < worst_after) worst_after = min_after;
            runs = runs + 1;
        end
        $display("%0d runs, %0d pixels, least steady time %0d ps before and %0d ps after the read (pixel = %0d ps), %0d bad",
                 runs, got, worst_before, worst_after, 2 * T, bad);
        if (bad == 0) $display("PASS"); else $display("FAIL");
        $finish;
    end
endmodule
