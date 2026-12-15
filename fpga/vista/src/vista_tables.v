// Replicated lookup tables for the 5-lane height unit.
//
// vista_pair_tbl: 8 true-dual-port BSRAM copies = 16 read ports.  Entry a is
//   {VAL[(a+1) & 63], VAL[a]}, so reading at iz gives {tz1, tz0}, reading at
//   (ix + tz) & 63 gives {h10, h00} / {h11, h01}.  5 lanes x 3 reads/cycle = 15 ports.
// vista_sst_tbl: 5 true-dual-port BSRAM copies = 10 read ports, 9-bit values 0..256.
//   5 lanes x 2 weights (fx, fz) = all 10 ports.
// During loading only port A writes the shared array; port B stays read-only so the
// Gowin DPB primitive never sees simultaneous writes on both ports to the same address.
// During loading only port A writes the shared array; port B stays read-only so the
// Gowin DPB primitive never sees simultaneous writes on both ports to the same address.

module vista_pair_tbl (
    input  wire          clk,
    input  wire          we,
    input  wire [5:0]    waddr,
    input  wire [15:0]   wdata,
    input  wire [16*9-1:0] raddr,
    output wire [16*16-1:0] rdata
);
    wire [8:0] wa9 = {3'b0, waddr};
    genvar i;
    generate
        for (i = 0; i < 8; i = i + 1) begin : g_copy
            wire [8:0] aa = we ? wa9 : raddr[(2*i)*9 +: 9];
            wire [8:0] ab = raddr[(2*i+1)*9 +: 9];
            vista_dpram #(.DW(16)) u (
                .clk(clk),
                .wea(we), .aa(aa), .da(wdata), .qa(rdata[(2*i)*16 +: 16]),
                .web(1'b0), .ab(ab), .db(16'd0), .qb(rdata[(2*i+1)*16 +: 16])
            );
        end
    endgenerate
endmodule

module vista_sst_tbl (
    input  wire          clk,
    input  wire          we,
    input  wire [8:0]    waddr,
    input  wire [8:0]    wdata,
    input  wire [10*9-1:0] raddr,
    output wire [10*9-1:0] rdata
);
    genvar i;
    generate
        for (i = 0; i < 5; i = i + 1) begin : g_copy
            wire [8:0] aa = we ? waddr : raddr[(2*i)*9 +: 9];
            wire [8:0] ab = raddr[(2*i+1)*9 +: 9];
            vista_dpram #(.DW(9)) u (
                .clk(clk),
                .wea(we), .aa(aa), .da(wdata), .qa(rdata[(2*i)*9 +: 9]),
                .web(1'b0), .ab(ab), .db(9'd0), .qb(rdata[(2*i+1)*9 +: 9])
            );
        end
    endgenerate
endmodule
