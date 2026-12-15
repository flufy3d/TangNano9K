// Bit-exact testbench for vista_height against model/vista.py vectors.
//   run from fpga/vista (files in sim/*.mem), e.g. with Questa vlog/vsim.
// Loads seed 1 VAL pairs, streams 2025 coordinate pairs (full signed 20-bit range plus
// directed edge cases), checks every output height and tag; then repeats with seed 5.
`timescale 1ns/1ps
module tb_height;
    parameter integer NV = 2025;
    reg clk = 0;
    always #5 clk = ~clk;
    reg rst = 1;

    reg               in_valid = 0;
    reg signed [19:0] in_x = 0, in_z = 0;
    reg  [11:0]       in_tag = 0;
    wire              out_valid;
    wire signed [15:0] out_h;
    wire [11:0]       out_tag;

    reg        val_we = 0;
    reg  [5:0] val_waddr = 0;
    reg [15:0] val_wdata = 0;
    wire       sst_ready;

    vista_height #(.TW(12)) dut (
        .clk(clk), .rst(rst),
        .in_valid(in_valid), .in_x(in_x), .in_z(in_z), .in_tag(in_tag),
        .out_valid(out_valid), .out_h(out_h), .out_tag(out_tag),
        .val_we(val_we), .val_waddr(val_waddr), .val_wdata(val_wdata),
        .sst_ready(sst_ready), .sst_we_o(), .sst_waddr_o(), .sst_wdata_o(), .aux_addr(6'd0), .aux_pair()
    );

    reg [15:0] pair1 [0:63];
    reg [15:0] pair5 [0:63];
    reg [55:0] vec1 [0:NV-1];
    reg [55:0] vec5 [0:NV-1];

    integer cyc = 0;
    integer errors = 0;
    integer recv1 = 0, recv5 = 0;
    integer sst_cycle = -1;
    integer first_out1 = -1;
    integer i;
    reg [1:0] phase = 0;

    always @(posedge clk) cyc = cyc + 1;

    // Monitor at the falling edge (outputs have settled since the rising edge).
    always @(negedge clk) begin
        if (!rst && out_valid) begin
            if (phase == 1) begin
                if (out_tag >= NV) begin
                    $display("ERROR seed1 out_tag %0d out of range", out_tag);
                    errors = errors + 1;
                end else begin
                    if (out_h[15:0] !== vec1[out_tag][15:0]) begin
                        if (errors < 12)
                            $display("ERROR seed1 tag %0d x=%0d z=%0d got %0d (0x%04x) exp %0d (0x%04x)",
                                out_tag,
                                $signed(vec1[out_tag][55:36]),
                                $signed(vec1[out_tag][35:16]),
                                $signed(out_h), out_h[15:0],
                                $signed(vec1[out_tag][15:0]), vec1[out_tag][15:0]);
                        errors = errors + 1;
                    end
                    recv1 = recv1 + 1;
                    if (first_out1 < 0) first_out1 = cyc;
                end
            end else if (phase == 2) begin
                if (out_tag >= NV) begin
                    $display("ERROR seed5 out_tag %0d out of range", out_tag);
                    errors = errors + 1;
                end else begin
                    if (out_h[15:0] !== vec5[out_tag][15:0]) begin
                        if (errors < 12)
                            $display("ERROR seed5 tag %0d x=%0d z=%0d got %0d (0x%04x) exp %0d (0x%04x)",
                                out_tag,
                                $signed(vec5[out_tag][55:36]),
                                $signed(vec5[out_tag][35:16]),
                                $signed(out_h), out_h[15:0],
                                $signed(vec5[out_tag][15:0]), vec5[out_tag][15:0]);
                        errors = errors + 1;
                    end
                    recv5 = recv5 + 1;
                end
            end
        end
    end

    task load_pairs1;
        integer k;
        begin
            for (k = 0; k < 64; k = k + 1) begin
                val_we = 1; val_waddr = k[5:0]; val_wdata = pair1[k];
                @(negedge clk);
            end
            val_we = 0;
        end
    endtask

    task load_pairs5;
        integer k;
        begin
            for (k = 0; k < 64; k = k + 1) begin
                val_we = 1; val_waddr = k[5:0]; val_wdata = pair5[k];
                @(negedge clk);
            end
            val_we = 0;
        end
    endtask

    initial begin
        #300000;
        $display("WATCHDOG timeout cyc=%0d phase=%0d recv1=%0d recv5=%0d", cyc, phase, recv1, recv5);
        $finish;
    end

    initial begin
        $readmemh("sim/val_pair_seed1.mem", pair1);
        $readmemh("sim/val_pair_seed5.mem", pair5);
        $readmemh("sim/height_seed1.mem", vec1);
        $readmemh("sim/height_seed5.mem", vec5);
        phase = 0;
        repeat (8) @(negedge clk);
        rst = 0;
        wait (sst_ready === 1'b1);
        sst_cycle = cyc;
        repeat (4) @(negedge clk);

        // ---------------- seed 1
        load_pairs1;
        @(negedge clk);
        phase = 1;
        for (i = 0; i < NV; i = i + 1) begin
            in_valid = 1;
            in_x = $signed(vec1[i][55:36]);
            in_z = $signed(vec1[i][35:16]);
            in_tag = i[11:0];
            @(negedge clk);
        end
        in_valid = 0;
        while (recv1 < NV) @(negedge clk);
        repeat (12) @(negedge clk);
        if (out_valid) begin
            $display("ERROR pipeline did not drain after seed 1");
            errors = errors + 1;
        end
        $display("seed 1: %0d vectors checked, first output at cycle %0d", recv1, first_out1);

        // ---------------- seed 5
        phase = 2;
        $display("starting seed 5 load at cycle %0d", cyc);
        load_pairs5;
        $display("seed 5 pairs loaded at cycle %0d", cyc);
        @(negedge clk);
        for (i = 0; i < NV; i = i + 1) begin
            in_valid = 1;
            in_x = $signed(vec5[i][55:36]);
            in_z = $signed(vec5[i][35:16]);
            in_tag = i[11:0];
            @(negedge clk);
            if ((i % 512) == 0) $display("seed5 send i=%0d cyc=%0d recv5=%0d", i, cyc, recv5);
        end
        in_valid = 0;
        $display("seed 5 send done at cycle %0d recv5=%0d", cyc, recv5);
        while (recv5 < NV) @(negedge clk);
        repeat (12) @(negedge clk);
        $display("seed 5: %0d vectors checked", recv5);

        $display("SST init ready at cycle %0d", sst_cycle);
        if (errors == 0 && recv1 == NV && recv5 == NV)
            $display("HEIGHT TEST PASS");
        else
            $display("HEIGHT TEST FAIL errors=%0d recv1=%0d recv5=%0d", errors, recv1, recv5);
        $finish;
    end
endmodule
