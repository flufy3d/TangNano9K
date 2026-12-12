`timescale 1ns/1ps
// Runs ca_engine for GENS passes on a grid loaded from init.hex, dumps out.hex.
module tb_engine;
    reg clk = 0; always #5 clk = ~clk;
    reg ph = 0;  always @(posedge clk) ph <= ~ph;

    reg  [63:0] prm;
    integer GENS;
    wire [1:0] fam   = prm[1:0];
    wire [7:0] nmask = prm[9:2];
    wire [5:0] nlast = prm[15:10];
    wire [8:0] bmask = prm[24:16];
    wire [8:0] smask = prm[33:25];
    wire       flag  = prm[34];
    wire [3:0] thr   = prm[38:35];
    wire [1:0] k1    = prm[40:39];
    wire [1:0] k2    = prm[42:41];
    wire [5:0] inc   = prm[48:43];

    reg start = 0;
    wire busy, done, we;
    wire [15:0] changed, raddr, waddr;
    wire [5:0] rdata, wdata;

    grid_ram u_ram (.clk(clk), .we(we), .waddr(waddr), .wdata(wdata),
                    .raddr(ph ? raddr : 16'hFFFF), .rdata(rdata));
    ca_engine dut (.clk(clk), .ph(ph), .start(start), .busy(busy), .done(done), .changed(changed),
                   .fam(fam), .nmask(nmask), .nlast(nlast), .bmask(bmask), .smask(smask), .flag(flag),
                   .thr(thr), .k1(k1), .k2(k2), .inc(inc),
                   .raddr(raddr), .rdata(rdata), .we(we), .waddr(waddr), .wdata(wdata));

    integer g, k, f;
    initial begin
        if (!$value$plusargs("prm=%h", prm)) prm = 0;
        if (!$value$plusargs("gens=%d", GENS)) GENS = 1;
        $readmemh("init.hex", u_ram.mem, 0, 57599);
        repeat (7) @(posedge clk);
        for (g = 0; g < GENS; g = g + 1) begin
            @(posedge clk); start <= 1; @(posedge clk); start <= 0;
            @(posedge done);
            $display("gen %0d changed %0d", g, changed);
            repeat (3) @(posedge clk);
        end
        f = $fopen("out.hex", "w");
        for (k = 0; k < 57600; k = k + 1) $fdisplay(f, "%02x", u_ram.mem[k]);
        $fclose(f);
        $finish;
    end
endmodule
