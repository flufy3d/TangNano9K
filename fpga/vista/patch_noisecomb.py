# land: combinational noise request outputs + reuse tmpd for fog output
p='src/vista_land.v'; s=open(p).read()
s=s.replace("    output reg  signed [19:0] nz_x = 0, nz_z = 0,\n    output reg  [2:0]         nz_k = 0,\n    output reg  [5:0]         nz_ox = 0, nz_oz = 0,\n",
            "    output wire signed [19:0] nz_x, nz_z,\n    output wire [2:0]         nz_k,\n    output wire [5:0]         nz_ox, nz_oz,\n")
# reset remove nz_x.. aux? reset line contains nz_x<=0...
s=s.replace("            h_req_x<=0; h_req_z<=0; nz_x<=0; nz_z<=0; nz_k<=0; nz_ox<=0; nz_oz<=0; aux_addr<=0;",
            "            h_req_x<=0; h_req_z<=0; aux_addr<=0;")
# add combinational assigns near outputs
old="""    assign aux_req_valid = (st == ST_AUXREQ);
    assign nz_req_valid = (st == ST_NZREQ);
    assign nz_req_tag = 2'd0;
"""
new="""    assign aux_req_valid = (st == ST_AUXREQ);
    assign nz_req_valid = (st == ST_NZREQ);
    assign nz_req_tag = 2'd0;
    assign nz_x = {{2{hx[17]}}, hx};
    assign nz_z = {{2{hz[17]}}, hz};
    assign nz_k = (ret == ST_TEX_CNW) ? 3'd3 : 3'd1;
    assign nz_ox = (ret == ST_TEX_CNW) ? 6'd13 : 6'd2;
    assign nz_oz = (ret == ST_TEX_CNW) ? 6'd27 : 6'd3;
"""
assert old in s; s=s.replace(old,new)
# remove state assignments
old="""                ST_TEX_CN: begin
                    nz_x <= {{2{hx[17]}}, hx}; nz_z <= {{2{hz[17]}}, hz};
                    nz_k <= 3'd3; nz_ox <= 6'd13; nz_oz <= 6'd27;
                    nzret <= ST_TEX_CNW; st <= ST_NZREQ;
                end
                ST_TEX_CNW: begin
                    cn <= nzres;
                    nz_x <= {{2{hx[17]}}, hx}; nz_z <= {{2{hz[17]}}, hz};
                    nz_k <= 3'd1; nz_ox <= 6'd2; nz_oz <= 6'd3;
                    nzret <= ST_TEX_CN2W; st <= ST_NZREQ;
                end"""
new="""                ST_TEX_CN: begin
                    nzret <= ST_TEX_CNW; st <= ST_NZREQ;
                end
                ST_TEX_CNW: begin
                    cn <= nzres;
                    nzret <= ST_TEX_CN2W; st <= ST_NZREQ;
                end"""
assert old in s; s=s.replace(old,new)
# reuse tmpd regs for fog output; drop out regs
s=s.replace("    reg [7:0] out_r = 0, out_g = 0, out_b = 0;\n","")
s=s.replace("            terr_r<=0; terr_g<=0; terr_b<=0; out_r<=0; out_g<=0; out_b<=0; ch<=0;",
            "            terr_r<=0; terr_g<=0; terr_b<=0; ch<=0;")
old="""                ST_FG_LOOP: begin
                    set_out(ch, fog_out_c);
                    if (ch != 2'd2) begin ch <= chn; st <= ST_FG_PREP; end
                    else st <= ST_OUT;
                end
                ST_OUT: begin px_rgb <= {out_r, out_g, out_b}; px_valid <= 1; st <= ST_WAIT_PX; end"""
new="""                ST_FG_LOOP: begin
                    if (ch == 2'd0) tmpd_r <= fog_out_c;
                    else if (ch == 2'd1) tmpd_g <= fog_out_c;
                    else tmpd_b <= fog_out_c;
                    if (ch != 2'd2) begin ch <= chn; st <= ST_FG_PREP; end
                    else st <= ST_OUT;
                end
                ST_OUT: begin px_rgb <= {tmpd_r, tmpd_g, tmpd_b}; px_valid <= 1; st <= ST_WAIT_PX; end"""
assert old in s; s=s.replace(old,new)
open(p,'w',newline='\n').write(s)

# water: combinational noise outputs
p='src/vista_water.v'; s=open(p).read()
s=s.replace("    output reg  signed [19:0] nz_x = 0, nz_z = 0,\n    output reg  [2:0]         nz_k = 0,\n    output reg  [5:0]         nz_ox = 0, nz_oz = 0,\n",
            "    output wire signed [19:0] nz_x, nz_z,\n    output wire [2:0]         nz_k,\n    output wire [5:0]         nz_ox, nz_oz,\n")
s=s.replace("            mret<=0; nret<=0; nzret<=0; aret<=0; nz_x<=0; nz_z<=0; nz_k<=0; nz_ox<=0; nz_oz<=0; aux_addr<=0;",
            "            mret<=0; nret<=0; nzret<=0; aret<=0; aux_addr<=0;")
old="""    assign aux_req_valid = (st == ST_AUXREQ);

    assign ref_req_valid = (st == ST_REF_REQ);"""
new="""    assign aux_req_valid = (st == ST_AUXREQ);
    assign nz_k = 3'd1;
    assign nz_x = (nzret == ST_A1_GOT || nzret == ST_A2_GOT) ? wx_wxo :
                  (nzret == ST_B1_GOT) ? wx20 : wx230;
    assign nz_z = (nzret == ST_A1_GOT) ? wz20 :
                  (nzret == ST_A2_GOT) ? wz230 : wz_wzo;
    assign nz_ox = (nzret == ST_A1_GOT || nzret == ST_A2_GOT) ? 6'd4 : 6'd14;
    assign nz_oz = (nzret == ST_A1_GOT || nzret == ST_A2_GOT) ? 6'd6 : 6'd8;

    assign ref_req_valid = (st == ST_REF_REQ);"""
assert old in s; s=s.replace(old,new)
old="""                ST_A1_SET: begin
                    nz_x <= wx_wxo; nz_z <= wz20;
                    nz_k <= 3'd1; nz_ox <= 6'd4; nz_oz <= 6'd6;
                    nzret <= ST_A1_GOT; st <= ST_NZREQ;
                end
                ST_A1_GOT: begin
                    nz1 <= nz2;   // nz2 holds response from previous request helper
                    // NOTE: response captured in nz2; copy to nz1 and request a2
                    nz_x <= wx_wxo; nz_z <= wz230;
                    nz_k <= 3'd1; nz_ox <= 6'd4; nz_oz <= 6'd6;
                    nzret <= ST_A2_GOT; st <= ST_NZREQ;
                end
                ST_A2_GOT: begin
                    rnxa <= rnx_w;
                    nz_x <= wx20; nz_z <= wz_wzo;
                    nz_k <= 3'd1; nz_ox <= 6'd14; nz_oz <= 6'd8;
                    nzret <= ST_B1_GOT; st <= ST_NZREQ;
                end
                ST_B1_GOT: begin
                    nz1 <= nz2;
                    nz_x <= wx230; nz_z <= wz_wzo;
                    nz_k <= 3'd1; nz_ox <= 6'd14; nz_oz <= 6'd8;
                    nzret <= ST_B2_GOT; st <= ST_NZREQ;
                end"""
new="""                ST_A1_SET: begin
                    nzret <= ST_A1_GOT; st <= ST_NZREQ;
                end
                ST_A1_GOT: begin
                    nz1 <= nz2;
                    nzret <= ST_A2_GOT; st <= ST_NZREQ;
                end
                ST_A2_GOT: begin
                    rnxa <= rnx_w;
                    nzret <= ST_B1_GOT; st <= ST_NZREQ;
                end
                ST_B1_GOT: begin
                    nz1 <= nz2;
                    nzret <= ST_B2_GOT; st <= ST_NZREQ;
                end"""
assert old in s; s=s.replace(old,new)
open(p,'w',newline='\n').write(s)
print('noise combinational + land out merge written')
