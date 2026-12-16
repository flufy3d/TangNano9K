// VISTA full-sky planet/ring layer (bit-exact with model/vista.py::eval_planet_ring_fixed).
// Model-accurate 64-bit arithmetic implementation for standalone Step 3d verification;
// shares only the noise2 engine port (planet surface and ring stripe noise).
module vista_sky_planet (
    input  wire               clk,
    input  wire               rst,
    input  wire               in_valid,
    output wire               in_ready,
    input  wire [23:0]        in_rgb,
    input  wire signed [15:0] ux, uy, uz,
    input  wire [7:0]         env_sun_r, env_sun_g, env_sun_b,
    input  wire [8:0]         env_day, env_night,
    // noise2 tag 2
    output wire               nz_req_valid,
    input  wire               nz_req_ready,
    output wire [1:0]         nz_req_tag,
    output wire signed [19:0] nz_x, nz_z,
    output wire [2:0]         nz_k,
    output wire [5:0]         nz_ox, nz_oz,
    input  wire               nz_resp_valid,
    input  wire [1:0]         nz_resp_tag,
    input  wire [7:0]         nz_resp_n,
    // pixel stream
    output reg                out_valid = 0,
    input  wire               out_ready,
    output reg  [23:0]        out_rgb = 0,
    output wire               busy
);
    localparam [3:0]
        ST_IDLE=4'd0, ST_CALC0=4'd1, ST_RINGCALC=4'd2, ST_PLANETCALC=4'd3,
        ST_NZ1REQ=4'd4, ST_NZ1WAIT=4'd5, ST_NSHADE=4'd6, ST_RINGSTART=4'd7,
        ST_NZ2REQ=4'd8, ST_NZ2WAIT=4'd9, ST_RSHADE=4'd10, ST_OUTSET=4'd11,
        ST_WAITOUT=4'd12;

    reg [3:0] st = ST_IDLE;
    reg [23:0] rgb_r = 0;
    reg signed [15:0] ux_r = 0, uy_r = 0, uz_r = 0;
    reg [8:0] day_r = 0, night_r = 0;
    reg [7:0] scr_r = 0, scg_r = 0, scb_r = 0;
    reg signed [63:0] bx_r = 0, D_r = 0, dn_r = 0, trv_r = 0;
    reg signed [63:0] qx_r = 0, qy_r = 0, qz_r = 0, q2_r = 0, tp_r = 0;
    reg signed [63:0] nix_r = 0, niy_r = 0, niz_r = 0, nxq_r = 0, nyq_r = 0, nzq_r = 0;
    reg signed [63:0] lat_r = 0, lon_r = 0, pnx_r = 0, pny_r = 0;
    reg signed [63:0] pn_r = 0, pnr_r = 0, rr_q8_r = 0;
    reg hitp_r = 0, ring_ok_r = 0;
    reg signed [19:0] nz_x_r = 0, nz_z_r = 0;
    reg [5:0] nz_ox_r = 0, nz_oz_r = 0;

    // module-level blocking temporaries for the combinational stages
    reg signed [63:0] t0, t1, t2, t3, t4, t5, t6, t7, t8, t9, t10, t11, t12, t13, t14, t15;
    reg signed [63:0] t16, t17, t18, t19, t20, t21, t22, t23, t24, t25, t26, t27, t28, t29;
    reg [23:0] w_rgb;
    integer kk;

    `include "src/vista_sky_sin8.vh"

    function signed [63:0] fdiv;
        input signed [63:0] a, b;
        reg signed [63:0] q, r;
        begin
            q = a / b;
            r = a - q * b;
            if (r != 0 && ((a < 0) != (b < 0))) q = q - 1;
            fdiv = q;
        end
    endfunction

    function signed [63:0] isqrt64;
        input signed [63:0] n;
        reg signed [63:0] r, c;
        integer i;
        begin
            r = 0;
            if (n < 0) n = 0;
            for (i = 18; i >= 0; i = i - 1) begin
                c = r + (64'sd1 << i);
                if (c * c <= n) r = c;
            end
            isqrt64 = r;
        end
    endfunction

    function signed [63:0] sstep_fn;
        input signed [63:0] x, lo, hi;
        reg signed [63:0] d, t;
        begin
            if (hi == lo) sstep_fn = (x >= lo) ? 64'sd256 : 64'sd0;
            else if (lo > hi) sstep_fn = 64'sd256 - sstep_fn(x, hi, lo);
            else begin
                d = x - lo;
                if (d < 0) d = 0;
                if (d > (hi - lo)) d = hi - lo;
                t = (d * 64'sd256) / (hi - lo);
                sstep_fn = (t * t * (64'sd384 - t) + 64'sd16384) >>> 15;
            end
        end
    endfunction

    function signed [63:0] abs64;
        input signed [63:0] x;
        begin abs64 = (x < 0) ? -x : x; end
    endfunction

    function [7:0] clip8v;
        input signed [63:0] v;
        begin
            if (v > 64'sd255) clip8v = 8'd255;
            else if (v < 64'sd0) clip8v = 8'd0;
            else clip8v = v[7:0];
        end
    endfunction

    function [7:0] pshade_ch;
        input integer ch;
        input signed [63:0] band, pn, brightf, polarf, shade, amb_t, dayf, nadd, rimamt;
        input [7:0] sunc;
        reg signed [63:0] col_a, col_b, col_c, base_add, rim_col, amb_col;
        reg signed [63:0] surf, lit, direct;
        begin
            if (ch == 0) begin
                col_a=184; col_b=235; col_c=107; base_add=26; rim_col=140; amb_col=15;
            end else if (ch == 1) begin
                col_a=143; col_b=214; col_c=87; base_add=36; rim_col=184; amb_col=20;
            end else begin
                col_a=107; col_b=179; col_c=89; base_add=61; rim_col=255; amb_col=36;
            end
            surf = col_a + (((col_b - col_a) * band) >>> 8);
            surf = (surf * brightf) >>> 8;
            surf = surf + (((col_c - surf) * polarf) >>> 8);
            direct = ({56'b0, sunc} * shade) >>> 8;
            lit = direct + ((amb_col * amb_t) >>> 8);
            lit = (lit * dayf) >>> 8;
            lit = lit + ((base_add * nadd) >>> 8);
            lit = clip8v(lit);
            lit = clip8v(lit + ((rim_col * rimamt) >>> 8));
            pshade_ch = lit[7:0];
        end
    endfunction

    wire signed [63:0] UX = {{48{ux_r[15]}}, ux_r};
    wire signed [63:0] UY = {{48{uy_r[15]}}, uy_r};
    wire signed [63:0] UZ = {{48{uz_r[15]}}, uz_r};
    wire signed [63:0] DAY = {55'b0, day_r};
    wire signed [63:0] NIGHT = {55'b0, night_r};

    assign in_ready = (st == ST_IDLE) && !out_valid;
    assign busy = (st != ST_IDLE) || out_valid;
    assign nz_req_valid = (st == ST_NZ1REQ) || (st == ST_NZ2REQ);
    assign nz_req_tag = 2'd2;
    assign nz_x = nz_x_r;
    assign nz_z = nz_z_r;
    assign nz_k = 3'd0;
    assign nz_ox = nz_ox_r;
    assign nz_oz = nz_oz_r;

    always @(posedge clk) begin
        if (rst) begin
            st <= ST_IDLE; out_valid <= 0; out_rgb <= 0; rgb_r <= 0;
            ux_r <= 0; uy_r <= 0; uz_r <= 0; day_r <= 0; night_r <= 0;
            scr_r <= 0; scg_r <= 0; scb_r <= 0;
            bx_r <= 0; D_r <= 0; dn_r <= 0; trv_r <= 0;
            qx_r <= 0; qy_r <= 0; qz_r <= 0; q2_r <= 0; tp_r <= 0;
            nix_r <= 0; niy_r <= 0; niz_r <= 0; nxq_r <= 0; nyq_r <= 0; nzq_r <= 0;
            lat_r <= 0; lon_r <= 0; pnx_r <= 0; pny_r <= 0;
            pn_r <= 0; pnr_r <= 0; rr_q8_r <= 0;
            hitp_r <= 0; ring_ok_r <= 0;
            nz_x_r <= 0; nz_z_r <= 0; nz_ox_r <= 0; nz_oz_r <= 0;
        end else begin
            case (st)
                ST_IDLE: begin
                    out_valid <= 1'b0;
                    if (in_valid && in_ready) begin
                        ux_r <= ux; uy_r <= uy; uz_r <= uz;
                        day_r <= env_day; night_r <= env_night;
                        scr_r <= env_sun_r; scg_r <= env_sun_g; scb_r <= env_sun_b;
                        rgb_r <= in_rgb;
                        st <= ST_CALC0;
                    end
                end

                // ---------------------------------------------- gate + halo
                ST_CALC0: begin
                    t0 = (UX * 64'sd26345 + UY * 64'sd10808 - UZ * 64'sd16213) >>> 15;
                    if (t0 <= 64'sd26214) begin
                        st <= ST_OUTSET;
                    end else begin
                        bx_r <= t0;
                        t1 = t0 * t0 - 64'sd1038172528; // D
                        D_r <= t1;
                        hitp_r <= (t1 > 0);
                        if (t1 < 0 && t1 > -64'sd64424509 && day_r != 0) begin
                            t2 = sstep_fn(t1, -64'sd64424509, 64'sd0);
                            t2 = (t2 * t2) >>> 8;
                            t2 = (t2 * t2) >>> 8;
                            t3 = (((t2 * DAY) >>> 8) * 64'sd90) >>> 8;
                            w_rgb = rgb_r;
                            t4 = {56'b0, w_rgb[23:16]} + ((64'sd140 * t3) >>> 8);
                            t5 = {56'b0, w_rgb[15:8]}  + ((64'sd166 * t3) >>> 8);
                            t6 = {56'b0, w_rgb[7:0]}   + ((64'sd242 * t3) >>> 8);
                            w_rgb = {clip8v(t4), clip8v(t5), clip8v(t6)};
                            rgb_r <= w_rgb;
                        end
                        st <= ST_RINGCALC;
                    end
                end

                // ---------------------------------------------- ring geometry
                ST_RINGCALC: begin
                    t10 = (UX * (-64'sd3287) + UY * 64'sd32543 + UZ * 64'sd1972) >>> 15;
                    dn_r <= t10;
                    ring_ok_r <= 1'b0;
                    if (t10 > 4 || t10 < -4) begin
                        t11 = fdiv(64'sd233144320, t10); // RING_CN<<15 = 7115<<15
                        if (t11 > 0 && t11 < 64'sd4194304) begin
                            t12 = ((t11 * UX) >>> 15) - 64'sd26345;
                            t13 = ((t11 * UY) >>> 15) - 64'sd10808;
                            t14 = ((t11 * UZ) >>> 15) + 64'sd16213;
                            if (t12 < 64'sd14607 && t12 > -64'sd14607 &&
                                t13 < 64'sd14607 && t13 > -64'sd14607 &&
                                t14 < 64'sd14607 && t14 > -64'sd14607) begin
                                t15 = t12*t12 + t13*t13 + t14*t14;
                                if (t15 > 64'sd71503936 && t15 < 64'sd213364449) begin
                                    ring_ok_r <= 1'b1;
                                    trv_r <= t11;
                                    qx_r <= t12; qy_r <= t13; qz_r <= t14; q2_r <= t15;
                                end
                            end
                        end
                    end
                    if (hitp_r) st <= ST_PLANETCALC;
                    else st <= ST_RINGSTART;
                end

                // ---------------------------------------------- planet geometry
                ST_PLANETCALC: begin
                    t20 = isqrt64(D_r);
                    t21 = bx_r - t20; // tp
                    tp_r <= t21;
                    t22 = ((t21 * UX) >>> 15) - 64'sd26345;
                    t23 = ((t21 * UY) >>> 15) - 64'sd10808;
                    t24 = ((t21 * UZ) >>> 15) + 64'sd16213;
                    nix_r <= t22; niy_r <= t23; niz_r <= t24;
                    t25 = (t22 * 64'sd11) >>> 8;
                    t26 = (t23 * 64'sd11) >>> 8;
                    t27 = (t24 * 64'sd11) >>> 8;
                    nxq_r <= t25; nyq_r <= t26; nzq_r <= t27;
                    t28 = (t25 * 64'sd95 + t26 * 64'sd231 + t27 * 64'sd54) >>> 8;
                    t29 = (t25 * 64'sd54 - t27 * 64'sd95) >>> 8;
                    lat_r <= t28; lon_r <= t29;
                    t0 = ((t29 * 64'sd563) >>> 8) + ((t28 * 64'sd128) >>> 8);
                    t1 = (t28 * 64'sd1280) >>> 8;
                    pnx_r <= t0; pny_r <= t1;
                    nz_x_r <= t0[19:0]; nz_z_r <= t1[19:0];
                    nz_ox_r <= 6'd7; nz_oz_r <= 6'd15;
                    st <= ST_NZ1REQ;
                end
                ST_NZ1REQ: if (nz_req_ready) st <= ST_NZ1WAIT;
                ST_NZ1WAIT: if (nz_resp_valid && nz_resp_tag == 2'd2) begin
                    pn_r <= {56'b0, nz_resp_n};
                    st <= ST_NSHADE;
                end

                // ---------------------------------------------- planet shading
                ST_NSHADE: begin
                    // s_lon = SIN8[((lon*82)>>8)&255]
                    t2 = (((lon_r * 64'sd82) >>> 8) & 64'sd255);
                    t2 = sin8v(t2[7:0]);
                    t3 = ((lat_r * 64'sd448) >>> 8) + ((pn_r * 64'sd73) >>> 8) + ((t2 * 64'sd33) >>> 8);
                    t4 = clip8v(64'sd128 + sin8v(t3[7:0])); // band
                    t5 = (nix_r * (-64'sd2623) + niy_r * 64'sd9836 + niz_r * 64'sd31147) >>> 15; // pdot
                    t6 = clip8v((t5 * 64'sd11) >>> 8); // ndl8
                    t7 = sstep_fn(t5, -64'sd357, 64'sd1669); // lightf
                    t8 = sstep_fn(abs64(lat_r), 64'sd64, 64'sd154); // polar
                    t9 = (t8 * 64'sd90) >>> 8; // polarf
                    t10 = 64'sd184 + ((pn_r * 64'sd118) >>> 8); // brightf
                    t11 = (t6 * 64'sd230) >>> 8; // shade
                    t12 = ((64'sd255 - t6) * 64'sd255) >>> 8; // amb_t
                    t13 = 64'sd9 + ((DAY * 64'sd247) >>> 8); // dayf
                    t14 = (NIGHT * 64'sd77) >>> 8; // nadd
                    t15 = (nix_r * UX + niy_r * UY + niz_r * UZ) >>> 15; // dotn
                    t16 = clip8v(((-t15) * 64'sd11) >>> 8); // ndv8
                    t17 = 64'sd255 - t16;
                    t18 = (t17 * t17) >>> 8;
                    t18 = (t18 * t17) >>> 8;
                    t19 = 64'sd30 + ((DAY * 64'sd198) >>> 8); // rimfac
                    t20 = (((t18 * t7) >>> 8) * t19) >>> 8; // rim_amt
                    w_rgb = rgb_r;
                    w_rgb[23:16] = pshade_ch(0, t4, pn_r, t10, t9, t11, t12, t13, t14, t20, scr_r);
                    w_rgb[15:8]  = pshade_ch(1, t4, pn_r, t10, t9, t11, t12, t13, t14, t20, scg_r);
                    w_rgb[7:0]   = pshade_ch(2, t4, pn_r, t10, t9, t11, t12, t13, t14, t20, scb_r);
                    rgb_r <= w_rgb;
                    if (ring_ok_r) st <= ST_RINGSTART;
                    else st <= ST_OUTSET;
                end

                // ---------------------------------------------- ring noise + shading
                ST_RINGSTART: begin
                    if (!ring_ok_r) st <= ST_OUTSET;
                    else begin
                        t21 = isqrt64(q2_r);
                        t22 = fdiv(t21 * 64'sd256, 64'sd5964);
                        rr_q8_r <= t22;
                        t23 = (t22 * 64'sd1152) >>> 8;
                        t24 = (t22 * 64'sd563) >>> 8;
                        nz_x_r <= t23[19:0]; nz_z_r <= t24[19:0];
                        nz_ox_r <= 6'd5; nz_oz_r <= 6'd5;
                        st <= ST_NZ2REQ;
                    end
                end
                ST_NZ2REQ: if (nz_req_ready) st <= ST_NZ2WAIT;
                ST_NZ2WAIT: if (nz_resp_valid && nz_resp_tag == 2'd2) begin
                    pnr_r <= {56'b0, nz_resp_n};
                    st <= ST_RSHADE;
                end
                ST_RSHADE: begin
                    t0 = (((rr_q8_r * 64'sd244) >>> 8) + 64'sd33) & 64'sd255;
                    t0 = sin8v(t0[7:0]); // s_in_sin
                    t1 = ((rr_q8_r * 64'sd652) >>> 8) + ((t0 * 64'sd49) >>> 8) + ((pnr_r * 64'sd82) >>> 8);
                    t2 = sin8v(t1[7:0]); // stripe_s
                    t3 = clip8v(64'sd148 + ((t2 * 64'sd215) >>> 8)); // stripe8
                    t4 = (sstep_fn(rr_q8_r, 456, 466) * (64'sd256 - sstep_fn(rr_q8_r, 476, 486))) >>> 8; // gap1
                    t5 = (sstep_fn(rr_q8_r, 538, 545) * (64'sd256 - sstep_fn(rr_q8_r, 555, 563))) >>> 8; // gap2
                    t6 = t3;
                    t6 = t6 - ((((t6 * t4) >>> 8) * 64'sd218) >>> 8);
                    t6 = t6 - ((((t6 * t5) >>> 8) * 64'sd179) >>> 8);
                    t7 = (t6 * 64'sd221) >>> 8; // a256
                    t8 = (qx_r * (-64'sd2623) + qy_r * 64'sd9836 + qz_r * 64'sd31147) >>> 15; // ps
                    t9 = q2_r - t8 * t8; // perp2
                    t10 = DAY + (((64'sd256 - DAY) * 64'sd10) >>> 8); // lf
                    if (t8 < 0 && t9 < 64'sd35569296) t10 = (t10 * 64'sd20) >>> 8;
                    if (t10 > 64'sd256) t10 = 64'sd256;
                    if (t10 < 0) t10 = 0;
                    t11 = 64'sd64 + ((DAY * 64'sd192) >>> 8); // dayf
                    t12 = (NIGHT * 64'sd192) >>> 8; // ncoef
                    t13 = (t7 * t10) >>> 8; // a_f
                    t14 = (hitp_r && (tp_r < trv_r)) ? 64'sd1 : 64'sd0; // occl
                    w_rgb = rgb_r;
                    for (kk = 0; kk < 3; kk = kk + 1) begin
                        if (kk == 0) t15 = 219; else if (kk == 1) t15 = 199; else t15 = 163;
                        if (kk == 0) t16 = 38;  else if (kk == 1) t16 = 51;  else t16 = 82;
                        t17 = clip8v(((t15 * t11) >>> 8) + ((t16 * t12) >>> 8));
                        if (kk == 0) t18 = {56'b0, w_rgb[23:16]};
                        else if (kk == 1) t18 = {56'b0, w_rgb[15:8]};
                        else t18 = {56'b0, w_rgb[7:0]};
                        if (t14 == 0) t18 = t18 + (((t17 - t18) * t13) >>> 8);
                        if (kk == 0) w_rgb[23:16] = clip8v(t18);
                        else if (kk == 1) w_rgb[15:8] = clip8v(t18);
                        else w_rgb[7:0] = clip8v(t18);
                    end
                    rgb_r <= w_rgb;
                    st <= ST_OUTSET;
                end

                ST_OUTSET: begin out_rgb <= rgb_r; out_valid <= 1'b1; st <= ST_WAITOUT; end
                ST_WAITOUT: if (out_ready) begin out_valid <= 1'b0; st <= ST_IDLE; end
                default: st <= ST_IDLE;
            endcase
        end
    end
endmodule
