`timescale 1ns/1ps
module tb_ray;
`include "sim/ray_meta.vh"
    reg clk=0; always #5 clk=~clk; reg rst=1, start=0; wire done;
    wire n_req_valid, n_req_ready; wire [1:0] n_req_tag, n_op_tag; wire [35:0] n_req_l2;
    wire signed [17:0] rg_hx, rg_hy, rg_hz;
    wire n_rv; wire [1:0] n_rt; wire signed [15:0] n_qa, n_qb, n_qc; wire [17:0] n_sqrt;
    vista_norm u_n(.clk(clk), .rst(rst),
        .req_valid(n_req_valid), .req_ready(n_req_ready), .req_tag(n_req_tag),
        .req_sqrt_only(1'b0), .req_l2(n_req_l2),
        .op_tag(n_op_tag), .op_a(rg_hx), .op_b(rg_hy), .op_c(rg_hz),
        .resp_valid(n_rv), .resp_tag(n_rt),
        .resp_qa(n_qa), .resp_qb(n_qb), .resp_qc(n_qc), .resp_sqrt(n_sqrt));
    wire m_req_valid, m_req_ready, m_resp_valid; wire signed [17:0] m_req_a, m_req_b; wire signed [35:0] m_resp_p;
    wire [4:0] ms_rv; wire [5*36-1:0] ms_rp; wire ms_rdy1,ms_rdy2,ms_rdy3,ms_rdy4;
    reg signed [17:0] m_a = 0, m_b = 0; // dummy hold for other clients
    vista_mul_srv u_ms(.clk(clk), .req_valid({4'b0000,m_req_valid}),
        .req_ready({ms_rdy4,ms_rdy3,ms_rdy2,ms_rdy1,m_req_ready}),
        .req_a({m_a,m_a,m_a,m_a,m_req_a}),
        .req_b({m_a,m_a,m_a,m_a,m_req_b}),
        .resp_valid(ms_rv), .resp_p(ms_rp));
    assign m_resp_valid=ms_rv[0]; assign m_resp_p=ms_rp[35:0];
    wire ray_valid; wire signed [15:0] ray_dx, ray_dy, ray_dz; wire [14:0] ray_pix;
    vista_raygen u_r(.clk(clk), .rst(rst), .start(start), .done(done),
        .f_x(FX), .f_y(FY), .f_z(FZ), .r_x(RX), .r_y(RY), .r_z(RZ), .u_x(UX), .u_y(UY), .u_z(UZ),
        .m_req_valid(m_req_valid), .m_req_ready(m_req_ready), .m_req_a(m_req_a), .m_req_b(m_req_b),
        .m_resp_valid(m_resp_valid), .m_resp_p(m_resp_p),
        .n_req_valid(n_req_valid), .n_req_ready(n_req_ready), .n_req_tag(n_req_tag), .n_req_l2(n_req_l2),
        .hold_x(rg_hx), .hold_y(rg_hy), .hold_z(rg_hz),
        .n_resp_valid(n_rv), .n_resp_tag(n_rt), .n_resp_qa(n_qa), .n_resp_qb(n_qb), .n_resp_qc(n_qc),
        .ray_valid(ray_valid), .ray_ready(1'b1), .ray_dx(ray_dx), .ray_dy(ray_dy), .ray_dz(ray_dz), .ray_pix(ray_pix));
    localparam NR=24000;
    reg [47:0] exp [0:NR-1];
    reg seen [0:NR-1];
    integer idx=0, errors=0, cyc=0, pixidx=0, k=0;
    always @(posedge clk) begin
        if (!rst) begin
            cyc = cyc + 1;
            if (ray_valid) begin
                pixidx = ray_pix[14:8] * 200 + ray_pix[7:0];
                if (idx >= NR || pixidx >= NR) begin $display("ERROR extra ray"); errors=errors+1; end
                else begin
                    if (seen[pixidx]) begin $display("ERROR duplicate pix %0d", pixidx); errors=errors+1; end
                    seen[pixidx] = 1'b1;
                    if (ray_dx !== $signed(exp[pixidx][47:32]) ||
                        ray_dy !== $signed(exp[pixidx][31:16]) || ray_dz !== $signed(exp[pixidx][15:0])) begin
                        if (errors<12) $display("ERROR ray %0d pix=%0d dirs %0d,%0d,%0d exp %0d,%0d,%0d", idx, ray_pix,
                            ray_dx,ray_dy,ray_dz, $signed(exp[pixidx][47:32]),$signed(exp[pixidx][31:16]),$signed(exp[pixidx][15:0]));
                        errors=errors+1;
                    end
                end
                idx = idx + 1;
            end
        end
    end
    initial begin
        $readmemh("sim/ray_exp.mem", exp);
        for (k=0;k<NR;k=k+1) seen[k]=1'b0;
        repeat(4) @(posedge clk); rst<=0; repeat(2) @(posedge clk);
        start<=1; @(posedge clk); start<=0;
        wait(done===1'b1); @(posedge clk);
        for (k=0;k<NR;k=k+1) if (!seen[k]) begin if(errors<12) $display("ERROR missing pix %0d",k); errors=errors+1; end
        $display("rays=%0d cycles=%0d cycles/ray=%0d errors=%0d", idx, cyc, cyc/24000, errors);
        if (errors==0 && idx==24000) $display("RAY TEST PASS"); else $display("RAY TEST FAIL");
        $finish;
    end
    initial begin #50000000; $display("WATCHDOG idx=%0d errors=%0d", idx, errors); $finish; end
endmodule
