// Testbench for src/vsp_nd.v: two frames of rays against vista.ray_dirs while coprocessor
// requests of every kind run through the same unit (model/gen_nd_vecs.py), with random
// back-pressure on the rays, a long stall of the ray output (the coprocessor must keep
// answering) and a reset in the middle of a frame.
`timescale 1ns/1ps
module tb_vsp_nd;
`include "sim/nd_meta.vh"
    reg clk = 0; always #5 clk = ~clk;
    reg rst = 1;
    integer cyc = 0; always @(posedge clk) cyc <= cyc + 1;
    reg [31:0] lfsr = 32'h13579BDF;
    always @(posedge clk) lfsr <= {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};

    reg [15:0] r16 [0:1023];
    reg [47:0] rays [0:47999];
    reg [147:0] reqs [0:NREQ-1];
    initial begin
        $readmemh("sim/vsp_r16.mem", r16);
        $readmemh("sim/nd_rays.mem", rays);
        $readmemh("sim/nd_req.mem", reqs);
    end

    reg         ray_start = 0;
    wire        ray_busy;
    reg         basis = 0;
    wire [9:0]  scr_addr;
    reg  [15:0] scr_q = 0;
    always @(posedge clk) scr_q <= r16[scr_addr];
    wire        ray_valid;
    reg  [1:0]  ready_mode = 0;                 // 0 random, 1 always, 2 never
    wire        ray_ready = (ready_mode == 2'd1) ? 1'b1 : (ready_mode == 2'd2) ? 1'b0 : (lfsr[3] & lfsr[11]);
    wire signed [15:0] ray_dx, ray_dy, ray_dz;
    wire [14:0] ray_pix;
    reg         c_req_valid = 0;
    wire        c_req_ready;
    reg  [147:0] cur = 0;
    reg  [2:0]  c_req_thr = 0;
    wire        c_rsp_valid;
    wire [2:0]  c_rsp_thr;
    wire signed [17:0] c_rsp_q0, c_rsp_q1, c_rsp_q2;

    vsp_nd u_dut (
        .clk(clk), .rst(rst), .ray_start(ray_start), .ray_busy(ray_busy),
        .f_x(basis ? B1_FX : B0_FX), .f_y(basis ? B1_FY : B0_FY), .f_z(basis ? B1_FZ : B0_FZ),
        .r_x(basis ? B1_RX : B0_RX), .r_y(basis ? B1_RY : B0_RY), .r_z(basis ? B1_RZ : B0_RZ),
        .u_x(basis ? B1_UX : B0_UX), .u_y(basis ? B1_UY : B0_UY), .u_z(basis ? B1_UZ : B0_UZ),
        .scr_addr(scr_addr), .scr_q(scr_q),
        .ray_valid(ray_valid), .ray_ready(ray_ready),
        .ray_dx(ray_dx), .ray_dy(ray_dy), .ray_dz(ray_dz), .ray_pix(ray_pix),
        .c_req_valid(c_req_valid), .c_req_ready(c_req_ready), .c_req_kind(cur[146:144]),
        .c_req_a(cur[143:108]), .c_req_b(cur[107:72]), .c_req_y(cur[71:54]), .c_req_thr(c_req_thr),
        .c_rsp_valid(c_rsp_valid), .c_rsp_thr(c_rsp_thr),
        .c_rsp_q0(c_rsp_q0), .c_rsp_q1(c_rsp_q1), .c_rsp_q2(c_rsp_q2)
    );

    // ---- rays
    integer errors = 0, nray = 0, expect_ray = 0, ray_t0 = 0;
    // ray number n of a frame is pixel (y, x) = (n / 600 + 40 * (n % 3), (n / 3) % 200):
    // the three bands of 40 rows take turns pixel by pixel
    wire [31:0] ex_y = expect_ray / 600 + 40 * (expect_ray % 3);
    wire [31:0] ex_x = (expect_ray / 3) % 200;
    wire [47:0] er = rays[(basis ? 24000 : 0) + ex_y * 200 + ex_x];
    always @(posedge clk) if (!rst && ray_valid && ray_ready) begin
        if (ray_pix !== {ex_y[6:0], ex_x[7:0]} ||
            {ray_dx, ray_dy, ray_dz} !== er) begin
            errors = errors + 1;
            if (errors <= 10) $display("RAY MISMATCH #%0d pix %0d: got %0d %0d %0d expected %0d %0d %0d",
                expect_ray, ray_pix, ray_dx, ray_dy, ray_dz, $signed(er[47:32]), $signed(er[31:16]), $signed(er[15:0]));
        end
        expect_ray = expect_ray + 1; nray = nray + 1;
    end

    // ---- coprocessor: one request outstanding per thread tag
    reg         pend [0:7];
    reg [53:0]  exq [0:7];
    integer     t_req [0:7];
    integer     i, nreq = 0, nrsp = 0, req_on = 0;
    integer     lat_min [0:4], lat_max [0:4], lat_sum [0:4], lat_n [0:4];
    reg [2:0]   kind_of [0:7];
    initial for (i = 0; i < 8; i = i + 1) pend[i] = 0;
    initial for (i = 0; i < 5; i = i + 1) begin lat_min[i] = 100000; lat_max[i] = 0; lat_sum[i] = 0; lat_n[i] = 0; end
    integer next_req = 0;
    reg [2:0] tagc = 0;
    always @(posedge clk) begin
        if (rst) begin
            c_req_valid <= 0;
            for (i = 0; i < 8; i = i + 1) pend[i] = 0;
        end else begin
            if (c_req_valid && c_req_ready) begin
                pend[c_req_thr] = 1; exq[c_req_thr] = cur[53:0]; t_req[c_req_thr] = cyc; kind_of[c_req_thr] = cur[146:144];
                nreq = nreq + 1;
                c_req_valid <= 0;
            end
            if (c_rsp_valid) begin
                nrsp = nrsp + 1;
                if (!pend[c_rsp_thr] || {c_rsp_q0, c_rsp_q1, c_rsp_q2} !== exq[c_rsp_thr]) begin
                    errors = errors + 1;
                    if (errors <= 10) $display("RSP MISMATCH thr %0d kind %0d: got %0d %0d %0d expected %0d %0d %0d (pending %b)",
                        c_rsp_thr, kind_of[c_rsp_thr], c_rsp_q0, c_rsp_q1, c_rsp_q2,
                        $signed(exq[c_rsp_thr][53:36]), $signed(exq[c_rsp_thr][35:18]), $signed(exq[c_rsp_thr][17:0]), pend[c_rsp_thr]);
                end else begin
                    i = kind_of[c_rsp_thr];
                    if (cyc - t_req[c_rsp_thr] < lat_min[i]) lat_min[i] = cyc - t_req[c_rsp_thr];
                    if (cyc - t_req[c_rsp_thr] > lat_max[i]) lat_max[i] = cyc - t_req[c_rsp_thr];
                    lat_sum[i] = lat_sum[i] + cyc - t_req[c_rsp_thr]; lat_n[i] = lat_n[i] + 1;
                end
                pend[c_rsp_thr] = 0;
            end
            // issue the next request with a free tag, after a random gap
            if (req_on && !c_req_valid && !pend[tagc] && (lfsr[20:16] == 5'd0 || req_on == 2)) begin
                cur <= reqs[next_req]; c_req_thr <= tagc; c_req_valid <= 1;
                next_req = (next_req == NREQ - 1) ? 0 : next_req + 1; tagc <= tagc + 3'd1;
            end else if (pend[tagc]) tagc <= tagc + 3'd1;
        end
    end

    task frame;
        input integer b;
        begin
            basis = b; expect_ray = 0;
            @(posedge clk); ray_start <= 1; @(posedge clk); ray_start <= 0;
            ray_t0 = cyc;
        end
    endtask
    integer stall_rsp;
    initial begin
        repeat (5) @(posedge clk); rst <= 0; @(posedge clk);
        // phase 1: rays only, output always taken -> clocks per ray
        ready_mode = 1; frame(0);
        wait (expect_ray == 2000);
        $display("rays only: %0d clocks per ray", (cyc - ray_t0) / 2000);
        // phase 2: random back-pressure with coprocessor requests
        ready_mode = 0; req_on = 1;
        wait (expect_ray == 9000);
        // phase 3: ray output stalled, the coprocessor must keep answering
        ready_mode = 2; req_on = 2; stall_rsp = nrsp;
        repeat (6000) @(posedge clk);
        if (nrsp - stall_rsp < 100) begin errors = errors + 1; $display("STALL: only %0d answers while rays were blocked", nrsp - stall_rsp); end
        else $display("stall: %0d answers in 6000 clocks while the ray output was blocked", nrsp - stall_rsp);
        ready_mode = 0; req_on = 1;
        wait (expect_ray == 24000);
        repeat (200) @(posedge clk);
        if (ray_busy) begin errors = errors + 1; $display("ray_busy still high after the frame"); end
        // phase 4: second pose, reset in the middle, clean restart
        frame(1);
        wait (expect_ray == 3000);
        rst <= 1; req_on = 0; repeat (3) @(posedge clk); rst <= 0; @(posedge clk);
        ready_mode = 1; req_on = 1;
        frame(1);
        wait (expect_ray == 24000);
        req_on = 2;
        repeat (60000) @(posedge clk);
        req_on = 0;
        repeat (400) @(posedge clk);
        for (i = 0; i < 5; i = i + 1)
            $display("kind %0d: %0d answers, latency min %0d avg %0d max %0d", i, lat_n[i], lat_min[i],
                     lat_n[i] ? lat_sum[i] / lat_n[i] : 0, lat_max[i]);
        $display("rays %0d requests %0d answers %0d", nray, nreq, nrsp);
        if (errors == 0 && nrsp == nreq && nreq > NREQ) $display("ND TEST PASS");
        else $display("ND TEST FAIL errors=%0d", errors);
        $finish;
    end
    initial begin #400000000; $display("ND TEST TIMEOUT rays=%0d req=%0d rsp=%0d", nray, nreq, nrsp); $finish; end
endmodule
