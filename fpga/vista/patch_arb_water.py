# top_lcd: fixed-priority arbiters (clients hold one request/pixel until served)
p='src/top_lcd.v'; s=open(p).read()
old="""    reg [1:0] nr_rr = 0;
    reg gn_rg, gn_lnd, gn_wat;
    always @(*) begin
        gn_rg = 0; gn_lnd = 0; gn_wat = 0;
        if (nr_rr == 2'd0) begin
            if (rg_nv) gn_rg = 1; else if (lnd_nv) gn_lnd = 1; else if (wat_nv) gn_wat = 1;
        end else if (nr_rr == 2'd1) begin
            if (lnd_nv) gn_lnd = 1; else if (wat_nv) gn_wat = 1; else if (rg_nv) gn_rg = 1;
        end else begin
            if (wat_nv) gn_wat = 1; else if (rg_nv) gn_rg = 1; else if (lnd_nv) gn_lnd = 1;
        end
    end
    assign norm_req_valid = gn_rg | gn_lnd | gn_wat;
    assign norm_req_tag = gn_rg ? 2'd0 : gn_lnd ? 2'd1 : 2'd2;
    assign norm_l2 = gn_rg ? rg_nl2 : gn_lnd ? lnd_nl2 : wat_nl2;
    assign norm_sqrt = gn_rg ? 1'b0 : gn_lnd ? lnd_nsq : wat_nsq;
    assign rg_nr = gn_rg && norm_req_ready;
    assign lnd_nr = gn_lnd && norm_req_ready;
    assign wat_nr = gn_wat && norm_req_ready;
    always @(posedge clk) begin
        if (rst) nr_rr <= 0;
        else if (norm_req_valid && norm_req_ready) begin
            if (gn_rg) nr_rr <= 2'd1;
            else if (gn_lnd) nr_rr <= 2'd2;
            else nr_rr <= 2'd0;
        end
    end
"""
new="""    wire gn_rg = rg_nv;
    wire gn_lnd = lnd_nv && !rg_nv;
    wire gn_wat = wat_nv && !rg_nv && !lnd_nv;
    assign norm_req_valid = gn_rg | gn_lnd | gn_wat;
    assign norm_req_tag = gn_rg ? 2'd0 : gn_lnd ? 2'd1 : 2'd2;
    assign norm_l2 = gn_rg ? rg_nl2 : gn_lnd ? lnd_nl2 : wat_nl2;
    assign norm_sqrt = gn_rg ? 1'b0 : gn_lnd ? lnd_nsq : wat_nsq;
    assign rg_nr = gn_rg && norm_req_ready;
    assign lnd_nr = gn_lnd && norm_req_ready;
    assign wat_nr = gn_wat && norm_req_ready;
"""
assert old in s; s=s.replace(old,new)
old="""    reg nz_rr = 0;
    wire gz_lnd = lnd_nzv && (!wat_nzv || !nz_rr);
    wire gz_wat = wat_nzv && (!lnd_nzv ||  nz_rr);
"""
new="""    wire gz_lnd = lnd_nzv;
    wire gz_wat = wat_nzv && !lnd_nzv;
"""
assert old in s; s=s.replace(old,new)
old="""    always @(posedge clk) begin
        if (rst) nz_rr <= 0;
        else if (nz_req_valid && nz_ready) begin
            if (gz_lnd) nz_rr <= 1;
            else nz_rr <= 0;
        end
    end
"""
assert old in s; s=s.replace(old,"")
old="""    reg [1:0] px_rr = 0;
    reg ps_l, ps_w, ps_s;
    always @(*) begin
        ps_l = 0; ps_w = 0; ps_s = 0;
        if (px_rr == 2'd0) begin
            if (lnd_px_valid) ps_l = 1; else if (wat_px_valid) ps_w = 1; else if (sky_px_valid) ps_s = 1;
        end else if (px_rr == 2'd1) begin
            if (wat_px_valid) ps_w = 1; else if (sky_px_valid) ps_s = 1; else if (lnd_px_valid) ps_l = 1;
        end else begin
            if (sky_px_valid) ps_s = 1; else if (lnd_px_valid) ps_l = 1; else if (wat_px_valid) ps_w = 1;
        end
    end
"""
new="""    wire ps_l = lnd_px_valid;
    wire ps_w = wat_px_valid && !lnd_px_valid;
    wire ps_s = sky_px_valid && !lnd_px_valid && !wat_px_valid;
"""
assert old in s; s=s.replace(old,new)
old="""    always @(posedge clk) begin
        if (rst) px_rr <= 0;
        else if (dw_valid && dw_ready) begin
            if (ps_l) px_rr <= 1;
            else if (ps_w) px_rr <= 2;
            else px_rr <= 0;
        end
    end
"""
assert old in s; s=s.replace(old,"")
open(p,'w',newline='\n').write(s)

# water: reuse wcol regs for fog result, drop out regs
p='src/vista_water.v'; s=open(p).read()
s=s.replace("    reg [7:0] out_r = 0, out_g = 0, out_b = 0;\n","")
s=s.replace("            rcol_r<=0; rcol_g<=0; rcol_b<=0; wcol_r<=0; wcol_g<=0; wcol_b<=0;\n            out_r<=0; out_g<=0; out_b<=0; fog8<=0; ch<=0;",
            "            rcol_r<=0; rcol_g<=0; rcol_b<=0; wcol_r<=0; wcol_g<=0; wcol_b<=0; fog8<=0; ch<=0;")
# remove set_out task
old="""    task set_out;
        input [1:0] c; input [7:0] v;
        begin
            if (c==2'd0) out_r <= v; else if (c==2'd1) out_g <= v; else out_b <= v;
        end
    endtask
"""
assert old in s; s=s.replace(old,"")
old="""                ST_WFG_LOOP: begin
                    set_out(ch, fog_out_c);
                    if (ch != 2'd2) begin ch <= chn; st <= ST_WFG_PREP; end
                    else st <= ST_OUT;
                end
                ST_OUT: begin px_rgb <= {out_r, out_g, out_b}; px_valid <= 1; st <= ST_WPX; end"""
new="""                ST_WFG_LOOP: begin
                    if (ch == 2'd0) wcol_r <= fog_out_c;
                    else if (ch == 2'd1) wcol_g <= fog_out_c;
                    else wcol_b <= fog_out_c;
                    if (ch != 2'd2) begin ch <= chn; st <= ST_WFG_PREP; end
                    else st <= ST_OUT;
                end
                ST_OUT: begin px_rgb <= {wcol_r, wcol_g, wcol_b}; px_valid <= 1; st <= ST_WPX; end"""
assert old in s; s=s.replace(old,new)
open(p,'w',newline='\n').write(s)
print('top arbiter + water out merge written')
