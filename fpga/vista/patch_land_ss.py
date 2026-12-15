p='src/vista_land.v'; s=open(p).read()
# replace ss registers
old="""    // sstep subroutine
    reg signed [17:0] ss_x = 0, ss_lo = 0, ss_D = 0, ss_M = 0;
    reg [4:0] ss_sh = 0;
    reg signed [17:0] ss_d = 0;
    reg [8:0] ss_res = 0;
"""
new="""    // sstep subroutine: shared parameter lookup by 3-bit operation code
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
"""
assert old in s; s=s.replace(old,new)
s=s.replace("            ares<=0; nzres<=0; ss_x<=0; ss_lo<=0; ss_D<=0; ss_M<=0; ss_sh<=0; ss_d<=0; ss_res<=0;",
            "            ares<=0; nzres<=0; ss_x<=0; ss_op<=0; ss_res<=0;")
# state addition
s=s.replace("        ST_LM2=7'd103, ST_SNOW_LINE=7'd104, ST_N_GZ=7'd105, ST_LIT_T=7'd86;",
            "        ST_LM2=7'd103, ST_SNOW_LINE=7'd104, ST_N_GZ=7'd105, ST_LIT_T=7'd86, ST_SNOW_SS=7'd106;")
# SS_D remove ss_d
s=s.replace("                ST_SS_D: begin\n                    ss_d <= ss_clamp;\n                    ma18 <= ss_clamp; mb18 <= ss_M; mret <= ST_SS_T; st <= ST_MREQ;\n                end",
            "                ST_SS_D: begin\n                    ma18 <= ss_clamp; mb18 <= ss_M; mret <= ST_SS_T; st <= ST_MREQ;\n                end")
# call sites
repls=[
("                    ss_x <= hy; ss_lo <= 18'sd102; ss_D <= 18'sd461;\n                    ss_M <= 18'sd2275; ss_sh <= 5'd12; ssret <= ST_A_SS1; st <= ST_SS_D;",
 "                    ss_x <= hy; ss_op <= 3'd0; ssret <= ST_A_SS1; st <= ST_SS_D;"),
("                    ss_x <= hy; ss_lo <= 18'sd1664; ss_D <= 18'sd768;\n                    ss_M <= 18'sd683; ss_sh <= 5'd11; ssret <= ST_A_SS2; st <= ST_SS_D;",
 "                    ss_x <= hy; ss_op <= 3'd1; ssret <= ST_A_SS2; st <= ST_SS_D;"),
("                    ss_x <= {10'b0, slope8}; ss_lo <= 18'sd89; ss_D <= 18'sd69;\n                    ss_M <= 18'sd7599; ss_sh <= 5'd11; ssret <= ST_A_SS3; st <= ST_SS_D;",
 "                    ss_x <= {10'b0, slope8}; ss_op <= 3'd2; ssret <= ST_A_SS3; st <= ST_SS_D;"),
("                        ss_x <= hy; ss_lo <= 18'sd13; ss_D <= 18'sd217;\n                        ss_M <= 18'sd19329; ss_sh <= 5'd14; ssret <= ST_A_SD1; st <= ST_SS_D;",
 "                        ss_x <= hy; ss_op <= 3'd3; ssret <= ST_A_SD1; st <= ST_SS_D;"),
("                    ss_x <= {10'b0, slope8}; ss_lo <= 18'sd64; ss_D <= 18'sd64;\n                    ss_M <= 18'sd1024; ss_sh <= 5'd8; ssret <= ST_A_SD2; st <= ST_SS_D;",
 "                    ss_x <= {10'b0, slope8}; ss_op <= 3'd4; ssret <= ST_A_SD2; st <= ST_SS_D;"),
("                    ss_x <= {10'b0, slope8}; ss_lo <= 18'sd64; ss_D <= 18'sd76;\n                    ss_M <= 18'sd1725; ss_sh <= 5'd9; ssret <= ST_A_TR1; st <= ST_SS_D;",
 "                    ss_x <= {10'b0, slope8}; ss_op <= 3'd5; ssret <= ST_A_TR1; st <= ST_SS_D;"),
("                    ss_x <= hy; ss_lo <= 18'sd2176; ss_D <= 18'sd896;\n                    ss_M <= 18'sd2341; ss_sh <= 5'd13; ssret <= ST_A_TR2; st <= ST_SS_D;",
 "                    ss_x <= hy; ss_op <= 3'd6; ssret <= ST_A_TR2; st <= ST_SS_D;"),
]
for a,b in repls:
    assert a in s, a
    s=s.replace(a,b)
# snow states
old="""                ST_SNOW_SST: begin
                    if (mres_sr18[8:0] >= 9'd256) begin
                        sn <= 9'd256;
                        ss_x <= {10'b0, slope8}; ss_lo <= 18'sd215; ss_D <= 18'sd36;
                        ss_M <= 18'sd1821; ss_sh <= 5'd8; ssret <= ST_SNOW_F1; st <= ST_SS_D;
                    end else begin
                        aux_addr <= {2'b11, mres_sr18[7:0]};
                        aret <= ST_SNOW_USE; st <= ST_AUXREQ;
                    end
                end
                ST_SNOW_USE: begin
                    sn <= ares;
                    ss_x <= {10'b0, slope8}; ss_lo <= 18'sd215; ss_D <= 18'sd36;
                    ss_M <= 18'sd1821; ss_sh <= 5'd8; ssret <= ST_SNOW_F1; st <= ST_SS_D;
                end"""
new="""                ST_SNOW_SST: begin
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
                end"""
assert old in s; s=s.replace(old,new)
open(p,'w',newline='\n').write(s)
print('land sstep param patch written')
