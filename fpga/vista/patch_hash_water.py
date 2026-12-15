# hash shared adder
p='src/vista_hash.v'; s=open(p).read()
old="""    function [31:0] hstep;
        input [31:0] h;
        input [7:0] b;
        begin hstep = (h << 5) + h + {24'b0, b} + 32'd1; end
    endfunction
"""
new="""    function [31:0] hstep;
        input [31:0] h;
        input [7:0] b;
        begin hstep = (h << 5) + h + {24'b0, b} + 32'd1; end
    endfunction
    wire [7:0] hbyte = (st == H_B0) ? rb_q[23:16] :
                       (st == H_B1) ? rb_q[15:8] : rb_q[7:0];
    wire [31:0] hnext = hstep(acc, hbyte);
"""
assert old in s; s=s.replace(old,new)
s=s.replace("H_B0: begin acc <= hstep(acc, rb_q[23:16]); st <= H_B1; end","H_B0: begin acc <= hnext; st <= H_B1; end")
s=s.replace("H_B1: begin acc <= hstep(acc, rb_q[15:8]); st <= H_B2; end","H_B1: begin acc <= hnext; st <= H_B2; end")
s=s.replace("hash <= hstep(acc, rb_q[7:0]);","hash <= hnext;")
s=s.replace("acc <= hstep(acc, rb_q[7:0]);","acc <= hnext;")
open(p,'w',newline='\n').write(s)

# water final loops refactor to current-channel selects only
p='src/vista_water.v'; s=open(p).read()
old="""    wire [7:0] deep_c = sel_rgb(ch, env_deep_r, env_deep_g, env_deep_b);
    wire [7:0] deep_n = sel_rgb(chn, env_deep_r, env_deep_g, env_deep_b);
    wire [7:0] rcol_c = sel_rgb(ch, rcol_r, rcol_g, rcol_b);
    wire [7:0] rcol_n = sel_rgb(chn, rcol_r, rcol_g, rcol_b);
    wire [7:0] sc_c = sel_rgb(ch, env_sun_r, env_sun_g, env_sun_b);
    wire [7:0] sc_n = sel_rgb(chn, env_sun_r, env_sun_g, env_sun_b);
    wire [7:0] wcol_c = sel_rgb(ch, wcol_r, wcol_g, wcol_b);
    wire [7:0] wcol_n = sel_rgb(chn, wcol_r, wcol_g, wcol_b);
    wire [7:0] fc_c = sel_rgb(ch, env_fogc_r, env_fogc_g, env_fogc_b);
    wire [7:0] fc_n = sel_rgb(chn, env_fogc_r, env_fogc_g, env_fogc_b);
    wire [7:0] out_c = sel_rgb(ch, out_r, out_g, out_b);
"""
new="""    wire [7:0] deep_c = sel_rgb(ch, env_deep_r, env_deep_g, env_deep_b);
    wire [7:0] rcol_c = sel_rgb(ch, rcol_r, rcol_g, rcol_b);
    wire [7:0] sc_c = sel_rgb(ch, env_sun_r, env_sun_g, env_sun_b);
    wire [7:0] wcol_c = sel_rgb(ch, wcol_r, wcol_g, wcol_b);
    wire [7:0] fc_c = sel_rgb(ch, env_fogc_r, env_fogc_g, env_fogc_b);
"""
assert old in s; s=s.replace(old,new)
old="""    wire signed [9:0] dfog_cur = $signed({2'b0, fc_c}) - $signed({2'b0, wcol_c});
    wire signed [9:0] dfog_n = $signed({2'b0, fc_n}) - $signed({2'b0, wcol_n});
"""
new="""    wire signed [9:0] dfog_cur = $signed({2'b0, fc_c}) - $signed({2'b0, wcol_c});
"""
assert old in s; s=s.replace(old,new)
old="""                ST_WAIT_REF: if (ref_done) st <= ST_WC_PREP;
                // ---------------------------------------------- final colour
                ST_WC_PREP: begin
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
new="""                ST_WAIT_REF: if (ref_done) begin ch <= 2'd0; st <= ST_WC_PREP; end
                // ---------------------------------------------- final colour
                ST_WC_PREP: begin
                    ma18 <= $signed({10'b0, rcol_c}) - $signed({10'b0, deep_c});
                    mb18 <= $signed({9'b0, fres8});
                    mret <= ST_WC_LOOP; st <= ST_MREQ;
                end
                ST_WC_LOOP: begin
                    set_wcol(ch, wc_blend);
                    if (ch != 2'd2) begin ch <= chn; st <= ST_WC_PREP; end
                    else begin ch <= 2'd0; st <= ST_SA_PREP; end
                end
                ST_SA_PREP: begin
                    ma18 <= $signed({10'b0, sc_c});
                    mb18 <= $signed({9'b0, spec_amt[8:0]});
                    mret <= ST_SA_LOOP; st <= ST_MREQ;
                end
                ST_SA_LOOP: begin
                    set_wcol(ch, spec_out_c);
                    if (ch != 2'd2) begin ch <= chn; st <= ST_SA_PREP; end
                    else begin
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
                    if (ch != 2'd2) begin ch <= chn; st <= ST_WFG_PREP; end
                    else st <= ST_OUT;
                end"""
assert old in s; s=s.replace(old,new)
open(p,'w',newline='\n').write(s)
print('hash+water patches written')
