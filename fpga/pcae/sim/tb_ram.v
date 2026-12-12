`timescale 1ns/1ps
// grid_ram built from SDPB primitives (Gowin prim_sim.v) vs. a plain array.
module tb_ram;
    reg clk = 0; always #5 clk = ~clk;
    reg we = 0; reg [15:0] wa = 0, ra = 0; reg [5:0] wd = 0; wire [5:0] rd;
    grid_ram dut (.clk(clk), .we(we), .waddr(wa), .wdata(wd), .raddr(ra), .rdata(rd));
    reg [5:0] ref [0:65535]; reg [5:0] e0, e1;
    integer i, errs = 0, seed = 1;
    reg [15:0] ra1;
    initial begin
        for (i = 0; i < 65536; i = i + 1) begin
            @(negedge clk); we = 1; wa = i; wd = $random(seed); ref[i] = wd;
        end
        @(negedge clk); we = 0;
        // random reads while a second ascending write pass (first half only) is in flight
        for (i = 0; i < 200000; i = i + 1) begin
            @(negedge clk);
            if (i > 2 && rd !== ref[ra1]) errs = errs + 1;
            ra1 = ra; ra = $random(seed) | 16'h8000;
            we = (i < 32768); wa = i; wd = $random(seed);
            if (we) ref[wa] = wd;
            if (i == 40000) seed = 7;
            if (i > 40000) ra = $random(seed);
        end
        $display("grid_ram primitive check: %0d errors", errs);
        $finish;
    end
endmodule
module GSR (input GSRI); wire GSRO = GSRI; endmodule
