p='src/vista_norm.v'; s=open(p).read()
# remove stored copies/signs
s=s.replace("    reg [17:0] d_ln = 0;\n    reg [17:0] d_ma = 0, d_mb = 0, d_mc = 0;\n    reg        d_na = 0, d_nb = 0, d_nc = 0;\n","    reg [17:0] d_ln = 0;\n")
s=s.replace("            d_ma <= 0; d_mb <= 0; d_mc <= 0; d_na <= 0; d_nb <= 0; d_nc <= 0;\n","")
s=s.replace("    assign op_tag = q_out_tag;\n","    assign op_tag = d_busy ? d_tag : q_out_tag;\n")
s=s.replace("    wire [17:0] cur_mag = (d_comp == 2'd0) ? d_ma : (d_comp == 2'd1) ? d_mb : d_mc;\n",
            "    wire [17:0] cur_mag = (d_comp == 2'd0) ? mag_a : (d_comp == 2'd1) ? mag_b : mag_c;\n")
s=s.replace("    wire cur_neg = (d_comp == 2'd0) ? d_na : (d_comp == 2'd1) ? d_nb : d_nc;\n",
            "    wire cur_neg = (d_comp == 2'd0) ? op_a[17] : (d_comp == 2'd1) ? op_b[17] : op_c[17];\n")
s=s.replace("    wire [17:0] ma_init = d_ma[17:1];\n    wire [17:0] mb_init = d_mb[17:1];\n    wire [17:0] mc_init = d_mc[17:1];\n",
            "    wire [17:0] mb_init = mag_b[17:1];\n    wire [17:0] mc_init = mag_c[17:1];\n")
s=s.replace("                d_busy <= 1'b1; d_tag <= q_out_tag; d_ln <= q_out_root;\n                d_na <= op_a[17]; d_nb <= op_b[17]; d_nc <= op_c[17];\n                d_ma <= mag_a; d_mb <= mag_b; d_mc <= mag_c;\n                d_comp <= 2'd0; d_cnt <= 4'd0; d_q <= 16'd0; d_rem <= mag_a[17:1];\n",
            "                d_busy <= 1'b1; d_tag <= q_out_tag; d_ln <= q_out_root;\n                d_comp <= 2'd0; d_cnt <= 4'd0; d_q <= 16'd0; d_rem <= mag_a[17:1];\n")
open(p,'w',newline='\n').write(s)
print('norm2 patched')
