p='src/vista_land.v'; s=open(p).read()
# add channel-current muxes tmpc_c, tmpd_c and drop now-unused next-channel muxes
old="""    wire [7:0] alb_n = sel_rgb(chn, alb_r, alb_g, alb_b);
    wire [7:0] tmpc_n = sel_rgb(chn, tmpc_r, tmpc_g, tmpc_b);
    wire [7:0] tmpd_n = sel_rgb(chn, tmpd_r, tmpd_g, tmpd_b);
    wire [7:0] fc_n = sel_rgb(chn, env_fogc_r, env_fogc_g, env_fogc_b);
    wire [7:0] st_n = sel_rgb(chn, env_sunterm_r, env_sunterm_g, env_sunterm_b);
    wire [7:0] amb_n = sel_rgb(chn, env_amb_r, env_amb_g, env_amb_b);
    wire [7:0] zen_n = sel_rgb(chn, env_zen_r, env_zen_g, env_zen_b);"""
new="""    wire [7:0] alb_n = sel_rgb(chn, alb_r, alb_g, alb_b);
    wire [7:0] tmpc_c = sel_rgb(ch, tmpc_r, tmpc_g, tmpc_b);
    wire [7:0] tmpd_c = sel_rgb(ch, tmpd_r, tmpd_g, tmpd_b);
    wire [7:0] st_n = sel_rgb(chn, env_sunterm_r, env_sunterm_g, env_sunterm_b);"""
assert old in s; s=s.replace(old,new)
s=s.replace("    wire signed [11:0] terr_n = (chn == 2'd0) ? terr_r : (chn == 2'd1) ? terr_g : terr_b;\n","")
s=s.replace("    wire signed [12:0] dif_n = $signed({5'b0, fc_n}) - $signed({terr_n[11], terr_n});\n","")
s=s.replace("    wire signed [9:0] dif_n10 = $signed(dif_n[9:0]);\n","")
# grass
old="""                ST_GRS_PREP: begin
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
new="""                ST_GRS_PREP: begin
                    ma18 <= $signed({10'b0, grass_fn(ch, gfac)}) - $signed({10'b0, alb_c});
                    mb18 <= $signed({9'b0, tg});
                    mret <= ST_GRS_LOOP; st <= ST_MREQ;
                end
                ST_GRS_LOOP: begin
                    set_alb(ch, blend_c);
                    if (ch != 2'd2) begin
                        ch <= chn; st <= ST_GRS_PREP;
                    end else begin
                        ss_x <= hy; ss_lo <= 18'sd13; ss_D <= 18'sd217;
                        ss_M <= 18'sd19329; ss_sh <= 5'd14; ssret <= ST_A_SD1; st <= ST_SS_D;
                    end
                end"""
assert old in s; s=s.replace(old,new)
# sand
old="""                ST_SND_PREP: begin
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
new="""                ST_SND_PREP: begin
                    ma18 <= $signed({10'b0, sand_fn(ch)}) - $signed({10'b0, alb_c});
                    mb18 <= $signed({9'b0, ts});
                    mret <= ST_SND_LOOP; st <= ST_MREQ;
                end
                ST_SND_LOOP: begin
                    set_alb(ch, blend_c);
                    if (ch != 2'd2) begin
                        ch <= chn; st <= ST_SND_PREP;
                    end else begin
                        ma18 <= hy; mb18 <= 18'sd106;
                        mret <= ST_PH_B; st <= ST_MREQ;
                    end
                end"""
assert old in s; s=s.replace(old,new)
# rock
old="""                ST_RKB_PREP: begin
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
new="""                ST_RKB_PREP: begin
                    ma18 <= $signed({10'b0, rockdiff_fn(ch)});
                    mb18 <= $signed({10'b0, cn2});
                    mret <= ST_RKB_LOOP; st <= ST_MREQ;
                end
                ST_RKB_LOOP: begin
                    case (ch)
                        2'd0: tmpc_r <= rocklo_fn(ch) + mres_sr8u[7:0];
                        2'd1: tmpc_g <= rocklo_fn(ch) + mres_sr8u[7:0];
                        default: tmpc_b <= rocklo_fn(ch) + mres_sr8u[7:0];
                    endcase
                    if (ch != 2'd2) begin ch <= chn; st <= ST_RKB_PREP; end
                    else begin ch <= 2'd0; st <= ST_RKC_PREP; end
                end
                ST_RKC_PREP: begin
                    ma18 <= $signed({10'b0, tmpc_c});
                    mb18 <= $signed({10'b0, strata});
                    mret <= ST_RKC_LOOP; st <= ST_MREQ;
                end
                ST_RKC_LOOP: begin
                    case (ch)
                        2'd0: tmpd_r <= mres_sr8u[7:0];
                        2'd1: tmpd_g <= mres_sr8u[7:0];
                        default: tmpd_b <= mres_sr8u[7:0];
                    endcase
                    if (ch != 2'd2) begin ch <= chn; st <= ST_RKC_PREP; end
                    else begin ch <= 2'd0; st <= ST_RKD_PREP; end
                end
                ST_RKD_PREP: begin
                    ma18 <= $signed({10'b0, tmpd_c}) - $signed({10'b0, alb_c});
                    mb18 <= $signed({9'b0, trock});
                    mret <= ST_RKD_LOOP; st <= ST_MREQ;
                end
                ST_RKD_LOOP: begin
                    set_alb(ch, blend_c);
                    if (ch != 2'd2) begin ch <= chn; st <= ST_RKD_PREP; end
                    else begin ch <= 2'd0; st <= ST_SNOW_LINE; end
                end"""
assert old in s; s=s.replace(old,new)
# snow
old="""                ST_SNW_PREP: begin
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
new="""                ST_SNW_PREP: begin
                    ma18 <= $signed({10'b0, snow_fn(ch)}) - $signed({10'b0, alb_c});
                    mb18 <= $signed({9'b0, snow_amt});
                    mret <= ST_SNW_LOOP; st <= ST_MREQ;
                end
                ST_SNW_LOOP: begin
                    set_alb(ch, blend_c);
                    if (ch != 2'd2) begin ch <= chn; st <= ST_SNW_PREP; end
                    else begin
                        ma18 <= $signed({10'b0, ndl8});
                        mb18 <= $signed({9'b0, sh8});
                        mret <= ST_LM0; st <= ST_MREQ;
                    end
                end"""
assert old in s; s=s.replace(old,new)
# fog
old="""                ST_FG_PREP: begin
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
new="""                ST_FG_PREP: begin
                    ma18 <= {{8{dif_cur10[9]}}, dif_cur10};
                    mb18 <= $signed({10'b0, fog8});
                    mret <= ST_FG_LOOP; st <= ST_MREQ;
                end
                ST_FG_LOOP: begin
                    set_out(ch, fog_out_c);
                    if (ch != 2'd2) begin ch <= chn; st <= ST_FG_PREP; end
                    else st <= ST_OUT;
                end"""
assert old in s; s=s.replace(old,new)
assert "ST_A_TG2: begin\n                    tg <= mres_sr8u[8:0]; ch <= 2'd0; st <= ST_GRS_PREP;" in s
assert "ST_A_SD3: begin ts <= mres_sr8u[8:0]; ch <= 2'd0; st <= ST_SND_PREP;" in s
assert "ch <= 2'd0; st <= ST_RKB_PREP;" in s
assert "snow_amt <= mres_sr8u[8:0]; ch <= 2'd0; st <= ST_SNW_PREP;" in s
assert "ST_FOG_W: begin fog8 <= ares[7:0]; ch <= 2'd0; st <= ST_FG_PREP;" in s
open(p,'w',newline='\n').write(s)
print('land loop refactor written')
