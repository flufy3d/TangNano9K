p='src/vista_sky.v'; s=open(p).read()
# remove now-unused next-channel colour muxes
s=s.replace("    wire [7:0] sc_n  = (chn == 2'd0) ? env_sun_r : (chn == 2'd1) ? env_sun_g : env_sun_b;\n","")
s=s.replace("    wire [7:0] db_n  = (chn == 2'd0) ? 8'd255 : (chn == 2'd1) ? 8'd230 : 8'd200;\n","")
# replace power regs
old="""    reg [14:0] q1=0, q2=0, q3=0, q4=0, q32=0, q64=0, q128=0;
    reg [14:0] t1=0, t2=0, pow180=0, pow24=0;
"""
new="""    reg [14:0] pow180=0, pow24=0;
"""
assert old in s; s=s.replace(old,new)
# reset
old="""            sd <= 0; pp15 <= 0; q1<=0; q2<=0; q3<=0; q4<=0; q32<=0; q64<=0; q128<=0;
            t1<=0; t2<=0; pow180<=0; pow24<=0; pstep <= 0;
"""
new="""            sd <= 0; pp15 <= 0; pow180<=0; pow24<=0; pstep <= 0;
"""
assert old in s; s=s.replace(old,new)
# pow operand mux
old="""    reg signed [17:0] pow_a_w, pow_b_w;
    always @(*) begin
        case (pstep)
            4'd0:  begin pow_a_w = {3'b0, pp15}; pow_b_w = {3'b0, pp15}; end
            4'd1:  begin pow_a_w = {3'b0, q1};   pow_b_w = {3'b0, q1};   end
            4'd2:  begin pow_a_w = {3'b0, q2};   pow_b_w = {3'b0, q2};   end
            4'd3:  begin pow_a_w = {3'b0, q3};   pow_b_w = {3'b0, q3};   end
            4'd4:  begin pow_a_w = {3'b0, q4};   pow_b_w = {3'b0, q4};   end
            4'd5:  begin pow_a_w = {3'b0, q32};  pow_b_w = {3'b0, q32};  end
            4'd6:  begin pow_a_w = {3'b0, q64};  pow_b_w = {3'b0, q64};  end
            4'd7:  begin pow_a_w = {3'b0, q2};   pow_b_w = {3'b0, q4};   end
            4'd8:  begin pow_a_w = {3'b0, t1};   pow_b_w = {3'b0, q32};  end
            4'd9:  begin pow_a_w = {3'b0, t2};   pow_b_w = {3'b0, q128}; end
            default: begin pow_a_w = {3'b0, q3}; pow_b_w = {3'b0, q4};   end
        endcase
    end
"""
new="""    reg signed [17:0] pow_a_w, pow_b_w;
    always @(*) begin
        if (pstep == 4'd4)       pow_a_w = {3'b0, pow24};
        else if (pstep == 4'd5 || pstep == 4'd7 || pstep == 4'd10)
                                 pow_a_w = {3'b0, pow180};
        else                     pow_a_w = {3'b0, pp15};
        pow_b_w = {3'b0, pp15};
    end
"""
assert old in s; s=s.replace(old,new)
# pow wait state result updates
old="""                ST_POW_WAIT: if (m_resp_valid) begin
                    case (pstep)
                        4'd0: q1 <= mp15;
                        4'd1: q2 <= mp15;
                        4'd2: q3 <= mp15;
                        4'd3: q4 <= mp15;
                        4'd4: q32 <= mp15;
                        4'd5: q64 <= mp15;
                        4'd6: q128 <= mp15;
                        4'd7: t1 <= mp15;
                        4'd8: t2 <= mp15;
                        4'd9: pow180 <= mp15;
                        default: pow24 <= mp15;
                    endcase
                    if (pstep == 4'd10) begin
                        misc_a <= $signed({11'b0, mp15[14:7]});  // p24_8
                        misc_b <= 18'sd141;
                        st <= ST_GLOW_REQ;
                    end else begin pstep <= pstep + 4'd1; st <= ST_POW_REQ; end
                end
"""
new="""                ST_POW_WAIT: if (m_resp_valid) begin
                    case (pstep)
                        4'd0: pp15 <= mp15;
                        4'd1: begin pp15 <= mp15; pow180 <= mp15; end
                        4'd2: begin pp15 <= mp15; pow24 <= mp15; end
                        4'd3: pp15 <= mp15;
                        4'd4: pow24 <= mp15;
                        4'd5: pow180 <= mp15;
                        4'd6: pp15 <= mp15;
                        4'd7: pow180 <= mp15;
                        4'd8: pp15 <= mp15;
                        4'd9: pp15 <= mp15;
                        default: pow180 <= mp15;
                    endcase
                    if (pstep == 4'd10) begin
                        misc_a <= $signed({11'b0, pow24[14:7]});  // p24_8
                        misc_b <= 18'sd141;
                        st <= ST_GLOW_REQ;
                    end else begin pstep <= pstep + 4'd1; st <= ST_POW_REQ; end
                end
"""
assert old in s; s=s.replace(old,new)
# sun loop
old="""                ST_SUN_AMT: begin
                    sun_amt <= mres_sr8s[8:0];
                    ch <= 2'd0;
                    misc_a <= $signed({10'b0, env_sun_r});
                    misc_b <= $signed({10'b0, mres_sr8s[8:0]});
                    mret <= ST_SUN_USE; st <= ST_MREQ;
                end
                ST_SUN_REQ: begin st <= ST_SUN_USE; end
                ST_SUN_USE: begin
                    set_cur(ch, sunadd_c);
                    if (ch != 2'd2) begin
                        ch <= chn;
                        misc_a <= $signed({10'b0, sc_n});
                        misc_b <= $signed({10'b0, sun_amt});
                        mret <= ST_SUN_USE; st <= ST_MREQ;
                    end else begin
                        ch <= 2'd0;
                        misc_a <= $signed({9'b0, env_day});
                        misc_b <= 18'sd154;
                        st <= ST_DDAY_REQ; // uses dedicated REQ/R states; set next state? DDAY_REQ is request state, need set st
                    end
                end"""
new="""                ST_SUN_AMT: begin
                    sun_amt <= mres_sr8s[8:0];
                    ch <= 2'd0;
                    st <= ST_SUN_REQ;
                end
                ST_SUN_REQ: begin
                    misc_a <= $signed({10'b0, sc_c});
                    misc_b <= $signed({10'b0, sun_amt});
                    mret <= ST_SUN_USE; st <= ST_MREQ;
                end
                ST_SUN_USE: begin
                    set_cur(ch, sunadd_c);
                    if (ch != 2'd2) begin
                        ch <= chn; st <= ST_SUN_REQ;
                    end else begin
                        ch <= 2'd0;
                        misc_a <= $signed({9'b0, env_day});
                        misc_b <= 18'sd154;
                        st <= ST_DDAY_REQ;
                    end
                end"""
assert old in s; s=s.replace(old,new)
# disk loop
old="""                ST_DISK_M2: begin
                    disk_amt <= (mres_sr8s > 36'sd256) ? 9'd256 : mres_sr8s[8:0];
                    ch <= 2'd0;
                    misc_a <= $signed({10'b0, db_c});
                    misc_b <= $signed({10'b0, mres_sr8s[8:0]});
                    mret <= ST_DISK_USE; st <= ST_MREQ;
                end
                ST_DISK_REQ: st <= ST_DISK_USE;
                ST_DISK_USE: begin
                    set_cur(ch, sunadd_c);
                    if (ch != 2'd2) begin
                        ch <= chn;
                        misc_a <= $signed({10'b0, db_n});
                        misc_b <= $signed({10'b0, disk_amt});
                        mret <= ST_DISK_USE; st <= ST_MREQ;
                    end else st <= ST_OUT;
                end"""
new="""                ST_DISK_M2: begin
                    disk_amt <= (mres_sr8s > 36'sd256) ? 9'd256 : mres_sr8s[8:0];
                    ch <= 2'd0;
                    st <= ST_DISK_REQ;
                end
                ST_DISK_REQ: begin
                    misc_a <= $signed({10'b0, db_c});
                    misc_b <= $signed({10'b0, disk_amt});
                    mret <= ST_DISK_USE; st <= ST_MREQ;
                end
                ST_DISK_USE: begin
                    set_cur(ch, sunadd_c);
                    if (ch != 2'd2) begin
                        ch <= chn; st <= ST_DISK_REQ;
                    end else st <= ST_OUT;
                end"""
assert old in s; s=s.replace(old,new)
open(p,'w',newline='\n').write(s)
print('sky pow/loops patch written')
