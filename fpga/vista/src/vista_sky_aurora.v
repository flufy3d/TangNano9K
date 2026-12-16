// VISTA full-sky aurora layer (bit-exact with model/vista.py::eval_aurora_fixed).
module vista_sky_aurora (
    input  wire               clk,
    input  wire               rst,
    input  wire               in_valid,
    output wire               in_ready,
    input  wire [23:0]        in_rgb,
    input  wire signed [15:0] ux, uy, uz,
    input  wire [15:0]        frame,
    input  wire [8:0]         env_night,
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
    localparam [7:0]
        ST_IDLE=8'd0, ST_CHECK=8'd1, ST_MREQ=8'd2, ST_MWAIT=8'd3,
        ST_NZREQ=8'd4, ST_NZWAIT=8'd5, ST_AUXQ=8'd6, ST_AUXW=8'd7,
        ST_DIVST=8'd8, ST_DIVW=8'd9,
        ST_SS_GO=8'd10, ST_SS_D=8'd11, ST_SS_A=8'd12,
        ST_A_LIN1=8'd13, ST_A_CA1=8'd14, ST_A_CA2=8'd15,
        ST_A_CB1=8'd16, ST_A_CB2=8'd17, ST_A_N1D=8'd18, ST_A_N1BD=8'd19,
        ST_A_W1M1=8'd20, ST_A_W1M2=8'd21,
        ST_A_SS1=8'd22, ST_A_CA2M=8'd23, ST_A_CB2M=8'd24, ST_A_N2D=8'd25,
        ST_A_SS2=8'd26, ST_A_SS2M=8'd27, ST_A_HF1=8'd28, ST_A_HF2=8'd29,
        ST_A_HF1M=8'd30, ST_A_HF3=8'd31, ST_A_HF4=8'd32, ST_A_HF2M=8'd33,
        ST_A_LR1=8'd34, ST_A_PH1=8'd35, ST_A_PH1B=8'd36, ST_A_SIN1=8'd37,
        ST_A_RAY1=8'd38, ST_A_RFAC1=8'd39, ST_A_LR2=8'd40, ST_A_PH2=8'd41,
        ST_A_PH2B=8'd42, ST_A_SIN2=8'd43, ST_A_RAY2=8'd44, ST_A_RFAC2=8'd45,
        ST_A_A1M=8'd46, ST_A_A1M2=8'd47, ST_A_A2M=8'd48, ST_A_A2M2=8'd49,
        ST_A_SSMIX=8'd50, ST_A_GFAC=8'd51, ST_A_AMT1=8'd52, ST_A_ARG1=8'd53,
        ST_A_AMT2=8'd54, ST_A_ARG2=8'd55, ST_A_TGL=8'd56, ST_A_TG2=8'd57,
        ST_A_TG3=8'd58, ST_A_CH1=8'd59, ST_A_CH2=8'd60, ST_A_CH3=8'd61,
        ST_A_CH4=8'd62, ST_A_CH5=8'd63, ST_A_CH6=8'd64,
        ST_OUTSET=8'd65, ST_WAITOUT=8'd66;

    reg [7:0] st = ST_IDLE;
    reg signed [35:0] mres = 0;
    reg signed [17:0] misc_a = 0, misc_b = 0;
    reg [7:0] mret = 0, nz_ret = 0, aux_ret = 0, div_ret = 0, ss_ret = 0;
    reg signed [19:0] nz_x_r = 0, nz_z_r = 0;
    reg [2:0] nz_k_r = 0;
    reg [5:0] nz_ox_r = 0, nz_oz_r = 0;
    reg [7:0] nz_res = 0;
    reg [9:0] aux_addr_r = 0;
    reg signed [8:0] aux_val = 0;
    reg signed [29:0] div_a_r = 0;
    reg [19:0] div_b_r = 0;
    reg signed [25:0] div_res = 0;
    // sstep helper
    reg signed [19:0] ss_x = 0;
    reg [2:0] ss_op = 0;
    reg [8:0] ss_res = 0;
    // working registers
    reg signed [19:0] ca_r = 0, cb_r = 0, ca2_r = 0, cb2_r = 0, ph_r = 0;
    reg [7:0] n1a_r = 0, n1b_r = 0, w1_r = 0, w2_r = 0;
    reg [8:0] sheet1_r = 0, hfall_r = 0, hfall2_r = 0, hf1a_r = 0, hf2a_r = 0;
    reg [7:0] sheet2_r = 0, rfac_r = 0, rfac2_r = 0, a1_r = 0, a2_r = 0;
    reg [8:0] mixh_r = 0, gfac_r = 0, add1_arg_r = 0, add2_arg_r = 0, amt_g_r = 0;
    reg [1:0] ch = 0;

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

    // frame animation constants
    wire [19:0] f11 = ({4'b0, frame} << 3) + ({4'b0, frame} << 1) + {4'b0, frame};
    wire [7:0] aur_w = f11[12:5];
    wire [19:0] f3 = ({4'b0, frame} << 1) + {4'b0, frame};
    wire [13:0] caoff_w = f3[15:2];
    wire [19:0] f5 = ({4'b0, frame} << 2) + {4'b0, frame};
    wire [13:0] cboff_w = f5[15:2];

    wire signed [35:0] mres_sr8  = mres >>> 8;
    wire signed [35:0] mres_sr15 = mres >>> 15;

    wire signed [17:0] lin_ca_w = $signed({{2{ux[15]}}, ux}) + $signed(mres_sr15[17:0]);
    wire signed [17:0] lin_cb_w = $signed({{2{uz[15]}}, uz}) - $signed(mres_sr15[17:0]);
    wire signed [19:0] ca_calc = mres_sr15[19:0] + $signed({6'b0, caoff_w});
    wire signed [19:0] cb_calc = mres_sr15[19:0] - $signed({6'b0, cboff_w});
    wire signed [19:0] ca2_calc = mres_sr8[19:0] + 20'sd2304;
    wire signed [19:0] cb2_calc = mres_sr8[19:0] + 20'sd512;
    wire [17:0] w1_sum18 = ph_r[17:0] + mres[17:0];
    wire [7:0] w1_calc = w1_sum18[15:8];

    reg signed [19:0] ss_lo_w, ss_D_w;
    always @(*) begin
        case (ss_op)
            3'd0: begin ss_lo_w = 20'sd128;  ss_D_w = 20'sd26;    end
            3'd1: begin ss_lo_w = 20'sd135;  ss_D_w = 20'sd26;    end
            3'd2: begin ss_lo_w = 20'sd1311; ss_D_w = 20'sd5243;  end
            3'd3: begin ss_lo_w = 20'sd9830; ss_D_w = 20'sd16384; end
            3'd4: begin ss_lo_w = 20'sd2621; ss_D_w = 20'sd6554;  end
            3'd5: begin ss_lo_w = 20'sd14746;ss_D_w = 20'sd16384; end
            default: begin ss_lo_w = 20'sd7209; ss_D_w = 20'sd13107; end
        endcase
    end
    wire signed [20:0] ss_diff = $signed({ss_x[19], ss_x}) - $signed({ss_lo_w[19], ss_lo_w});
    wire [20:0] ss_D_pos = {1'b0, ss_D_w};
    wire [19:0] ss_clamp = (ss_diff <= 21'sd0) ? 20'd0 :
                           (ss_diff >= $signed(ss_D_pos)) ? ss_D_w[19:0] : ss_diff[19:0];

    wire signed [17:0] lin_r_w = $signed({{2{ux[15]}}, ux}) + $signed(mres_sr15[17:0]);
    wire signed [17:0] lin_r2_w = $signed({{2{ux[15]}}, ux}) - $signed(mres_sr15[17:0]);
    wire [7:0] ph1_w = ph_r[7:0] + mres_sr8[7:0] + aur_w;
    wire [7:0] ph2_w = ph_r[7:0] + mres_sr8[7:0] - aur_w;

    wire signed [20:0] ray_sum = 21'sd148 + $signed({{1{mres_sr8[19]}}, mres_sr8[19:0]});
    wire [7:0] rays8_w = (ray_sum <= 21'sd0) ? 8'd0 :
                         (ray_sum >= 21'sd255) ? 8'd255 : ray_sum[7:0];

    wire signed [20:0] w1_minus = $signed({5'b0, w1_r}) - 21'sd128;
    wire signed [20:0] mixarg_w = $signed({{5{uy[15]}}, uy}) +
        (w1_minus <<< 4) + (w1_minus <<< 2);

    wire [7:0] idx_w = uy[15] ? 8'd0 : uy[14:7];
    wire [8:0] gfac_w = (mres_sr8[8:0] > 9'd256) ? 9'd256 : mres_sr8[8:0];
    wire [8:0] sh1_w = mres_sr8[8:0];
    wire [8:0] amt_g_w = {3'b0, mres[15:10]};
    wire [8:0] add1_w = mres_sr8[8:0];
    wire [8:0] add2_w = {1'b0, mres_sr8[7:0]};
    wire [8:0] addg_w = {1'b0, mres_sr8[7:0]};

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
    reg [7:0] c1a_c, c2a_c, baseg_c;
    reg signed [8:0] diff1_c, diff2_c;
    always @(*) begin
        case (ch)
            2'd0: begin c1a_c=8'd26;  diff1_c=9'sd81;   c2a_c=8'd38;  diff2_c=9'sd140;  baseg_c=8'd31;  end
            2'd1: begin c1a_c=8'd242; diff1_c=-9'sd171; c2a_c=8'd199; diff2_c=-9'sd135; baseg_c=8'd191; end
            default: begin c1a_c=8'd107; diff1_c=9'sd128; c2a_c=8'd184; diff2_c=9'sd7; baseg_c=8'd97; end
        endcase
    end
    wire signed [11:0] col1_w = $signed({4'b0, c1a_c}) + $signed({{1{mres_sr8[11]}}, mres_sr8[11:0]});
    wire signed [11:0] col2_w = $signed({4'b0, c2a_c}) + $signed({{1{mres_sr8[11]}}, mres_sr8[11:0]});
    wire [9:0] sum1 = {2'b0, out_c} + {1'b0, add1_w};
    wire [9:0] sum2 = {2'b0, out_c} + {1'b0, add2_w};
    wire [9:0] sum3 = {2'b0, out_c} + {1'b0, addg_w};
    wire [7:0] clip1_w = (sum1 > 10'd255) ? 8'd255 : sum1[7:0];
    wire [7:0] clip2_w = (sum2 > 10'd255) ? 8'd255 : sum2[7:0];
    wire [7:0] clip3_w = (sum3 > 10'd255) ? 8'd255 : sum3[7:0];

    always @(posedge clk) begin
        if (rst) begin
            st <= ST_IDLE; out_valid <= 0; out_rgb <= 0;
            mres <= 0; misc_a <= 0; misc_b <= 0; mret <= 0;
            nz_ret <= 0; aux_ret <= 0; div_ret <= 0; ss_ret <= 0;
            nz_x_r <= 0; nz_z_r <= 0; nz_k_r <= 0; nz_ox_r <= 0; nz_oz_r <= 0; nz_res <= 0;
            aux_addr_r <= 0; aux_val <= 0; div_a_r <= 0; div_b_r <= 0; div_res <= 0;
            ss_x <= 0; ss_op <= 0; ss_res <= 0;
            ca_r <= 0; cb_r <= 0; ca2_r <= 0; cb2_r <= 0; ph_r <= 0;
            n1a_r <= 0; n1b_r <= 0; w1_r <= 0; w2_r <= 0;
            sheet1_r <= 0; hfall_r <= 0; hfall2_r <= 0; hf1a_r <= 0; hf2a_r <= 0;
            sheet2_r <= 0; rfac_r <= 0; rfac2_r <= 0; a1_r <= 0; a2_r <= 0;
            mixh_r <= 0; gfac_r <= 0; add1_arg_r <= 0; add2_arg_r <= 0; amt_g_r <= 0; ch <= 0;
        end else begin
            case (st)
                ST_IDLE: begin
                    out_valid <= 1'b0;
                    if (in_valid && in_ready) begin out_rgb <= in_rgb; st <= ST_CHECK; end
                end
                ST_CHECK: if (env_night < 9'd4) st <= ST_OUTSET; else st <= ST_A_LIN1;
                ST_MREQ: if (m_req_ready) st <= ST_MWAIT;
                ST_MWAIT: if (m_resp_valid) begin mres <= m_resp_p; st <= mret; end
                ST_NZREQ: if (nz_req_ready) st <= ST_NZWAIT;
                ST_NZWAIT: if (nz_resp_valid && nz_resp_tag == 2'd2) begin nz_res <= nz_resp_n; st <= nz_ret; end
                ST_AUXQ: if (aux_req_ready) st <= ST_AUXW;
                ST_AUXW: if (aux_resp_valid && aux_resp_port == 2'd1) begin aux_val <= aux_resp_data; st <= aux_ret; end
                ST_DIVST: st <= ST_DIVW;
                ST_DIVW: if (div_done) begin div_res <= div_q; st <= div_ret; end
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
                ST_SS_A: begin ss_res <= aux_val; st <= ss_ret; end
                // ---------------------------------------------- ca / cb and noise layers
                ST_A_LIN1: begin
                    misc_a <= {{2{uz[15]}}, uz}; misc_b <= 18'sd7209;
                    mret <= ST_A_CA1; st <= ST_MREQ;
                end
                ST_A_CA1: begin
                    misc_a <= lin_ca_w; misc_b <= 18'sd1536;
                    mret <= ST_A_CA2; st <= ST_MREQ;
                end
                ST_A_CA2: begin
                    ca_r <= ca_calc;
                    misc_a <= {{2{ux[15]}}, ux}; misc_b <= 18'sd6554;
                    mret <= ST_A_CB1; st <= ST_MREQ;
                end
                ST_A_CB1: begin
                    misc_a <= lin_cb_w; misc_b <= 18'sd768;
                    mret <= ST_A_CB2; st <= ST_MREQ;
                end
                ST_A_CB2: begin
                    cb_r <= cb_calc;
                    nz_x_r <= ca_r; nz_z_r <= cb_calc;
                    nz_k_r <= 3'd0; nz_ox_r <= 6'd4; nz_oz_r <= 6'd9;
                    nz_ret <= ST_A_N1D; st <= ST_NZREQ;
                end
                ST_A_N1D: begin
                    n1a_r <= nz_res;
                    nz_x_r <= ca_r <<< 1; nz_z_r <= cb_r <<< 1;
                    nz_ox_r <= 6'd19; nz_oz_r <= 6'd3;
                    nz_ret <= ST_A_N1BD; st <= ST_NZREQ;
                end
                ST_A_N1BD: begin
                    n1b_r <= nz_res;
                    misc_a <= $signed({10'b0, n1a_r}); misc_b <= 18'sd184;
                    mret <= ST_A_W1M1; st <= ST_MREQ;
                end
                ST_A_W1M1: begin
                    ph_r <= mres[19:0];
                    misc_a <= $signed({10'b0, n1b_r}); misc_b <= 18'sd72;
                    mret <= ST_A_W1M2; st <= ST_MREQ;
                end
                ST_A_W1M2: begin
                    w1_r <= w1_calc;
                    ss_x <= $signed({12'b0, w1_calc}); ss_op <= 3'd0; ss_ret <= ST_A_SS1;
                    st <= ST_SS_GO;
                end
                ST_A_SS1: begin
                    sheet1_r <= ss_res;
                    misc_a <= ca_r[17:0]; misc_b <= 18'sd205;
                    mret <= ST_A_CA2M; st <= ST_MREQ;
                end
                ST_A_CA2M: begin
                    ca2_r <= ca2_calc;
                    misc_a <= cb_r[17:0]; misc_b <= 18'sd205;
                    mret <= ST_A_CB2M; st <= ST_MREQ;
                end
                ST_A_CB2M: begin
                    cb2_r <= cb2_calc;
                    nz_x_r <= ca2_r; nz_z_r <= cb2_calc;
                    nz_ox_r <= 6'd22; nz_oz_r <= 6'd17;
                    nz_ret <= ST_A_N2D; st <= ST_NZREQ;
                end
                ST_A_N2D: begin
                    w2_r <= nz_res;
                    ss_x <= $signed({12'b0, nz_res}); ss_op <= 3'd1; ss_ret <= ST_A_SS2;
                    st <= ST_SS_GO;
                end
                ST_A_SS2: begin
                    misc_a <= $signed({9'b0, ss_res}); misc_b <= 18'sd141;
                    mret <= ST_A_SS2M; st <= ST_MREQ;
                end
                ST_A_SS2M: begin
                    sheet2_r <= mres_sr8[7:0];
                    ss_x <= {{4{uy[15]}}, uy}; ss_op <= 3'd2; ss_ret <= ST_A_HF1;
                    st <= ST_SS_GO;
                end
                ST_A_HF1: begin
                    hf1a_r <= ss_res;
                    ss_x <= {{4{uy[15]}}, uy}; ss_op <= 3'd3; ss_ret <= ST_A_HF2;
                    st <= ST_SS_GO;
                end
                ST_A_HF2: begin
                    misc_a <= $signed({9'b0, hf1a_r});
                    misc_b <= $signed({9'b0, 9'd256 - ss_res});
                    mret <= ST_A_HF1M; st <= ST_MREQ;
                end
                ST_A_HF1M: begin
                    hfall_r <= mres_sr8[8:0];
                    ss_x <= {{4{uy[15]}}, uy}; ss_op <= 3'd4; ss_ret <= ST_A_HF3;
                    st <= ST_SS_GO;
                end
                ST_A_HF3: begin
                    hf2a_r <= ss_res;
                    ss_x <= {{4{uy[15]}}, uy}; ss_op <= 3'd5; ss_ret <= ST_A_HF4;
                    st <= ST_SS_GO;
                end
                ST_A_HF4: begin
                    misc_a <= $signed({9'b0, hf2a_r});
                    misc_b <= $signed({9'b0, 9'd256 - ss_res});
                    mret <= ST_A_HF2M; st <= ST_MREQ;
                end
                ST_A_HF2M: begin
                    hfall2_r <= mres_sr8[8:0];
                    misc_a <= {{2{uz[15]}}, uz}; misc_b <= 18'sd5898;
                    mret <= ST_A_LR1; st <= ST_MREQ;
                end
                ST_A_LR1: begin
                    misc_a <= lin_r_w; misc_b <= 18'sd5215;
                    mret <= ST_A_PH1; st <= ST_MREQ;
                end
                ST_A_PH1: begin
                    ph_r <= mres_sr15[19:0];
                    misc_a <= $signed({10'b0, w1_r}); misc_b <= 18'sd367;
                    mret <= ST_A_PH1B; st <= ST_MREQ;
                end
                ST_A_PH1B: begin
                    aux_addr_r <= {2'b00, ph1_w}; aux_ret <= ST_A_SIN1; st <= ST_AUXQ;
                end
                ST_A_SIN1: begin
                    misc_a <= {{9{aux_val[8]}}, aux_val}; misc_b <= 18'sd215;
                    mret <= ST_A_RAY1; st <= ST_MREQ;
                end
                ST_A_RAY1: begin
                    misc_a <= $signed({10'b0, rays8_w}); misc_b <= 18'sd166;
                    mret <= ST_A_RFAC1; st <= ST_MREQ;
                end
                ST_A_RFAC1: begin
                    rfac_r <= 8'd90 + mres_sr8[7:0];
                    misc_a <= {{2{uz[15]}}, uz}; misc_b <= 18'sd4915;
                    mret <= ST_A_LR2; st <= ST_MREQ;
                end
                ST_A_LR2: begin
                    misc_a <= lin_r2_w; misc_b <= 18'sd3911;
                    mret <= ST_A_PH2; st <= ST_MREQ;
                end
                ST_A_PH2: begin
                    ph_r <= mres_sr15[19:0];
                    misc_a <= $signed({10'b0, w2_r}); misc_b <= 18'sd285;
                    mret <= ST_A_PH2B; st <= ST_MREQ;
                end
                ST_A_PH2B: begin
                    aux_addr_r <= {2'b00, ph2_w}; aux_ret <= ST_A_SIN2; st <= ST_AUXQ;
                end
                ST_A_SIN2: begin
                    misc_a <= {{9{aux_val[8]}}, aux_val}; misc_b <= 18'sd215;
                    mret <= ST_A_RAY2; st <= ST_MREQ;
                end
                ST_A_RAY2: begin
                    misc_a <= $signed({10'b0, rays8_w}); misc_b <= 18'sd166;
                    mret <= ST_A_RFAC2; st <= ST_MREQ;
                end
                ST_A_RFAC2: begin
                    rfac2_r <= 8'd90 + mres_sr8[7:0];
                    misc_a <= $signed({9'b0, sheet1_r}); misc_b <= $signed({9'b0, hfall_r});
                    mret <= ST_A_A1M; st <= ST_MREQ;
                end
                ST_A_A1M: begin
                    misc_a <= $signed({9'b0, sh1_w}); misc_b <= $signed({10'b0, rfac_r});
                    mret <= ST_A_A1M2; st <= ST_MREQ;
                end
                ST_A_A1M2: begin
                    a1_r <= mres_sr8[7:0];
                    misc_a <= $signed({10'b0, sheet2_r}); misc_b <= $signed({9'b0, hfall2_r});
                    mret <= ST_A_A2M; st <= ST_MREQ;
                end
                ST_A_A2M: begin
                    misc_a <= $signed({9'b0, sh1_w}); misc_b <= $signed({10'b0, rfac2_r});
                    mret <= ST_A_A2M2; st <= ST_MREQ;
                end
                ST_A_A2M2: begin
                    a2_r <= mres_sr8[7:0];
                    ss_x <= mixarg_w[19:0]; ss_op <= 3'd6; ss_ret <= ST_A_SSMIX;
                    st <= ST_SS_GO;
                end
                ST_A_SSMIX: begin
                    mixh_r <= ss_res;
                    misc_a <= $signed({9'b0, env_night}); misc_b <= 18'sd294;
                    mret <= ST_A_GFAC; st <= ST_MREQ;
                end
                ST_A_GFAC: begin
                    gfac_r <= gfac_w;
                    misc_a <= $signed({10'b0, a1_r}); misc_b <= $signed({9'b0, gfac_w});
                    mret <= ST_A_AMT1; st <= ST_MREQ;
                end
                ST_A_AMT1: begin
                    misc_a <= $signed({10'b0, mres_sr8[7:0]}); misc_b <= 18'sd320;
                    mret <= ST_A_ARG1; st <= ST_MREQ;
                end
                ST_A_ARG1: begin
                    add1_arg_r <= mres_sr8[8:0];
                    misc_a <= $signed({10'b0, a2_r}); misc_b <= $signed({9'b0, gfac_r});
                    mret <= ST_A_AMT2; st <= ST_MREQ;
                end
                ST_A_AMT2: begin
                    misc_a <= $signed({10'b0, mres_sr8[7:0]}); misc_b <= 18'sd230;
                    mret <= ST_A_ARG2; st <= ST_MREQ;
                end
                ST_A_ARG2: begin
                    add2_arg_r <= {1'b0, mres_sr8[7:0]};
                    aux_addr_r <= {2'b01, idx_w}; aux_ret <= ST_A_TGL; st <= ST_AUXQ;
                end
                ST_A_TGL: begin
                    misc_a <= $signed({10'b0, idx_w}); misc_b <= $signed({10'b0, aux_val[7:0]});
                    mret <= ST_A_TG2; st <= ST_MREQ;
                end
                ST_A_TG2: begin
                    misc_a <= $signed({10'b0, mres_sr8[7:0]}); misc_b <= $signed({9'b0, env_night});
                    mret <= ST_A_TG3; st <= ST_MREQ;
                end
                ST_A_TG3: begin
                    amt_g_r <= amt_g_w;
                    ch <= 2'd0; st <= ST_A_CH1;
                end
                // ---------------------------------------------- final per-channel adds
                ST_A_CH1: begin
                    misc_a <= {{9{diff1_c[8]}}, diff1_c}; misc_b <= $signed({9'b0, mixh_r});
                    mret <= ST_A_CH2; st <= ST_MREQ;
                end
                ST_A_CH2: begin
                    misc_a <= {{6{col1_w[11]}}, col1_w}; misc_b <= $signed({9'b0, add1_arg_r});
                    mret <= ST_A_CH3; st <= ST_MREQ;
                end
                ST_A_CH3: begin
                    case (ch)
                        2'd0: out_rgb[23:16] <= clip1_w;
                        2'd1: out_rgb[15:8] <= clip1_w;
                        default: out_rgb[7:0] <= clip1_w;
                    endcase
                    misc_a <= {{9{diff2_c[8]}}, diff2_c}; misc_b <= $signed({9'b0, mixh_r});
                    mret <= ST_A_CH4; st <= ST_MREQ;
                end
                ST_A_CH4: begin
                    misc_a <= {{6{col2_w[11]}}, col2_w}; misc_b <= $signed({9'b0, add2_arg_r});
                    mret <= ST_A_CH5; st <= ST_MREQ;
                end
                ST_A_CH5: begin
                    case (ch)
                        2'd0: out_rgb[23:16] <= clip2_w;
                        2'd1: out_rgb[15:8] <= clip2_w;
                        default: out_rgb[7:0] <= clip2_w;
                    endcase
                    misc_a <= $signed({10'b0, baseg_c}); misc_b <= $signed({9'b0, amt_g_r});
                    mret <= ST_A_CH6; st <= ST_MREQ;
                end
                ST_A_CH6: begin
                    case (ch)
                        2'd0: out_rgb[23:16] <= clip3_w;
                        2'd1: out_rgb[15:8] <= clip3_w;
                        default: out_rgb[7:0] <= clip3_w;
                    endcase
                    if (ch == 2'd2) st <= ST_OUTSET;
                    else begin ch <= ch + 2'd1; st <= ST_A_CH1; end
                end
                ST_OUTSET: begin out_valid <= 1'b1; st <= ST_WAITOUT; end
                ST_WAITOUT: if (out_ready) begin out_valid <= 1'b0; st <= ST_IDLE; end
                default: st <= ST_IDLE;
            endcase
        end
    end
endmodule
