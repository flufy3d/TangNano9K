// VISTA land shading engine (Step 3c): bit-exact model/vista.py::shade_world land branch
// (normals, shadow_land, albedo layers, lighting and fog).
module vista_land (
    input  wire               clk,
    input  wire               rst,
    input  wire               in_valid,
    output wire               in_ready,
    input  wire [14:0]        in_pix,
    input  wire signed [17:0] in_hx,
    input  wire signed [17:0] in_hy,
    input  wire signed [17:0] in_hz,
    input  wire [14:0]        in_t,
    input  wire signed [15:0] env_sun_x, env_sun_y, env_sun_z,
    input  wire [7:0]         env_amb_r, env_amb_g, env_amb_b,
    input  wire [7:0]         env_sunterm_r, env_sunterm_g, env_sunterm_b,
    input  wire [7:0]         env_fogc_r, env_fogc_g, env_fogc_b,
    input  wire [7:0]         env_zen_r, env_zen_g, env_zen_b,
    input  wire [8:0]         env_day,
    output wire               h_req_valid,
    input  wire               h_req_ready,
    output reg  signed [19:0] h_req_x = 0, h_req_z = 0,
    input  wire               h_rsp_valid,
    input  wire signed [15:0] h_rsp_h,
    output wire               n_req_valid,
    input  wire               n_req_ready,
    output wire [1:0]         n_req_tag,
    output wire [35:0]        n_req_l2,
    output wire               n_req_sqrt,
    output wire signed [17:0] hold_a, hold_b, hold_c,
    input  wire               n_resp_valid,
    input  wire [1:0]         n_resp_tag,
    input  wire signed [15:0] n_resp_qa, n_resp_qb, n_resp_qc,
    input  wire [17:0]        n_resp_sqrt,
    output wire               m_req_valid,
    input  wire               m_req_ready,
    output wire signed [17:0] m_req_a, m_req_b,
    input  wire               m_resp_valid,
    input  wire signed [35:0] m_resp_p,
    output wire               nz_req_valid,
    input  wire               nz_req_ready,
    output wire [1:0]         nz_req_tag,
    output wire signed [19:0] nz_x, nz_z,
    output wire [2:0]         nz_k,
    output wire [5:0]         nz_ox, nz_oz,
    input  wire               nz_resp_valid,
    input  wire [1:0]         nz_resp_tag,
    input  wire [7:0]         nz_resp_n,
    output wire               aux_req_valid,
    input  wire               aux_req_ready,
    output reg  [9:0]         aux_addr = 0,
    input  wire               aux_resp_valid,
    input  wire [1:0]         aux_resp_port,
    input  wire [8:0]         aux_resp_data,
    input  wire               sst_we,
    input  wire [8:0]         sst_waddr,
    input  wire [8:0]         sst_wdata,
    output reg                px_valid = 0,
    input  wire               px_ready,
    output wire [7:0]         px_x,
    output wire [6:0]         px_y,
    output reg  [23:0]        px_rgb = 0
);
    localparam [6:0]
        ST_IDLE=7'd0, ST_HREQ=7'd1, ST_HWAIT=7'd2, ST_MREQ=7'd3, ST_MWAIT=7'd4,
        ST_AUXREQ=7'd5, ST_AUXWAIT=7'd6, ST_NZREQ=7'd7, ST_NZWAIT=7'd8,
        ST_NREQ=7'd9, ST_NWAIT=7'd10,
        ST_SS_D=7'd11, ST_SS_T=7'd12, ST_SS_RD=7'd13, ST_SS_USE=7'd14,
        ST_N_HX=7'd20, ST_N_HZ=7'd21, ST_N_SQ1=7'd22, ST_N_SQ2=7'd23,
        ST_N_DONE=7'd24, ST_N_DOT1=7'd25, ST_N_DOT2=7'd26, ST_N_DOT3=7'd27,
        ST_SH_QB=7'd30, ST_SH_GB=7'd31, ST_SH_HG=7'd34,
        ST_SH_FIN=7'd35, ST_SH_DONE=7'd36, ST_SH_PUT=7'd37,
        ST_N_BGWAIT=7'd38, ST_BATCH=7'd39,
        ST_TEX_CN=7'd40, ST_TEX_CNW=7'd41, ST_TEX_CN2W=7'd42,
        ST_A_INIT=7'd50, ST_A_SS1=7'd51, ST_A_SS2=7'd52, ST_A_GRM=7'd53,
        ST_A_SS3=7'd54, ST_A_TG2=7'd55, ST_GRS_PREP=7'd56, ST_GRS_LOOP=7'd57,
        ST_A_SD1=7'd58, ST_A_SD2=7'd59, ST_A_SD3=7'd60, ST_SND_PREP=7'd61, ST_SND_LOOP=7'd62,
        ST_RPH_W=7'd64, ST_A_TR1=7'd65, ST_A_TR2=7'd66,
        ST_RKB_PREP=7'd67, ST_RKB_LOOP=7'd68, ST_RKC_PREP=7'd69, ST_RKC_LOOP=7'd70,
        ST_RKD_PREP=7'd71, ST_RKD_LOOP=7'd72,
        ST_SNOW_M=7'd73, ST_SNOW_SST=7'd74, ST_SNOW_RD=7'd75, ST_SNOW_USE=7'd76,
        ST_SNOW_F1=7'd77, ST_SNOW_F2=7'd78, ST_SNOW_F3=7'd79,
        ST_SNW_PREP=7'd80, ST_SNW_LOOP=7'd81,
        ST_LM0=7'd82, ST_LM1=7'd83, ST_RM0=7'd84, ST_RM1=7'd85,
        ST_LIT_DIR=7'd87, ST_LIT_TERR=7'd88, ST_LIT_AZ=7'd89, ST_LIT_RIM=7'd90,
        ST_FOG_W=7'd92, ST_FG_PREP=7'd93, ST_FG_LOOP=7'd94,
        ST_OUT=7'd95, ST_WAIT_PX=7'd96,
        ST_N_GX=7'd97, ST_SH_LIM=7'd98, ST_SH_DST=7'd99,
        ST_PH_B=7'd100, ST_PH_C=7'd101, ST_A_GFAC=7'd102,
        ST_LM2=7'd103, ST_SNOW_LINE=7'd104, ST_N_GZ=7'd105, ST_LIT_T=7'd86, ST_SNOW_SS=7'd106;

    reg [6:0] st = ST_IDLE;
    reg [6:0] hret = 0, mret = 0, nret = 0, aret = 0, ssret = 0;

    reg [14:0] pix_r = 0;
    reg signed [17:0] hx = 0, hy = 0, hz = 0;
    reg [14:0] thit = 0;
    reg signed [15:0] hsx = 0;
    reg signed [17:0] gx = 0, gz = 0;
    reg [7:0] ndl8 = 0, slope8 = 0;
    reg [8:0] sh8 = 0;
    reg [7:0] cn = 0, cn2 = 0;
    reg signed [15:0] h_res = 0;
    reg signed [17:0] ma18 = 0, mb18 = 0;
    reg signed [35:0] mres = 0;
    reg [35:0] n_l2 = 0;
    reg n_sqrt = 0;
    reg signed [15:0] nrqa = 0, nrqb = 0, nrqc = 0;
    reg [17:0] nrsqrt = 0;
    reg signed [8:0] ares = 0;
    // sstep subroutine: shared parameter lookup by 3-bit operation code
    reg signed [17:0] ss_x = 0;
    reg [2:0] ss_op = 0;
    reg [8:0] ss_res = 0;
    reg [41:0] ssp;
    always @(*) begin
        case (ss_op)
            3'd0: ssp = {12'd102, 10'd461, 15'd2275,  5'd12};
            3'd1: ssp = {12'd1664,10'd768, 15'd683,   5'd11};
            3'd2: ssp = {12'd89,  10'd69,  15'd7599,  5'd11};
            3'd3: ssp = {12'd13,  10'd217, 15'd19329, 5'd14};
            3'd4: ssp = {12'd64,  10'd64,  15'd1024,  5'd8};
            3'd5: ssp = {12'd64,  10'd76,  15'd1725,  5'd9};
            3'd6: ssp = {12'd2176,10'd896, 15'd2341,  5'd13};
            default: ssp = {12'd215,10'd36,15'd1821, 5'd8};
        endcase
    end
    wire [11:0] ss_lo_w = ssp[41:30];
    wire [9:0]  ss_D_w  = ssp[29:20];
    wire [14:0] ss_M_w  = ssp[19:5];
    wire [4:0]  ss_sh   = ssp[4:0];
    wire signed [17:0] ss_lo = {6'b0, ss_lo_w};
    wire signed [17:0] ss_D  = {8'b0, ss_D_w};
    wire signed [17:0] ss_M  = {3'b0, ss_M_w};
    // shadow
    reg [8:0] sh_soft = 0;
    reg signed [15:0] sh_st = 0;
    reg [3:0] sh_step = 0;
    reg signed [19:0] sqx = 0, sqy = 0, sqz = 0;
    reg [1:0] sh_qsend = 0, sh_qrecv = 0, sh_qlast = 0;
    reg [1:0] sh_gsend = 0;
    reg       sh_glast = 0;
    reg [9:0] sh_dst_r = 0;
    // colours / misc
    reg [7:0] alb_r = 0, alb_g = 0, alb_b = 0;
    reg [7:0] tmpc_r = 0, tmpc_g = 0, tmpc_b = 0;
    reg [7:0] tmpd_r = 0, tmpd_g = 0, tmpd_b = 0;
    reg signed [11:0] terr_r = 0, terr_g = 0, terr_b = 0;
    reg [1:0] ch = 0;
    reg [8:0] gfac = 0, tg = 0, ts = 0, trock = 0, t1 = 0, tr1 = 0;
    reg [7:0] strata = 0, fog8 = 0;
    reg [8:0] sn = 0, snow_fac = 0, snow_amt = 0;
    reg [7:0] rm_v = 0;
    reg [8:0] light_amt = 0;
    reg [7:0] rim_amt = 0;

    reg signed [15:0] gap_r = 0;
    reg [7:0] ph_a = 0;
    reg signed [13:0] snow_line_r = 0;
    reg nr_pending = 0, nr_got = 0;
    // background texture-noise driver: starts both noise2 calls at pixel accept so
    // they overlap normals and the shadow loop
    localparam [2:0] NZ_IDLE=3'd0, NZ_CN_REQ=3'd1, NZ_CN_WAIT=3'd2,
                     NZ_CN2_REQ=3'd3, NZ_CN2_WAIT=3'd4, NZ_DONE=3'd5;
    reg [2:0] nzbg_st = NZ_IDLE;
    reg h2_pending = 0;
    reg [1:0] h_dual = 0;
    // channel-parallel batch sequencer (11 phases of 3 independent channel products)
    reg [3:0] b_op = 0;
    reg [1:0] b_send = 0, b_recv = 0, b_last = 0;

    assign in_ready = (st == ST_IDLE) && !px_valid;
    assign px_x = pix_r[7:0];
    assign px_y = pix_r[14:8];

    assign h_req_valid = (st == ST_HREQ) || ((st == ST_HWAIT) && h2_pending);
    wire sh_q_req = (st == ST_SH_QB) && (sh_qsend != 2'd3);
    wire sh_g_req = (st == ST_SH_GB) && (sh_gsend != 2'd2);
    wire b_req = (st == ST_BATCH) && (b_send != 2'd3);
    assign m_req_valid = (st == ST_MREQ) | sh_q_req | sh_g_req | b_req;
    wire signed [17:0] sx18 = {{2{env_sun_x[15]}}, env_sun_x};
    wire signed [17:0] sy18 = {{2{env_sun_y[15]}}, env_sun_y};
    wire signed [17:0] sz18 = {{2{env_sun_z[15]}}, env_sun_z};
    wire signed [17:0] st18 = {{2{sh_st[15]}}, sh_st};
    wire signed [17:0] gap18 = {{2{gap_r[15]}}, gap_r};

    // batch operand selection (by phase op and channel send index)
    wire [7:0] b_alb = sel_rgb(b_send, alb_r, alb_g, alb_b);
    wire [7:0] b_tmpc = sel_rgb(b_send, tmpc_r, tmpc_g, tmpc_b);
    wire [7:0] b_tmpd = sel_rgb(b_send, tmpd_r, tmpd_g, tmpd_b);
    wire [7:0] b_stc = sel_rgb(b_send, env_sunterm_r, env_sunterm_g, env_sunterm_b);
    wire [7:0] b_ambc = sel_rgb(b_send, env_amb_r, env_amb_g, env_amb_b);
    wire [7:0] b_zenc = sel_rgb(b_send, env_zen_r, env_zen_g, env_zen_b);
    wire [7:0] b_fcc = sel_rgb(b_send, env_fogc_r, env_fogc_g, env_fogc_b);
    wire signed [11:0] b_terr = (b_send == 2'd0) ? terr_r :
                                (b_send == 2'd1) ? terr_g : terr_b;
    wire signed [19:0] b_sq = (b_send == 2'd0) ? sqx :
                              (b_send == 2'd1) ? sqy : sqz;
    wire [8:0] b_ambd = {1'b0, b_ambc} + b_sq[8:0];
    wire signed [12:0] b_dif = $signed({5'b0, b_fcc}) - $signed({b_terr[11], b_terr});
    wire signed [9:0] b_dif10 = $signed(b_dif[9:0]);

    reg signed [17:0] b_req_a, b_req_b;
    always @(*) begin
        b_req_a = 18'sd0; b_req_b = 18'sd0;
        case (b_op)
            4'd0: begin // grass blend
                b_req_a = $signed({10'b0, grass_fn(b_send, gfac)}) - $signed({10'b0, b_alb});
                b_req_b = $signed({9'b0, tg});
            end
            4'd1: begin // sand blend
                b_req_a = $signed({10'b0, sand_fn(b_send)}) - $signed({10'b0, b_alb});
                b_req_b = $signed({9'b0, ts});
            end
            4'd2: begin // rock base colour
                b_req_a = $signed({10'b0, rockdiff_fn(b_send)});
                b_req_b = $signed({10'b0, cn2});
            end
            4'd3: begin // rock strata shading
                b_req_a = $signed({10'b0, b_tmpc});
                b_req_b = $signed({10'b0, strata});
            end
            4'd4: begin // rock blend
                b_req_a = $signed({10'b0, b_tmpd}) - $signed({10'b0, b_alb});
                b_req_b = $signed({9'b0, trock});
            end
            4'd5: begin // snow blend
                b_req_a = $signed({10'b0, snow_fn(b_send)}) - $signed({10'b0, b_alb});
                b_req_b = $signed({9'b0, snow_amt});
            end
            4'd6: begin // lighting direct sun product
                b_req_a = $signed({10'b0, b_stc});
                b_req_b = $signed({9'b0, light_amt});
            end
            4'd7: begin // ambient + direct times albedo
                b_req_a = $signed({10'b0, b_alb});
                b_req_b = $signed({9'b0, b_ambd});
            end
            4'd8: begin // albedo * zenith for sky rim
                b_req_a = $signed({10'b0, b_alb});
                b_req_b = $signed({10'b0, b_zenc});
            end
            4'd9: begin // rim term
                b_req_a = $signed({1'b0, b_sq[16:0]});
                b_req_b = $signed({10'b0, rim_amt});
            end
            default: begin // fog
                b_req_a = {{8{b_dif10[9]}}, b_dif10};
                b_req_b = $signed({10'b0, fog8});
            end
        endcase
    end
    assign m_req_a = (st == ST_MREQ) ? ma18 :
                     (st == ST_SH_QB) ? ((sh_qsend == 2'd0) ? sx18 :
                                         (sh_qsend == 2'd1) ? sz18 : sy18) :
                     (st == ST_BATCH) ? b_req_a : gap18;
    assign m_req_b = (st == ST_MREQ) ? mb18 :
                     (st == ST_SH_QB) ? st18 :
                     (st == ST_BATCH) ? b_req_b :
                     (sh_gsend[0] == 1'b0 ? 18'sd358 : 18'sd205);
    assign aux_req_valid = (st == ST_AUXREQ);
    assign nz_req_valid = (nzbg_st == NZ_CN_REQ) || (nzbg_st == NZ_CN2_REQ);
    assign nz_req_tag = 2'd0;
    assign nz_x = {{2{hx[17]}}, hx};
    assign nz_z = {{2{hz[17]}}, hz};
    assign nz_k = (nzbg_st == NZ_CN_REQ) ? 3'd3 : 3'd1;
    assign nz_ox = (nzbg_st == NZ_CN_REQ) ? 6'd13 : 6'd2;
    assign nz_oz = (nzbg_st == NZ_CN_REQ) ? 6'd27 : 6'd3;
    assign n_req_valid = (st == ST_NREQ);
    assign n_req_tag = 2'd1;
    assign n_req_l2 = n_l2;
    assign n_req_sqrt = n_sqrt;
    assign hold_a = gx;
    assign hold_b = 18'sd256;
    assign hold_c = gz;

    // ------------------------------------------------------------ channel muxes
    wire [1:0] chn = (ch == 2'd2) ? 2'd0 : (ch + 2'd1);
    function [7:0] sel_rgb;
        input [1:0] c;
        input [7:0] r, g, b;
        begin
            if (c == 2'd0) sel_rgb = r;
            else if (c == 2'd1) sel_rgb = g;
            else sel_rgb = b;
        end
    endfunction
    function [7:0] grass_fn;
        input [1:0] c;
        input [8:0] gf;
        reg [16:0] v;
        begin
            if (c == 2'd0) begin
                v = ({8'b0, gf} << 6);
                grass_fn = v[15:8];
            end else if (c == 2'd1) begin
                v = ({8'b0, gf} << 6) + ({8'b0, gf} << 3) + ({8'b0, gf} << 2) +
                    ({8'b0, gf} << 1) + {8'b0, gf};
                grass_fn = v[15:8];
            end else begin
                v = ({8'b0, gf} << 5) + ({8'b0, gf} << 2) + ({8'b0, gf} << 1);
                grass_fn = v[15:8];
            end
        end
    endfunction
    function [7:0] sand_fn; input [1:0] c;
        begin sand_fn = (c==0)?8'd148:(c==1)?8'd128:8'd87; end
    endfunction
    function [7:0] snow_fn; input [1:0] c;
        begin snow_fn = (c==1)?8'd235:8'd240; end
    endfunction
    function [7:0] rocklo_fn; input [1:0] c;
        begin rocklo_fn = (c==0)?8'd77:(c==1)?8'd59:8'd48; end
    endfunction
    function [7:0] rockdiff_fn; input [1:0] c;
        begin rockdiff_fn = (c==0)?8'd112:(c==1)?8'd86:8'd59; end
    endfunction

    wire [7:0] amb_c = sel_rgb(ch, env_amb_r, env_amb_g, env_amb_b);
    wire [7:0] st_c = sel_rgb(ch, env_sunterm_r, env_sunterm_g, env_sunterm_b);
    wire [7:0] fc_c = sel_rgb(ch, env_fogc_r, env_fogc_g, env_fogc_b);
    wire [7:0] zen_c = sel_rgb(ch, env_zen_r, env_zen_g, env_zen_b);
    wire [7:0] alb_c = sel_rgb(ch, alb_r, alb_g, alb_b);
    wire signed [11:0] terr_c = (ch == 2'd0) ? terr_r : (ch == 2'd1) ? terr_g : terr_b;
    wire [7:0] tmpc_c = sel_rgb(ch, tmpc_r, tmpc_g, tmpc_b);
    wire [7:0] tmpd_c = sel_rgb(ch, tmpd_r, tmpd_g, tmpd_b);

    function [7:0] clip8_21;
        input signed [20:0] v;
        begin
            if (v > 21'sd255) clip8_21 = 8'd255;
            else if (v < 21'sd0) clip8_21 = 8'd0;
            else clip8_21 = v[7:0];
        end
    endfunction
    function [7:0] blend8;
        input [7:0] dst;
        input signed [19:0] add;
        reg signed [20:0] v;
        begin
            v = $signed({13'b0, dst}) + $signed({{1{add[19]}}, add});
            if (v > 21'sd255) blend8 = 8'd255;
            else if (v < 21'sd0) blend8 = 8'd0;
            else blend8 = v[7:0];
        end
    endfunction

    // batch response helpers computed directly from the shared multiplier product
    wire [35:0] mrp_u = m_resp_p;
    wire signed [35:0] mrp_sr8s = m_resp_p >>> 8;
    wire [35:0] mrp_sr8u = mrp_u >> 8;
    wire [35:0] mrp_sr16 = mrp_u >> 16;
    wire signed [19:0] mrp_cadd = $signed({{10{mrp_sr8s[9]}}, mrp_sr8s[9:0]});
    wire [7:0] b_last_alb = sel_rgb(b_last, alb_r, alb_g, alb_b);
    wire [7:0] b_last_blend = blend8(b_last_alb, mrp_cadd);
    wire signed [11:0] b_last_terr = (b_last == 2'd0) ? terr_r :
                                     (b_last == 2'd1) ? terr_g : terr_b;
    wire [7:0] b_last_fog = clip8_21($signed({{9{b_last_terr[11]}}, b_last_terr}) +
                                     $signed({{11{mrp_sr8s[9]}}, mrp_sr8s[9:0]}));
    wire [11:0] mrp_terr_clamp = (mrp_sr8u[8:0] > 9'd255) ? 12'd255 :
                                 {3'b0, mrp_sr8u[7:0]};
    wire [11:0] mrp_rim_add = mrp_sr16[11:0];
    wire signed [12:0] mrp_terr_rim = $signed({b_last_terr[11], b_last_terr}) +
                                      $signed({1'b0, mrp_rim_add[11:0]});

    // ------------------------------------------------------------ arithmetic wires
    wire signed [19:0] hy20 = {{2{hy[17]}}, hy};
    wire signed [19:0] hx20 = {{2{hx[17]}}, hx};
    wire signed [19:0] hz20 = {{2{hz[17]}}, hz};
    wire signed [19:0] dx_h = {{4{hsx[15]}}, hsx} - hy20;
    wire signed [19:0] dz_h = {{4{h_res[15]}}, h_res} - hy20;
    wire signed [31:0] dx32 = {{12{dx_h[19]}}, dx_h};
    wire signed [31:0] dz32 = {{12{dz_h[19]}}, dz_h};
    wire [35:0] mres_u = mres;
    wire signed [35:0] mres_sr8s = mres >>> 8;
    wire signed [35:0] gx_neg_w = -mres_sr8s;
    wire signed [35:0] gz_neg_w = -mres_sr8s;

    wire signed [35:0] dot_full = $signed(n_l2) + mres;
    wire signed [35:0] ndl_shift = dot_full >>> 22;
    wire [7:0] ndl_w = (ndl_shift <= 36'sd0) ? 8'd0 :
                       (ndl_shift >= 36'sd255) ? 8'd255 : ndl_shift[7:0];
    wire signed [17:0] ny_shift = {{2{nrqb[15]}}, nrqb} >>> 7;
    wire signed [17:0] slope_raw = 18'sd255 - ny_shift;
    wire [7:0] slope_w = (slope_raw <= 18'sd0) ? 8'd0 :
                         (slope_raw >= 18'sd255) ? 8'd255 : slope_raw[7:0];

    // shadow wires (use sqy, h_res)
    wire signed [35:0] mres_sh15 = mres >>> 15;
    wire signed [19:0] mdelta = mres_sh15[19:0];
    wire signed [19:0] qx_w = hx20 + mdelta;
    wire signed [19:0] qy_w = hy20 + mdelta;
    wire signed [19:0] qz_w = hz20 + mdelta;
    // direct response versions for batched shadow requests (response not held in mres)
    wire signed [35:0] mp_sh15 = m_resp_p >>> 15;
    wire signed [19:0] mdelta_p = mp_sh15[19:0];
    wire signed [19:0] qx_p = hx20 + mdelta_p;
    wire signed [19:0] qy_p = hy20 + mdelta_p;
    wire signed [19:0] qz_p = hz20 + mdelta_p;
    wire signed [35:0] lim_raw_p = m_resp_p >>> 8;
    wire [8:0] lim_p = (lim_raw_p <= 36'sd0) ? 9'd0 :
                       (lim_raw_p >= 36'sd256) ? 9'd256 : lim_raw_p[8:0];
    wire [8:0] soft_new_p = (lim_p < sh_soft) ? lim_p : sh_soft;
    wire signed [35:0] dst_raw_p = m_resp_p >>> 8;
    wire [9:0] dst_p = (dst_raw_p < 36'sd46) ? 10'd46 :
                       (dst_raw_p > 36'sd614) ? 10'd614 : dst_raw_p[9:0];
    wire signed [19:0] gy20 = h_res[15] ? 20'sd0 : $signed({4'b0, h_res});
    wire signed [19:0] gap_w = sqy - gy20;
    wire signed [15:0] gap16_w = gap_w[15:0];
    wire signed [35:0] lim_raw = mres >>> 8;
    wire [8:0] lim_w = (lim_raw <= 36'sd0) ? 9'd0 :
                       (lim_raw >= 36'sd256) ? 9'd256 : lim_raw[8:0];
    wire [8:0] soft_new = (lim_w < sh_soft) ? lim_w : sh_soft;
    wire signed [35:0] dst_raw = mres >>> 8;
    wire [9:0] dst_w = (dst_raw < 36'sd46) ? 10'd46 :
                       (dst_raw > 36'sd614) ? 10'd614 : dst_raw[9:0];
    wire signed [15:0] st2_sh = sh_st + $signed({6'b0, sh_dst_r});
    wire [35:0] mres_sr8u = mres_u >> 8;

    // gfac / phase / strata / snow (products via shared DSP multiplier)
    wire signed [8:0] sin_sh = ares >>> 2;
    wire [7:0] strata_val = 8'd207 + sin_sh[7:0];

    wire signed [9:0] cnm128 = $signed({2'b0, cn}) - 10'sd128;
    wire signed [18:0] snow_diff = $signed({1'b0, hy}) - $signed({{5{snow_line_r[13]}}, snow_line_r});
    wire [9:0] snow_sd_w = (snow_diff <= 19'sd0) ? 10'd0 :
                           (snow_diff >= 19'sd563) ? 10'd563 : snow_diff[9:0];
    wire signed [13:0] snow_line_new = 14'sd2048 + $signed(mres_sr8s[13:0]);
    wire signed [18:0] snow_diff_new = $signed({1'b0, hy}) - $signed({{5{snow_line_new[13]}}, snow_line_new});
    wire [9:0] snow_sd_new = (snow_diff_new <= 19'sd0) ? 10'd0 :
                             (snow_diff_new >= 19'sd563) ? 10'd563 : snow_diff_new[9:0];
    wire [9:0] trock_sum = {1'b0, tr1} + {1'b0, ss_res};
    wire [8:0] srev_val = 9'd256 - ss_res;
    wire [17:0] srev176 = ({9'b0, srev_val} << 7) + ({9'b0, srev_val} << 5) +
                          ({9'b0, srev_val} << 4);
    wire [8:0] snowfac_w = 9'd80 + {1'b0, srev176[15:8]};

    // lighting scalar helpers
    wire [8:0] light_amt_w = {1'b0, mres_sr8u[8:0]};
    wire [13:0] rim_raw = ({6'b0, rm_v} << 5) + ({6'b0, rm_v} << 3) + {6'b0, rm_v};
    wire [7:0] rim_amt_w = {2'b0, rim_raw[13:8]};

    // lighting/fog channel wires
    wire [8:0] ambd_w = {1'b0, amb_c} + mres_sr8u[8:0];
    wire signed [12:0] dif_cur = $signed({5'b0, fc_c}) - $signed({terr_c[11], terr_c});
    wire signed [9:0] dif_cur10 = $signed(dif_cur[9:0]);
    wire [7:0] fidx_w = thit[14:7];
    wire [35:0] mres_sr18 = mres_u >> 18;
    wire [35:0] mres_sr16 = mres_u >> 16;
    wire [11:0] rim_add_w = mres_sr16[11:0];
    wire signed [12:0] terr_plus_rim = $signed({terr_c[11], terr_c}) + $signed({1'b0, rim_add_w[11:0]});
    wire signed [19:0] cadd20 = $signed({{10{mres_sr8s[9]}}, mres_sr8s[9:0]});
    wire signed [20:0] terr_fog_sum = $signed({{9{terr_c[11]}}, terr_c}) + $signed({{11{mres_sr8s[9]}}, mres_sr8s[9:0]});
    wire [7:0] blend_c = blend8(alb_c, cadd20);
    wire [7:0] fog_out_c = clip8_21(terr_fog_sum);
    wire [11:0] terr_clamp_w = (mres_sr8u[8:0] > 9'd255) ? 12'd255 : {3'b0, mres_sr8u[7:0]};

    // sstep clamp and result index
    wire signed [17:0] ss_diff = ss_x - ss_lo;
    wire signed [17:0] ss_clamp = (ss_diff <= 18'sd0) ? 18'sd0 :
                                  (ss_diff >= ss_D) ? ss_D : ss_diff;
    wire [35:0] ss_prod_sh = mres_u >> ss_sh;


    task set_alb;
        input [1:0] c; input [7:0] v;
        begin
            if (c==2'd0) alb_r <= v; else if (c==2'd1) alb_g <= v; else alb_b <= v;
        end
    endtask
    always @(posedge clk) begin
        if (rst) begin
            st <= ST_IDLE; px_valid <= 0; px_rgb <= 0;
            hx<=0; hy<=0; hz<=0; thit<=0; pix_r<=0; hsx<=0; gx<=0; gz<=0;
            ndl8<=0; slope8<=0; sh8<=0; cn<=0; cn2<=0; h_res<=0;
            ma18<=0; mb18<=0; mres<=0; n_l2<=0; n_sqrt<=0; nrqa<=0; nrqb<=0; nrqc<=0; nrsqrt<=0;
            ares<=0; ss_x<=0; ss_op<=0; ss_res<=0;
            sh_soft<=0; sh_st<=0; sh_step<=0; sqx<=0; sqy<=0; sqz<=0;
            sh_qsend<=0; sh_qrecv<=0; sh_qlast<=0; sh_gsend<=0; sh_glast<=0; sh_dst_r<=0;
            alb_r<=0; alb_g<=0; alb_b<=0; tmpc_r<=0; tmpc_g<=0; tmpc_b<=0; tmpd_r<=0; tmpd_g<=0; tmpd_b<=0;
            terr_r<=0; terr_g<=0; terr_b<=0; ch<=0;
            gfac<=0; tg<=0; ts<=0; trock<=0; t1<=0; tr1<=0; strata<=0; fog8<=0;
            sn<=0; snow_fac<=0; snow_amt<=0; rm_v<=0; light_amt<=0; rim_amt<=0;
            gap_r<=0; ph_a<=0; snow_line_r<=0;
            nr_pending<=0; nr_got<=0; nzbg_st<=NZ_IDLE; cn<=0; cn2<=0;
            h2_pending<=0; h_dual<=0;
            b_op<=0; b_send<=0; b_recv<=0; b_last<=0;
            hret<=0; mret<=0; nret<=0; aret<=0; ssret<=0;
            h_req_x<=0; h_req_z<=0; aux_addr<=0;
        end else begin
            // normal-vector normalization result arrives asynchronously while the
            // shadow loop keeps the engine busy
            if (nr_pending && n_resp_valid && n_resp_tag == 2'd1) begin
                nrqa <= n_resp_qa; nrqb <= n_resp_qb; nrqc <= n_resp_qc;
                nr_pending <= 1'b0; nr_got <= 1'b1;
            end
            // background texture-noise driver
            case (nzbg_st)
                NZ_CN_REQ: if (nz_req_ready) nzbg_st <= NZ_CN_WAIT;
                NZ_CN_WAIT: if (nz_resp_valid && nz_resp_tag == 2'd0) begin
                    cn <= nz_resp_n; nzbg_st <= NZ_CN2_REQ;
                end
                NZ_CN2_REQ: if (nz_req_ready) nzbg_st <= NZ_CN2_WAIT;
                NZ_CN2_WAIT: if (nz_resp_valid && nz_resp_tag == 2'd0) begin
                    cn2 <= nz_resp_n; nzbg_st <= NZ_DONE;
                end
                default: ;
            endcase
            // second prefetched normal-height request is driven while waiting for the first
            if ((st == ST_HWAIT) && h2_pending && h_req_ready) h2_pending <= 1'b0;
            case (st)
                // ---------------------------------------------- helpers
                ST_HWAIT: if (h_rsp_valid) begin
                    if (h_dual == 2'd2) begin
                        hsx <= h_rsp_h; h_dual <= 2'd1;
                    end else if (h_dual == 2'd1) begin
                        h_res <= h_rsp_h; h_dual <= 2'd0; st <= ST_N_HZ;
                    end else begin
                        h_res <= h_rsp_h; st <= hret;
                    end
                end
                ST_HREQ:  if (h_req_ready) begin
                    st <= ST_HWAIT;
                    if (h2_pending) begin h_req_x <= {{2{hx[17]}}, hx}; h_req_z <= hz20 + 20'sd90; end
                end
                ST_MWAIT: if (m_resp_valid) begin mres <= m_resp_p; st <= mret; end
                ST_MREQ:  if (m_req_ready) st <= ST_MWAIT;
                ST_AUXWAIT: if (aux_resp_valid && aux_resp_port == 2'd0) begin ares <= aux_resp_data; st <= aret; end
                ST_AUXREQ:  if (aux_req_ready) st <= ST_AUXWAIT;
                ST_NWAIT:  if (n_resp_valid && n_resp_tag == 2'd1) begin
                                nrqa <= n_resp_qa; nrqb <= n_resp_qb; nrqc <= n_resp_qc;
                                nrsqrt <= n_resp_sqrt; st <= nret;
                            end
                ST_NREQ:   if (n_req_ready) begin
                    if (!n_sqrt) begin
                        nr_pending <= 1'b1; nr_got <= 1'b0;
                        if (env_sun_y <= 16'sd0) st <= ST_N_BGWAIT;
                        else begin
                            sh_soft <= 9'd256; sh_st <= 16'sd46; sh_step <= 4'd0;
                            sh_qsend <= 0; sh_qrecv <= 0; sh_qlast <= 0;
                            st <= ST_SH_QB;
                        end
                    end else st <= ST_NWAIT;
                end
                ST_SS_D: begin
                    ma18 <= ss_clamp; mb18 <= ss_M; mret <= ST_SS_T; st <= ST_MREQ;
                end
                ST_SS_T: begin
                    if (ss_prod_sh[8:0] >= 9'd256) begin
                        ss_res <= 9'd256; st <= ssret;
                    end else begin
                        aux_addr <= {2'b11, ss_prod_sh[7:0]};
                        aret <= ST_SS_USE; st <= ST_AUXREQ;
                    end
                end
                ST_SS_USE: begin ss_res <= ares; st <= ssret; end

                ST_IDLE: begin
                    px_valid <= 1'b0;
                    if (in_valid && in_ready) begin
                        pix_r <= in_pix; hx <= in_hx; hy <= in_hy; hz <= in_hz; thit <= in_t;
                        h_req_x <= {{2{in_hx[17]}}, in_hx} + 20'sd90;
                        h_req_z <= {{2{in_hz[17]}}, in_hz};
                        h2_pending <= 1'b1; h_dual <= 2'd2;
                        nzbg_st <= NZ_CN_REQ;
                        hret <= ST_N_HX; st <= ST_HREQ;
                    end
                end
                // ---------------------------------------------- normals
                ST_N_HZ: begin
                    ma18 <= dx_h[17:0]; mb18 <= 18'sd728;
                    mret <= ST_N_GX; st <= ST_MREQ;
                end
                ST_N_GX: begin
                    gx <= gx_neg_w[17:0];
                    ma18 <= dz_h[17:0]; mb18 <= 18'sd728;
                    mret <= ST_N_GZ; st <= ST_MREQ;
                end
                ST_N_GZ: begin
                    gz <= gz_neg_w[17:0];
                    ma18 <= gx; mb18 <= gx;
                    mret <= ST_N_SQ1; st <= ST_MREQ;
                end
                ST_N_SQ1: begin
                    n_l2 <= mres[35:0];
                    ma18 <= gz; mb18 <= gz; mret <= ST_N_SQ2; st <= ST_MREQ;
                end
                ST_N_SQ2: begin
                    n_l2 <= n_l2 + mres[35:0] + 36'd65536;
                    n_sqrt <= 1'b0; nret <= ST_N_DONE; st <= ST_NREQ;
                end
                ST_N_BGWAIT: if (!nr_pending && nr_got) begin
                    nr_got <= 1'b0;
                    slope8 <= slope_w;
                    ma18 <= {{2{nrqa[15]}}, nrqa};
                    mb18 <= {{2{env_sun_x[15]}}, env_sun_x};
                    mret <= ST_N_DOT1; st <= ST_MREQ;
                end
                ST_N_DOT1: begin
                    n_l2 <= mres[35:0];
                    ma18 <= {{2{nrqb[15]}}, nrqb};
                    mb18 <= {{2{env_sun_y[15]}}, env_sun_y};
                    mret <= ST_N_DOT2; st <= ST_MREQ;
                end
                ST_N_DOT2: begin
                    n_l2 <= n_l2 + mres[35:0];
                    ma18 <= {{2{nrqc[15]}}, nrqc};
                    mb18 <= {{2{env_sun_z[15]}}, env_sun_z};
                    mret <= ST_N_DOT3; st <= ST_MREQ;
                end
                ST_N_DOT3: begin
                    ndl8 <= ndl_w;
                    if (env_sun_y <= 16'sd0) begin
                        sh8 <= 9'd0; st <= ST_TEX_CN;
                    end else st <= ST_SH_FIN;
                end
                // ---------------------------------------------- shadow
                // Three q vector products (x,z,y) are issued back-to-back to the shared
                // multiplier; responses arrive one clock later in the same order.
                ST_SH_QB: begin
                    if (sh_q_req && m_req_ready) begin
                        sh_qlast <= sh_qsend;
                        sh_qsend <= sh_qsend + 2'd1;
                    end
                    if (m_resp_valid) begin
                        case (sh_qlast)
                            2'd0: sqx <= qx_p;
                            2'd1: sqz <= qz_p;
                            default: sqy <= qy_p;
                        endcase
                        if (sh_qrecv == 2'd2) begin
                            sh_qrecv <= 2'd0;
                            h_req_x <= sqx;
                            h_req_z <= sqz;
                            hret <= ST_SH_HG;
                            st <= ST_HREQ;
                        end else sh_qrecv <= sh_qrecv + 2'd1;
                    end
                end
                ST_SH_HG: begin
                    gap_r <= gap16_w;
                    sh_gsend <= 0; sh_glast <= 0;
                    st <= ST_SH_GB;
                end
                // Two gap products (358 and 205) are issued back-to-back.
                ST_SH_GB: begin
                    if (sh_g_req && m_req_ready) begin
                        sh_glast <= sh_gsend[0];
                        sh_gsend <= sh_gsend + 2'd1;
                    end
                    if (m_resp_valid) begin
                        if (!sh_glast) sh_soft <= soft_new_p;
                        else begin
                            sh_dst_r <= dst_p;
                            st <= ST_SH_DST;
                        end
                    end
                end
                ST_SH_DST: begin
                    if ((gap_r < 16'sd5) || (sh_step == 4'd13) || (st2_sh > 16'sd4352))
                        st <= ST_N_BGWAIT;
                    else begin
                        sh_st <= st2_sh; sh_step <= sh_step + 4'd1;
                        sh_qsend <= 0; sh_qrecv <= 0; sh_qlast <= 0;
                        st <= ST_SH_QB;
                    end
                end
                ST_SH_FIN: begin
                    n_l2 <= {19'b0, sh_soft, 8'b0};
                    n_sqrt <= 1'b1; nret <= ST_SH_DONE; st <= ST_NREQ;
                end
                ST_SH_DONE: begin
                    ma18 <= $signed({9'b0, sh_soft});
                    mb18 <= $signed({9'b0, nrsqrt[8:0]});
                    mret <= ST_SH_PUT; st <= ST_MREQ;
                end
                ST_SH_PUT: begin sh8 <= mres_sr8u[8:0]; st <= ST_TEX_CN; end
                // ---------------------------------------------- textures
                ST_TEX_CN: if (nzbg_st == NZ_DONE) st <= ST_A_INIT;
                // ---------------------------------------------- albedo
                ST_A_INIT: begin
                    alb_r <= 8'd51; alb_g <= 8'd43; alb_b <= 8'd31;
                    ma18 <= $signed({10'b0, cn}); mb18 <= 18'sd179;
                    mret <= ST_A_GFAC; st <= ST_MREQ;
                end
                ST_A_GFAC: begin
                    gfac <= 9'd166 + {1'b0, mres_sr8u[7:0]};
                    ss_x <= hy; ss_op <= 3'd0; ssret <= ST_A_SS1; st <= ST_SS_D;
                end
                ST_A_SS1: begin
                    t1 <= ss_res;
                    ss_x <= hy; ss_op <= 3'd1; ssret <= ST_A_SS2; st <= ST_SS_D;
                end
                ST_A_SS2: begin
                    ma18 <= $signed({9'b0, t1});
                    mb18 <= $signed({9'b0, 9'd256 - ss_res});
                    mret <= ST_A_GRM; st <= ST_MREQ;
                end
                ST_A_GRM: begin
                    tg <= mres_sr8u[8:0];
                    ss_x <= {10'b0, slope8}; ss_op <= 3'd2; ssret <= ST_A_SS3; st <= ST_SS_D;
                end
                ST_A_SS3: begin
                    ma18 <= $signed({9'b0, tg});
                    mb18 <= $signed({9'b0, 9'd256 - ss_res});
                    mret <= ST_A_TG2; st <= ST_MREQ;
                end
                ST_A_TG2: begin
                    tg <= mres_sr8u[8:0];
                    ss_x <= hy; ss_op <= 3'd3; ssret <= ST_A_SD1; st <= ST_SS_D;
                end
                ST_A_SD1: begin
                    t1 <= ss_res;
                    ss_x <= {10'b0, slope8}; ss_op <= 3'd4; ssret <= ST_A_SD2; st <= ST_SS_D;
                end
                ST_A_SD2: begin
                    ma18 <= $signed({9'b0, 9'd256 - t1});
                    mb18 <= $signed({9'b0, 9'd256 - ss_res});
                    mret <= ST_A_SD3; st <= ST_MREQ;
                end
                ST_A_SD3: begin
                    ts <= mres_sr8u[8:0];
                    ma18 <= hy; mb18 <= 18'sd106;
                    mret <= ST_PH_B; st <= ST_MREQ;
                end
                ST_PH_B: begin
                    ph_a <= mres_sr8u[7:0];
                    ma18 <= $signed({10'b0, cn}); mb18 <= 18'sd204;
                    mret <= ST_PH_C; st <= ST_MREQ;
                end
                ST_PH_C: begin
                    aux_addr <= {2'b00, ph_a + mres_sr8u[7:0]};
                    aret <= ST_RPH_W; st <= ST_AUXREQ;
                end
                ST_RPH_W: begin
                    strata <= strata_val;
                    ss_x <= {10'b0, slope8}; ss_op <= 3'd5; ssret <= ST_A_TR1; st <= ST_SS_D;
                end
                ST_A_TR1: begin
                    tr1 <= ss_res;
                    ss_x <= hy; ss_op <= 3'd6; ssret <= ST_A_TR2; st <= ST_SS_D;
                end
                ST_A_TR2: begin
                    trock <= (trock_sum > 10'd256) ? 9'd256 : trock_sum[8:0];
                    st <= ST_SNOW_LINE;
                end
                // ---------------------------------------------- snow scalars
                ST_SNOW_LINE: begin
                    ma18 <= {{8{cnm128[9]}}, cnm128};
                    mb18 <= 18'sd900;
                    mret <= ST_SNOW_M; st <= ST_MREQ;
                end
                ST_SNOW_M: begin
                    snow_line_r <= snow_line_new;
                    ma18 <= $signed({8'b0, snow_sd_new});
                    mb18 <= 18'sd119199;
                    mret <= ST_SNOW_SST; st <= ST_MREQ;
                end
                ST_SNOW_SST: begin
                    if (mres_sr18[8:0] >= 9'd256) begin
                        sn <= 9'd256; st <= ST_SNOW_SS;
                    end else begin
                        aux_addr <= {2'b11, mres_sr18[7:0]};
                        aret <= ST_SNOW_USE; st <= ST_AUXREQ;
                    end
                end
                ST_SNOW_USE: begin sn <= ares; st <= ST_SNOW_SS; end
                ST_SNOW_SS: begin
                    ss_x <= {10'b0, slope8}; ss_op <= 3'd7;
                    ssret <= ST_SNOW_F1; st <= ST_SS_D;
                end
                ST_SNOW_F1: begin
                    snow_fac <= snowfac_w;
                    ma18 <= $signed({9'b0, sn});
                    mb18 <= $signed({9'b0, snowfac_w});
                    mret <= ST_SNOW_F2; st <= ST_MREQ;
                end
                ST_SNOW_F2: begin
                    ma18 <= $signed({9'b0, mres_sr8u[8:0]});
                    mb18 <= 18'sd215;
                    mret <= ST_SNOW_F3; st <= ST_MREQ;
                end
                ST_SNOW_F3: begin
                    snow_amt <= mres_sr8u[8:0];
                    ma18 <= $signed({10'b0, ndl8});
                    mb18 <= $signed({9'b0, sh8});
                    mret <= ST_LM0; st <= ST_MREQ;
                end
                // ---------------------------------------------- lighting scalars
                ST_LM0: begin
                    ma18 <= $signed({10'b0, mres_sr8u[7:0]});
                    mb18 <= 18'sd350;
                    mret <= ST_LM2; st <= ST_MREQ;
                end
                ST_LM2: begin
                    light_amt <= mres_sr8u[8:0];
                    ma18 <= $signed({10'b0, slope8});
                    mb18 <= $signed({9'b0, env_day});
                    mret <= ST_RM0; st <= ST_MREQ;
                end
                ST_RM0: begin
                    rm_v <= mres_sr8u[7:0];
                    st <= ST_RM1;
                end
                ST_RM1: begin
                    rim_amt <= rim_amt_w;
                    aux_addr <= {2'b10, fidx_w};
                    aret <= ST_FOG_W; st <= ST_AUXREQ;
                end
                ST_FOG_W: begin
                    fog8 <= ares[7:0];
                    b_op <= 4'd0; b_send <= 2'd0; b_recv <= 2'd0; b_last <= 2'd0;
                    st <= ST_BATCH;
                end
                // ---------------------------------------------- 3-channel batch shading
                // Each phase issues three independent channel products back-to-back and
                // applies the three replies in issue order (one shared multiplier slot).
                ST_BATCH: begin
                    if (b_req && m_req_ready) begin
                        b_last <= b_send;
                        b_send <= b_send + 2'd1;
                    end
                    if (m_resp_valid) begin
                        case (b_op)
                            4'd0, 4'd1, 4'd4, 4'd5: begin
                                case (b_last)
                                    2'd0: alb_r <= b_last_blend;
                                    2'd1: alb_g <= b_last_blend;
                                    default: alb_b <= b_last_blend;
                                endcase
                            end
                            4'd2: begin
                                case (b_last)
                                    2'd0: tmpc_r <= rocklo_fn(b_last) + mrp_sr8u[7:0];
                                    2'd1: tmpc_g <= rocklo_fn(b_last) + mrp_sr8u[7:0];
                                    default: tmpc_b <= rocklo_fn(b_last) + mrp_sr8u[7:0];
                                endcase
                            end
                            4'd3: begin
                                case (b_last)
                                    2'd0: tmpd_r <= mrp_sr8u[7:0];
                                    2'd1: tmpd_g <= mrp_sr8u[7:0];
                                    default: tmpd_b <= mrp_sr8u[7:0];
                                endcase
                            end
                            4'd6: begin
                                case (b_last)
                                    2'd0: sqx <= {11'b0, mrp_sr8u[8:0]};
                                    2'd1: sqy <= {11'b0, mrp_sr8u[8:0]};
                                    default: sqz <= {11'b0, mrp_sr8u[8:0]};
                                endcase
                            end
                            4'd7: begin
                                case (b_last)
                                    2'd0: terr_r <= mrp_terr_clamp;
                                    2'd1: terr_g <= mrp_terr_clamp;
                                    default: terr_b <= mrp_terr_clamp;
                                endcase
                            end
                            4'd8: begin
                                case (b_last)
                                    2'd0: sqx <= {3'b0, m_resp_p[16:0]};
                                    2'd1: sqy <= {3'b0, m_resp_p[16:0]};
                                    default: sqz <= {3'b0, m_resp_p[16:0]};
                                endcase
                            end
                            4'd9: begin
                                case (b_last)
                                    2'd0: terr_r <= mrp_terr_rim[11:0];
                                    2'd1: terr_g <= mrp_terr_rim[11:0];
                                    default: terr_b <= mrp_terr_rim[11:0];
                                endcase
                            end
                            default: begin
                                case (b_last)
                                    2'd0: px_rgb[23:16] <= b_last_fog;
                                    2'd1: px_rgb[15:8] <= b_last_fog;
                                    default: px_rgb[7:0] <= b_last_fog;
                                endcase
                            end
                        endcase
                        if (b_recv == 2'd2) begin
                            b_recv <= 2'd0; b_send <= 2'd0;
                            if (b_op == 4'd10) st <= ST_OUT;
                            else b_op <= b_op + 4'd1;
                        end else b_recv <= b_recv + 2'd1;
                    end
                end
                ST_OUT: begin px_valid <= 1'b1; st <= ST_WAIT_PX; end
                ST_WAIT_PX: if (px_ready) begin px_valid <= 0; st <= ST_IDLE; end
                default: st <= ST_IDLE;
            endcase
        end
    end
endmodule
