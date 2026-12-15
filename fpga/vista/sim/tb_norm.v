`timescale 1ns/1ps
module tb_norm;
    reg clk = 0; always #5 clk = ~clk;
    reg rst = 1;
    reg req_valid = 0; wire req_ready;
    reg [1:0] req_tag = 0; reg req_sqrt_only = 0;
    reg [35:0] req_l2 = 0;
    reg signed [17:0] hold_a = 0, hold_b = 0, hold_c = 0; wire [1:0] op_tag;
    wire resp_valid; wire [1:0] resp_tag;
    wire signed [15:0] resp_qa, resp_qb, resp_qc; wire [17:0] resp_sqrt;
    vista_norm u (
        .clk(clk), .rst(rst), .req_valid(req_valid), .req_ready(req_ready),
        .req_tag(req_tag), .req_sqrt_only(req_sqrt_only), .req_l2(req_l2),
        .op_tag(op_tag), .op_a(hold_a), .op_b(hold_b), .op_c(hold_c),
        .resp_valid(resp_valid), .resp_tag(resp_tag),
        .resp_qa(resp_qa), .resp_qb(resp_qb), .resp_qc(resp_qc), .resp_sqrt(resp_sqrt)
    );
    localparam NN = 2500, NS = 1200;
    reg [101:0] nvec [0:NN-1];
    reg [35:0] l2mem [0:NN-1];
    reg [35:0]  svec [0:NS-1];
    integer i, errors = 0;
    task send_norm; input signed [17:0] a,b,c; input [1:0] tg;
        begin
            req_sqrt_only <= 0; hold_a <= a; hold_b <= b; hold_c <= c; req_tag <= tg; req_valid <= 1;
            @(posedge clk); while (!req_ready) @(posedge clk);
            req_valid <= 0; req_tag <= req_tag + 2'd1;
        end
    endtask
    task send_sqrt; input [17:0] rad; input [1:0] tg;
        begin
            req_sqrt_only <= 1; req_l2 <= {18'b0, rad}; req_tag <= tg; req_valid <= 1;
            @(posedge clk); while (!req_ready) @(posedge clk);
            req_valid <= 0; req_tag <= req_tag + 2'd1;
        end
    endtask
    initial begin
        $readmemh("sim/norm_vecs.mem", nvec);
        $readmemh("sim/norm_l2.mem", l2mem);
        $readmemh("sim/sqrt_vecs.mem", svec);
        repeat(4) @(posedge clk); rst <= 0; @(posedge clk);
        // norm vectors one at a time
        for (i = 0; i < NN; i = i + 1) begin
            req_l2 <= l2mem[i];
            send_norm(nvec[i][101:84], nvec[i][83:66], nvec[i][65:48], i[1:0]);
            @(posedge clk);
            while (!resp_valid) @(posedge clk);
            if (resp_tag !== i[1:0] || resp_qa !== nvec[i][47:32] ||
                resp_qb !== nvec[i][31:16] || resp_qc !== nvec[i][15:0]) begin
                if (errors < 15)
                    $display("ERROR norm %0d a=%0d b=%0d c=%0d got %0d %0d %0d exp %0d %0d %0d", i,
                        $signed(nvec[i][101:84]), $signed(nvec[i][83:66]), $signed(nvec[i][65:48]),
                        $signed(resp_qa), $signed(resp_qb), $signed(resp_qc),
                        $signed(nvec[i][47:32]), $signed(nvec[i][31:16]), $signed(nvec[i][15:0]));
                errors = errors + 1;
            end
        end
        $display("norm done errors=%0d", errors);
        for (i = 0; i < NS; i = i + 1) begin
            send_sqrt(svec[i][35:18], i[1:0]);
            @(posedge clk);
            while (!resp_valid) @(posedge clk);
            if (resp_tag !== i[1:0] || resp_sqrt !== svec[i][17:0]) begin
                if (errors < 15) $display("ERROR sqrt %0d rad=%0d got %0d exp %0d", i, svec[i][35:18], resp_sqrt, svec[i][17:0]);
                errors = errors + 1;
            end
        end
        if (errors == 0) $display("NORM TEST PASS"); else $display("NORM TEST FAIL errors=%0d", errors);
        $finish;
    end
endmodule
