// VISTA full-sky planet/ring layer (bit-exact with model/vista.py::eval_planet_ring_fixed).
// Fixed-width resource-shared implementation: all multiplies use the shared 18x18
// multiplier port, divisions the shared sky divider, SIN8/SST the shared aux ROM port,
// ring stripe noise the shared noise2 port, and the two integer square roots the small
// local vista_sky_sqrt engine.  Dead model surface-colour/noise computations that do
// not reach the output are omitted.
module vista_sky_planet (
    input  wire               clk,
    input  wire               rst,
    input  wire               in_valid,
    output wire               in_ready,
    input  wire [23:0]        in_rgb,
    input  wire signed [15:0] ux, uy, uz,
    input  wire [7:0]         env_sun_r, env_sun_g, env_sun_b,
    input  wire [8:0]         env_day, env_night,
    // shared multiplier
    output wire               m_req_valid,
    input  wire               m_req_ready,
    output wire signed [17:0] m_req_a, m_req_b,
    input  wire               m_resp_valid,
    input  wire signed [35:0] m_resp_p,
    // shared divider
    output wire               div_start,
    output wire signed [35:0] div_a,
    output wire signed [26:0] div_b,
    input  wire               div_done,
    input  wire signed [25:0] div_q,
    // shared aux ROM port
    output wire               aux_req_valid,
    input  wire               aux_req_ready,
    output wire [9:0]         aux_addr,
    input  wire               aux_resp_valid,
    input  wire [1:0]         aux_resp_port,
    input  wire signed [8:0]  aux_resp_data,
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
    localparam [7:0]
        ST_IDLE=8'd0,
        G0=8'd1, G0R=8'd2, G1R=8'd3, G2R=8'd4, G3=8'd5, G4R=8'd6,
        HALO_A=8'd7, HALO_R1=8'd8, HALO_R2=8'd9, HALO_R3=8'd10, HALO_R4=8'd11,
        HALO_C0=8'd12, HALO_C1=8'd13, HALO_C2=8'd14,
        RG0=8'd15, RG1=8'd16, RG2=8'd17, RG3=8'd18, RG4=8'd19, RG5=8'd20,
        RGX1=8'd21, RGX2=8'd22, RGY1=8'd23, RGY2=8'd24, RGZ1=8'd25, RGZ2=8'd26,
        RGQ1=8'd27, RGQ2=8'd28, RGQ3=8'd29,
        PL_SQSTART=8'd30, SQRT_REQ=8'd31, SQRT_WAIT=8'd32,
        PL_TP=8'd33, PL_NX1=8'd34, PL_NY1=8'd35, PL_NZ1=8'd36,
        PL_PD1=8'd37, PL_PD2=8'd38, PL_PD3=8'd39, PL_PD3R=8'd40,
        PL_PLIGHT=8'd41, PL_NDL1=8'd42, PL_SHADE=8'd43, PL_AMBT=8'd44,
        PL_DAYF=8'd45, PL_NADD=8'd46,
        PL_DN1=8'd47, PL_DN2=8'd48, PL_DN3=8'd49, PL_NDV0=8'd50,
        PL_RIM0=8'd51, PL_RIM1=8'd52, PL_RIM2=8'd53, PL_RIM3=8'd54, PL_RIM4=8'd55,
        PL_CH_START=8'd56, PL_CH_D1=8'd57, PL_CH_D2=8'd58, PL_CH_D3=8'd59,
        PL_CH_D4=8'd60, PL_CH_D5=8'd61,
        RS_CHK=8'd63,
        RS_SQSTART=8'd64, RS_SQ=8'd65, RS_RR=8'd66, RS_NX0=8'd67, RS_NZ0=8'd68,
        RS_SH0=8'd69, RS_S0=8'd70, RS_S1=8'd71, RS_S2=8'd72, RS_S3=8'd73,
        RS_S4=8'd74, RS_S5=8'd75, RS_S6=8'd76,
        RS_G1A=8'd77, RS_G1B=8'd78, RS_G1C=8'd79,
        RS_G2A=8'd80, RS_G2B=8'd81, RS_G2C=8'd82,
        RS_A1=8'd84, RS_A2=8'd85, RS_A3=8'd86, RS_A4=8'd87, RS_A5=8'd88,
        RS_PS1=8'd89, RS_PS2=8'd90, RS_PS3=8'd91, RS_PS4=8'd92,
        RS_LF1=8'd93, RS_LF2=8'd94, RS_LF3=8'd117, RS_LFSET=8'd95,
        RS_DAYF1=8'd97, RS_NCO0=8'd98, RS_AF=8'd99,
        RS_CH0=8'd100, RS_CH1=8'd101, RS_CH2=8'd102, RS_CH3=8'd103,
        SS_GO=8'd104, SS_D=8'd105, SS_A=8'd106,
        ST_MREQ=8'd107, ST_MWAIT=8'd108, ST_DIVST=8'd109, ST_DIVW=8'd110,
        ST_NZREQ=8'd111, ST_NZWAIT=8'd112, ST_AUXQ=8'd113, ST_AUXW=8'd114,
        OUTSET=8'd115, WAITOUT=8'd116;

    localparam signed [35:0] K_D = 36'sd1038172528;
    localparam signed [35:0] HALO_N = 36'sd64424509;
    localparam signed [35:0] NEG_HALO = -36'sd64424509;

    reg [7:0] st = ST_IDLE;
    reg signed [35:0] mres = 0;
    reg signed [17:0] misc_a = 0, misc_b = 0;
    reg [7:0] mret = 0;
    reg [23:0] rgb_r = 0;
    reg signed [15:0] ux_r = 0, uy_r = 0, uz_r = 0;
    reg [8:0] day_r = 0, night_r = 0;
    reg [7:0] scr_r = 0, scg_r = 0, scb_r = 0;
    reg signed [35:0] acc = 0;
    reg signed [17:0] bx_r = 0, tp_r = 0;
    reg signed [31:0] D_r = 0, q2_r = 0;
    reg hitp_r = 0, ring_ok_r = 0;
    reg signed [25:0] trv_r = 0;
    reg signed [17:0] qx_r = 0, qy_r = 0, qz_r = 0;
    reg signed [17:0] nix_r = 0, niy_r = 0, niz_r = 0;
    reg signed [17:0] pdot_r = 0, dotn_r = 0;
    reg signed [17:0] tmp0 = 0, tmp1 = 0;
    reg [8:0] h_r = 0;
    reg [7:0] nz_n_r = 0;

    // sstep helper
    reg signed [27:0] ss_x = 0, ss_lo = 0, ss_D = 0;
    reg [7:0] ss_ret = 0;
    reg [8:0] ss_res = 0;
    // divider helper
    reg signed [35:0] div_a_r = 0;
    reg signed [26:0] div_b_r = 0;
    reg [7:0] div_ret = 0;
    reg signed [25:0] div_res = 0;
    // aux helper
    reg [9:0] aux_addr_r = 0;
    reg [7:0] aux_ret = 0;
    reg signed [8:0] aux_val = 0;
    // sqrt helper
    reg [31:0] sqrt_n = 0;
    reg [7:0] sqrt_ret = 0;
    reg [15:0] sqrt_res = 0;
    // noise helper
    reg signed [19:0] nz_x_r = 0, nz_z_r = 0;
    reg [2:0] nz_k_r = 0;
    reg [5:0] nz_ox_r = 0, nz_oz_r = 0;
    reg [7:0] nz_ret = 0;

    // planet shade scalars
    reg [8:0] lightf_r = 0, ndl_r = 0, shade_r = 0, ambt_r = 0, nadd_r = 0, rimamt_r = 0;
    reg [8:0] dayf_r = 0;
    reg [1:0] ch = 0;
    // ring shade scalars
    reg [7:0] stripe_r = 0;
    reg [8:0] g1b_r = 0, g2b_r = 0, a256_r = 0, a_f_r = 0, lf_r = 0;
    reg signed [8:0] s_in_r = 0;
    reg signed [17:0] a_r = 0, ps_r = 0;
    reg [9:0] rr_r = 0;
    reg [8:0] ncoef_r = 0;

    wire signed [35:0] m_sr8 = mres >>> 8;
    wire signed [35:0] m_sr15 = mres >>> 15;
    wire signed [35:0] tmp0_36 = {{18{tmp0[17]}}, tmp0};
    wire signed [35:0] tmp1_36 = {{18{tmp1[17]}}, tmp1};

    function [7:0] clip8v;
        input signed [35:0] v;
        begin
            if (v > 36'sd255) clip8v = 8'd255;
            else if (v < 36'sd0) clip8v = 8'd0;
            else clip8v = v[7:0];
        end
    endfunction

    task mq;
        input signed [17:0] a;
        input signed [17:0] b;
        input [7:0] r;
        begin
            misc_a <= a; misc_b <= b; mret <= r; st <= ST_MREQ;
        end
    endtask

    // ---- combinational helpers
    wire signed [35:0] b_w = acc >>> 15;
    wire signed [35:0] d_w = mres - K_D;
    wire signed [35:0] dn_w = acc >>> 15;
    wire signed [35:0] qx_w = acc + m_sr15 - 36'sd26345;
    wire signed [35:0] qy_w = acc + m_sr15 - 36'sd10808;
    wire signed [35:0] qz_w = acc + m_sr15 + 36'sd16213;
    wire signed [35:0] q2_w = acc + mres;
    wire signed [17:0] tp_w = bx_r - $signed({2'b0, sqrt_res});
    wire signed [27:0] ss_diff_w = ss_x - ss_lo;
    wire signed [17:0] gcomp_w = 18'sd256 - $signed({9'b0, ss_res});
    wire signed [35:0] q2_36 = {{4{q2_r[31]}}, q2_r};
    wire signed [35:0] perp2_w = q2_36 - mres;
    wire signed [35:0] nday_w = 18'sd256 - $signed({9'b0, day_r});
    wire signed [35:0] ph1_w = acc + m_sr8;
    wire signed [35:0] ps_w = (acc + mres) >>> 15;
    wire signed [35:0] pdot_w = (acc + mres) >>> 15;
    wire signed [35:0] dotn_w = (acc + mres) >>> 15;
    wire signed [17:0] dotn18 = dotn_w[17:0];
    wire signed [35:0] om_ndv36 = 36'sd255 - $signed({28'b0, clip8v(m_sr8)});
    wire signed [35:0] lit1_w = tmp0_36 + m_sr8;
    wire signed [35:0] lit3_w = tmp0_36 + m_sr8;
    wire signed [35:0] lit4_w = tmp0_36 + m_sr8;
    wire signed [35:0] a_sub1 = a_r - m_sr8;
    wire signed [35:0] a_sub2 = a_r - m_sr8;
    wire signed [35:0] stripe_sum = 36'sd148 + m_sr8;
    wire signed [35:0] lf1_w = $signed({9'b0, day_r}) + m_sr8;
    wire signed [35:0] rimfac_w = 36'sd30 + m_sr8;
    wire signed [35:0] rcol_w = acc + m_sr8;

    // channel constants
    wire signed [17:0] ca_w = (ch == 2'd0) ? 18'sd184 : (ch == 2'd1) ? 18'sd143 : 18'sd107;
    wire signed [17:0] cb_w = (ch == 2'd0) ? 18'sd235 : (ch == 2'd1) ? 18'sd214 : 18'sd179;
    wire signed [17:0] cc_w = (ch == 2'd0) ? 18'sd107 : (ch == 2'd1) ? 18'sd87 : 18'sd89;
    wire signed [17:0] badd_c = (ch == 2'd0) ? 18'sd26 : (ch == 2'd1) ? 18'sd36 : 18'sd61;
    wire signed [17:0] rimc_c = (ch == 2'd0) ? 18'sd140 : (ch == 2'd1) ? 18'sd184 : 18'sd255;
    wire signed [17:0] ambc_c = (ch == 2'd0) ? 18'sd15 : (ch == 2'd1) ? 18'sd20 : 18'sd36;
    wire [7:0] sunc_b = (ch == 2'd0) ? scr_r : (ch == 2'd1) ? scg_r : scb_r;
    wire signed [17:0] sunc_c = {10'b0, sunc_b};
    wire signed [17:0] warm_c = (ch == 2'd0) ? 18'sd219 : (ch == 2'd1) ? 18'sd199 : 18'sd163;
    wire signed [17:0] cool_c = (ch == 2'd0) ? 18'sd38 : (ch == 2'd1) ? 18'sd51 : 18'sd82;
    wire [7:0] ctx_b = (ch == 2'd0) ? rgb_r[23:16] : (ch == 2'd1) ? rgb_r[15:8] : rgb_r[7:0];
    wire signed [17:0] ctx_c = {10'b0, ctx_b};

    assign in_ready = (st == ST_IDLE) && !out_valid;
    assign busy = (st != ST_IDLE) || out_valid;
    assign m_req_valid = (st == ST_MREQ);
    assign m_req_a = misc_a;
    assign m_req_b = misc_b;
    assign div_start = (st == ST_DIVST);
    assign div_a = div_a_r;
    assign div_b = div_b_r;
    assign aux_req_valid = (st == ST_AUXQ);
    assign aux_addr = aux_addr_r;
    assign nz_req_valid = (st == ST_NZREQ);
    assign nz_req_tag = 2'd2;
    assign nz_x = nz_x_r;
    assign nz_z = nz_z_r;
    assign nz_k = nz_k_r;
    assign nz_ox = nz_ox_r;
    assign nz_oz = nz_oz_r;

    wire sqrt_start = (st == SQRT_REQ);
    wire sqrt_done;
    wire [15:0] sqrt_q;
    vista_sky_sqrt u_sqrt (.clk(clk), .rst(rst), .start(sqrt_start), .n(sqrt_n),
                           .done(sqrt_done), .q(sqrt_q));

    always @(posedge clk) begin
        if (rst) begin
            st <= ST_IDLE; out_valid <= 0; out_rgb <= 0; mres <= 0;
            misc_a <= 0; misc_b <= 0; mret <= 0; rgb_r <= 0;
            ux_r <= 0; uy_r <= 0; uz_r <= 0; day_r <= 0; night_r <= 0;
            scr_r <= 0; scg_r <= 0; scb_r <= 0; acc <= 0; bx_r <= 0; tp_r <= 0;
            D_r <= 0; q2_r <= 0; hitp_r <= 0; ring_ok_r <= 0; trv_r <= 0;
            qx_r <= 0; qy_r <= 0; qz_r <= 0; nix_r <= 0; niy_r <= 0; niz_r <= 0;
            pdot_r <= 0; dotn_r <= 0; tmp0 <= 0; tmp1 <= 0; h_r <= 0; nz_n_r <= 0;
            ss_x <= 0; ss_lo <= 0; ss_D <= 0; ss_ret <= 0; ss_res <= 0;
            div_a_r <= 0; div_b_r <= 0; div_ret <= 0; div_res <= 0;
            aux_addr_r <= 0; aux_ret <= 0; aux_val <= 0;
            sqrt_n <= 0; sqrt_ret <= 0; sqrt_res <= 0;
            nz_x_r <= 0; nz_z_r <= 0; nz_k_r <= 0; nz_ox_r <= 0; nz_oz_r <= 0; nz_ret <= 0;
            lightf_r <= 0; ndl_r <= 0; shade_r <= 0; ambt_r <= 0; nadd_r <= 0;
            rimamt_r <= 0; dayf_r <= 0; ch <= 0;
            stripe_r <= 0; g1b_r <= 0; g2b_r <= 0; a256_r <= 0; a_f_r <= 0; lf_r <= 0;
            s_in_r <= 0; a_r <= 0; ps_r <= 0; rr_r <= 0; ncoef_r <= 0;
        end else begin
            case (st)
                ST_IDLE: begin
                    out_valid <= 1'b0;
                    if (in_valid && in_ready) begin
                        ux_r <= ux; uy_r <= uy; uz_r <= uz;
                        rgb_r <= in_rgb; day_r <= env_day; night_r <= env_night;
                        scr_r <= env_sun_r; scg_r <= env_sun_g; scb_r <= env_sun_b;
                        st <= G0;
                    end
                end
                // ---------------- gate b = dot(u,C)>>15
                G0:  mq(ux_r, 18'sd26345, G0R);
                G0R: begin acc <= mres; mq(uy_r, 18'sd10808, G1R); end
                G1R: begin acc <= acc + mres; mq(uz_r, -18'sd16213, G2R); end
                G2R: begin acc <= acc + mres; st <= G3; end
                G3: begin
                    if (b_w <= 36'sd26214) st <= OUTSET;
                    else begin
                        bx_r <= b_w[17:0];
                        mq(b_w[17:0], b_w[17:0], G4R);
                    end
                end
                G4R: begin
                    D_r <= d_w[31:0];
                    hitp_r <= (d_w > 36'sd0);
                    ring_ok_r <= 1'b0;
                    if (d_w < 36'sd0 && d_w > NEG_HALO && day_r != 9'd0) begin
                        ss_x <= d_w[27:0];
                        ss_lo <= -28'sd64424509;
                        ss_D <= 28'sd64424509;
                        ss_ret <= HALO_A;
                        st <= SS_GO;
                    end else st <= RG0;
                end
                // ---------------- halo
                HALO_A: begin h_r <= ss_res; mq({9'b0, ss_res}, {9'b0, ss_res}, HALO_R1); end
                HALO_R1: begin h_r <= m_sr8[8:0]; mq(m_sr8[17:0], m_sr8[17:0], HALO_R2); end
                HALO_R2: mq(m_sr8[17:0], {9'b0, day_r}, HALO_R3);
                HALO_R3: mq(m_sr8[17:0], 18'sd90, HALO_R4);
                HALO_R4: begin h_r <= m_sr8[8:0]; mq(18'sd140, m_sr8[17:0], HALO_C0); end
                HALO_C0: begin
                    rgb_r[23:16] <= clip8v($signed({28'b0, rgb_r[23:16]}) + m_sr8);
                    mq(18'sd166, {9'b0, h_r}, HALO_C1);
                end
                HALO_C1: begin
                    rgb_r[15:8] <= clip8v($signed({28'b0, rgb_r[15:8]}) + m_sr8);
                    mq(18'sd242, {9'b0, h_r}, HALO_C2);
                end
                HALO_C2: begin
                    rgb_r[7:0] <= clip8v($signed({28'b0, rgb_r[7:0]}) + m_sr8);
                    st <= RG0;
                end
                // ---------------- ring geometry
                RG0: mq(ux_r, -18'sd3287, RG1);
                RG1: begin acc <= mres; mq(uy_r, 18'sd32543, RG2); end
                RG2: begin acc <= acc + mres; mq(uz_r, 18'sd1972, RG3); end
                RG3: begin acc <= acc + mres; st <= RG4; end
                RG4: begin
                    if (dn_w > 36'sd4 || dn_w < -36'sd4) begin
                        div_a_r <= 36'sd233144320;
                        div_b_r <= dn_w[26:0];
                        div_ret <= RG5;
                        st <= ST_DIVST;
                    end else st <= hitp_r ? PL_SQSTART : RS_CHK;
                end
                RG5: begin
                    if (div_res > 26'sd0 && div_res < 26'sd4194304) begin
                        trv_r <= div_res;
                        mq({11'b0, div_res[21:15]}, ux_r, RGX1);
                    end else st <= hitp_r ? PL_SQSTART : RS_CHK;
                end
                RGX1: begin acc <= mres; mq({3'b0, trv_r[14:0]}, ux_r, RGX2); end
                RGX2: begin
                    if (qx_w < 36'sd14607 && qx_w > -36'sd14607) begin
                        qx_r <= qx_w[17:0];
                        mq({11'b0, trv_r[21:15]}, uy_r, RGY1);
                    end else st <= hitp_r ? PL_SQSTART : RS_CHK;
                end
                RGY1: begin acc <= mres; mq({3'b0, trv_r[14:0]}, uy_r, RGY2); end
                RGY2: begin
                    if (qy_w < 36'sd14607 && qy_w > -36'sd14607) begin
                        qy_r <= qy_w[17:0];
                        mq({11'b0, trv_r[21:15]}, uz_r, RGZ1);
                    end else st <= hitp_r ? PL_SQSTART : RS_CHK;
                end
                RGZ1: begin acc <= mres; mq({3'b0, trv_r[14:0]}, uz_r, RGZ2); end
                RGZ2: begin
                    if (qz_w < 36'sd14607 && qz_w > -36'sd14607) begin
                        qz_r <= qz_w[17:0];
                        mq(qx_r, qx_r, RGQ1);
                    end else st <= hitp_r ? PL_SQSTART : RS_CHK;
                end
                RGQ1: begin acc <= mres; mq(qy_r, qy_r, RGQ2); end
                RGQ2: begin acc <= acc + mres; mq(qz_r, qz_r, RGQ3); end
                RGQ3: begin
                    if (q2_w > 36'sd71503936 && q2_w < 36'sd213364449) begin
                        ring_ok_r <= 1'b1;
                        q2_r <= q2_w[31:0];
                    end
                    st <= hitp_r ? PL_SQSTART : RS_CHK;
                end
                // ---------------- planet geometry
                PL_SQSTART: begin sqrt_n <= D_r; sqrt_ret <= PL_TP; st <= SQRT_REQ; end
                SQRT_REQ: st <= SQRT_WAIT;
                SQRT_WAIT: if (sqrt_done) begin sqrt_res <= sqrt_q; st <= sqrt_ret; end
                PL_TP: begin tp_r <= tp_w; mq(tp_w, ux_r, PL_NX1); end
                PL_NX1: begin nix_r <= m_sr15 - 36'sd26345; mq(tp_r, uy_r, PL_NY1); end
                PL_NY1: begin niy_r <= m_sr15 - 36'sd10808; mq(tp_r, uz_r, PL_NZ1); end
                PL_NZ1: begin niz_r <= m_sr15 + 36'sd16213; st <= PL_PD1; end
                // ---------------- planet shading (live terms only)
                PL_PD1: mq(nix_r, -18'sd2623, PL_PD2);
                PL_PD2: begin acc <= mres; mq(niy_r, 18'sd9836, PL_PD3); end
                PL_PD3: begin acc <= acc + mres; mq(niz_r, 18'sd31147, PL_PD3R); end
                PL_PD3R: begin
                    pdot_r <= pdot_w[17:0];
                    ss_x <= pdot_w[27:0];
                    ss_lo <= -28'sd357;
                    ss_D <= 28'sd2026;
                    ss_ret <= PL_PLIGHT;
                    st <= SS_GO;
                end
                PL_PLIGHT: begin lightf_r <= ss_res; mq(pdot_r, 18'sd11, PL_NDL1); end
                PL_NDL1: begin
                    ndl_r <= {1'b0, clip8v(m_sr8)};
                    mq($signed({10'b0, clip8v(m_sr8)}), 18'sd230, PL_SHADE);
                end
                PL_SHADE: begin
                    shade_r <= m_sr8[8:0];
                    mq(18'sd255 - $signed({10'b0, ndl_r[7:0]}), 18'sd255, PL_AMBT);
                end
                PL_AMBT: begin ambt_r <= m_sr8[8:0]; mq($signed({9'b0, day_r}), 18'sd247, PL_DAYF); end
                PL_DAYF: begin
                    dayf_r <= 9'd9 + {1'b0, m_sr8[7:0]};
                    mq($signed({9'b0, night_r}), 18'sd77, PL_NADD);
                end
                PL_NADD: begin nadd_r <= m_sr8[8:0]; mq(nix_r, ux_r, PL_DN1); end
                PL_DN1: begin acc <= mres; mq(niy_r, uy_r, PL_DN2); end
                PL_DN2: begin acc <= acc + mres; mq(niz_r, uz_r, PL_DN3); end
                PL_DN3: begin
                    dotn_r <= dotn18; // unused downstream except sign extension safety
                    mq(-dotn18, 18'sd11, PL_NDV0);
                end
                PL_NDV0: begin
                    h_r <= om_ndv36[8:0];
                    mq(om_ndv36[17:0], om_ndv36[17:0], PL_RIM0);
                end
                PL_RIM0: mq(m_sr8[17:0], {9'b0, h_r}, PL_RIM1);
                PL_RIM1: mq(m_sr8[17:0], {9'b0, lightf_r}, PL_RIM2);
                PL_RIM2: begin tmp0 <= m_sr8[17:0]; mq($signed({9'b0, day_r}), 18'sd198, PL_RIM3); end
                PL_RIM3: begin tmp1 <= rimfac_w[17:0]; mq(tmp0, rimfac_w[17:0], PL_RIM4); end
                PL_RIM4: begin rimamt_r <= m_sr8[8:0]; ch <= 2'd0; st <= PL_CH_START; end
                PL_CH_START: mq(sunc_c, {9'b0, shade_r}, PL_CH_D1);
                PL_CH_D1: begin tmp0 <= m_sr8[17:0]; mq(ambc_c, {9'b0, ambt_r}, PL_CH_D2); end
                PL_CH_D2: begin tmp0 <= lit1_w[17:0]; mq(lit1_w[17:0], {9'b0, dayf_r}, PL_CH_D3); end
                PL_CH_D3: begin tmp0 <= m_sr8[17:0]; mq(badd_c, {9'b0, nadd_r}, PL_CH_D4); end
                PL_CH_D4: begin
                    tmp0 <= {10'b0, clip8v(lit3_w)};
                    mq(rimc_c, {9'b0, rimamt_r}, PL_CH_D5);
                end
                PL_CH_D5: begin
                    case (ch)
                        2'd0: rgb_r[23:16] <= clip8v(lit4_w);
                        2'd1: rgb_r[15:8]  <= clip8v(lit4_w);
                        default: rgb_r[7:0] <= clip8v(lit4_w);
                    endcase
                    if (ch == 2'd2) st <= RS_CHK;
                    else begin ch <= ch + 2'd1; st <= PL_CH_START; end
                end
                // ---------------- ring shading
                RS_CHK: if (!ring_ok_r) st <= OUTSET; else st <= RS_SQSTART;
                RS_SQSTART: begin sqrt_n <= q2_r; sqrt_ret <= RS_SQ; st <= SQRT_REQ; end
                RS_SQ: begin
                    div_a_r <= {12'b0, sqrt_res, 8'b0};
                    div_b_r <= 27'sd5964;
                    div_ret <= RS_RR;
                    st <= ST_DIVST;
                end
                RS_RR: begin
                    rr_r <= div_res[9:0];
                    mq({8'b0, div_res[9:0]}, 18'sd1152, RS_NX0);
                end
                RS_NX0: begin
                    nz_x_r <= m_sr8[19:0];
                    mq({8'b0, rr_r}, 18'sd563, RS_NZ0);
                end
                RS_NZ0: begin
                    nz_z_r <= m_sr8[19:0];
                    nz_k_r <= 3'd0; nz_ox_r <= 6'd5; nz_oz_r <= 6'd5;
                    nz_ret <= RS_SH0; st <= ST_NZREQ;
                end
                RS_SH0: mq({8'b0, rr_r}, 18'sd244, RS_S0);
                RS_S0: begin
                    aux_addr_r <= {2'b00, (m_sr8[7:0] + 8'd33)};
                    aux_ret <= RS_S1; st <= ST_AUXQ;
                end
                RS_S1: begin s_in_r <= aux_val; mq({8'b0, rr_r}, 18'sd652, RS_S2); end
                RS_S2: begin acc <= m_sr8; mq(s_in_r, 18'sd49, RS_S3); end
                RS_S3: begin acc <= acc + m_sr8; mq(nz_n_r, 18'sd82, RS_S4); end
                RS_S4: begin
                    aux_addr_r <= {2'b00, ph1_w[7:0]};
                    aux_ret <= RS_S5; st <= ST_AUXQ;
                end
                RS_S5: mq({{9{aux_val[8]}}, aux_val}, 18'sd215, RS_S6);
                RS_S6: begin
                    stripe_r <= clip8v(stripe_sum);
                    ss_x <= {18'b0, rr_r};
                    ss_lo <= 28'sd456; ss_D <= 28'sd10; ss_ret <= RS_G1A;
                    st <= SS_GO;
                end
                RS_G1A: begin
                    h_r <= ss_res;
                    ss_x <= {18'b0, rr_r};
                    ss_lo <= 28'sd476; ss_D <= 28'sd10; ss_ret <= RS_G1B;
                    st <= SS_GO;
                end
                RS_G1B: mq({9'b0, h_r}, gcomp_w, RS_G1C);
                RS_G1C: begin
                    g1b_r <= m_sr8[8:0];
                    ss_x <= {18'b0, rr_r};
                    ss_lo <= 28'sd538; ss_D <= 28'sd7; ss_ret <= RS_G2A;
                    st <= SS_GO;
                end
                RS_G2A: begin
                    h_r <= ss_res;
                    ss_x <= {18'b0, rr_r};
                    ss_lo <= 28'sd555; ss_D <= 28'sd8; ss_ret <= RS_G2B;
                    st <= SS_GO;
                end
                RS_G2B: mq({9'b0, h_r}, gcomp_w, RS_G2C);
                RS_G2C: begin
                    g2b_r <= m_sr8[8:0];
                    a_r <= {9'b0, stripe_r};
                    mq({9'b0, stripe_r}, {9'b0, g1b_r}, RS_A1);
                end
                RS_A1: mq(m_sr8[17:0], 18'sd218, RS_A2);
                RS_A2: begin
                    a_r <= a_sub1[17:0];
                    mq(a_sub1[17:0], {9'b0, g2b_r}, RS_A3);
                end
                RS_A3: mq(m_sr8[17:0], 18'sd179, RS_A4);
                RS_A4: begin
                    a_r <= a_sub2[17:0];
                    mq(a_sub2[17:0], 18'sd221, RS_A5);
                end
                RS_A5: begin a256_r <= m_sr8[8:0]; mq(qx_r, -18'sd2623, RS_PS2); end
                RS_PS2: begin acc <= mres; mq(qy_r, 18'sd9836, RS_PS3); end
                RS_PS3: begin acc <= acc + mres; mq(qz_r, 18'sd31147, RS_PS4); end
                RS_PS4: begin ps_r <= ps_w[17:0]; mq(ps_w[17:0], ps_w[17:0], RS_LF1); end
                RS_LF1: begin
                    acc <= perp2_w;
                    mq(nday_w[17:0], 18'sd10, RS_LF2);
                end
                RS_LF2: begin
                    tmp0 <= lf1_w[17:0];
                    if (ps_r < 18'sd0 && acc < 36'sd35569296)
                        mq(lf1_w[17:0], 18'sd20, RS_LF3);
                    else st <= RS_LFSET;
                end
                RS_LF3: begin tmp0 <= m_sr8[17:0]; st <= RS_LFSET; end
                RS_LFSET: begin
                    if (tmp0_36 > 36'sd256) lf_r <= 9'd256;
                    else if (tmp0_36 < 36'sd0) lf_r <= 9'd0;
                    else lf_r <= tmp0_36[8:0];
                    mq($signed({9'b0, day_r}), 18'sd192, RS_DAYF1);
                end
                RS_DAYF1: begin
                    dayf_r <= 9'd64 + {1'b0, m_sr8[7:0]};
                    mq($signed({9'b0, night_r}), 18'sd192, RS_NCO0);
                end
                RS_NCO0: begin
                    ncoef_r <= {1'b0, m_sr8[7:0]};
                    mq({9'b0, a256_r}, {9'b0, lf_r}, RS_AF);
                end
                RS_AF: begin
                    a_f_r <= m_sr8[8:0];
                    if (hitp_r && (tp_r < trv_r)) st <= OUTSET;
                    else begin ch <= 2'd0; st <= RS_CH0; end
                end
                RS_CH0: mq(warm_c, {9'b0, dayf_r}, RS_CH1);
                RS_CH1: begin acc <= m_sr8; mq(cool_c, {9'b0, ncoef_r}, RS_CH2); end
                RS_CH2: begin
                    mq($signed({10'b0, clip8v(rcol_w)}) - ctx_c, {9'b0, a_f_r}, RS_CH3);
                end
                RS_CH3: begin
                    case (ch)
                        2'd0: rgb_r[23:16] <= clip8v($signed({28'b0, rgb_r[23:16]}) + m_sr8);
                        2'd1: rgb_r[15:8]  <= clip8v($signed({28'b0, rgb_r[15:8]}) + m_sr8);
                        default: rgb_r[7:0] <= clip8v($signed({28'b0, rgb_r[7:0]}) + m_sr8);
                    endcase
                    if (ch == 2'd2) st <= OUTSET;
                    else begin ch <= ch + 2'd1; st <= RS_CH0; end
                end
                // ---------------- shared service helpers
                ST_MREQ: if (m_req_ready) st <= ST_MWAIT;
                ST_MWAIT: if (m_resp_valid) begin mres <= m_resp_p; st <= mret; end
                ST_DIVST: st <= ST_DIVW;
                ST_DIVW: if (div_done) begin div_res <= div_q; st <= div_ret; end
                ST_NZREQ: if (nz_req_ready) st <= ST_NZWAIT;
                ST_NZWAIT: if (nz_resp_valid && nz_resp_tag == 2'd2) begin
                    nz_n_r <= nz_resp_n; st <= nz_ret;
                end
                ST_AUXQ: if (aux_req_ready) st <= ST_AUXW;
                ST_AUXW: if (aux_resp_valid && aux_resp_port == 2'd1) begin
                    aux_val <= aux_resp_data; st <= aux_ret;
                end
                SS_GO: begin
                    if (ss_diff_w <= 28'sd0) begin ss_res <= 9'd0; st <= ss_ret; end
                    else if (ss_diff_w >= ss_D) begin ss_res <= 9'd256; st <= ss_ret; end
                    else begin
                        div_a_r <= {ss_diff_w, 8'b0};
                        div_b_r <= ss_D[26:0];
                        div_ret <= SS_D;
                        st <= ST_DIVST;
                    end
                end
                SS_D: begin
                    if (div_res >= 26'sd256) begin ss_res <= 9'd256; st <= ss_ret; end
                    else begin
                        aux_addr_r <= {2'b11, div_res[7:0]};
                        aux_ret <= SS_A;
                        st <= ST_AUXQ;
                    end
                end
                SS_A: begin ss_res <= aux_val; st <= ss_ret; end
                OUTSET: begin out_rgb <= rgb_r; out_valid <= 1'b1; st <= WAITOUT; end
                WAITOUT: if (out_ready) begin out_valid <= 1'b0; st <= ST_IDLE; end
                default: st <= ST_IDLE;
            endcase
        end
    end
endmodule
