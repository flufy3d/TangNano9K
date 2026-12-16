// VISTA full-sky star layer (bit-exact with model/vista.py::eval_stars_fixed).
module vista_sky_stars (
    input  wire               clk,
    input  wire               rst,
    input  wire               in_valid,
    output wire               in_ready,
    input  wire [23:0]        in_rgb,
    input  wire signed [15:0] ux, uy, uz,
    input  wire [15:0]        frame,
    input  wire [8:0]         env_night,
    // VAL pair table load / read (entry a = {VAL[a+1],VAL[a]}, low byte = VAL[a])
    input  wire               val_we,
    input  wire [5:0]         val_waddr,
    input  wire [15:0]        val_wdata,
    // shared multiplier
    output wire               m_req_valid,
    input  wire               m_req_ready,
    output wire signed [17:0] m_req_a, m_req_b,
    input  wire               m_resp_valid,
    input  wire signed [35:0] m_resp_p,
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
        ST_VWAIT=8'd4, ST_DIVST=8'd5, ST_DIVW=8'd6,
        ST_L_INIT=8'd7, ST_L_LIN=8'd8, ST_L_UQ=8'd9, ST_L_VQ=8'd10,
        ST_L_VA=8'd11, ST_L_VB=8'd12, ST_L_H1=8'd13, ST_L_H2=8'd14,
        ST_L_PRES=8'd15, ST_L_DX2=8'd16, ST_L_DY2=8'd17, ST_L_D96=8'd18,
        ST_L_STR=8'd19, ST_L_SB=8'd20, ST_L_TW=8'd21, ST_L_ADDW=8'd22, ST_L_NEXT=8'd23,
        ST_F_SCAL=8'd24, ST_F_FAC=8'd25, ST_F_AMT=8'd26, ST_F_ARG=8'd27,
        ST_F_CH=8'd28, ST_F_ADD=8'd29, ST_OUTSET=8'd30, ST_WAITOUT=8'd31;

    reg [7:0] st = ST_IDLE;
    reg signed [35:0] mres = 0;
    reg signed [17:0] misc_a = 0, misc_b = 0;
    reg [7:0] mret = 0;
    reg signed [29:0] div_a_r = 0;
    reg [19:0] div_b_r = 0;
    reg [7:0] div_ret = 0;
    reg signed [25:0] div_res = 0;
    // VAL read helper
    reg [5:0] val_addr_r = 0;
    reg [7:0] val_ret = 0;
    wire [15:0] val_qa;
    vista_dpram #(.DW(16)) u_val (
        .clk(clk), .wea(val_we), .aa(val_we ? {3'b0, val_waddr} : {3'b0, val_addr_r}),
        .da(val_wdata), .qa(val_qa),
        .web(1'b0), .ab(9'd0), .db(16'd0), .qb()
    );
    // working registers
    reg signed [21:0] lin_u_r = 0, lin_v_r = 0;
    reg [5:0] ix6_r = 0, iy6_r = 0;
    reg [7:0] fx_r = 0, fy_r = 0;
    reg [7:0] va_r = 0, vb_r = 0, h1_r = 0, h2_r = 0;
    reg [1:0] sl_idx = 0;
    reg [9:0] star_acc = 0;
    reg [17:0] acc18 = 0;
    reg [7:0] str_r = 0, strength_r = 0;
    reg [8:0] addarg_r = 0;
    reg [1:0] ch = 0;

    assign in_ready = (st == ST_IDLE) && !out_valid;
    assign busy = (st != ST_IDLE) || out_valid;
    assign m_req_valid = (st == ST_MREQ);
    assign m_req_a = misc_a;
    assign m_req_b = misc_b;
    assign div_start = (st == ST_DIVST);
    assign div_a = {{6{div_a_r[29]}}, div_a_r};
    assign div_b = {{7{div_b_r[19]}}, div_b_r};

    // per-layer constants
    reg [11:0] scale_w;
    reg [13:0] voff_w;
    reg [7:0]  weight_w;
    reg [15:0] r2_w;
    reg [4:0]  uoff_w;
    always @(*) begin
        case (sl_idx)
            2'd0: begin scale_w=12'd64;  voff_w=14'd0;    weight_w=8'd242; r2_w=16'd6400; uoff_w=5'd0;  end
            2'd1: begin scale_w=12'd103; voff_w=14'd1792; weight_w=8'd140; r2_w=16'd5184; uoff_w=5'd0;  end
            default: begin scale_w=12'd47; voff_w=14'd3584; weight_w=8'd140; r2_w=16'd4624; uoff_w=5'd0; end
        endcase
    end
    wire [8:0] lay11 = (sl_idx == 2'd0) ? 9'd0 : (sl_idx == 2'd1) ? 9'd11 : 9'd22;
    wire [8:0] lay5  = (sl_idx == 2'd0) ? 9'd0 : (sl_idx == 2'd1) ? 9'd5  : 9'd10;
    wire [8:0] lay17 = (sl_idx == 2'd0) ? 9'd0 : (sl_idx == 2'd1) ? 9'd17 : 9'd34;
    wire [8:0] lay29 = (sl_idx == 2'd0) ? 9'd29 : (sl_idx == 2'd1) ? 9'd30 : 9'd31;

    wire signed [35:0] mres_sr7  = mres >>> 7;
    wire signed [35:0] mres_sr8  = mres >>> 8;
    wire signed [35:0] mres_sr15 = mres >>> 15;
    wire signed [20:0] uq_w = mres_sr7[20:0] +
        ((sl_idx == 2'd0) ? 21'sd0 : (sl_idx == 2'd1) ? 21'sd2816 : 21'sd5632);
    wire signed [20:0] vq_w = mres_sr7[20:0] + $signed({7'b0, voff_w});
    wire [5:0] ix6_w = uq_w[13:8];
    wire [5:0] iy6_w = vq_w[13:8];

    // index helpers
    wire [8:0] iy5_tmp = ({3'b0, iy6_w} << 2) + {3'b0, iy6_w} + lay11;
    wire [5:0] idxA_w = iy5_tmp[5:0];
    wire [9:0] iy9_tmp = ({4'b0, iy6_r} << 3) + {4'b0, iy6_r} + lay5;
    wire [5:0] idxB_w = iy9_tmp[5:0];
    wire [9:0] ix7_tmp = ({4'b0, ix6_r} << 3) - {4'b0, ix6_r} + {2'b0, va_r} + lay17;
    wire [5:0] idx1_w = ix7_tmp[5:0];
    wire [9:0] ix3_tmp = ({4'b0, ix6_r} << 1) + {4'b0, ix6_r} + {2'b0, vb_r} + lay29;
    wire [5:0] idx2_w = ix3_tmp[5:0];

    // star geometry
    wire signed [17:0] lin_u_w = $signed({{2{ux[15]}}, ux}) + mres_sr15[17:0];
    wire signed [17:0] lin_v_w = $signed({{2{uy[15]}}, uy}) + mres_sr15[17:0];

    wire [7:0] ox_w = 8'd76 + {1'b0, h2_r[2:0], 4'b0};
    wire [7:0] oy_w = 8'd76 + {1'b0, h2_r[5:3], 4'b0};
    wire signed [8:0] dx_w = $signed({1'b0, fx_r}) - $signed({1'b0, ox_w});
    wire signed [8:0] dy_w = $signed({1'b0, fy_r}) - $signed({1'b0, oy_w});
    wire present_w = (h1_r[3:0] < ((sl_idx == 2'd0) ? 4'd2 : 4'd1));
    wire [17:0] d2_w = acc18 + mres[17:0];

    // br and twinkle
    wire [11:0] brp = ({8'b0, h1_r[7:4]} << 3) + {8'b0, h1_r[7:4]};
    wire [7:0] br_w = 8'd120 + brp[7:0];
    wire [19:0] frm20 = {4'b0, frame};
    wire [19:0] frm2w = {3'b0, frame, 1'b0};
    wire [19:0] frm4w = {2'b0, frame, 2'b0};
    wire [19:0] frame_mul = (h1_r[1:0] == 2'd0) ? frm20 :
                            (h1_r[1:0] == 2'd1) ? frm2w :
                            (h1_r[1:0] == 2'd2) ? (frm20 + frm2w) : frm4w;
    wire [19:0] h1x7 = {9'b0, h1_r, 3'b0} - {12'b0, h1_r};
    wire [19:0] ph_full = frame_mul + h1x7;
    wire [5:0] ph_w = ph_full[5:0];
    wire [5:0] ph_inv = 6'd63 - ph_w;
    wire [7:0] tri_w = ph_w[5] ? {1'b0, ph_inv[4:0], 3'b0} : {1'b0, ph_w[4:0], 3'b0};
    wire [7:0] twf_w = 8'd176 + {2'b0, tri_w[7:2]};

    // final scalar terms
    wire [7:0] strength_w = (star_acc > 10'd255) ? 8'd255 : star_acc[7:0];
    wire signed [20:0] uy21 = $signed({{5{uy[15]}}, uy});
    wire signed [21:0] up655 = {uy21[20], uy21} + 22'sd655;
    wire signed [23:0] up655_24 = {{2{up655[21]}}, up655};
    wire signed [23:0] umul3 = up655_24 + (up655_24 <<< 1);
    wire signed [23:0] ush5 = umul3 >>> 5;
    wire [8:0] above_w = (ush5 <= 24'sd0) ? 9'd0 :
                         (ush5 >= 24'sd256) ? 9'd256 : ush5[8:0];
    wire [7:0] col_c = (ch == 2'd0) ? 8'd224 : (ch == 2'd1) ? 8'd235 : 8'd255;
    wire [7:0] out_c = (ch == 2'd0) ? out_rgb[23:16] :
                       (ch == 2'd1) ? out_rgb[15:8] : out_rgb[7:0];
    wire [8:0] add_w = mres_sr8[8:0];
    wire [9:0] out_sum_w = {2'b0, out_c} + {1'b0, add_w};
    wire [7:0] out_new_w = (out_sum_w > 10'd255) ? 8'd255 : out_sum_w[7:0];
    wire signed [35:0] mres_sr8_f = mres >>> 8;

    always @(posedge clk) begin
        if (rst) begin
            st <= ST_IDLE; out_valid <= 0; out_rgb <= 0;
            mres <= 0; misc_a <= 0; misc_b <= 0; mret <= 0;
            div_a_r <= 0; div_b_r <= 0; div_ret <= 0; div_res <= 0;
            val_addr_r <= 0; val_ret <= 0;
            lin_u_r <= 0; lin_v_r <= 0; ix6_r <= 0; iy6_r <= 0; fx_r <= 0; fy_r <= 0;
            va_r <= 0; vb_r <= 0; h1_r <= 0; h2_r <= 0; sl_idx <= 0; star_acc <= 0;
            acc18 <= 0; str_r <= 0; strength_r <= 0; addarg_r <= 0; ch <= 0;
        end else begin
            case (st)
                ST_IDLE: begin
                    out_valid <= 1'b0;
                    if (in_valid && in_ready) begin
                        out_rgb <= in_rgb;
                        sl_idx <= 2'd0; star_acc <= 10'd0;
                        st <= ST_CHECK;
                    end
                end
                ST_CHECK: if (env_night < 9'd4) st <= ST_OUTSET; else st <= ST_L_INIT;
                ST_MREQ: if (m_req_ready) st <= ST_MWAIT;
                ST_MWAIT: if (m_resp_valid) begin mres <= m_resp_p; st <= mret; end
                ST_VWAIT: st <= val_ret;
                ST_DIVST: st <= ST_DIVW;
                ST_DIVW: if (div_done) begin div_res <= div_q; st <= div_ret; end

                ST_L_INIT: begin
                    misc_a <= {{2{uz[15]}}, uz}; misc_b <= 18'sd12452;
                    mret <= ST_L_LIN; st <= ST_MREQ;
                end
                ST_L_LIN: begin
                    lin_u_r <= $signed({{4{ux[15]}}, ux}) + mres_sr15[21:0];
                    lin_v_r <= $signed({{4{uy[15]}}, uy}) + mres_sr15[21:0];
                    misc_a <= lin_u_w; misc_b <= $signed({6'b0, scale_w});
                    mret <= ST_L_UQ; st <= ST_MREQ;
                end
                ST_L_UQ: begin
                    fx_r <= uq_w[7:0]; ix6_r <= ix6_w;
                    misc_a <= lin_v_r[17:0]; misc_b <= $signed({6'b0, scale_w});
                    mret <= ST_L_VQ; st <= ST_MREQ;
                end
                ST_L_VQ: begin
                    fy_r <= vq_w[7:0]; iy6_r <= iy6_w;
                    val_addr_r <= idxA_w; val_ret <= ST_L_VA; st <= ST_VWAIT;
                end
                ST_L_VA: begin
                    va_r <= val_qa[7:0];
                    val_addr_r <= idxB_w; val_ret <= ST_L_VB; st <= ST_VWAIT;
                end
                ST_L_VB: begin
                    vb_r <= val_qa[7:0];
                    val_addr_r <= idx1_w; val_ret <= ST_L_H1; st <= ST_VWAIT;
                end
                ST_L_H1: begin
                    h1_r <= val_qa[7:0];
                    val_addr_r <= idx2_w; val_ret <= ST_L_H2; st <= ST_VWAIT;
                end
                ST_L_H2: begin
                    h2_r <= val_qa[7:0];
                    st <= ST_L_PRES;
                end
                ST_L_PRES: begin
                    if (!present_w) st <= ST_L_NEXT;
                    else begin
                        misc_a <= {{9{dx_w[8]}}, dx_w};
                        misc_b <= {{9{dx_w[8]}}, dx_w};
                        mret <= ST_L_DX2; st <= ST_MREQ;
                    end
                end
                ST_L_DX2: begin
                    acc18 <= mres[17:0];
                    misc_a <= {{9{dy_w[8]}}, dy_w};
                    misc_b <= {{9{dy_w[8]}}, dy_w};
                    mret <= ST_L_DY2; st <= ST_MREQ;
                end
                ST_L_DY2: begin
                    if (d2_w >= {2'b0, r2_w}) st <= ST_L_NEXT;
                    else begin
                        misc_a <= $signed(d2_w); misc_b <= 18'sd96;
                        mret <= ST_L_D96; st <= ST_MREQ;
                    end
                end
                ST_L_D96: begin
                    div_a_r <= mres[29:0];
                    div_b_r <= {4'b0, r2_w};
                    div_ret <= ST_L_STR; st <= ST_DIVST;
                end
                ST_L_STR: begin
                    str_r <= 8'd255 - div_res[7:0];
                    misc_a <= $signed({10'b0, 8'd255 - div_res[7:0]});
                    misc_b <= $signed({10'b0, br_w});
                    mret <= ST_L_SB; st <= ST_MREQ;
                end
                ST_L_SB: begin
                    misc_a <= $signed({10'b0, mres_sr8[7:0]});
                    misc_b <= $signed({10'b0, twf_w});
                    mret <= ST_L_TW; st <= ST_MREQ;
                end
                ST_L_TW: begin
                    misc_a <= $signed({10'b0, mres_sr8[7:0]});
                    misc_b <= $signed({10'b0, weight_w});
                    mret <= ST_L_ADDW; st <= ST_MREQ;
                end
                ST_L_ADDW: begin
                    star_acc <= star_acc + {2'b0, mres_sr8[7:0]};
                    st <= ST_L_NEXT;
                end
                ST_L_NEXT: begin
                    if (sl_idx == 2'd2) st <= ST_F_SCAL;
                    else begin sl_idx <= sl_idx + 2'd1; st <= ST_L_INIT; end
                end

                // ---------------------------------------------- final colour add
                ST_F_SCAL: begin
                    strength_r <= strength_w;
                    misc_a <= $signed({9'b0, above_w}); misc_b <= $signed({9'b0, env_night});
                    mret <= ST_F_FAC; st <= ST_MREQ;
                end
                ST_F_FAC: begin
                    misc_a <= $signed({10'b0, strength_r});
                    misc_b <= $signed({9'b0, mres_sr8[8:0]});
                    mret <= ST_F_AMT; st <= ST_MREQ;
                end
                ST_F_AMT: begin
                    misc_a <= $signed({10'b0, mres_sr8[7:0]});
                    misc_b <= 18'sd290;
                    mret <= ST_F_ARG; st <= ST_MREQ;
                end
                ST_F_ARG: begin
                    addarg_r <= mres_sr8[8:0];
                    ch <= 2'd0; st <= ST_F_CH;
                end
                ST_F_CH: begin
                    misc_a <= $signed({10'b0, col_c});
                    misc_b <= $signed({9'b0, addarg_r});
                    mret <= ST_F_ADD; st <= ST_MREQ;
                end
                ST_F_ADD: begin
                    case (ch)
                        2'd0: out_rgb[23:16] <= out_new_w;
                        2'd1: out_rgb[15:8] <= out_new_w;
                        default: out_rgb[7:0] <= out_new_w;
                    endcase
                    if (ch == 2'd2) st <= ST_OUTSET;
                    else begin ch <= ch + 2'd1; st <= ST_F_CH; end
                end
                ST_OUTSET: begin out_valid <= 1'b1; st <= ST_WAITOUT; end
                ST_WAITOUT: if (out_ready) begin out_valid <= 1'b0; st <= ST_IDLE; end
                default: st <= ST_IDLE;
            endcase
        end
    end
endmodule
