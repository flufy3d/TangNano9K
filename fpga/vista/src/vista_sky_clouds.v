// VISTA full-sky cloud layer (bit-exact with model/vista.py::eval_clouds_fixed).
module vista_sky_clouds (
    input  wire               clk,
    input  wire               rst,
    input  wire               in_valid,
    output wire               in_ready,
    input  wire [23:0]        in_rgb,
    input  wire signed [15:0] ux, uy, uz,
    input  wire [15:0]        frame,
    input  wire [7:0]         env_sun_r, env_sun_g, env_sun_b,
    input  wire [7:0]         env_hor_r, env_hor_g, env_hor_b,
    input  wire [7:0]         env_zen_r, env_zen_g, env_zen_b,
    input  wire [8:0]         env_day, env_night,
    // shared multiplier
    output wire               m_req_valid,
    input  wire               m_req_ready,
    output wire signed [17:0] m_req_a, m_req_b,
    input  wire               m_resp_valid,
    input  wire signed [35:0] m_resp_p,
    // noise2 tag 2
    output wire               nz_req_valid,
    input  wire               nz_req_ready,
    output wire [1:0]         nz_req_tag,
    output wire signed [19:0] nz_x, nz_z,
    output wire [2:0]         nz_k,
    output wire [5:0]         nz_ox, nz_oz,
    input  wire               nz_resp_valid,
    input  wire [1:0]         nz_resp_tag,
    input  wire [7:0]         nz_resp_n,
    // aux ROM port 1
    output wire               aux_req_valid,
    input  wire               aux_req_ready,
    output wire [9:0]         aux_addr,
    input  wire               aux_resp_valid,
    input  wire [1:0]         aux_resp_port,
    input  wire signed [8:0]  aux_resp_data,
    // divider
    output wire               div_start,
    output wire signed [35:0] div_a,
    output wire signed [26:0] div_b,
    input  wire               div_done,
    input  wire signed [25:0] div_q,
    // pixel stream
    output reg                out_valid = 0,
    input  wire               out_ready,
    output reg  [23:0]        out_rgb = 0,
    output wire               busy
);
    localparam [8:0]
        ST_IDLE=9'd0, ST_CHECK=9'd1, ST_CL_XMUL=9'd2, ST_MREQ=9'd3, ST_MWAIT=9'd4,
        ST_CL_XDIVSET=9'd5, ST_DIVST=9'd6, ST_DIVW=9'd7, ST_CL_XDONE=9'd8,
        ST_CL_YDIVSET=9'd9, ST_CL_YDONE=9'd10, ST_NZREQ=9'd11, ST_NZWAIT=9'd12,
        ST_CL_NOISE=9'd13, ST_CL_F1=9'd14, ST_CL_F1R=9'd15, ST_CL_F2R=9'd16,
        ST_CL_F3R=9'd17, ST_CL_SS1=9'd18, ST_CL_SS2=9'd19, ST_CL_COV=9'd20,
        ST_CL_FM1=9'd21, ST_CL_FM2=9'd22, ST_CL_LIT=9'd23, ST_CL_LF=9'd24,
        ST_CL_DAYF=9'd25, ST_CL_AFAC=9'd26, ST_CL_NAMT=9'd27, ST_CL_AA=9'd28,
        ST_CH_SH1=9'd29, ST_CH_SH1R=9'd30, ST_CH_SH2=9'd31, ST_CH_LITC=9'd32,
        ST_CH_CC1=9'd33, ST_CH_CC2=9'd34, ST_CH_ADD=9'd35, ST_CH_OUT=9'd36,
        ST_OUTSET=9'd37, ST_WAITOUT=9'd38,
        ST_SS_GO=9'd39, ST_SS_D=9'd40, ST_SS_A=9'd41,
        ST_AUXQ=9'd42, ST_AUXW=9'd43;

    reg [8:0] st = ST_IDLE;
    reg signed [35:0] mres = 0;
    reg signed [17:0] misc_a = 0, misc_b = 0;
    reg [8:0] mret = 0;
    // divider request
    reg signed [29:0] div_a_r = 0;
    reg [19:0] div_b_r = 0;
    reg [8:0] div_ret = 0;
    reg signed [25:0] div_res = 0;
    // noise request
    reg signed [19:0] nz_x_r = 0, nz_z_r = 0;
    reg [2:0] nz_k_r = 0;
    reg [5:0] nz_ox_r = 0, nz_oz_r = 0;
    reg [8:0] nz_ret = 0;
    reg [7:0] nz_res = 0;
    // aux request
    reg [9:0] aux_addr_r = 0;
    reg [8:0] aux_ret = 0;
    reg signed [8:0] aux_val = 0;
    // sstep helper
    reg signed [19:0] ss_x = 0;
    reg [1:0] ss_op = 0;
    reg [8:0] ss_ret = 0;
    reg [8:0] ss_res = 0;
    // layer working registers
    reg [1:0] cl_l = 0, ch = 0;
    reg [7:0] n0_r = 0, n1_r = 0, n2_r = 0;
    reg [17:0] cl_acc = 0;
    reg [7:0] f_r = 0, fmix_r = 0;
    reg [17:0] fm_acc = 0;
    reg [8:0] ss1_r = 0, ss2_r = 0, cov_r = 0, lit_r = 0;
    reg [7:0] lf_r = 0, afac_r = 0, nadd_amt_r = 0, a_r = 0;
    reg [8:0] dayfac_r = 0;
    reg [17:0] sh_acc = 0;
    reg [8:0] shade_r = 0;
    reg [7:0] litcol_r = 0;
    reg [9:0] ccol2_r = 0;

    assign in_ready = (st == ST_IDLE) && !out_valid;
    assign busy = (st != ST_IDLE) || out_valid;

    assign m_req_valid = (st == ST_MREQ);
    assign m_req_a = misc_a;
    assign m_req_b = misc_b;
    assign nz_req_valid = (st == ST_NZREQ);
    assign nz_req_tag = 2'd2;
    assign nz_x = nz_x_r;
    assign nz_z = nz_z_r;
    assign nz_k = nz_k_r;
    assign nz_ox = nz_ox_r;
    assign nz_oz = nz_oz_r;
    assign aux_req_valid = (st == ST_AUXQ);
    assign aux_addr = aux_addr_r;
    assign div_start = (st == ST_DIVST);
    assign div_a = {{6{div_a_r[29]}}, div_a_r};
    assign div_b = {{7{div_b_r[19]}}, div_b_r};

    // cloud projection denominator and animation offsets
    wire [15:0] uy_pos = uy[15] ? 16'd0 : uy;
    wire [16:0] d14_w = 17'd4588 + {2'b0, uy_pos[15:1]};
    wire [17:0] den_w = {d14_w, 1'b0};
    wire [15:0] frm = frame;
    wire [19:0] f7  = ({4'b0, frm} << 3) - {4'b0, frm};
    wire [19:0] f11 = ({4'b0, frm} << 3) + ({4'b0, frm} << 1) + {4'b0, frm};
    wire [19:0] f15 = ({4'b0, frm} << 4) - {4'b0, frm};
    wire [13:0] c1_w = f7[17:4] & 14'h3FFF;
    wire [13:0] c2_w = f11[17:4] & 14'h3FFF;
    wire [13:0] c3_w = f15[17:4] & 14'h3FFF;

    reg [11:0] scale_w;
    reg [13:0] coff_w;
    reg [5:0]  ox_w, oz_w;
    always @(*) begin
        case (cl_l)
            2'd0: begin scale_w = 12'd614;  coff_w = c1_w; ox_w = 6'd3;  oz_w = 6'd11; end
            2'd1: begin scale_w = 12'd1306; coff_w = c2_w; ox_w = 6'd9;  oz_w = 6'd2;  end
            default: begin scale_w = 12'd2688; coff_w = c3_w; ox_w = 6'd15; oz_w = 6'd23; end
        endcase
    end

    // sstep helper constants (all cloud calls have lo < hi)
    reg signed [19:0] ss_lo_w, ss_D_w;
    always @(*) begin
        case (ss_op)
            2'd0: begin ss_lo_w = 20'sd115; ss_D_w = 20'sd48;   end // 115..163
            2'd1: begin ss_lo_w = 20'sd492; ss_D_w = 20'sd2129; end // 492..2621
            default: begin ss_lo_w = 20'sd128; ss_D_w = 20'sd102; end // 128..230
        endcase
    end
    wire signed [20:0] ss_diff = $signed({ss_x[19], ss_x}) - $signed({ss_lo_w[19], ss_lo_w});
    wire [20:0] ss_D_pos = {1'b0, ss_D_w};
    wire [19:0] ss_clamp = (ss_diff <= 21'sd0) ? 20'd0 :
                           (ss_diff >= $signed(ss_D_pos)) ? ss_D_w[19:0] :
                           ss_diff[19:0];

    // signed response shifts
    wire signed [35:0] mres_sr8 = mres >>> 8;
    wire [17:0] fm_sum = cl_acc + mres[17:0];
    wire [7:0] f_w = fm_sum[15:8];
    wire [17:0] fmix_sum = fm_acc + mres[17:0];
    wire [7:0] fmix_w = fmix_sum[15:8];
    wire [17:0] shade_sum = sh_acc + mres[17:0];

    function [7:0] sel_rgb;
        input [1:0] c;
        input [7:0] r, g, b;
        begin
            if (c == 2'd0) sel_rgb = r;
            else if (c == 2'd1) sel_rgb = g;
            else sel_rgb = b;
        end
    endfunction
    wire [7:0] out_c = sel_rgb(ch, out_rgb[23:16], out_rgb[15:8], out_rgb[7:0]);
    wire [7:0] sun_c = sel_rgb(ch, env_sun_r, env_sun_g, env_sun_b);
    wire [7:0] hor_c = sel_rgb(ch, env_hor_r, env_hor_g, env_hor_b);
    wire [7:0] zen_c = sel_rgb(ch, env_zen_r, env_zen_g, env_zen_b);
    wire [7:0] base_lit_c = (ch == 2'd0) ? 8'd64 : (ch == 2'd1) ? 8'd64 : 8'd77;
    wire [7:0] base_add_c = (ch == 2'd0) ? 8'd13 : (ch == 2'd1) ? 8'd18 : 8'd33;
    wire [9:0] lit_sum_w = {2'b0, mres_sr8[7:0]} + {2'b0, base_lit_c};
    wire [7:0] litcol_w = (lit_sum_w > 10'd255) ? 8'd255 : lit_sum_w[7:0];
    wire signed [10:0] c_diff_w = $signed({3'b0, litcol_w}) - $signed({2'b0, shade_r});
    wire signed [12:0] ccol_w = $signed({4'b0, shade_r}) + $signed({{1{mres_sr8[11]}}, mres_sr8[11:0]});
    wire signed [25:0] div_x_w = div_res + $signed({12'b0, coff_w});
    wire [10:0] ccol_sum_w = {1'b0, ccol2_r} + {3'b0, mres_sr8[7:0]};
    wire [7:0] ccol8_w = (ccol_sum_w > 11'd255) ? 8'd255 : ccol_sum_w[7:0];
    wire signed [12:0] out_sum_w = $signed({5'b0, out_c}) + $signed({{1{mres_sr8[11]}}, mres_sr8[11:0]});

    integer k;
    always @(posedge clk) begin
        if (rst) begin
            st <= ST_IDLE; out_valid <= 0; out_rgb <= 0;
            mres <= 0; misc_a <= 0; misc_b <= 0; mret <= 0;
            div_a_r <= 0; div_b_r <= 0; div_ret <= 0; div_res <= 0;
            nz_x_r <= 0; nz_z_r <= 0; nz_k_r <= 0; nz_ox_r <= 0; nz_oz_r <= 0; nz_ret <= 0; nz_res <= 0;
            aux_addr_r <= 0; aux_ret <= 0; aux_val <= 0;
            ss_x <= 0; ss_op <= 0; ss_ret <= 0; ss_res <= 0;
            cl_l <= 0; ch <= 0; n0_r <= 0; n1_r <= 0; n2_r <= 0; cl_acc <= 0;
            f_r <= 0; fmix_r <= 0; fm_acc <= 0; ss1_r <= 0; ss2_r <= 0; cov_r <= 0;
            lit_r <= 0; lf_r <= 0; dayfac_r <= 0; afac_r <= 0; nadd_amt_r <= 0;
            a_r <= 0; sh_acc <= 0; shade_r <= 0; litcol_r <= 0; ccol2_r <= 0;
        end else begin
            case (st)
                ST_IDLE: begin
                    out_valid <= 1'b0;
                    if (in_valid && in_ready) begin
                        out_rgb <= in_rgb;
                        st <= ST_CHECK;
                    end
                end
                ST_CHECK: begin
                    if (uy <= 16'sd492) st <= ST_OUTSET;
                    else begin cl_l <= 0; st <= ST_CL_XMUL; end
                end
                // ---------------------------------------------- cloud projection loop
                ST_CL_XMUL: begin
                    misc_a <= {{2{ux[15]}}, ux};
                    misc_b <= $signed({6'b0, scale_w});
                    mret <= ST_CL_XDIVSET; st <= ST_MREQ;
                end
                ST_MREQ: if (m_req_ready) st <= ST_MWAIT;
                ST_MWAIT: if (m_resp_valid) begin mres <= m_resp_p; st <= mret; end
                ST_CL_XDIVSET: begin
                    div_a_r <= mres[29:0];
                    div_b_r <= {2'b0, den_w};
                    div_ret <= ST_CL_XDONE; st <= ST_DIVST;
                end
                ST_DIVST: st <= ST_DIVW;
                ST_DIVW: if (div_done) begin div_res <= div_q; st <= div_ret; end
                ST_CL_XDONE: begin
                    nz_x_r <= div_x_w[19:0];
                    misc_a <= {{2{uz[15]}}, uz};
                    misc_b <= $signed({6'b0, scale_w});
                    mret <= ST_CL_YDIVSET; st <= ST_MREQ;
                end
                ST_CL_YDIVSET: begin
                    div_a_r <= mres[29:0];
                    div_b_r <= {2'b0, den_w};
                    div_ret <= ST_CL_YDONE; st <= ST_DIVST;
                end
                ST_CL_YDONE: begin
                    nz_z_r <= div_res[19:0];
                    nz_k_r <= 3'd0;
                    nz_ox_r <= ox_w; nz_oz_r <= oz_w;
                    nz_ret <= ST_CL_NOISE; st <= ST_NZREQ;
                end
                ST_NZREQ: if (nz_req_ready) st <= ST_NZWAIT;
                ST_NZWAIT: if (nz_resp_valid && nz_resp_tag == 2'd2) begin
                    nz_res <= nz_resp_n; st <= nz_ret;
                end
                ST_CL_NOISE: begin
                    case (cl_l)
                        2'd0: n0_r <= nz_res;
                        2'd1: n1_r <= nz_res;
                        default: n2_r <= nz_res;
                    endcase
                    if (cl_l == 2'd2) st <= ST_CL_F1;
                    else begin cl_l <= cl_l + 2'd1; st <= ST_CL_XMUL; end
                end
                // ---------------------------------------------- cloud density f
                ST_CL_F1: begin
                    misc_a <= $signed({10'b0, n0_r}); misc_b <= 18'sd141;
                    mret <= ST_CL_F1R; st <= ST_MREQ;
                end
                ST_CL_F1R: begin
                    cl_acc <= mres[17:0];
                    misc_a <= $signed({10'b0, n1_r}); misc_b <= 18'sd77;
                    mret <= ST_CL_F2R; st <= ST_MREQ;
                end
                ST_CL_F2R: begin
                    cl_acc <= cl_acc + mres[17:0];
                    misc_a <= $signed({10'b0, n2_r}); misc_b <= 18'sd38;
                    mret <= ST_CL_F3R; st <= ST_MREQ;
                end
                ST_CL_F3R: begin
                    f_r <= f_w;
                    ss_x <= $signed({12'b0, f_w}); ss_op <= 2'd0; ss_ret <= ST_CL_SS1;
                    st <= ST_SS_GO;
                end
                // ---------------------------------------------- sstep helper
                ST_SS_GO: begin
                    div_a_r <= {2'b0, ss_clamp, 8'b0};
                    div_b_r <= {4'b0, ss_D_w[15:0]};
                    div_ret <= ST_SS_D; st <= ST_DIVST;
                end
                ST_SS_D: begin
                    if (div_res >= 26'sd256) begin ss_res <= 9'd256; st <= ss_ret; end
                    else begin
                        aux_addr_r <= {2'b11, div_res[7:0]};
                        aux_ret <= ST_SS_A; st <= ST_AUXQ;
                    end
                end
                ST_AUXQ: if (aux_req_ready) st <= ST_AUXW;
                ST_AUXW: if (aux_resp_valid && aux_resp_port == 2'd1) begin
                    aux_val <= aux_resp_data; st <= aux_ret;
                end
                ST_SS_A: begin ss_res <= aux_val; st <= ss_ret; end
                // ---------------------------------------------- coverage / lighting
                ST_CL_SS1: begin
                    ss1_r <= ss_res;
                    ss_x <= {{4{uy[15]}}, uy}; ss_op <= 2'd1; ss_ret <= ST_CL_SS2;
                    st <= ST_SS_GO;
                end
                ST_CL_SS2: begin
                    ss2_r <= ss_res;
                    misc_a <= $signed({9'b0, ss1_r}); misc_b <= $signed({9'b0, ss_res});
                    mret <= ST_CL_COV; st <= ST_MREQ;
                end
                ST_CL_COV: begin
                    cov_r <= mres_sr8[8:0];
                    misc_a <= $signed({10'b0, f_r}); misc_b <= 18'sd179;
                    mret <= ST_CL_FM1; st <= ST_MREQ;
                end
                ST_CL_FM1: begin
                    fm_acc <= mres[17:0];
                    misc_a <= $signed({10'b0, n1_r}); misc_b <= 18'sd77;
                    mret <= ST_CL_FM2; st <= ST_MREQ;
                end
                ST_CL_FM2: begin
                    fmix_r <= fmix_w;
                    ss_x <= $signed({12'b0, fmix_w}); ss_op <= 2'd2; ss_ret <= ST_CL_LIT;
                    st <= ST_SS_GO;
                end
                ST_CL_LIT: begin
                    lit_r <= ss_res;
                    misc_a <= $signed({9'b0, ss_res}); misc_b <= 18'sd200;
                    mret <= ST_CL_LF; st <= ST_MREQ;
                end
                ST_CL_LF: begin
                    lf_r <= mres_sr8[7:0];
                    misc_a <= $signed({9'b0, env_day}); misc_b <= 18'sd210;
                    mret <= ST_CL_DAYF; st <= ST_MREQ;
                end
                ST_CL_DAYF: begin
                    dayfac_r <= 9'd46 + {1'b0, mres_sr8[7:0]};
                    misc_a <= $signed({9'b0, env_night}); misc_b <= 18'sd87;
                    mret <= ST_CL_AFAC; st <= ST_MREQ;
                end
                ST_CL_AFAC: begin
                    afac_r <= 8'd220 - mres_sr8[7:0];
                    misc_a <= $signed({9'b0, env_night}); misc_b <= 18'sd210;
                    mret <= ST_CL_NAMT; st <= ST_MREQ;
                end
                ST_CL_NAMT: begin
                    nadd_amt_r <= mres_sr8[7:0];
                    misc_a <= $signed({9'b0, cov_r}); misc_b <= $signed({10'b0, afac_r});
                    mret <= ST_CL_AA; st <= ST_MREQ;
                end
                ST_CL_AA: begin
                    a_r <= mres_sr8[7:0];
                    ch <= 2'd0; st <= ST_CH_SH1;
                end
                // ---------------------------------------------- per-channel colour
                ST_CH_SH1: begin
                    misc_a <= $signed({10'b0, hor_c}); misc_b <= 18'sd108;
                    mret <= ST_CH_SH1R; st <= ST_MREQ;
                end
                ST_CH_SH1R: begin
                    sh_acc <= mres[17:0];
                    misc_a <= $signed({10'b0, zen_c}); misc_b <= 18'sd174;
                    mret <= ST_CH_SH2; st <= ST_MREQ;
                end
                ST_CH_SH2: begin
                    shade_r <= shade_sum[16:8];
                    misc_a <= $signed({10'b0, sun_c}); misc_b <= 18'sd192;
                    mret <= ST_CH_LITC; st <= ST_MREQ;
                end
                ST_CH_LITC: begin
                    litcol_r <= litcol_w;
                    misc_a <= {{7{c_diff_w[10]}}, c_diff_w};
                    misc_b <= $signed({10'b0, lf_r});
                    mret <= ST_CH_CC1; st <= ST_MREQ;
                end
                ST_CH_CC1: begin
                    misc_a <= {{5{ccol_w[12]}}, ccol_w};
                    misc_b <= $signed({9'b0, dayfac_r});
                    mret <= ST_CH_CC2; st <= ST_MREQ;
                end
                ST_CH_CC2: begin
                    ccol2_r <= mres_sr8[8:0];
                    misc_a <= $signed({10'b0, base_add_c});
                    misc_b <= $signed({10'b0, nadd_amt_r});
                    mret <= ST_CH_ADD; st <= ST_MREQ;
                end
                ST_CH_ADD: begin
                    misc_a <= $signed({10'b0, ccol8_w}) - $signed({10'b0, out_c});
                    misc_b <= $signed({10'b0, a_r});
                    mret <= ST_CH_OUT; st <= ST_MREQ;
                end
                ST_CH_OUT: begin
                    case (ch)
                        2'd0: out_rgb[23:16] <= out_sum_w[7:0];
                        2'd1: out_rgb[15:8] <= out_sum_w[7:0];
                        default: out_rgb[7:0] <= out_sum_w[7:0];
                    endcase
                    if (ch == 2'd2) st <= ST_OUTSET;
                    else begin ch <= ch + 2'd1; st <= ST_CH_SH1; end
                end
                ST_OUTSET: begin out_valid <= 1'b1; st <= ST_WAITOUT; end
                ST_WAITOUT: if (out_ready) begin out_valid <= 1'b0; st <= ST_IDLE; end
                default: st <= ST_IDLE;
            endcase
        end
    end
endmodule
