// Cell grid: 65536 x 6 bit, write port + read port, read latency 2 clocks.
// Writes must arrive in ascending address order starting at an even address.
module grid_ram (
    input  wire        clk,
    input  wire        we,
    input  wire [15:0] waddr,
    input  wire [5:0]  wdata,
    input  wire [15:0] raddr,
    output reg  [5:0]  rdata
);
`ifdef SIM_RAM
    // behavioural model (simulation)
    reg [5:0] mem [0:65535];
    reg [5:0] q0;
    always @(posedge clk) begin
        if (we) mem[waddr] <= wdata;
        q0    <= mem[raddr];
        rdata <= q0;
    end
`else
    // The GW1NR-9C block RAM has no 1- or 2-bit mode (4 bits minimum), so two
    // 6-bit cells share one 12-bit word: 8 address blocks x 3 nibbles = 24 SDPB
    // in 4096 x 4 mode, 32768 words. Every writer in this design walks the grid
    // in ascending order from an even address, so the even cell is parked for
    // one write and stored together with its odd neighbour -- no read-modify-write.
    reg  [5:0]  even;
    always @(posedge clk) if (we && !waddr[0]) even <= wdata;
    wire        wwe   = we && waddr[0];
    wire [11:0] wword = {wdata, even};

    wire [11:0] q [0:7];
    reg  [2:0]  rblk;
    reg         rodd;
    genvar blk, nib;
    generate
        for (blk = 0; blk < 8; blk = blk + 1) begin : g_blk
            for (nib = 0; nib < 3; nib = nib + 1) begin : g_nib
                wire [31:0] dout;
                SDPB #(
                    .READ_MODE(1'b0), .BIT_WIDTH_0(4), .BIT_WIDTH_1(4),
                    .BLK_SEL_0(blk[2:0]), .BLK_SEL_1(3'b000), .RESET_MODE("SYNC")
                ) u_ram (
                    .CLKA(clk), .CEA(wwe), .RESETA(1'b0), .BLKSELA(waddr[15:13]),
                    .ADA({waddr[12:1], 2'b00}), .DI({28'b0, wword[nib*4 +: 4]}),
                    .CLKB(clk), .CEB(1'b1), .RESETB(1'b0), .OCE(1'b1), .BLKSELB(3'b000),
                    .ADB({raddr[12:1], 2'b00}), .DO(dout)
                );
                assign q[blk][nib*4 +: 4] = dout[3:0];
            end
        end
    endgenerate
    wire [11:0] qw = q[rblk];
    always @(posedge clk) begin
        rblk  <= raddr[15:13];
        rodd  <= raddr[0];
        rdata <= rodd ? qw[11:6] : qw[5:0];
    end
`endif
endmodule

// Two-row delay line for the 3x3 window: 512 x 12 bit, 1-clock read.
module line_ram (
    input  wire        clk,
    input  wire        we,
    input  wire [8:0]  waddr,
    input  wire [11:0] wdata,
    input  wire [8:0]  raddr,
    output reg  [11:0] rdata
);
    reg [11:0] mem [0:511] /* synthesis syn_ramstyle = "block_ram" */;
    always @(posedge clk) begin
        if (we) mem[waddr] <= wdata;
        rdata <= mem[raddr];
    end
endmodule
