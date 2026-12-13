`timescale 1ns/1ps
// Runs ca_engine for GENS passes on a grid loaded from init.hex, dumps out.hex.
// +prm is the rule word (the fields of seed_ctrl's ovr_rule).
module tb_engine;
    parameter W = 320, H = 180, AW = 16;
    reg clk = 0; always #5 clk = ~clk;
    reg ph = 0;  always @(posedge clk) ph <= ~ph;

    reg  [63:0] prm;
    integer GENS;
    wire [2:0] fam   = prm[2:0];
    wire [7:0] nmask = prm[10:3];
    wire [5:0] nlast = prm[16:11];
    wire [8:0] bmask = prm[25:17];
    wire [8:0] smask = prm[34:26];
    wire       flag  = prm[35];
    wire [3:0] thr   = prm[39:36];
    wire [1:0] k1    = prm[41:40];
    wire [1:0] k2    = prm[43:42];
    wire [5:0] inc   = prm[49:44];
    wire [2:0] ga    = prm[52:50];
    wire [1:0] gs    = prm[54:53];
    wire       fx    = prm[55];
    wire       fy    = prm[56];
    wire [1:0] fsh   = prm[58:57];
    wire       wet   = prm[59];
    wire       fp    = prm[60];
    wire       speak = prm[61];

    reg start = 0;
    wire busy, done, we;
    wire [15:0] changed;
    wire [AW-1:0] raddr, waddr;
    wire [5:0] wdata;

    // the grid: read latency 2 clocks, and as in v1 the read port is the engine's only in its own slot
    reg [5:0] mem [0:(1<<AW)-1];
    reg [5:0] q0, rdata;
    always @(posedge clk) begin
        if (we) mem[waddr] <= wdata;
        q0    <= ph ? mem[raddr] : 6'bx;
        rdata <= q0;
    end

    ca_engine #(.W(W), .H(H), .AW(AW)) dut (
        .clk(clk), .ph(ph), .start(start), .busy(busy), .done(done), .changed(changed),
        .fam(fam), .nmask(nmask), .nlast(nlast), .bmask(bmask), .smask(smask), .flag(flag),
        .thr(thr), .k1(k1), .k2(k2), .inc(inc),
        .ga(ga), .gs(gs), .fx(fx), .fy(fy), .fsh(fsh), .wet(wet), .fp(fp), .speak(speak),
        .raddr(raddr), .rx(), .rdata(rdata), .we(we), .waddr(waddr), .wdata(wdata));

    integer g, k, f;
    initial begin
        if (!$value$plusargs("prm=%h", prm)) prm = 0;
        if (!$value$plusargs("gens=%d", GENS)) GENS = 1;
        $readmemh("init.hex", mem, 0, W * H - 1);
        repeat (7) @(posedge clk);
        for (g = 0; g < GENS; g = g + 1) begin
            @(posedge clk); start <= 1; @(posedge clk); start <= 0;
            @(posedge done);
            $display("gen %0d changed %0d", g, changed);
            repeat (3) @(posedge clk);
        end
        f = $fopen("out.hex", "w");
        for (k = 0; k < W * H; k = k + 1) $fdisplay(f, "%02x", mem[k]);
        $fclose(f);
        $finish;
    end
endmodule
