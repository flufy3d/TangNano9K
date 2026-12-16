// Testbench for src/vsp_noise.v against model noise2 vectors (model/gen_nzunit_vecs.py):
// value, thread tag and the fixed answer latency of 9 clocks, back to back and with gaps.
`timescale 1ns/1ps
module tb_vsp_noise;
`include "sim/nzu_meta.vh"
    localparam integer LAT = 9;
    reg clk = 0; always #5 clk = ~clk;
    reg rst = 1;
    integer cyc = 0; always @(posedge clk) cyc <= cyc + 1;
    reg [31:0] lfsr = 32'hC0FFEE11;
    always @(posedge clk) lfsr <= {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};

    reg [15:0] pair [0:63];
    reg [8:0]  auxm [0:2047];
    reg [51:0] vecs [0:NVEC-1];
    initial $readmemh("sim/vsp_aux.mem", auxm);

    reg         req_valid = 0;
    wire        req_ready;
    reg  [2:0]  req_thr = 0;
    reg  [51:0] cur = 0;
    wire        rsp_valid;
    wire [2:0]  rsp_thr;
    wire [7:0]  rsp_n;
    wire [5:0]  pair_addr;
    reg  [15:0] pair_q = 0;
    wire [10:0] sst_addr;
    reg  [8:0]  sst_q = 0;
    always @(posedge clk) begin pair_q <= pair[pair_addr]; sst_q <= auxm[sst_addr]; end

    vsp_noise u_dut (
        .clk(clk), .rst(rst), .req_valid(req_valid), .req_ready(req_ready), .req_thr(req_thr),
        .req_cfg(cur[51:48]), .req_x(cur[47:28]), .req_z(cur[27:8]),
        .rsp_valid(rsp_valid), .rsp_thr(rsp_thr), .rsp_n(rsp_n),
        .pair_addr(pair_addr), .pair_q(pair_q), .sst_addr(sst_addr), .sst_q(sst_q)
    );

    // expected answers by clock
    reg        exp_v [0:63];
    reg [7:0]  exp_n [0:63];
    reg [2:0]  exp_t [0:63];
    integer i, errors = 0, sent = 0, got = 0, last_acc = -100, min_gap = 1000, phase = 0, seedi;
    initial for (i = 0; i < 64; i = i + 1) exp_v[i] = 0;
    always @(posedge clk) begin
        if (!rst && req_valid && req_ready) begin
            exp_v[(cyc + LAT) % 64] <= 1; exp_n[(cyc + LAT) % 64] <= cur[7:0]; exp_t[(cyc + LAT) % 64] <= req_thr;
            if (cyc - last_acc < min_gap) min_gap = cyc - last_acc;
            last_acc = cyc;
        end
        if (!rst) begin
            if (rsp_valid !== exp_v[cyc % 64]) begin
                errors = errors + 1;
                if (errors <= 10) $display("valid mismatch at cycle %0d: rsp_valid=%b expected=%b", cyc, rsp_valid, exp_v[cyc % 64]);
            end else if (rsp_valid) begin
                got = got + 1;
                if (rsp_n !== exp_n[cyc % 64] || rsp_thr !== exp_t[cyc % 64]) begin
                    errors = errors + 1;
                    if (errors <= 10) $display("MISMATCH cycle %0d: n=%0d exp=%0d thr=%0d exp=%0d", cyc, rsp_n, exp_n[cyc % 64], rsp_thr, exp_t[cyc % 64]);
                end
            end
            exp_v[cyc % 64] <= 0;
        end
    end

    task run_seed;
        input integer gaps;
        begin
            for (i = 0; i < NVEC; i = i + 1) begin
                if (gaps) repeat (lfsr[2:0] + (lfsr[7] ? 6 : 0)) @(posedge clk);
                cur <= vecs[i]; req_thr <= lfsr[10:8]; req_valid <= 1;
                @(posedge clk);
                while (!req_ready) @(posedge clk);
                sent = sent + 1;
                req_valid <= 0;
                if (!gaps) begin cur <= vecs[i]; end
            end
            req_valid <= 0;
            repeat (20) @(posedge clk);
        end
    endtask

    initial begin
        for (seedi = 0; seedi < 2; seedi = seedi + 1) begin
            if (seedi == 0) begin
                $readmemh("sim/val_pair_seed1.mem", pair); $readmemh("sim/nzu_vecs_seed1.mem", vecs);
            end else begin
                $readmemh("sim/val_pair_seed5.mem", pair); $readmemh("sim/nzu_vecs_seed5.mem", vecs);
            end
            rst <= 1; repeat (4) @(posedge clk); rst <= 0; @(posedge clk);
            run_seed(0);
            run_seed(1);
        end
        $display("sent %0d answered %0d min accept gap %0d", sent, got, min_gap);
        if (errors == 0 && got == sent) $display("NOISE UNIT TEST PASS");
        else $display("NOISE UNIT TEST FAIL errors=%0d", errors);
        $finish;
    end
endmodule
