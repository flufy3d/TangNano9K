// True dual-port block RAM used as a replicated lookup-table copy.  Port A is the only
// write port during table loading; port B is tied read-only in vista_tables.v.  During
// operation both ports are read independently.  One clock of read latency: q is the
// contents of `addr` from the previous cycle.
module vista_dpram #(
    parameter DW = 16
) (
    input  wire          clk,
    input  wire          wea,
    input  wire [8:0]    aa,
    input  wire [DW-1:0] da,
    output reg  [DW-1:0] qa,
    input  wire          web,
    input  wire [8:0]    ab,
    input  wire [DW-1:0] db,
    output reg  [DW-1:0] qb
);
    reg [DW-1:0] mem [0:511] /* synthesis syn_ramstyle = "block_ram" */;
    always @(posedge clk) begin
        if (wea) mem[aa] <= da;
        else     qa <= mem[aa];
        if (web) mem[ab] <= db;
        else     qb <= mem[ab];
    end
endmodule
