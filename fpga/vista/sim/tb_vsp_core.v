// Testbench for the VSP core: runs the microcode image of model/gen_vsp.py coretest on the
// pixel records of one model frame and compares every PUT with the emulator's colour.
// The height unit and the shadow unit are the real ones; noise and the norm/divide unit
// are behavioural models with random stalls so that the retry paths are exercised.
`timescale 1ns/1ps
module tb_vsp_core;
`include "sim/vsp_t_meta.vh"
    parameter integer HLAT = 12;      // clocks from the request to the height answer
    reg clk = 0;
    always #5 clk = ~clk;
    reg rst = 1;
    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    reg [31:0] lfsr = 32'hACE1_1234;
    always @(posedge clk) lfsr <= {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};

    // ------------------------------------------------------------ tables for the models
    reg [15:0] pair [0:63];
    reg [8:0]  auxm [0:2047];
    initial begin
        $readmemh("sim/vsp_t_pair.mem", pair);
        $readmemh("sim/vsp_aux.mem", auxm);
    end

    // ------------------------------------------------------------ DUT wires
    wire        res_ready;
    reg         res_valid = 0;
    reg [133:0] rec = 0;
    wire        h_req_valid, h_req_ready;
    wire signed [19:0] h_req_x, h_req_z;
    wire [2:0]  h_req_thr;
    wire        nz_req_valid;
    wire signed [19:0] nz_req_x, nz_req_z;
    wire [3:0]  nz_req_cfg;
    wire [2:0]  nz_req_thr;
    wire        c_req_valid;
    wire [2:0]  c_req_kind, c_req_thr;
    wire signed [35:0] c_req_a, c_req_b;
    wire signed [17:0] c_req_y;
    wire [10:0] aux_addr;
    wire [8:0]  aux_q, aux_qb;
    wire [8:0]  qsin_addr;
    wire [15:0] qsin_q, r16_qa;
    wire        px_valid;
    wire [14:0] px_pix;
    wire [23:0] px_rgb;
    wire        px_ready = lfsr[5] | lfsr[9];
    wire        out_stb;
    wire [3:0]  out_port;
    wire signed [17:0] out_data;

    // ------------------------------------------------------------ height unit (real)
    wire        h_out_valid;
    wire signed [15:0] h_out_h;
    wire [4:0]  h_out_tag, h_pre_tag;
    wire        h_pre_valid;
    wire        sh_h_req_valid;
    wire signed [19:0] sh_h_req_x, sh_h_req_z;
    wire [2:0]  sh_h_req_ctx;
    wire        s_req_valid, s_req_ready, s_rsp_valid;
    wire [2:0]  s_rsp_thr;
    wire [7:0]  s_rsp_gmin;
    reg         val_we = 0;
    reg [5:0]   val_waddr = 0;
    reg [15:0]  val_wdata = 0;
    wire        sst_ready;
    assign h_req_ready = lfsr[3] | lfsr[7];          // random grant (march busy model)
    wire core_h_take = h_req_valid && h_req_ready;
    wire sh_h_req_ready = !h_req_valid && (lfsr[11] | lfsr[14]);
    wire sh_h_take = sh_h_req_valid && sh_h_req_ready;
    vista_height #(.TW(5)) u_h (
        .clk(clk), .rst(rst),
        .in_valid(core_h_take | sh_h_take),
        .in_x(core_h_take ? h_req_x : sh_h_req_x), .in_z(core_h_take ? h_req_z : sh_h_req_z),
        .in_tag(core_h_take ? {2'b01, h_req_thr} : {2'b10, sh_h_req_ctx}),
        .out_valid(h_out_valid), .out_h(h_out_h), .out_tag(h_out_tag),
        .pre_valid(h_pre_valid), .pre_tag(h_pre_tag),
        .val_we(val_we), .val_waddr(val_waddr), .val_wdata(val_wdata), .sst_ready(sst_ready),
        .sst_we_o(), .sst_waddr_o(), .sst_wdata_o(), .aux_addr(6'd0), .aux_pair()
    );
    wire h_rsp_pre = h_pre_valid && (h_pre_tag[4:3] == 2'b01);

    // ------------------------------------------------------------ shadow unit (real)
    reg         sun_we = 0;
    reg [1:0]   sun_wa = 0;
    reg signed [15:0] sun_wd = 0;
    vsp_shadow u_shadow (
        .clk(clk), .rst(rst), .sun_we(sun_we), .sun_wa(sun_wa), .sun_wd(sun_wd),
        .req_valid(s_req_valid), .req_ready(s_req_ready), .req_thr(c_req_thr),
        .req_x(c_req_a[17:0]), .req_y(c_req_y[14:0]), .req_z(c_req_b[17:0]),
        .h_req_valid(sh_h_req_valid), .h_req_x(sh_h_req_x), .h_req_z(sh_h_req_z),
        .h_req_ctx(sh_h_req_ctx), .h_req_ready(sh_h_req_ready),
        .h_rsp_valid(h_out_valid && (h_out_tag[4:3] == 2'b10)), .h_rsp_ctx(h_out_tag[2:0]), .h_rsp_h(h_out_h),
        .rsp_valid(s_rsp_valid), .rsp_thr(s_rsp_thr), .rsp_gmin(s_rsp_gmin)
    );

    // ------------------------------------------------------------ noise model
    function [7:0] noise2f;
        input signed [19:0] x;
        input signed [19:0] z;
        input [3:0] cfg;
        integer k, ox, oz, u, v, ix, iz, fx, fz, wx, wz, tz0, tz1, h00, h10, h01, h11, a, b, xi, zi;
        begin
            case (cfg)
                4'd0: begin k = 3; ox = 13; oz = 27; end
                4'd1: begin k = 1; ox = 2;  oz = 3;  end
                4'd2: begin k = 1; ox = 4;  oz = 6;  end
                4'd3: begin k = 1; ox = 14; oz = 8;  end
                4'd4: begin k = 0; ox = 3;  oz = 11; end
                4'd5: begin k = 0; ox = 9;  oz = 2;  end
                4'd6: begin k = 0; ox = 15; oz = 23; end
                4'd7: begin k = 0; ox = 5;  oz = 5;  end
                4'd8: begin k = 0; ox = 4;  oz = 9;  end
                4'd9: begin k = 0; ox = 19; oz = 3;  end
                4'd10: begin k = 0; ox = 22; oz = 17; end
                default: begin k = 0; ox = 7; oz = 15; end
            endcase
            xi = x; zi = z;
            if (cfg == 4'd15) noise2f = pair[zi & 63][7:0];
            else begin
                u = (xi >>> k) + (ox << 8);
                v = (zi >>> k) + (oz << 8);
                ix = u >>> 8; iz = v >>> 8; fx = u & 255; fz = v & 255;
                wx = auxm[1024 + fx]; if (wx > 255) wx = 255;
                wz = auxm[1024 + fz]; if (wz > 255) wz = 255;
                tz0 = pair[iz & 63][7:0];
                tz1 = pair[(iz + 1) & 63][7:0];
                h00 = pair[(ix + tz0) & 63][7:0];
                h10 = pair[(ix + 1 + tz0) & 63][7:0];
                h01 = pair[(ix + tz1) & 63][7:0];
                h11 = pair[(ix + 1 + tz1) & 63][7:0];
                a = h00 + (((h10 - h00) * wx) >>> 8);
                b = h01 + (((h11 - h01) * wx) >>> 8);
                noise2f = a + (((b - a) * wz) >>> 8);
            end
        end
    endfunction
    reg        nz_busy = 0;
    reg [3:0]  nz_cnt = 0;
    reg [7:0]  nz_val = 0;
    reg [2:0]  nz_thr_r = 0;
    reg        nz_rsp_valid = 0;
    reg [2:0]  nz_rsp_thr = 0;
    reg [7:0]  nz_rsp_n = 0;
    wire nz_req_ready = !nz_busy;
    always @(posedge clk) begin
        nz_rsp_valid <= 1'b0;
        if (rst) nz_busy <= 0;
        else if (!nz_busy) begin
            if (nz_req_valid) begin
                nz_busy <= 1; nz_cnt <= 4'd5; nz_thr_r <= nz_req_thr;
                nz_val <= noise2f(nz_req_x, nz_req_z, nz_req_cfg);
            end
        end else if (nz_cnt != 0) nz_cnt <= nz_cnt - 4'd1;
        else begin
            nz_busy <= 0; nz_rsp_valid <= 1'b1; nz_rsp_thr <= nz_thr_r; nz_rsp_n <= nz_val;
        end
    end

    // ------------------------------------------------------------ norm / divide model
    function signed [63:0] fdiv;
        input signed [63:0] n;
        input signed [63:0] d;
        reg signed [63:0] q;
        begin
            q = n / d;
            if ((n % d != 0) && ((n < 0) != (d < 0))) q = q - 1;
            fdiv = q;
        end
    endfunction
    function [31:0] isqrt64;
        input [63:0] n;
        reg [63:0] r, t;
        integer i;
        begin
            r = 0;
            for (i = 31; i >= 0; i = i - 1) begin
                t = r | (64'd1 << i);
                if (t * t <= n) r = t;
            end
            isqrt64 = r[31:0];
        end
    endfunction
    function signed [17:0] clampq;
        input signed [63:0] v;
        begin
            clampq = (v > 64'sd32767) ? 18'sd32767 : (v < -64'sd32767) ? -18'sd32767 : v[17:0];
        end
    endfunction
    reg        c_busy = 0;
    reg [6:0]  c_cnt = 0;
    reg [2:0]  c_thr_r = 0;
    reg signed [17:0] cq0 = 0, cq1 = 0, cq2 = 0;
    reg        c_rsp_valid = 0;
    reg [2:0]  c_rsp_thr = 0;
    reg signed [17:0] c_rsp_q0 = 0, c_rsp_q1 = 0, c_rsp_q2 = 0;
    wire c_req_ready = !c_busy;
    reg signed [63:0] nx, ny, nzv, ln;
    always @(posedge clk) begin
        c_rsp_valid <= 1'b0;
        if (rst) c_busy <= 0;
        else if (!c_busy) begin
            if (c_req_valid) begin
                c_busy <= 1; c_cnt <= 7'd8 + lfsr[12:8]; c_thr_r <= c_req_thr;
                nx = $signed(c_req_a[17:0]); ny = c_req_y; nzv = $signed(c_req_b[17:0]);
                case (c_req_kind)
                    3'd0: begin
                        ln = isqrt64(nx * nx + ny * ny + nzv * nzv);
                        if (ln == 0) ln = 1;
                        cq0 <= clampq(fdiv(nx * 32768, ln));
                        cq1 <= clampq(fdiv(ny * 32768, ln));
                        cq2 <= clampq(fdiv(nzv * 32768, ln));
                    end
                    3'd1: begin
                        cq0 <= c_req_a[35] ? 18'd0 : isqrt64({28'd0, c_req_a});
                        cq1 <= 0; cq2 <= 0;
                    end
                    3'd2: begin
                        cq0 <= fdiv(nx * 614, {28'd0, c_req_b});
                        cq1 <= fdiv(nx * 1306, {28'd0, c_req_b});
                        cq2 <= fdiv(nx * 2688, {28'd0, c_req_b});
                    end
                    3'd3: begin
                        cq0 <= fdiv({{28{c_req_a[35]}}, c_req_a}, {28'd0, c_req_b});
                        cq1 <= 0; cq2 <= 0;
                    end
                    default: begin
                        cq0 <= fdiv({{28{c_req_a[35]}}, c_req_a} * 256, {28'd0, c_req_b});
                        cq1 <= 0; cq2 <= 0;
                    end
                endcase
            end
        end else if (c_cnt != 0) c_cnt <= c_cnt - 7'd1;
        else begin
            c_busy <= 0; c_rsp_valid <= 1'b1; c_rsp_thr <= c_thr_r;
            c_rsp_q0 <= cq0; c_rsp_q1 <= cq1; c_rsp_q2 <= cq2;
        end
    end

    // ------------------------------------------------------------ lookup ROMs
    vsp_rom_aux u_aux (.clk(clk), .addr_a(aux_addr), .q_a(aux_q), .addr_b(11'd0), .q_b(aux_qb));
    vsp_rom16 u_r16 (.clk(clk), .addr_a(10'd0), .q_a(r16_qa), .addr_b({1'b1, qsin_addr}), .q_b(qsin_q));

    // ------------------------------------------------------------ DUT
    vsp_core #(.ROM_FILE("sim/vsp_t_rom.mem"), .RF_FILE("sim/vsp_t_rf.mem"), .NZ_LAT(7), .H_LAT(HLAT)) u_dut (
        .dbg_pc0(), .dbg_flags(),
        .clk(clk), .rst(rst), .setup_req(1'b0), .in_frame(16'd0), .in_seed(32'd1),
        .out_stb(out_stb), .out_port(out_port), .out_data(out_data),
        .res_valid(res_valid), .res_ready(res_ready),
        .res_hit(rec[133:132] != 2'd0), .res_water(rec[133:132] == 2'd2),
        .res_pix(rec[131:117]), .res_t(rec[116:102]),
        .res_px(rec[101:84]), .res_py(rec[83:66]), .res_pz(rec[65:48]),
        .res_dx(rec[47:32]), .res_dy(rec[31:16]), .res_dz(rec[15:0]),
        .h_req_valid(h_req_valid), .h_req_x(h_req_x), .h_req_z(h_req_z), .h_req_thr(h_req_thr),
        .h_req_ready(h_req_ready),
        .h_rsp_pre(h_rsp_pre), .h_rsp_thr(h_pre_tag[2:0]), .h_rsp_h(h_out_h),
        .nz_req_valid(nz_req_valid), .nz_req_x(nz_req_x), .nz_req_z(nz_req_z),
        .nz_req_cfg(nz_req_cfg), .nz_req_thr(nz_req_thr), .nz_req_ready(nz_req_ready),
        .nz_rsp_valid(nz_rsp_valid), .nz_rsp_thr(nz_rsp_thr), .nz_rsp_n(nz_rsp_n),
        .c_req_valid(c_req_valid), .c_req_kind(c_req_kind), .c_req_a(c_req_a), .c_req_b(c_req_b),
        .c_req_y(c_req_y), .c_req_thr(c_req_thr), .c_req_ready(c_req_ready),
        .c_rsp_valid(c_rsp_valid), .c_rsp_thr(c_rsp_thr),
        .c_rsp_q0(c_rsp_q0), .c_rsp_q1(c_rsp_q1), .c_rsp_q2(c_rsp_q2),
        .s_req_valid(s_req_valid), .s_req_ready(s_req_ready),
        .s_rsp_valid(s_rsp_valid), .s_rsp_thr(s_rsp_thr), .s_rsp_gmin(s_rsp_gmin),
        .aux_addr(aux_addr), .aux_q(aux_q), .qsin_addr(qsin_addr), .qsin_q(qsin_q),
        .px_valid(px_valid), .px_pix(px_pix), .px_rgb(px_rgb), .px_ready(px_ready)
    );

    // ------------------------------------------------------------ stimulus / checking
    reg [133:0] recs [0:NPIX-1];
    reg [24:0]  exp [0:32767];
    reg         seen [0:32767];
    integer i, sent = 0, got = 0, errors = 0, start_cyc = 0;
    initial begin
        $readmemh("sim/vsp_t_pix.mem", recs);
        $readmemh("sim/vsp_t_exp.mem", exp);
        for (i = 0; i < 32768; i = i + 1) seen[i] = 0;
        repeat (5) @(posedge clk);
        rst <= 0;
        // load the VAL pair table
        for (i = 0; i < 64; i = i + 1) begin
            @(posedge clk); val_we <= 1; val_waddr <= i[5:0]; val_wdata <= pair[i];
        end
        @(posedge clk); val_we <= 0;
        sun_we <= 1; sun_wa <= 2'd1; sun_wd <= SUN_X;
        @(posedge clk); sun_wa <= 2'd2; sun_wd <= SUN_Y;
        @(posedge clk); sun_wa <= 2'd3; sun_wd <= SUN_Z;
        @(posedge clk); sun_we <= 0;
        wait (sst_ready);
        @(posedge clk);
        start_cyc = cyc;
        // feed the pixel records
        for (i = 0; i < NPIX; i = i + 1) begin
            rec <= recs[i]; res_valid <= 1;
            @(posedge clk);
            while (!res_ready) @(posedge clk);
            sent = sent + 1;
        end
        res_valid <= 0;
    end
    always @(posedge clk) begin
        if (px_valid && px_ready) begin
            got = got + 1;
            if (!exp[px_pix][24] || seen[px_pix]) begin
                errors = errors + 1;
                if (errors <= 10) $display("unexpected pixel %0d", px_pix);
            end else if (exp[px_pix][23:0] !== px_rgb) begin
                errors = errors + 1;
                if (errors <= 10) $display("MISMATCH pix %0d got %06x exp %06x", px_pix, px_rgb, exp[px_pix][23:0]);
            end
            seen[px_pix] = 1;
            if (got == NPIX) begin
                $display("pixels %0d cycles %0d (%0d.%0d per pixel)", got, cyc - start_cyc,
                         (cyc - start_cyc) / NPIX, ((cyc - start_cyc) * 10 / NPIX) % 10);
                if (errors == 0) $display("VSP CORE TEST PASS");
                else $display("VSP CORE TEST FAIL errors=%0d", errors);
                $finish;
            end
        end
        if (cyc > 40000000) begin
            $display("VSP CORE TEST TIMEOUT sent=%0d got=%0d errors=%0d", sent, got, errors);
            $finish;
        end
    end
endmodule
