p='src/vista_water.v'; s=open(p).read()
s=s.replace("""    reg signed [9:0] ma10 = 0, mb10 = 0;
    wire signed [19:0] mp;
    vista_mul10s u_cm (.a(ma10), .b(mb10), .p(mp));
    wire signed [19:0] mp8 = mp >>> 8;
""","")
s=s.replace("            out_r<=0; out_g<=0; out_b<=0; fog8<=0; ch<=0; ma10<=0; mb10<=0;",
"            out_r<=0; out_g<=0; out_b<=0; fog8<=0; ch<=0;")
# wires replace
old="""    // spec product for current channel
    wire [20:0] spec_low_p = $signed({{1{mp[19]}}, mp});
    wire [20:0] spec_hi_p = spec_amt[9] ? {4'b0, sc_c, 9'b0} : 21'd0;
    wire [20:0] spec_prod = spec_low_p + spec_hi_p;
    wire [12:0] spec_add = spec_prod[20:8];
    wire signed [20:0] wfog_sum = $signed({13'b0, wcol_c}) + $signed({{1{mp8[19]}}, mp8});
"""
new="""    // spec product for current channel (shared DSP raw product mres = sc*low9)
    wire [20:0] spec_hi_p = spec_amt[9] ? {4'b0, sc_c, 9'b0} : 21'd0;
    wire [20:0] spec_prod = mres_u[20:0] + spec_hi_p;
    wire [12:0] spec_add = spec_prod[20:8];
    wire signed [35:0] mres_sr8s = mres >>> 8;
    wire signed [19:0] cadd20 = $signed({{10{mres_sr8s[9]}}, mres_sr8s[9:0]});
    wire signed [20:0] wfog_sum = $signed({13'b0, wcol_c}) + $signed({{11{mres_sr8s[9]}}, mres_sr8s[9:0]});
"""
assert old in s; s=s.replace(old,new)
old="""    wire [7:0] wc_blend = blend8(deep_c, mp8);
    wire [7:0] spec_out_c = clip8_21($signed({13'b0, wcol_c}) + $signed({11'b0, spec_add[9:0]}));
    wire [7:0] fog_out_c = clip8_21(wfog_sum);
"""
new="""    wire [7:0] wc_blend = blend8(deep_c, cadd20);
    wire [7:0] spec_out_c = clip8_21($signed({13'b0, wcol_c}) + $signed({11'b0, spec_add[9:0]}));
    wire [7:0] fog_out_c = clip8_21(wfog_sum);
"""
assert old in s; s=s.replace(old,new)
# states
old="""                ST_WC_PREP: begin
                    ch <= 2'd0;
                    ma10 <= $signed({2'b0, rcol_r}) - $signed({2'b0, env_deep_r});
                    mb10 <= $signed({1'b0, fres8});
                    st <= ST_WC_LOOP;
                end
                ST_WC_LOOP: begin
                    set_wcol(ch, wc_blend);
                    if (ch != 2'd2) begin
                        ch <= chn;
                        ma10 <= $signed({2'b0, rcol_n}) - $signed({2'b0, deep_n});
                        mb10 <= $signed({1'b0, fres8});
                    end else begin
                        ch <= 2'd0;
                        ma10 <= $signed({2'b0, env_sun_r});
                        mb10 <= $signed({1'b0, spec_amt[8:0]});
                        st <= ST_SA_LOOP;
                    end
                end
                ST_SA_PREP: begin
                    ma10 <= $signed({2'b0, env_sun_r});
                    mb10 <= $signed({1'b0, spec_amt[8:0]});
                    st <= ST_SA_LOOP;
                end
                ST_SA_LOOP: begin
                    set_wcol(ch, spec_out_c);
                    if (ch != 2'd2) begin
                        ch <= chn;
                        ma10 <= $signed({2'b0, sc_n});
                        mb10 <= $signed({1'b0, spec_amt[8:0]});
                    end else begin
                        ch <= 2'd0;
                        aux_addr <= {2'b10, fidx_w};
                        aret <= ST_WFOG_W; st <= ST_AUXREQ;
                    end
                end
                ST_WFOG_W: begin fog8 <= ares[7:0]; ch <= 2'd0; st <= ST_WFG_PREP; end
                ST_WFG_PREP: begin
                    ma10 <= dfog_cur; mb10 <= $signed({2'b0, fog8});
                    st <= ST_WFG_LOOP;
                end
                ST_WFG_LOOP: begin
                    set_out(ch, fog_out_c);
                    if (ch != 2'd2) begin
                        ch <= chn;
                        ma10 <= dfog_n; mb10 <= $signed({2'b0, fog8});
                    end else st <= ST_OUT;
                end"""
new="""                ST_WC_PREP: begin
                    ch <= 2'd0;
                    ma18 <= $signed({10'b0, rcol_r}) - $signed({10'b0, env_deep_r});
                    mb18 <= $signed({9'b0, fres8});
                    mret <= ST_WC_LOOP; st <= ST_MREQ;
                end
                ST_WC_LOOP: begin
                    set_wcol(ch, wc_blend);
                    if (ch != 2'd2) begin
                        ch <= chn;
                        ma18 <= $signed({10'b0, rcol_n}) - $signed({10'b0, deep_n});
                        mb18 <= $signed({9'b0, fres8});
                        mret <= ST_WC_LOOP; st <= ST_MREQ;
                    end else begin
                        ch <= 2'd0;
                        ma18 <= $signed({10'b0, env_sun_r});
                        mb18 <= $signed({9'b0, spec_amt[8:0]});
                        mret <= ST_SA_LOOP; st <= ST_MREQ;
                    end
                end
                ST_SA_PREP: st <= ST_SA_LOOP;
                ST_SA_LOOP: begin
                    set_wcol(ch, spec_out_c);
                    if (ch != 2'd2) begin
                        ch <= chn;
                        ma18 <= $signed({10'b0, sc_n});
                        mb18 <= $signed({9'b0, spec_amt[8:0]});
                        mret <= ST_SA_LOOP; st <= ST_MREQ;
                    end else begin
                        ch <= 2'd0;
                        aux_addr <= {2'b10, fidx_w};
                        aret <= ST_WFOG_W; st <= ST_AUXREQ;
                    end
                end
                ST_WFOG_W: begin fog8 <= ares[7:0]; ch <= 2'd0; st <= ST_WFG_PREP; end
                ST_WFG_PREP: begin
                    ma18 <= {{8{dfog_cur[9]}}, dfog_cur};
                    mb18 <= $signed({10'b0, fog8});
                    mret <= ST_WFG_LOOP; st <= ST_MREQ;
                end
                ST_WFG_LOOP: begin
                    set_out(ch, fog_out_c);
                    if (ch != 2'd2) begin
                        ch <= chn;
                        ma18 <= {{8{dfog_n[9]}}, dfog_n};
                        mb18 <= $signed({10'b0, fog8});
                        mret <= ST_WFG_LOOP; st <= ST_MREQ;
                    end else st <= ST_OUT;
                end"""
assert old in s; s=s.replace(old,new)
open(p,'w',newline='\n').write(s)
print('water color patch done')
