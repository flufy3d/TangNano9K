p='src/vista_sky.v'; s=open(p).read()
# add generic states, mres, mret
s=s.replace("        ST_GLOW_REQ2=6'd29, ST_GLOW_R2=6'd30, ST_DDAY_REQ=6'd31, ST_DDAY_R=6'd32;",
"        ST_GLOW_REQ2=6'd29, ST_GLOW_R2=6'd30, ST_DDAY_REQ=6'd31, ST_DDAY_R=6'd32,\n        ST_MREQ=6'd33, ST_MWAIT=6'd34;")
s=s.replace("    reg signed [17:0] misc_a = 0, misc_b = 0;",
"    reg signed [17:0] misc_a = 0, misc_b = 0;\n    reg signed [35:0] mres = 0;\n    reg [5:0] mret = 0;")
s=s.replace("            glow <= 0; g24_part <= 0; sun_amt <= 0; disk_amt <= 0; dot <= 0; misc_a <= 0; misc_b <= 0;",
"            glow <= 0; g24_part <= 0; sun_amt <= 0; disk_amt <= 0; dot <= 0; misc_a <= 0; misc_b <= 0; mres <= 0; mret <= 0;")
# remove private mul10s
s=s.replace("""    // logic 10x10 colour multiplier
    reg signed [9:0] ma = 0, mb = 0;
    wire signed [19:0] mp;
    vista_mul10s u_cm (.a(ma), .b(mb), .p(mp));
    wire signed [19:0] mp8 = mp >>> 8;
""","")
# request valid include generic
s=s.replace("    wire misc_req = (st == ST_DARK_REQ) || (st == ST_GLOW_REQ) || (st == ST_GLOW_REQ2) || (st == ST_DDAY_REQ);\n    assign m_req_valid = pow_req || dot_req || misc_req;",
"    wire misc_req = (st == ST_DARK_REQ) || (st == ST_GLOW_REQ) || (st == ST_GLOW_REQ2) || (st == ST_DDAY_REQ) || (st == ST_MREQ);\n    assign m_req_valid = pow_req || dot_req || misc_req;")
# add wires for shared shifted mres, channel selectors
old="""    wire [7:0] zen_c = (ch == 2'd0) ? env_zen_r : (ch == 2'd1) ? env_zen_g : env_zen_b;
    wire [7:0] hor_c = (ch == 2'd0) ? env_hor_r : (ch == 2'd1) ? env_hor_g : env_hor_b;
    wire [7:0] sc_c  = (ch == 2'd0) ? env_sun_r : (ch == 2'd1) ? env_sun_g : env_sun_b;
    wire [7:0] db_c  = (ch == 2'd0) ? 8'd255 : (ch == 2'd1) ? 8'd230 : 8'd200;
    wire [7:0] cur_c = (ch == 2'd0) ? cur_r : (ch == 2'd1) ? cur_g : cur_b;
"""
new="""    wire [1:0] chn = (ch == 2'd2) ? 2'd0 : (ch + 2'd1);
    wire [7:0] zen_c = (ch == 2'd0) ? env_zen_r : (ch == 2'd1) ? env_zen_g : env_zen_b;
    wire [7:0] hor_c = (ch == 2'd0) ? env_hor_r : (ch == 2'd1) ? env_hor_g : env_hor_b;
    wire [7:0] sc_c  = (ch == 2'd0) ? env_sun_r : (ch == 2'd1) ? env_sun_g : env_sun_b;
    wire [7:0] sc_n  = (chn == 2'd0) ? env_sun_r : (chn == 2'd1) ? env_sun_g : env_sun_b;
    wire [7:0] db_c  = (ch == 2'd0) ? 8'd255 : (ch == 2'd1) ? 8'd230 : 8'd200;
    wire [7:0] db_n  = (chn == 2'd0) ? 8'd255 : (chn == 2'd1) ? 8'd230 : 8'd200;
    wire [7:0] cur_c = (ch == 2'd0) ? cur_r : (ch == 2'd1) ? cur_g : cur_b;
    wire signed [35:0] mres_sr8s = mres >>> 8;
    wire [8:0] b1_w = {2'b0, zen_c} + mres_sr8s[8:0];
    wire [7:0] sun_mul_c = (mres_sr8s > 36'sd255) ? 8'd255 : (mres_sr8s < 36'sd0) ? 8'd0 : mres_sr8s[7:0];
"""
assert old in s; s=s.replace(old,new)
# fix sunadd_c wire references to mres_sr8s
s=s.replace("wire [7:0] sunadd_c = clip8($signed({13'b0, cur_c}) + $signed({{1{mp8[19]}}, mp8}));",
"wire [7:0] sunadd_c = clip8($signed({13'b0, cur_c}) + $signed({{11{mres_sr8s[9]}}, mres_sr8s[9:0]}));")
# Need p24/p180 wires before chn? p24_8 etc exist; fine.
# Add generic states in sequential case near helpers (before ST_HOR_WAIT etc)
s=s.replace("""                ST_HOR_WAIT: begin""","""                ST_MREQ: if (m_req_ready) st <= ST_MWAIT;
                ST_MWAIT: if (m_resp_valid) begin mres <= m_resp_p; st <= mret; end
                ST_HOR_WAIT: begin""")
# Base loop convert
old="""                ST_BASE_REQ: begin
                    ma <= $signed({1'b0, hor_c}) - $signed({1'b0, zen_c});
                    mb <= $signed({2'b0, hf});
                    st <= ST_BASE_USE;
                end
                ST_BASE_USE: begin
                    ma <= $signed({2'b0, zen_c}) + $signed(mp8[9:0]);
                    mb <= $signed({1'b0, dark});
                    st <= ST_BASE2_USE;
                end
                ST_BASE2_USE: begin
                    set_cur(ch, (mp8 > 20'sd255) ? 8'd255 : ((mp8 < 20'sd0) ? 8'd0 : mp8[7:0]));
                    if (ch != 2'd2) begin ch <= ch + 2'd1; st <= ST_BASE_REQ; end
                    else begin dot <= 36'sd0; st <= ST_DOT0_REQ; end
                end"""
new="""                ST_BASE_REQ: begin
                    misc_a <= $signed({10'b0, hor_c}) - $signed({10'b0, zen_c});
                    misc_b <= $signed({10'b0, hf});
                    mret <= ST_BASE_USE; st <= ST_MREQ;
                end
                ST_BASE_USE: begin
                    misc_a <= {{8{b1_w[8]}}, b1_w};
                    misc_b <= $signed({9'b0, dark});
                    mret <= ST_BASE2_USE; st <= ST_MREQ;
                end
                ST_BASE2_USE: begin
                    set_cur(ch, sun_mul_c);
                    if (ch != 2'd2) begin ch <= chn; st <= ST_BASE_REQ; end
                    else begin dot <= 36'sd0; st <= ST_DOT0_REQ; end
                end"""
assert old in s; s=s.replace(old,new)
# check b1_w width: mres_sr8s signed; zen + shifted product; use [8:0]? b1 range0..255; we used {2'b0,zen_c} 10 bits + mres_sr8s[8:0] 9 bits -> width10? declared [8:0] truncates! fix define [9:0] b1_w; later pass low10 signed? for misc_a signextend b1 signed? value positive fits9 actually zen0..255+ floor diff*hf/256 range could -? stays0..255? Use signed logic: mres_sr8s can negative; b1 = zen + floor(...) = signed9? Let's compute correctly: define `wire signed [9:0] b1_w = $signed({2'b0,zen_c}) + $signed(mres_sr8s[9:0]);` and misc_a <= {{8{b1_w[9]}}, b1_w}; update our replacement! I wrote wrong; fix below.
# Glow R2 -> launch sun multiply
old="""                ST_GLOW_R2: if (m_resp_valid) begin
                    glow <= glow_w2;
                    ma <= $signed({2'b0, glow_w2});
                    mb <= $signed({1'b0, sunfac_c});
                    st <= ST_SUN_AMT;
                end
                ST_SUN_AMT: begin
                    sun_amt <= (mp8 > 20'sd255) ? 9'd255 : mp8[8:0];
                    ch <= 2'd0; st <= ST_SUN_REQ;
                end
                ST_SUN_REQ: begin
                    ma <= $signed({2'b0, sc_c});
                    mb <= $signed({1'b0, sun_amt});
                    st <= ST_SUN_USE;
                end
                ST_SUN_USE: begin
                    set_cur(ch, sunadd_c);
                    if (ch != 2'd2) begin ch <= ch + 2'd1; st <= ST_SUN_REQ; end
                    else begin
                        ch <= 2'd0;
                        misc_a <= $signed({9'b0, env_day});
                        misc_b <= 18'sd154;
                        st <= ST_DDAY_REQ;
                    end
                end"""
new="""                ST_GLOW_R2: if (m_resp_valid) begin
                    glow <= glow_w2;
                    misc_a <= $signed({10'b0, glow_w2});
                    misc_b <= $signed({9'b0, sunfac_c});
                    mret <= ST_SUN_AMT; st <= ST_MREQ;
                end
                ST_SUN_AMT: begin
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
assert old in s; s=s.replace(old,new)
# Wait ST_DDAY_REQ is request state itself; in original ST_SUN_USE set st<=ST_DDAY_REQ after setting misc; our replacement set st<=ST_DDAY_REQ yes but then ST_DDAY_REQ transitions to ST_DDAY_R and response; need check old DDAY states code; we will adapt.
# DDAY_R -> launch disk multiply via generic MREQ
old="""                ST_DDAY_REQ: if (m_req_ready) st <= ST_DDAY_R;
                ST_DDAY_R: if (m_resp_valid) begin
                    ma <= $signed({2'b0, disk_w});
                    mb <= $signed({1'b0, disk_day_svc});
                    st <= ST_DISK_M2;
                end
                ST_DISK_M: begin
                    ma <= $signed({2'b0, disk_w});
                    mb <= $signed({1'b0, disk_day_svc});
                    st <= ST_DISK_M2;
                end
                ST_DISK_M2: begin
                    disk_amt <= (mp8 > 20'sd256) ? 9'd256 : mp8[8:0];
                    ch <= 2'd0; st <= ST_DISK_REQ;
                end
                ST_DISK_REQ: begin
                    ma <= $signed({2'b0, db_c});
                    mb <= $signed({1'b0, disk_amt});
                    st <= ST_DISK_USE;
                end
                ST_DISK_USE: begin
                    set_cur(ch, sunadd_c);
                    if (ch != 2'd2) begin ch <= ch + 2'd1; st <= ST_DISK_REQ; end
                    else st <= ST_OUT;
                end"""
new="""                ST_DDAY_REQ: if (m_req_ready) st <= ST_DDAY_R;
                ST_DDAY_R: if (m_resp_valid) begin
                    misc_a <= $signed({10'b0, disk_w});
                    misc_b <= $signed({10'b0, disk_day_svc});
                    mret <= ST_DISK_M2; st <= ST_MREQ;
                end
                ST_DISK_M: st <= ST_DISK_M2;
                ST_DISK_M2: begin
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
assert old in s; s=s.replace(old,new)
# fix b1_w declaration
s=s.replace("    wire [8:0] b1_w = {2'b0, zen_c} + mres_sr8s[8:0];",
"    wire signed [9:0] b1_w = $signed({2'b0, zen_c}) + $signed(mres_sr8s[9:0]);")
# Wait b1_w used before declared? It is declared near sun_mul wires after ch selects, which is after base states? wires declared before always, fine.
# Reset old ma/mb lines
s=s.replace("            ma <= 0; mb <= 0; px_valid <= 0; px_rgb <= 0; ref_valid <= 0; ref_rgb <= 0;",
"            px_valid <= 0; px_rgb <= 0; ref_valid <= 0; ref_rgb <= 0;")
open(p,'w',newline='\n').write(s)
print('sky color patch done')
