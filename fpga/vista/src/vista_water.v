// VISTA water shading engine (Step 3c): bit-exact model/vista.py::shade_world water branch.
// Ripple noise (4 calls), ripple normal, reflection direction, fresnel, half-vector normal,
// specular p12/p90 powers, deep-water/sun/fog blending.  Sky reflection uses the shared
// sky_base engine through a request/response handshake (in parallel with fresnel/spec).
module vista_water (
    input  wire               clk,
    input  wire               rst,
    input  wire               in_valid,
    output wire               in_ready,
    input  wire [14:0]        in_pix,
    input  wire signed [17:0] in_hx,
    input  wire signed [17:0] in_hz,
    input  wire [14:0]        in_t,
    input  wire signed [15:0] in_dx,
    input  wire signed [15:0] in_dy,
    input  wire signed [15:0] in_dz,
    input  wire [15:0]        frame_no,
    // environment
    input  wire signed [15:0] env_sun_x, env_sun_y, env_sun_z,
    input  wire [7:0]         env_sun_r, env_sun_g, env_sun_b,
    input  wire [7:0]         env_deep_r, env_deep_g, env_deep_b,
    input  wire [7:0]         env_fogc_r, env_fogc_g, env_fogc_b,
    input  wire [8:0]         env_day,
    // reflection request to sky engine
    output wire               ref_req_valid,
    input  wire               ref_req_ready,
    output wire signed [15:0] ref_dx, ref_dy, ref_dz,
    input  wire               ref_valid,
    output wire               ref_ready,
    input  wire [23:0]        ref_rgb,
    // shared multiplier client 2
    output wire               m_req_valid,
    input  wire               m_req_ready,
    output wire signed [17:0] m_req_a, m_req_b,
    input  wire               m_resp_valid,
    input  wire signed [35:0] m_resp_p,
    // noise client tag 1
    output wire               nz_req_valid,
    input  wire               nz_req_ready,
    output wire [1:0]         nz_req_tag,
    output wire signed [19:0] nz_x, nz_z,
    output wire [2:0]         nz_k,
    output wire [5:0]         nz_ox, nz_oz,
    input  wire               nz_resp_valid,
    input  wire [1:0]         nz_resp_tag,
    input  wire [7:0]         nz_resp_n,
    // norm client tag 2
    output wire               n_req_valid,
    input  wire               n_req_ready,
    output wire [1:0]         n_req_tag,
    output wire [35:0]        n_req_l2,
    output wire               n_req_sqrt,
    output wire signed [17:0] hold_a, hold_b, hold_c,
    input  wire               n_resp_valid,
    input  wire [1:0]         n_resp_tag,
    input  wire signed [15:0] n_resp_qa, n_resp_qb, n_resp_qc,
    input  wire [17:0]        n_resp_sqrt,
    // aux ROM service port 2
    output wire               aux_req_valid,
    input  wire               aux_req_ready,
    output reg  [9:0]         aux_addr = 0,
    input  wire               aux_resp_valid,
    input  wire [1:0]         aux_resp_port,
    input  wire [8:0]         aux_resp_data,
    // pixel write
    output reg                px_valid = 0,
    input  wire               px_ready,
    output wire [7:0]         px_x,
    output wire [6:0]         px_y,
    output reg  [23:0]        px_rgb = 0
);
    localparam [6:0]
        ST_IDLE=7'd0, ST_MREQ=7'd1, ST_MWAIT=7'd2, ST_AUXREQ=7'd3, ST_AUXWAIT=7'd4,
        ST_NZREQ=7'd5, ST_NZWAIT=7'd6, ST_NREQ=7'd7, ST_NWAIT=7'd8,
        ST_A1_SET=7'd10, ST_A1_GOT=7'd11, ST_A2_GOT=7'd12,
        ST_B1_GOT=7'd13, ST_B2_GOT=7'd14, ST_SQ1=7'd15, ST_SQ2=7'd16,
        ST_N1_DONE=7'd17, ST_DOT1=7'd18, ST_DOT2=7'd19, ST_DOT3=7'd20,
        ST_RX_DONE=7'd21, ST_RY_DONE=7'd22, ST_RZ_DONE=7'd23, ST_REF_REQ=7'd24,
        ST_FRES_T1=7'd25, ST_FRES_T2=7'd26, ST_FRES_T4=7'd27,
        ST_HSQ1=7'd28, ST_HSQ2=7'd29, ST_HSQ3=7'd30, ST_HDONE=7'd31,
        ST_NDH1=7'd32, ST_NDH2=7'd33, ST_NDH3=7'd34,
        ST_PQ1=7'd35, ST_PQ2=7'd36, ST_PQ3=7'd37, ST_PT90=7'd38, ST_P12=7'd39,
        ST_PQ4=7'd40, ST_PA4=7'd41, ST_PQ5=7'd42, ST_PQ6=7'd43, ST_PA6=7'd44,
        ST_SPEC_CALC=7'd45, ST_SPEC1=7'd46, ST_SPEC2=7'd47,
        ST_WAIT_REF=7'd48, ST_WC_PREP=7'd49, ST_WC_LOOP=7'd50,
        ST_SA_PREP=7'd51, ST_SA_LOOP=7'd52, ST_WFOG_W=7'd53,
        ST_WFG_PREP=7'd54, ST_WFG_LOOP=7'd55, ST_OUT=7'd56, ST_WPX=7'd57,
        ST_FRES_T4B=7'd58, ST_SPEC_C1=7'd59, ST_SPEC_C2=7'd60, ST_SPEC_C3=7'd61, ST_RZ_WAIT=7'd62;

    reg [6:0] st = ST_IDLE;
    reg [6:0] mret = 0, nret = 0, nzret = 0, aret = 0;

    reg [14:0] pix_r = 0;
    reg [14:0] thit = 0;
    reg signed [17:0] wx = 0, wz = 0;
    reg signed [15:0] wux = 0, wuy = 0, wuz = 0;
    reg signed [17:0] rnxa = 0, rnza = 0;
    reg signed [17:0] wh_a = 0, wh_b = 0, wh_c = 0;
    reg signed [17:0] ma18 = 0, mb18 = 0;
    reg signed [35:0] mres = 0;
    reg [35:0] n_l2 = 0;
    reg signed [15:0] nrqa = 0, nrqb = 0, nrqc = 0;
    reg signed [15:0] nrx = 0, nry = 0, nrz = 0;
    reg signed [17:0] ddn = 0;
    reg signed [15:0] rx_r = 0, ry_r = 0, rz_r = 0, ryc_r = 0;
    reg [14:0] ndh = 0;
    reg [14:0] pcur = 0, pacc = 0, p24r = 0;
    reg [7:0] p12_8 = 0, p90_8 = 0;
    reg [8:0] sunspec = 0;
    reg [9:0] spec1 = 0, spec_amt = 0, spec_part = 0, spec_sum_r = 0;
    reg [8:0] fres8 = 0;
    reg signed [35:0] dot_acc = 0;
    reg [35:0] l2_acc = 0;
    reg [7:0] nz1 = 0, nz2 = 0;
    reg signed [8:0] ares = 0;
    reg signed [35:0] raw_r = 0;
    reg [1:0] cap_idx = 0;
    reg cap_valid = 0;
    // result capture from sky
    reg ref_pending = 0, ref_done = 0;
    reg [7:0] rcol_r = 0, rcol_g = 0, rcol_b = 0;
    // colours
    reg [7:0] wcol_r = 0, wcol_g = 0, wcol_b = 0;
    reg [7:0] fog8 = 0;
    reg [1:0] ch = 0;

    assign in_ready = (st == ST_IDLE) && !px_valid;
    assign px_x = pix_r[7:0];
    assign px_y = pix_r[14:8];

    assign m_req_valid = (st == ST_MREQ);
    assign m_req_a = ma18;
    assign m_req_b = mb18;
    assign nz_req_valid = (st == ST_NZREQ);
    assign nz_req_tag = 2'd1;
    assign n_req_valid = (st == ST_NREQ);
    assign n_req_tag = 2'd2;
    assign n_req_l2 = n_l2;
    assign n_req_sqrt = 1'b0;
    assign hold_a = wh_a;
    assign hold_b = wh_b;
    assign hold_c = wh_c;
    assign aux_req_valid = (st == ST_AUXREQ);

    assign ref_req_valid = (st == ST_REF_REQ) && !cap_valid;
    assign ref_dx = rx_r;
    assign ref_dy = ryc_r;
    assign ref_dz = rz_r;
    assign ref_ready = ref_valid && ref_pending;

    // ------------------------------------------------------------ arithmetic wires
    wire [15:0] wxo_w = (frame_no + (frame_no << 1)) & 16'h3FFF;
    wire [15:0] wzo_w = (frame_no << 1) & 16'h3FFF;
    wire signed [19:0] wx20 = {{2{wx[17]}}, wx};
    wire signed [19:0] wz20 = {{2{wz[17]}}, wz};
    wire signed [19:0] wxo20 = $signed({6'b0, wxo_w[13:0]});
    wire signed [19:0] wzo20 = $signed({6'b0, wzo_w[13:0]});
    wire signed [19:0] wx_wxo = wx20 + wxo20;
    wire signed [19:0] wz_wzo = wz20 + wzo20;
    wire signed [19:0] wx230 = wx20 + 20'sd230;
    wire signed [19:0] wz230 = wz20 + 20'sd230;

    assign nz_k = 3'd1;
    assign nz_x = (nzret == ST_A1_GOT || nzret == ST_A2_GOT) ? wx_wxo :
                  (nzret == ST_B1_GOT) ? wx20 : wx230;
    assign nz_z = (nzret == ST_A1_GOT) ? wz20 :
                  (nzret == ST_A2_GOT) ? wz230 : wz_wzo;
    assign nz_ox = (nzret == ST_A1_GOT || nzret == ST_A2_GOT) ? 6'd4 : 6'd14;
    assign nz_oz = (nzret == ST_A1_GOT || nzret == ST_A2_GOT) ? 6'd6 : 6'd8;

    // signed ripple differences /4
    wire signed [8:0] da = $signed({1'b0, nz2}) - $signed({1'b0, nz1});
    wire signed [8:0] db = $signed({1'b0, nz2}) - $signed({1'b0, nz1});
    wire signed [17:0] rnx_w = $signed({{9{da[8]}}, da}) >>> 2;
    wire signed [17:0] rnz_w = $signed({{9{db[8]}}, db}) >>> 2;

    wire signed [35:0] dot_norm_full = dot_acc + mres;
    wire signed [35:0] ddn_shift = dot_norm_full >>> 15;
    wire signed [17:0] ddn_w = ddn_shift[17:0];
    wire [35:0] mres_u = mres;
    wire [35:0] mres_sr14 = mres_u >> 14;
    wire [35:0] mres_sr15 = mres_u >> 15;
    wire [35:0] mres_sr22 = mres_u >> 22;
    wire [14:0] m15 = mres_sr15[14:0];
    wire [7:0] m22 = mres_sr22[7:0];

    // reflection direction clip (shared datapath selected by state)
    wire signed [35:0] rprod_sh = mres >>> 14;
    wire signed [15:0] refl_base = (st == ST_RY_DONE) ? wuy : (st == ST_RZ_DONE) ? wuz : wux;
    wire signed [35:0] cur_raw = {{20{refl_base[15]}}, refl_base} - rprod_sh;
    function signed [15:0] clip15;
        input signed [35:0] v;
        begin
            if (v > 36'sd32767) clip15 = 16'sd32767;
            else if (v < -36'sd32767) clip15 = -16'sd32767;
            else clip15 = v[15:0];
        end
    endfunction
    wire signed [15:0] cur_clip = clip15(cur_raw);
    wire signed [15:0] raw_clip = clip15(raw_r);
    wire signed [15:0] ryc_w = (ry_r < 16'sd328) ? 16'sd328 : (ry_r > 16'sd32767) ? 16'sd32767 : ry_r;

    // fresnel wires
    wire signed [18:0] tt_sum = 19'sd32768 + {{1{ddn[17]}}, ddn};
    wire [15:0] tt_w = (tt_sum <= 19'sd0) ? 16'd0 : (tt_sum >= 19'sd32768) ? 16'd32768 : tt_sum[15:0];
    wire [15:0] t2_w = mres_sr15[15:0];
    wire signed [35:0] fres_shift = mres >>> 15;
    wire signed [35:0] fres_plus = fres_shift + 36'sd10;
    wire [8:0] fres_w2 = (fres_plus <= 36'sd0) ? 9'd0 :
                         (fres_plus >= 36'sd256) ? 9'd256 : fres_plus[8:0];

    // half-vector normal inputs
    wire signed [17:0] hxq_w = {{2{env_sun_x[15]}}, env_sun_x} - {{2{wux[15]}}, wux};
    wire signed [17:0] hyq_w = {{2{env_sun_y[15]}}, env_sun_y} - {{2{wuy[15]}}, wuy};
    wire signed [17:0] hzq_w = {{2{env_sun_z[15]}}, env_sun_z} - {{2{wuz[15]}}, wuz};

    wire signed [35:0] ndh_shift = dot_norm_full >>> 15;
    wire [14:0] ndh_w = (ndh_shift <= 36'sd0) ? 15'd0 :
                        (ndh_shift >= 36'sd32767) ? 15'd32767 : ndh_shift[14:0];

    // specular scalars
    wire signed [17:0] sy5 = {{2{env_sun_y[15]}}, env_sun_y} >>> 5;
    wire [8:0] sunclip_w = (sy5 <= 18'sd0) ? 9'd0 : (sy5 >= 18'sd256) ? 9'd256 : sy5[8:0];
    wire [35:0] mres_sr8 = mres_u >> 8;
    wire signed [35:0] sc205_sh = mres >>> 8;
    wire [8:0] sunspec_w2 = 9'd51 + {1'b0, sc205_sh[7:0]};

    // colour channel selects
    wire [1:0] chn = (ch == 2'd2) ? 2'd0 : (ch + 2'd1);
    function [7:0] sel_rgb;
        input [1:0] c;
        input [7:0] r, g, b;
        begin
            if (c == 2'd0) sel_rgb = r;
            else if (c == 2'd1) sel_rgb = g;
            else sel_rgb = b;
        end
    endfunction
    function [7:0] clip8_21;
        input signed [20:0] v;
        begin
            if (v > 21'sd255) clip8_21 = 8'd255;
            else if (v < 21'sd0) clip8_21 = 8'd0;
            else clip8_21 = v[7:0];
        end
    endfunction
    function [7:0] blend8;
        input [7:0] dst;
        input signed [19:0] add;
        reg signed [20:0] v;
        begin
            v = $signed({13'b0, dst}) + $signed({{1{add[19]}}, add});
            if (v > 21'sd255) blend8 = 8'd255;
            else if (v < 21'sd0) blend8 = 8'd0;
            else blend8 = v[7:0];
        end
    endfunction
    wire [7:0] deep_c = sel_rgb(ch, env_deep_r, env_deep_g, env_deep_b);
    wire [7:0] rcol_c = sel_rgb(ch, rcol_r, rcol_g, rcol_b);
    wire [7:0] sc_c = sel_rgb(ch, env_sun_r, env_sun_g, env_sun_b);
    wire [7:0] wcol_c = sel_rgb(ch, wcol_r, wcol_g, wcol_b);
    wire [7:0] fc_c = sel_rgb(ch, env_fogc_r, env_fogc_g, env_fogc_b);

    wire [7:0] fidx_w = thit[14:7];
    wire signed [9:0] dfog_cur = $signed({2'b0, fc_c}) - $signed({2'b0, wcol_c});
    // spec product for current channel (shared DSP raw product mres = sc*low9)
    wire [20:0] spec_hi_p = spec_amt[9] ? {4'b0, sc_c, 9'b0} : 21'd0;
    wire [20:0] spec_prod = mres_u[20:0] + spec_hi_p;
    wire [12:0] spec_add = spec_prod[20:8];
    wire signed [35:0] mres_sr8s = mres >>> 8;
    wire signed [19:0] cadd20 = $signed({{10{mres_sr8s[9]}}, mres_sr8s[9:0]});
    wire signed [20:0] wfog_sum = $signed({13'b0, wcol_c}) + $signed({{11{mres_sr8s[9]}}, mres_sr8s[9:0]});

    wire [7:0] wc_blend = blend8(deep_c, cadd20);
    wire [7:0] spec_out_c = clip8_21($signed({13'b0, wcol_c}) + $signed({11'b0, spec_add[9:0]}));
    wire [7:0] fog_out_c = clip8_21(wfog_sum);
    task set_wcol;
        input [1:0] c; input [7:0] v;
        begin
            if (c==2'd0) wcol_r <= v; else if (c==2'd1) wcol_g <= v; else wcol_b <= v;
        end
    endtask

    always @(posedge clk) begin
        if (rst) begin
            st <= ST_IDLE; px_valid <= 0; px_rgb <= 0;
            pix_r<=0; thit<=0; wx<=0; wz<=0; wux<=0; wuy<=0; wuz<=0;
            rnxa<=0; rnza<=0; wh_a<=0; wh_b<=0; wh_c<=0; ma18<=0; mb18<=0; mres<=0;
            n_l2<=0; nrqa<=0; nrqb<=0; nrqc<=0; nrx<=0; nry<=0; nrz<=0;
            ddn<=0; rx_r<=0; ry_r<=0; rz_r<=0; ryc_r<=0;
            ndh<=0; pcur<=0; pacc<=0; p24r<=0; p12_8<=0; p90_8<=0;
            sunspec<=0; spec1<=0; spec_amt<=0; spec_part<=0; spec_sum_r<=0; fres8<=0; dot_acc<=0; l2_acc<=0;
            nz1<=0; nz2<=0; ares<=0; raw_r<=0; cap_idx<=0; cap_valid<=0; ref_pending<=0; ref_done<=0;
            rcol_r<=0; rcol_g<=0; rcol_b<=0; wcol_r<=0; wcol_g<=0; wcol_b<=0; fog8<=0; ch<=0;
            mret<=0; nret<=0; nzret<=0; aret<=0; aux_addr<=0;
        end else begin
            // capture reflection response whenever available
            if (ref_valid && ref_pending) begin
                rcol_r <= ref_rgb[23:16]; rcol_g <= ref_rgb[15:8]; rcol_b <= ref_rgb[7:0];
                ref_pending <= 1'b0; ref_done <= 1'b1;
            end
            if (cap_valid) begin
                case (cap_idx)
                    2'd0: rx_r <= raw_clip;
                    2'd1: ry_r <= raw_clip;
                    default: rz_r <= raw_clip;
                endcase
                cap_valid <= 1'b0;
            end
            case (st)
                ST_MREQ: if (m_req_ready) st <= ST_MWAIT;
                ST_MWAIT: if (m_resp_valid) begin mres <= m_resp_p; st <= mret; end
                ST_AUXREQ: if (aux_req_ready) st <= ST_AUXWAIT;
                ST_AUXWAIT: if (aux_resp_valid && aux_resp_port == 2'd2) begin ares <= aux_resp_data; st <= aret; end
                ST_NZREQ: if (nz_req_ready) st <= ST_NZWAIT;
                ST_NZWAIT: if (nz_resp_valid && nz_resp_tag == 2'd1) begin nz2 <= nz_resp_n; st <= nzret; end
                ST_NREQ: if (n_req_ready) st <= ST_NWAIT;
                ST_NWAIT: if (n_resp_valid && n_resp_tag == 2'd2) begin
                    nrqa <= n_resp_qa; nrqb <= n_resp_qb; nrqc <= n_resp_qc; st <= nret;
                end
                ST_IDLE: begin
                    px_valid <= 1'b0;
                    if (in_valid && in_ready) begin
                        pix_r <= in_pix; thit <= in_t; wx <= in_hx; wz <= in_hz;
                        wux <= in_dx; wuy <= in_dy; wuz <= in_dz;
                        ref_pending <= 1'b0; ref_done <= 1'b0;
                        st <= ST_A1_SET;
                    end
                end
                // ---------------------------------------------- ripple noise
                ST_A1_SET: begin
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
                end
                ST_B2_GOT: begin
                    rnza <= rnz_w;
                    wh_a <= rnxa; wh_b <= 18'sd256; wh_c <= rnz_w;
                    ma18 <= rnxa; mb18 <= rnxa; mret <= ST_SQ1; st <= ST_MREQ;
                end
                ST_SQ1: begin
                    l2_acc <= mres[35:0];
                    ma18 <= rnza; mb18 <= rnza; mret <= ST_SQ2; st <= ST_MREQ;
                end
                ST_SQ2: begin
                    n_l2 <= l2_acc + mres[35:0] + 36'd65536;
                    nret <= ST_N1_DONE; st <= ST_NREQ;
                end
                ST_N1_DONE: begin
                    nrx <= nrqa; nry <= nrqb; nrz <= nrqc;
                    dot_acc <= 36'sd0;
                    ma18 <= {{2{wux[15]}}, wux}; mb18 <= {{2{nrqa[15]}}, nrqa};
                    mret <= ST_DOT1; st <= ST_MREQ;
                end
                ST_DOT1: begin
                    dot_acc <= mres;
                    ma18 <= {{2{wuy[15]}}, wuy}; mb18 <= {{2{nrqb[15]}}, nrqb};
                    mret <= ST_DOT2; st <= ST_MREQ;
                end
                ST_DOT2: begin
                    dot_acc <= dot_acc + mres;
                    ma18 <= {{2{wuz[15]}}, wuz}; mb18 <= {{2{nrqc[15]}}, nrqc};
                    mret <= ST_DOT3; st <= ST_MREQ;
                end
                ST_DOT3: begin
                    ddn <= ddn_w;
                    ma18 <= ddn_w; mb18 <= {{2{nrx[15]}}, nrx};
                    mret <= ST_RX_DONE; st <= ST_MREQ;
                end
                ST_RX_DONE: begin
                    raw_r <= $signed({{20{wux[15]}}, wux}) - rprod_sh;
                    cap_idx <= 2'd0; cap_valid <= 1'b1;
                    ma18 <= ddn; mb18 <= {{2{nry[15]}}, nry};
                    mret <= ST_RY_DONE; st <= ST_MREQ;
                end
                ST_RY_DONE: begin
                    raw_r <= $signed({{20{wuy[15]}}, wuy}) - rprod_sh;
                    cap_idx <= 2'd1; cap_valid <= 1'b1;
                    ma18 <= ddn; mb18 <= {{2{nrz[15]}}, nrz};
                    mret <= ST_RZ_DONE; st <= ST_MREQ;
                end
                ST_RZ_DONE: begin
                    raw_r <= $signed({{20{wuz[15]}}, wuz}) - rprod_sh;
                    cap_idx <= 2'd2; cap_valid <= 1'b1;
                    ryc_r <= ryc_w;
                    st <= ST_RZ_WAIT;
                end
                ST_RZ_WAIT: st <= ST_REF_REQ;
                ST_REF_REQ: if (ref_req_ready) begin
                    ref_pending <= 1'b1; ref_done <= 1'b0;
                    st <= ST_FRES_T1;
                end
                // ---------------------------------------------- fresnel
                ST_FRES_T1: begin
                    ma18 <= $signed({2'b0, tt_w}); mb18 <= $signed({2'b0, tt_w});
                    mret <= ST_FRES_T2; st <= ST_MREQ;
                end
                ST_FRES_T2: begin
                    ma18 <= $signed({2'b0, t2_w}); mb18 <= $signed({2'b0, t2_w});
                    mret <= ST_FRES_T4; st <= ST_MREQ;
                end
                ST_FRES_T4: begin
                    ma18 <= $signed({2'b0, mres_sr15[15:0]});
                    mb18 <= 18'sd246;
                    mret <= ST_FRES_T4B; st <= ST_MREQ;
                end
                ST_FRES_T4B: begin
                    fres8 <= fres_w2;
                    wh_a <= hxq_w; wh_b <= hyq_w; wh_c <= hzq_w;
                    ma18 <= hxq_w; mb18 <= hxq_w; mret <= ST_HSQ1; st <= ST_MREQ;
                end
                ST_HSQ1: begin
                    l2_acc <= mres[35:0];
                    ma18 <= wh_b; mb18 <= wh_b; mret <= ST_HSQ2; st <= ST_MREQ;
                end
                ST_HSQ2: begin
                    l2_acc <= l2_acc + mres[35:0];
                    ma18 <= wh_c; mb18 <= wh_c; mret <= ST_HSQ3; st <= ST_MREQ;
                end
                ST_HSQ3: begin
                    n_l2 <= l2_acc + mres[35:0];
                    nret <= ST_HDONE; st <= ST_NREQ;
                end
                ST_HDONE: begin
                    dot_acc <= 36'sd0;
                    ma18 <= {{2{nrx[15]}}, nrx}; mb18 <= {{2{nrqa[15]}}, nrqa};
                    mret <= ST_NDH1; st <= ST_MREQ;
                end
                ST_NDH1: begin
                    dot_acc <= mres;
                    ma18 <= {{2{nry[15]}}, nry}; mb18 <= {{2{nrqb[15]}}, nrqb};
                    mret <= ST_NDH2; st <= ST_MREQ;
                end
                ST_NDH2: begin
                    dot_acc <= dot_acc + mres;
                    ma18 <= {{2{nrz[15]}}, nrz}; mb18 <= {{2{nrqc[15]}}, nrqc};
                    mret <= ST_NDH3; st <= ST_MREQ;
                end
                ST_NDH3: begin
                    ndh <= ndh_w;
                    ma18 <= $signed({3'b0, ndh_w}); mb18 <= $signed({3'b0, ndh_w});
                    mret <= ST_PQ1; st <= ST_MREQ;
                end
                // ---------------------------------------------- spec powers
                ST_PQ1: begin
                    pacc <= m15; ma18 <= $signed({3'b0, m15}); mb18 <= $signed({3'b0, m15});
                    mret <= ST_PQ2; st <= ST_MREQ;
                end
                ST_PQ2: begin
                    p24r <= m15; ma18 <= $signed({3'b0, m15}); mb18 <= $signed({3'b0, m15});
                    mret <= ST_PQ3; st <= ST_MREQ;
                end
                ST_PQ3: begin
                    pcur <= m15;
                    ma18 <= $signed({3'b0, pacc}); mb18 <= $signed({3'b0, m15});
                    mret <= ST_PT90; st <= ST_MREQ;
                end
                ST_PT90: begin
                    pacc <= m15;
                    ma18 <= $signed({3'b0, p24r}); mb18 <= $signed({3'b0, pcur});
                    mret <= ST_P12; st <= ST_MREQ;
                end
                ST_P12: begin
                    p12_8 <= m22;
                    ma18 <= $signed({3'b0, pcur}); mb18 <= $signed({3'b0, pcur});
                    mret <= ST_PQ4; st <= ST_MREQ;
                end
                ST_PQ4: begin
                    pcur <= m15;
                    ma18 <= $signed({3'b0, pacc}); mb18 <= $signed({3'b0, m15});
                    mret <= ST_PA4; st <= ST_MREQ;
                end
                ST_PA4: begin
                    pacc <= m15;
                    ma18 <= $signed({3'b0, pcur}); mb18 <= $signed({3'b0, pcur});
                    mret <= ST_PQ5; st <= ST_MREQ;
                end
                ST_PQ5: begin
                    ma18 <= $signed({3'b0, m15}); mb18 <= $signed({3'b0, m15});
                    mret <= ST_PQ6; st <= ST_MREQ;
                end
                ST_PQ6: begin
                    ma18 <= $signed({3'b0, pacc}); mb18 <= $signed({3'b0, m15});
                    mret <= ST_PA6; st <= ST_MREQ;
                end
                ST_PA6: begin
                    p90_8 <= m22;
                    st <= ST_SPEC_CALC;
                end
                ST_SPEC_CALC: begin
                    ma18 <= $signed({10'b0, p90_8});
                    mb18 <= 18'sd563;
                    mret <= ST_SPEC_C1; st <= ST_MREQ;
                end
                ST_SPEC_C1: begin
                    spec_part <= mres_sr8[9:0];
                    ma18 <= $signed({10'b0, p12_8});
                    mb18 <= 18'sd46;
                    mret <= ST_SPEC_C2; st <= ST_MREQ;
                end
                ST_SPEC_C2: begin
                    spec_sum_r <= spec_part + {2'b0, mres_sr8[7:0]};
                    ma18 <= $signed({9'b0, sunclip_w});
                    mb18 <= 18'sd205;
                    mret <= ST_SPEC_C3; st <= ST_MREQ;
                end
                ST_SPEC_C3: begin
                    sunspec <= sunspec_w2;
                    ma18 <= $signed({8'b0, spec_sum_r});
                    mb18 <= $signed({9'b0, env_day});
                    mret <= ST_SPEC1; st <= ST_MREQ;
                end
                ST_SPEC1: begin
                    spec1 <= mres_sr8[9:0];
                    ma18 <= $signed({8'b0, mres_sr8[9:0]});
                    mb18 <= $signed({9'b0, sunspec});
                    mret <= ST_SPEC2; st <= ST_MREQ;
                end
                ST_SPEC2: begin
                    spec_amt <= mres_sr8[9:0];
                    st <= ST_WAIT_REF;
                end
                ST_WAIT_REF: if (ref_done) begin ch <= 2'd0; st <= ST_WC_PREP; end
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
                    if (ch == 2'd0) wcol_r <= fog_out_c;
                    else if (ch == 2'd1) wcol_g <= fog_out_c;
                    else wcol_b <= fog_out_c;
                    if (ch != 2'd2) begin ch <= chn; st <= ST_WFG_PREP; end
                    else st <= ST_OUT;
                end
                ST_OUT: begin px_rgb <= {wcol_r, wcol_g, wcol_b}; px_valid <= 1; st <= ST_WPX; end
                ST_WPX: if (px_ready) begin px_valid <= 0; st <= ST_IDLE; end
                default: st <= ST_IDLE;
            endcase
        end
    end
endmodule
