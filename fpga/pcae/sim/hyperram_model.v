// Behavioural model of one W955D8MBYA HyperRAM die, enough to check the controller's
// protocol: command decode, configuration register 0, latency, RWDS, DDR data.
// Only the low 2^AB bytes are kept (addresses wrap). Like the dies on the board, every burst
// wraps around inside a block of the configured length, whatever the command asks for.
`timescale 1ns/1ps
module hyperram_model #(
    parameter AB = 12,
    parameter real TCKD = 5.0,        // clock edge to data out, ns
    parameter real TSU  = 1.0         // input data is taken as it was this long before the edge
) (
    input  wire       ck,
    input  wire       cs_n,
    input  wire       reset_n,
    inout  wire [7:0] dq,
    inout  wire       rwds
);
    reg [7:0]  mem [0:(1 << AB) - 1];
    reg [15:0] cr0 = 16'h8F1F;        // power-up: latency 6, fixed double latency
    reg [7:0]  dq_o = 0;
    reg        dq_oe = 0, rwds_o = 0, rwds_oe = 0;
    assign dq   = (dq_oe && !cs_n)   ? dq_o   : 8'bz;     // chip select high frees the bus
    assign rwds = (rwds_oe && !cs_n) ? rwds_o : 1'bz;
    wire [7:0] #(TSU) dq_s = dq;
    wire       #(TSU) rwds_s = rwds;

    integer    n = 0;                 // clock edges seen in this transaction
    integer    first = 0;             // edge on which data starts
    reg [47:0] ca = 0;
    reg [7:0]  hi = 0;
    reg [AB-1:0] ptr = 0;
    wire [3:0] lc  = cr0[7:4];
    wire [3:0] lat = (lc == 4'b1110) ? 4'd3 : (lc == 4'b1111) ? 4'd4 : (lc == 4'b0000) ? 4'd5 : 4'd6;
    integer i;
    wire [7:0] wrap = (cr0[1:0] == 2'b00) ? 8'd127 : (cr0[1:0] == 2'b01) ? 8'd63 : (cr0[1:0] == 2'b10) ? 8'd15 : 8'd31;
    wire [AB-1:0] nxt = (ptr & ~{{(AB-8){1'b0}}, wrap}) | ((ptr + 1'b1) & {{(AB-8){1'b0}}, wrap});
    integer undriven = 0;             // write data bytes that came without RWDS being driven
    initial for (i = 0; i < (1 << AB); i = i + 1) mem[i] = 8'hEE;

    always @(negedge cs_n) begin
        n = 0; dq_oe = 1'b0;
        rwds_oe <= #2 1'b1; rwds_o <= #2 cr0[3];      // high announces double latency
    end
    always @(negedge reset_n) cr0 = 16'h8F1F;
    always @(posedge cs_n) begin
        dq_oe <= #1 1'b0; rwds_oe <= #1 1'b0;
    end
    always @(ck) if (cs_n === 1'b0 && (ck === 1'b0 || ck === 1'b1)) begin
        if (n < 6) ca[47 - 8 * n -: 8] = dq_s;
        if (n == 5) begin
            ptr = {ca[16 +: AB - 4], ca[2:0], 1'b0};
            if (!ca[47] && ca[46]) first = 6;                     // register write: no latency
            else first = 4 + 2 * lat * (cr0[3] ? 2 : 1);
            if (ca[47]) rwds_o <= #(TCKD) 1'b0;                   // read: low until data
            else        rwds_oe <= #(TCKD) 1'b0;                  // write: the master owns RWDS
        end
        if (n >= 6 && n >= first) begin
            if (ca[47]) begin
                dq_oe <= #(TCKD) 1'b1;
                dq_o  <= #(TCKD) mem[ptr];
                rwds_o <= #(TCKD) ~n[0];                          // even edges are rising edges
                ptr = nxt;
            end else if (ca[46]) begin
                if (n == 6) hi = dq_s;
                if (n == 7 && ca[45:0] == 46'h2000_0100_0000) begin
                    cr0 = {hi, dq_s};
                    $display("%m: CR0 <= %h", {hi, dq_s});
                end
            end else begin
                if (rwds_s === 1'b0) mem[ptr] = dq_s;
                else if (rwds_s !== 1'b1) undriven = undriven + 1;
                ptr = nxt;
            end
        end
        n = n + 1;
    end
endmodule
