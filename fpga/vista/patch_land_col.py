import re
p='src/vista_land.v'; s=open(p).read()

# remove private color multiplier
s=s.replace("""    reg signed [9:0] ma10 = 0, mb10 = 0;
    wire signed [19:0] mp;
    vista_mul10s u_cm (.a(ma10), .b(mb10), .p(mp));
    wire signed [19:0] mp8 = mp >>> 8;
""","")
s=s.replace("            dot_acc<=0; l2_acc<=0; ma10<=0; mb10<=0; gap_r<=0; ph_a<=0; snow_line_r<=0;",
"            dot_acc<=0; l2_acc<=0; gap_r<=0; ph_a<=0; snow_line_r<=0;")

# wires: replace color wires
old="""    wire signed [9:0] ambd_w = $signed({2'b0, amb_c}) + $signed(mp8[9:0]);
    wire signed [12:0] dif_cur = $signed({5'b0, fc_c}) - $signed({terr_c[11], terr_c});
    wire signed [12:0] dif_n = $signed({5'b0, fc_n}) - $signed({terr_n[11], terr_n});
    wire signed [9:0] dif_cur10 = $signed(dif_cur[9:0]);
    wire signed [9:0] dif_n10 = $signed(dif_n[9:0]);
    wire [7:0] fidx_w = thit[14:7];
    wire [35:0] mres_sr18 = mres_u >> 18;
    wire [35:0] mres_sr16 = mres_u >> 16;
    wire [11:0] rim_add_w = mres_sr16[11:0];
    wire signed [12:0] terr_plus_rim = $signed({terr_c[11], terr_c}) + $signed({1'b0, rim_add_w[11:0]});
    wire signed [12:0] terr_fog_sum = $signed({{9{terr_c[11]}}, terr_c}) + $signed({{1{mp8[19]}}, mp8});
    wire [7:0] blend_c = blend8(alb_c, mp8);
    wire [7:0] fog_out_c = clip8_21(terr_fog_sum);
"""
new="""    wire [8:0] ambd_w = {1'b0, amb_c} + mres_sr8u[8:0];
    wire signed [12:0] dif_cur = $signed({5'b0, fc_c}) - $signed({terr_c[11], terr_c});
    wire signed [12:0] dif_n = $signed({5'b0, fc_n}) - $signed({terr_n[11], terr_n});
    wire signed [9:0] dif_cur10 = $signed(dif_cur[9:0]);
    wire signed [9:0] dif_n10 = $signed(dif_n[9:0]);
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
"""
assert old in s; s=s.replace(old,new)

# SH_DONE / PUT
old="""                ST_SH_DONE: begin
                    ma10 <= $signed({1'b0, sh_soft});
                    mb10 <= $signed({1'b0, nrsqrt[8:0]});
                    st <= ST_SH_PUT;
                end
                ST_SH_PUT: begin sh8 <= mp8[8:0]; st <= ST_TEX_CN; end"""
new="""                ST_SH_DONE: begin
                    ma18 <= $signed({9'b0, sh_soft});
                    mb18 <= $signed({9'b0, nrsqrt[8:0]});
                    mret <= ST_SH_PUT; st <= ST_MREQ;
                end
                ST_SH_PUT: begin sh8 <= mres_sr8u[8:0]; st <= ST_TEX_CN; end"""
assert old in s; s=s.replace(old,new)

# A_SS2/GRM .. SND loop
old="""                ST_A_SS2: begin
                    ma10 <= $signed({1'b0, t1});
                    mb10 <= $signed({1'b0, 9'd256 - ss_res});
                    st <= ST_A_GRM;
                end
                ST_A_GRM: begin
                    tg <= mp8[8:0];
                    ss_x <= {10'b0, slope8}; ss_lo <= 18'sd89; ss_D <= 18'sd69;
                    ss_M <= 18'sd7599; ss_sh <= 5'd11; ssret <= ST_A_SS3; st <= ST_SS_D;
                end
                ST_A_SS3: begin
                    ma10 <= $signed({1'b0, tg});
                    mb10 <= $signed({1'b0, 9'd256 - ss_res});
                    st <= ST_A_TG2;
                end
                ST_A_TG2: begin
                    tg <= mp8[8:0]; ch <= 2'd0; st <= ST_GRS_PREP;
                end
                ST_GRS_PREP: begin
                    ma10 <= $signed({2'b0, grass_fn(2'd0, gfac)}) - $signed({2'b0, alb_r});
                    mb10 <= $signed({1'b0, tg});
                    st <= ST_GRS_LOOP;
                end
                ST_GRS_LOOP: begin
                    // use mp from current channel, set operands for next channel
                    set_alb(ch, blend_c);
                    if (ch != 2'd2) begin
                        ch <= chn;
                        ma10 <= $signed({2'b0, grass_fn(chn, gfac)}) - $signed({2'b0, alb_n});
                        mb10 <= $signed({1'b0, tg});
                    end else begin
                        ss_x <= hy; ss_lo <= 18'sd13; ss_D <= 18'sd217;
                        ss_M <= 18'sd19329; ss_sh <= 5'd14; ssret <= ST_A_SD1; st <= ST_SS_D;
                    end
                end"""
new="""                ST_A_SS2: begin
                    ma18 <= $signed({9'b0, t1});
                    mb18 <= $signed({9'b0, 9'd256 - ss_res});
                    mret <= ST_A_GRM; st <= ST_MREQ;
                end
                ST_A_GRM: begin
                    tg <= mres_sr8u[8:0];
                    ss_x <= {10'b0, slope8}; ss_lo <= 18'sd89; ss_D <= 18'sd69;
                    ss_M <= 18'sd7599; ss_sh <= 5'd11; ssret <= ST_A_SS3; st <= ST_SS_D;
                end
                ST_A_SS3: begin
                    ma18 <= $signed({9'b0, tg});
                    mb18 <= $signed({9'b0, 9'd256 - ss_res});
                    mret <= ST_A_TG2; st <= ST_MREQ;
                end
                ST_A_TG2: begin
                    tg <= mres_sr8u[8:0]; ch <= 2'd0; st <= ST_GRS_PREP;
                end
                ST_GRS_PREP: begin
                    ma18 <= $signed({10'b0, grass_fn(2'd0, gfac)}) - $signed({10'b0, alb_r});
                    mb18 <= $signed({9'b0, tg});
                    mret <= ST_GRS_LOOP; st <= ST_MREQ;
                end
                ST_GRS_LOOP: begin
                    set_alb(ch, blend_c);
                    if (ch != 2'd2) begin
                        ch <= chn;
                        ma18 <= $signed({10'b0, grass_fn(chn, gfac)}) - $signed({10'b0, alb_n});
                        mb18 <= $signed({9'b0, tg});
                        mret <= ST_GRS_LOOP; st <= ST_MREQ;
                    end else begin
                        ss_x <= hy; ss_lo <= 18'sd13; ss_D <= 18'sd217;
                        ss_M <= 18'sd19329; ss_sh <= 5'd14; ssret <= ST_A_SD1; st <= ST_SS_D;
                    end
                end"""
assert old in s; s=s.replace(old,new)

# SD2/SD3, SND
old="""                ST_A_SD2: begin
                    ma10 <= $signed({1'b0, 9'd256 - t1});
                    mb10 <= $signed({1'b0, 9'd256 - ss_res});
                    st <= ST_A_SD3;
                end
                ST_A_SD3: begin ts <= mp8[8:0]; ch <= 2'd0; st <= ST_SND_PREP; end
                ST_SND_PREP: begin
                    ma10 <= $signed({2'b0, sand_fn(2'd0)}) - $signed({2'b0, alb_r});
                    mb10 <= $signed({1'b0, ts});
                    st <= ST_SND_LOOP;
                end
                ST_SND_LOOP: begin
                    set_alb(ch, blend_c);
                    if (ch != 2'd2) begin
                        ch <= chn;
                        ma10 <= $signed({2'b0, sand_fn(chn)}) - $signed({2'b0, alb_n});
                        mb10 <= $signed({1'b0, ts});
                    end else begin
                        ma18 <= hy; mb18 <= 18'sd106;
                        mret <= ST_PH_B; st <= ST_MREQ;
                    end
                end"""
new="""                ST_A_SD2: begin
                    ma18 <= $signed({9'b0, 9'd256 - t1});
                    mb18 <= $signed({9'b0, 9'd256 - ss_res});
                    mret <= ST_A_SD3; st <= ST_MREQ;
                end
                ST_A_SD3: begin ts <= mres_sr8u[8:0]; ch <= 2'd0; st <= ST_SND_PREP; end
                ST_SND_PREP: begin
                    ma18 <= $signed({10'b0, sand_fn(2'd0)}) - $signed({10'b0, alb_r});
                    mb18 <= $signed({9'b0, ts});
                    mret <= ST_SND_LOOP; st <= ST_MREQ;
                end
                ST_SND_LOOP: begin
                    set_alb(ch, blend_c);
                    if (ch != 2'd2) begin
                        ch <= chn;
                        ma18 <= $signed({10'b0, sand_fn(chn)}) - $signed({10'b0, alb_n});
                        mb18 <= $signed({9'b0, ts});
                        mret <= ST_SND_LOOP; st <= ST_MREQ;
                    end else begin
                        ma18 <= hy; mb18 <= 18'sd106;
                        mret <= ST_PH_B; st <= ST_MREQ;
                    end
                end"""
assert old in s; s=s.replace(old,new)

# RKB/RKC/RKD
old="""                ST_RKB_PREP: begin
                    ma10 <= $signed({2'b0, rockdiff_fn(2'd0)});
                    mb10 <= $signed({2'b0, cn2});
                    st <= ST_RKB_LOOP;
                end
                ST_RKB_LOOP: begin
                    case (ch)
                        2'd0: tmpc_r <= rocklo_fn(2'd0) + mp8[7:0];
                        2'd1: tmpc_g <= rocklo_fn(2'd1) + mp8[7:0];
                        default: tmpc_b <= rocklo_fn(2'd2) + mp8[7:0];
                    endcase
                    if (ch != 2'd2) begin
                        ch <= chn;
                        ma10 <= $signed({2'b0, rockdiff_fn(chn)});
                        mb10 <= $signed({2'b0, cn2});
                    end else begin ch <= 2'd0; st <= ST_RKC_PREP; end
                end
                ST_RKC_PREP: begin
                    ma10 <= $signed({2'b0, tmpc_r});
                    mb10 <= $signed({2'b0, strata});
                    st <= ST_RKC_LOOP;
                end
                ST_RKC_LOOP: begin
                    case (ch)
                        2'd0: tmpd_r <= mp8[7:0];
                        2'd1: tmpd_g <= mp8[7:0];
                        default: tmpd_b <= mp8[7:0];
                    endcase
                    if (ch != 2'd2) begin
                        ch <= chn;
                        ma10 <= $signed({2'b0, tmpc_n});
                        mb10 <= $signed({2'b0, strata});
                    end else begin ch <= 2'd0; st <= ST_RKD_PREP; end
                end
                ST_RKD_PREP: begin
                    ma10 <= $signed({2'b0, tmpd_r}) - $signed({2'b0, alb_r});
                    mb10 <= $signed({1'b0, trock});
                    st <= ST_RKD_LOOP;
                end
                ST_RKD_LOOP: begin
                    set_alb(ch, blend_c);
                    if (ch != 2'd2) begin
                        ch <= chn;
                        ma10 <= $signed({2'b0, tmpd_n}) - $signed({2'b0, alb_n});
                        mb10 <= $signed({1'b0, trock});
                    end else begin ch <= 2'd0; st <= ST_SNOW_LINE; end
                end"""
new="""                ST_RKB_PREP: begin
                    ma18 <= $signed({10'b0, rockdiff_fn(2'd0)});
                    mb18 <= $signed({10'b0, cn2});
                    mret <= ST_RKB_LOOP; st <= ST_MREQ;
                end
                ST_RKB_LOOP: begin
                    case (ch)
                        2'd0: tmpc_r <= rocklo_fn(2'd0) + mres_sr8u[7:0];
                        2'd1: tmpc_g <= rocklo_fn(2'd1) + mres_sr8u[7:0];
                        default: tmpc_b <= rocklo_fn(2'd2) + mres_sr8u[7:0];
                    endcase
                    if (ch != 2'd2) begin
                        ch <= chn;
                        ma18 <= $signed({10'b0, rockdiff_fn(chn)});
                        mb18 <= $signed({10'b0, cn2});
                        mret <= ST_RKB_LOOP; st <= ST_MREQ;
                    end else begin ch <= 2'd0; st <= ST_RKC_PREP; end
                end
                ST_RKC_PREP: begin
                    ma18 <= $signed({10'b0, tmpc_r});
                    mb18 <= $signed({10'b0, strata});
                    mret <= ST_RKC_LOOP; st <= ST_MREQ;
                end
                ST_RKC_LOOP: begin
                    case (ch)
                        2'd0: tmpd_r <= mres_sr8u[7:0];
                        2'd1: tmpd_g <= mres_sr8u[7:0];
                        default: tmpd_b <= mres_sr8u[7:0];
                    endcase
                    if (ch != 2'd2) begin
                        ch <= chn;
                        ma18 <= $signed({10'b0, tmpc_n});
                        mb18 <= $signed({10'b0, strata});
                        mret <= ST_RKC_LOOP; st <= ST_MREQ;
                    end else begin ch <= 2'd0; st <= ST_RKD_PREP; end
                end
                ST_RKD_PREP: begin
                    ma18 <= $signed({10'b0, tmpd_r}) - $signed({10'b0, alb_r});
                    mb18 <= $signed({9'b0, trock});
                    mret <= ST_RKD_LOOP; st <= ST_MREQ;
                end
                ST_RKD_LOOP: begin
                    set_alb(ch, blend_c);
                    if (ch != 2'd2) begin
                        ch <= chn;
                        ma18 <= $signed({10'b0, tmpd_n}) - $signed({10'b0, alb_n});
                        mb18 <= $signed({9'b0, trock});
                        mret <= ST_RKD_LOOP; st <= ST_MREQ;
                    end else begin ch <= 2'd0; st <= ST_SNOW_LINE; end
                end"""
assert old in s; s=s.replace(old,new)

# Snow F/SNW
old="""                ST_SNOW_F1: begin
                    snow_fac <= snowfac_w;
                    ma10 <= $signed({1'b0, sn});
                    mb10 <= $signed({1'b0, snowfac_w});
                    st <= ST_SNOW_F2;
                end
                ST_SNOW_F2: begin
                    snow_v <= mp8[8:0];
                    ma10 <= $signed({1'b0, mp8[8:0]});
                    mb10 <= 10'sd215;
                    st <= ST_SNOW_F3;
                end
                ST_SNOW_F3: begin
                    snow_amt <= mp8[8:0]; ch <= 2'd0; st <= ST_SNW_PREP;
                end
                ST_SNW_PREP: begin
                    ma10 <= $signed({2'b0, snow_fn(2'd0)}) - $signed({2'b0, alb_r});
                    mb10 <= $signed({1'b0, snow_amt});
                    st <= ST_SNW_LOOP;
                end
                ST_SNW_LOOP: begin
                    set_alb(ch, blend_c);
                    if (ch != 2'd2) begin
                        ch <= chn;
                        ma10 <= $signed({2'b0, snow_fn(chn)}) - $signed({2'b0, alb_n});
                        mb10 <= $signed({1'b0, snow_amt});
                    end else begin
                        ma10 <= $signed({2'b0, ndl8});
                        mb10 <= $signed({1'b0, sh8});
                        st <= ST_LM0;
                    end
                end"""
new="""                ST_SNOW_F1: begin
                    snow_fac <= snowfac_w;
                    ma18 <= $signed({9'b0, sn});
                    mb18 <= $signed({9'b0, snowfac_w});
                    mret <= ST_SNOW_F2; st <= ST_MREQ;
                end
                ST_SNOW_F2: begin
                    snow_v <= mres_sr8u[8:0];
                    ma18 <= $signed({9'b0, mres_sr8u[8:0]});
                    mb18 <= 18'sd215;
                    mret <= ST_SNOW_F3; st <= ST_MREQ;
                end
                ST_SNOW_F3: begin
                    snow_amt <= mres_sr8u[8:0]; ch <= 2'd0; st <= ST_SNW_PREP;
                end
                ST_SNW_PREP: begin
                    ma18 <= $signed({10'b0, snow_fn(2'd0)}) - $signed({10'b0, alb_r});
                    mb18 <= $signed({9'b0, snow_amt});
                    mret <= ST_SNW_LOOP; st <= ST_MREQ;
                end
                ST_SNW_LOOP: begin
                    set_alb(ch, blend_c);
                    if (ch != 2'd2) begin
                        ch <= chn;
                        ma18 <= $signed({10'b0, snow_fn(chn)}) - $signed({10'b0, alb_n});
                        mb18 <= $signed({9'b0, snow_amt});
                        mret <= ST_SNW_LOOP; st <= ST_MREQ;
                    end else begin
                        ma18 <= $signed({10'b0, ndl8});
                        mb18 <= $signed({9'b0, sh8});
                        mret <= ST_LM0; st <= ST_MREQ;
                    end
                end"""
assert old in s; s=s.replace(old,new)

# Lighting / fog
old="""                // ---------------------------------------------- lighting / fog
                ST_LM0: begin lm_v <= mp8[7:0]; st <= ST_LM1; end
                ST_LM1: begin
                    ma10 <= $signed({2'b0, slope8});
                    mb10 <= $signed({1'b0, env_day});
                    ma18 <= $signed({10'b0, lm_v});
                    mb18 <= 18'sd350;
                    mret <= ST_LM2; st <= ST_MREQ;
                end
                ST_LM2: begin
                    light_amt <= light_amt_w;
                    rm_v <= mp8[7:0];
                    st <= ST_RM1;
                end
                ST_RM0: begin rm_v <= mp8[7:0]; st <= ST_RM1; end
                ST_RM1: begin
                    rim_amt <= rim_amt_w;
                    ch <= 2'd0;
                    ma10 <= $signed({2'b0, env_sunterm_r});
                    mb10 <= $signed({1'b0, light_amt});
                    st <= ST_LIT_DIR;
                end
                ST_LIT_DIR: begin
                    ma10 <= $signed({2'b0, alb_c});
                    mb10 <= ambd_w;
                    st <= ST_LIT_TERR;
                end
                ST_LIT_TERR: begin
                    case (ch)
                        2'd0: terr_r <= (mp8 > 20'sd255) ? 12'sd255 : (mp8 < 20'sd0) ? 12'sd0 : $signed({4'b0, mp8[7:0]});
                        2'd1: terr_g <= (mp8 > 20'sd255) ? 12'sd255 : (mp8 < 20'sd0) ? 12'sd0 : $signed({4'b0, mp8[7:0]});
                        default: terr_b <= (mp8 > 20'sd255) ? 12'sd255 : (mp8 < 20'sd0) ? 12'sd0 : $signed({4'b0, mp8[7:0]});
                    endcase
                    ma10 <= $signed({2'b0, alb_c});
                    mb10 <= $signed({2'b0, zen_c});
                    st <= ST_LIT_AZ;
                end
                ST_LIT_AZ: begin
                    ma18 <= $signed({1'b0, mp[16:0]});
                    mb18 <= $signed({10'b0, rim_amt});
                    mret <= ST_LIT_RIM; st <= ST_MREQ;
                end
                ST_LIT_RIM: begin
                    case (ch)
                        2'd0: terr_r <= $signed(terr_plus_rim[11:0]);
                        2'd1: terr_g <= $signed(terr_plus_rim[11:0]);
                        default: terr_b <= $signed(terr_plus_rim[11:0]);
                    endcase
                    if (ch != 2'd2) begin
                        ch <= chn;
                        ma10 <= $signed({2'b0, st_n});
                        mb10 <= $signed({1'b0, light_amt});
                        st <= ST_LIT_DIR;
                    end else begin
                        ch <= 2'd0;
                        aux_addr <= {2'b10, fidx_w};
                        aret <= ST_FOG_W; st <= ST_AUXREQ;
                    end
                end
                ST_FOG_W: begin fog8 <= ares[7:0]; ch <= 2'd0; st <= ST_FG_PREP; end
                ST_FG_PREP: begin
                    ma10 <= dif_cur10;
                    mb10 <= $signed({2'b0, fog8});
                    st <= ST_FG_LOOP;
                end
                ST_FG_LOOP: begin
                    set_out(ch, fog_out_c);
                    if (ch != 2'd2) begin
                        ch <= chn;
                        ma10 <= dif_n10;
                        mb10 <= $signed({2'b0, fog8});
                    end else st <= ST_OUT;
                end"""
new="""                // ---------------------------------------------- lighting / fog
                ST_LM0: begin
                    lm_v <= mres_sr8u[7:0];
                    ma18 <= $signed({10'b0, mres_sr8u[7:0]});
                    mb18 <= 18'sd350;
                    mret <= ST_LM2; st <= ST_MREQ;
                end
                ST_LM1: st <= ST_LM2;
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
                    ch <= 2'd0;
                    ma18 <= $signed({10'b0, env_sunterm_r});
                    mb18 <= $signed({9'b0, light_amt});
                    mret <= ST_LIT_DIR; st <= ST_MREQ;
                end
                ST_LIT_DIR: begin
                    ma18 <= $signed({10'b0, alb_c});
                    mb18 <= $signed({9'b0, ambd_w});
                    mret <= ST_LIT_TERR; st <= ST_MREQ;
                end
                ST_LIT_TERR: begin
                    terr_r <= terr_clamp_w; terr_g <= terr_clamp_w; terr_b <= terr_clamp_w;
                    ma18 <= $signed({10'b0, alb_c});
                    mb18 <= $signed({10'b0, zen_c});
                    mret <= ST_LIT_AZ; st <= ST_MREQ;
                end
                ST_LIT_AZ: begin
                    ma18 <= $signed({1'b0, mres[16:0]});
                    mb18 <= $signed({10'b0, rim_amt});
                    mret <= ST_LIT_RIM; st <= ST_MREQ;
                end
                ST_LIT_RIM: begin
                    if (ch != 2'd2) begin
                        case (ch)
                            2'd0: terr_r <= $signed(terr_plus_rim[11:0]);
                            2'd1: terr_g <= $signed(terr_plus_rim[11:0]);
                            default: terr_b <= $signed(terr_plus_rim[11:0]);
                        endcase
                        ch <= chn;
                        ma18 <= $signed({10'b0, st_n});
                        mb18 <= $signed({9'b0, light_amt});
                        mret <= ST_LIT_DIR; st <= ST_MREQ;
                    end else begin
                        terr_b <= $signed(terr_plus_rim[11:0]);
                        ch <= 2'd0;
                        aux_addr <= {2'b10, fidx_w};
                        aret <= ST_FOG_W; st <= ST_AUXREQ;
                    end
                end
                ST_FOG_W: begin fog8 <= ares[7:0]; ch <= 2'd0; st <= ST_FG_PREP; end
                ST_FG_PREP: begin
                    ma18 <= {{8{dif_cur10[9]}}, dif_cur10};
                    mb18 <= $signed({10'b0, fog8});
                    mret <= ST_FG_LOOP; st <= ST_MREQ;
                end
                ST_FG_LOOP: begin
                    set_out(ch, fog_out_c);
                    if (ch != 2'd2) begin
                        ch <= chn;
                        ma18 <= {{8{dif_n10[9]}}, dif_n10};
                        mb18 <= $signed({10'b0, fog8});
                        mret <= ST_FG_LOOP; st <= ST_MREQ;
                    end else st <= ST_OUT;
                end"""
assert old in s; s=s.replace(old,new)
# fix LIT_TERR per channel: previous replacement wrote all terr regs; need case per ch
s=s.replace("""                ST_LIT_TERR: begin
                    terr_r <= terr_clamp_w; terr_g <= terr_clamp_w; terr_b <= terr_clamp_w;""","""                ST_LIT_TERR: begin
                    if (ch == 2'd0) terr_r <= terr_clamp_w;
                    else if (ch == 2'd1) terr_g <= terr_clamp_w;
                    else terr_b <= terr_clamp_w;""")
open(p,'w',newline='\n').write(s)
print('land color patch done')
