// The PSRAM self-test design against two behavioural HyperRAM dies. Prints what the design
// would send over the serial port and stops after one sweep of the 16 clock phases.
//   iverilog -g2005 -DTCKD=5.0 -o tb_psram.vvp tb_psram.v hyperram_model.v \
//       ../src/top_psram_test.v ../src/psram.v <gowin>/IDE/simlib/gw1n/prim_sim.v
`timescale 1ns/1ps
`ifndef TCKD
`define TCKD 5.0
`endif
`ifndef TCKD1
`define TCKD1 `TCKD
`endif
module tb_psram;
    reg clk27 = 0;
    always #18.5185 clk27 = ~clk27;
    GSR GSR (.GSRI(1'b1));

    wire [1:0]  ck, ck_n, cs_n, rwds, reset_n;
    wire [15:0] dq;
    wire        tx;
    top_psram_test #(.AW(9), .UART_DIV(4), .SETTLE(6), .HOLD(8)) dut (
        .clk27(clk27), .led_n(), .uart_tx(tx),
        .O_psram_ck(ck), .O_psram_ck_n(ck_n), .IO_psram_rwds(rwds), .IO_psram_dq(dq),
        .O_psram_reset_n(reset_n), .O_psram_cs_n(cs_n)
    );
    hyperram_model #(.TCKD(`TCKD))  die0 (.ck(ck[0]), .cs_n(cs_n[0]), .reset_n(reset_n[0]), .dq(dq[7:0]),  .rwds(rwds[0]));
    hyperram_model #(.TCKD(`TCKD1)) die1 (.ck(ck[1]), .cs_n(cs_n[1]), .reset_n(reset_n[1]), .dq(dq[15:8]), .rwds(rwds[1]));

    always @(ck or ck_n) #0.1 if (dut.resetn && ck_n !== ~ck) begin $display("CK# is not the inverse of CK"); $finish; end
    always @(posedge dut.clk) if (dut.tx_go) $write("%c", dut.ch);
    always @(posedge dut.clk) if (dut.sweep == 1) $finish;
    initial begin
        `ifdef VCD
        $dumpfile("tb_psram.vcd"); $dumpvars(0, tb_psram);
        `endif
        #50_000_000 $display("timeout"); $finish;
    end
endmodule
