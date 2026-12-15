p='src/vista_norm.v'; s=open(p).read()
# declarations: remove r0,r1,r2 and d_out regs
s=s.replace("    reg        d_busy = 0, d_out_valid = 0;\n    reg [1:0]  d_tag = 0, d_out_tag = 0;\n","    reg        d_busy = 0;\n    reg [1:0]  d_tag = 0;\n")
s=s.replace("    reg signed [15:0] r0 = 0, r1 = 0, r2 = 0;\n","")
# reset
s=s.replace("""            d_busy <= 0; d_out_valid <= 0; d_tag <= 0; d_out_tag <= 0; d_ln <= 0;
            d_ma <= 0; d_mb <= 0; d_mc <= 0; d_na <= 0; d_nb <= 0; d_nc <= 0;
            d_comp <= 0; d_cnt <= 0; d_rem <= 0; d_q <= 0; r0 <= 0; r1 <= 0; r2 <= 0;
            resp_valid <= 0; resp_tag <= 0; resp_qa <= 0; resp_qb <= 0; resp_qc <= 0; resp_sqrt <= 0;""",
"""            d_busy <= 0; d_tag <= 0; d_ln <= 0;
            d_ma <= 0; d_mb <= 0; d_mc <= 0; d_na <= 0; d_nb <= 0; d_nc <= 0;
            d_comp <= 0; d_cnt <= 0; d_rem <= 0; d_q <= 0;
            resp_valid <= 0; resp_tag <= 0; resp_qa <= 0; resp_qb <= 0; resp_qc <= 0; resp_sqrt <= 0;""")
s=s.replace("""            resp_valid <= 1'b0;
            if (d_out_valid) begin
                resp_valid <= 1'b1; resp_tag <= d_out_tag;
                resp_qa <= r0; resp_qb <= r1; resp_qc <= r2; resp_sqrt <= 18'd0;
                d_out_valid <= 1'b0;
            end else if (q_out_valid && q_out_sqrt) begin""",
"""            resp_valid <= 1'b0;
            if (q_out_valid && q_out_sqrt) begin""")
# d_busy completion block
old="""                if (d_cnt == 4'd15) begin
                    if (d_comp == 2'd0) r0 <= qfin;
                    else if (d_comp == 2'd1) r1 <= qfin;
                    else r2 <= qfin;
                    if (d_comp == 2'd2) begin
                        d_busy <= 1'b0; d_out_valid <= 1'b1; d_out_tag <= d_tag;
                    end else begin"""
new="""                if (d_cnt == 4'd15) begin
                    if (d_comp == 2'd0) resp_qa <= qfin;
                    else if (d_comp == 2'd1) resp_qb <= qfin;
                    else resp_qc <= qfin;
                    if (d_comp == 2'd2) begin
                        d_busy <= 1'b0;
                        resp_valid <= 1'b1; resp_tag <= d_tag; resp_sqrt <= 18'd0;
                    end else begin"""
assert old in s; s=s.replace(old,new)
open(p,'w',newline='\n').write(s)
print('norm patched')
