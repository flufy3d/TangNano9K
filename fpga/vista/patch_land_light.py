p='src/vista_land.v'; s=open(p).read()
# remove st_n mux and unused alb_n? alb_n now unused; check only lighting uses st_n
s=s.replace("    wire [7:0] alb_n = sel_rgb(chn, alb_r, alb_g, alb_b);\n","")
s=s.replace("    wire [7:0] st_n = sel_rgb(chn, env_sunterm_r, env_sunterm_g, env_sunterm_b);\n","")
s=s.replace("    wire [7:0] amb_n = sel_rgb(chn, env_amb_r, env_amb_g, env_amb_b);\n","")
s=s.replace("    wire [7:0] zen_n = sel_rgb(chn, env_zen_r, env_zen_g, env_zen_b);\n","")
# add state
s=s.replace("        ST_LM2=7'd103, ST_SNOW_LINE=7'd104, ST_N_GZ=7'd105;",
            "        ST_LM2=7'd103, ST_SNOW_LINE=7'd104, ST_N_GZ=7'd105, ST_LIT_T=7'd86;")
old="""                ST_RM1: begin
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
                    if (ch == 2'd0) terr_r <= terr_clamp_w;
                    else if (ch == 2'd1) terr_g <= terr_clamp_w;
                    else terr_b <= terr_clamp_w;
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
                end"""
new="""                ST_RM1: begin
                    rim_amt <= rim_amt_w;
                    ch <= 2'd0;
                    st <= ST_LIT_T;
                end
                ST_LIT_T: begin
                    ma18 <= $signed({10'b0, st_c});
                    mb18 <= $signed({9'b0, light_amt});
                    mret <= ST_LIT_DIR; st <= ST_MREQ;
                end
                ST_LIT_DIR: begin
                    ma18 <= $signed({10'b0, alb_c});
                    mb18 <= $signed({9'b0, ambd_w});
                    mret <= ST_LIT_TERR; st <= ST_MREQ;
                end
                ST_LIT_TERR: begin
                    if (ch == 2'd0) terr_r <= terr_clamp_w;
                    else if (ch == 2'd1) terr_g <= terr_clamp_w;
                    else terr_b <= terr_clamp_w;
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
                    if (ch == 2'd0) terr_r <= $signed(terr_plus_rim[11:0]);
                    else if (ch == 2'd1) terr_g <= $signed(terr_plus_rim[11:0]);
                    else terr_b <= $signed(terr_plus_rim[11:0]);
                    if (ch != 2'd2) begin
                        ch <= chn; st <= ST_LIT_T;
                    end else begin
                        ch <= 2'd0;
                        aux_addr <= {2'b10, fidx_w};
                        aret <= ST_FOG_W; st <= ST_AUXREQ;
                    end
                end"""
assert old in s; s=s.replace(old,new)
open(p,'w',newline='\n').write(s)
print('land light refactor written')
