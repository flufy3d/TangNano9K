// VISTA sky_base engine (Step 3c) - bit-exact with model/vista.py::sky_base.
//
// Serial per-pixel engine with:
//   * shared auxiliary ROM port (HOR table, port 1) via 1-cycle LUT service
//   * shared 18x18 DSP multiplier client 1 for the sun dot product and p^24/p^180
//     power chains (shared p2,p4,p8,p16,p32,p64,p128 squares)
//   * one combinational logic 10x10 multiplier for colour factors (no DSP)
// Returns RGB888 through a ready/valid pixel-write port.
module vista_sky (
    input  wire               clk,
    input  wire               rst,
    input  wire               in_valid,
    output wire               in_ready,
    input  wire [14:0]        in_pix,
    input  wire               in_is_pix,
    input  wire signed [15:0] in_dx,
    input  wire signed [15:0] in_dy,
    input  wire signed [15:0] in_dz,
    input  wire signed [15:0] env_sun_x, env_sun_y, env_sun_z,
    input  wire [7:0]         env_sun_r, env_sun_g, env_sun_b,
    input  wire [7:0]         env_zen_r, env_zen_g, env_zen_b,
    input  wire [7:0]         env_hor_r, env_hor_g, env_hor_b,
    input  wire [8:0]         env_day, env_night,
    output reg                aux_req_valid = 0,
    input  wire               aux_req_ready,
    output reg  [9:0]         aux_addr = 0,
    input  wire               aux_resp_valid,
    input  wire [1:0]         aux_resp_port,
    input  wire [8:0]         aux_resp_data,
    // shared multiplier client 1
    output wire               m_req_valid,
    input  wire               m_req_ready,
    output reg  signed [17:0] m_req_a = 0,
    output reg  signed [17:0] m_req_b = 0,
    input  wire               m_resp_valid,
    input  wire signed [35:0] m_resp_p,
    // pixel write output (pixel tasks)
    output reg                px_valid = 0,
    input  wire               px_ready,
    output wire [7:0]         px_x,
    output wire [6:0]         px_y,
    output reg  [23:0]        px_rgb = 0,
    // reflection response (water tasks)
    output reg                ref_valid = 0,
    input  wire               ref_ready,
    output reg  [23:0]        ref_rgb = 0
);
    localparam [5:0]
        ST_IDLE=6'd0, ST_HOR_REQ=6'd1, ST_HOR_WAIT=6'd2,
        ST_BASE_REQ=6'd3, ST_BASE_USE=6'd4, ST_BASE2_USE=6'd5,
        ST_DOT0_REQ=6'd6, ST_DOT0_WAIT=6'd7, ST_DOT1_REQ=6'd8, ST_DOT1_WAIT=6'd9,
        ST_DOT2_REQ=6'd10, ST_DOT2_WAIT=6'd11,
        ST_POW_REQ=6'd12, ST_POW_WAIT=6'd13, ST_GLOW=6'd14,
        ST_SUN_AMT=6'd15, ST_SUN_REQ=6'd16, ST_SUN_USE=6'd17,
        ST_DISK_M=6'd18, ST_DISK_M2=6'd19, ST_DISK_REQ=6'd20, ST_DISK_USE=6'd21,
        ST_OUT=6'd22, ST_WAIT_PX=6'd23, ST_WAIT_REF=6'd24,
        ST_DARK_REQ=6'd25, ST_DARK_R=6'd26, ST_GLOW_REQ=6'd27, ST_GLOW_R1=6'd28,
        ST_GLOW_REQ2=6'd29, ST_GLOW_R2=6'd30, ST_DDAY_REQ=6'd31, ST_DDAY_R=6'd32,
        ST_MREQ=6'd33, ST_MWAIT=6'd34;

    reg [5:0] st = ST_IDLE;
    reg task_pix = 0;
    reg [14:0] pix_r = 0;
    reg signed [15:0] ux = 0, uy = 0, uz = 0;
    reg [1:0] ch = 0;
    reg [7:0] hf = 0;
    reg [8:0] dark = 0;
    reg [7:0] cur_r = 0, cur_g = 0, cur_b = 0;
    reg signed [17:0] sd = 0;
    reg [14:0] pp15 = 0;
    reg [14:0] pow180=0, pow24=0;
    reg [3:0] pstep = 0;
    reg [7:0] glow = 0, g24_part = 0;
    reg signed [17:0] misc_a = 0, misc_b = 0;
    reg signed [35:0] mres = 0;
    reg [5:0] mret = 0;
    reg [8:0] sun_amt = 0, disk_amt = 0;
    reg signed [35:0] dot = 0;

    assign in_ready = (st == ST_IDLE) && !px_valid && !ref_valid;
    assign px_x = pix_r[7:0];
    assign px_y = pix_r[14:8];

    wire [1:0] chn = (ch == 2'd2) ? 2'd0 : (ch + 2'd1);
    wire [7:0] zen_c = (ch == 2'd0) ? env_zen_r : (ch == 2'd1) ? env_zen_g : env_zen_b;
    wire [7:0] hor_c = (ch == 2'd0) ? env_hor_r : (ch == 2'd1) ? env_hor_g : env_hor_b;
    wire [7:0] sc_c  = (ch == 2'd0) ? env_sun_r : (ch == 2'd1) ? env_sun_g : env_sun_b;
    wire [7:0] db_c  = (ch == 2'd0) ? 8'd255 : (ch == 2'd1) ? 8'd230 : 8'd200;
    wire [7:0] cur_c = (ch == 2'd0) ? cur_r : (ch == 2'd1) ? cur_g : cur_b;
    wire signed [35:0] mres_sr8s = mres >>> 8;
    wire signed [9:0] b1_w = $signed({2'b0, zen_c}) + $signed(mres_sr8s[9:0]);
    wire [7:0] sun_mul_c = (mres_sr8s > 36'sd255) ? 8'd255 : (mres_sr8s < 36'sd0) ? 8'd0 : mres_sr8s[7:0];

    function [7:0] clip8;
        input signed [20:0] v;
        begin
            if (v > 21'sd255) clip8 = 8'd255;
            else if (v < 21'sd0) clip8 = 8'd0;
            else clip8 = v[7:0];
        end
    endfunction

    wire [15:0] abs_uy = uy[15] ? (~uy + 16'd1) : uy;
    wire [7:0] idx_h = (abs_uy[15:7] > 9'd255) ? 8'd255 : abs_uy[14:7];

    // below = clip((-uy*4)>>7, 0, 256)
    wire signed [19:0] neguy4 = -$signed({{2{uy[15]}}, uy, 2'b00});
    wire signed [19:0] below_sh = neguy4 >>> 7;
    wire [8:0] below_w = (below_sh < 20'sd0) ? 9'd0 :
                         (below_sh > 20'sd256) ? 9'd256 : below_sh[8:0];
    // dark = 256 - ((below*115)>>8) computed via shared multiplier
    wire [35:0] mres_u = m_resp_p;
    wire [35:0] mres_sr8u = mres_u >> 8;
    wire [8:0] dark_w2 = 9'd256 - {1'b0, mres_sr8u[7:0]};


    // shared multiplier request selection
    wire pow_req = (st == ST_POW_REQ);
    wire dot_req = (st == ST_DOT0_REQ) || (st == ST_DOT1_REQ) || (st == ST_DOT2_REQ);
    wire misc_req = (st == ST_DARK_REQ) || (st == ST_GLOW_REQ) || (st == ST_GLOW_REQ2) || (st == ST_DDAY_REQ) || (st == ST_MREQ);
    assign m_req_valid = pow_req || dot_req || misc_req;

    reg signed [17:0] pow_a_w, pow_b_w;
    always @(*) begin
        if (pstep == 4'd4)       pow_a_w = {3'b0, pow24};
        else if (pstep == 4'd5 || pstep == 4'd7 || pstep == 4'd10)
                                 pow_a_w = {3'b0, pow180};
        else                     pow_a_w = {3'b0, pp15};
        pow_b_w = {3'b0, pp15};
    end
    always @(*) begin
        m_req_a = 18'sd0; m_req_b = 18'sd0;
        if (pow_req) begin
            m_req_a = pow_a_w; m_req_b = pow_b_w;
        end else if (st == ST_DOT0_REQ) begin
            m_req_a = {{2{env_sun_x[15]}}, env_sun_x};
            m_req_b = {{2{ux[15]}}, ux};
        end else if (st == ST_DOT1_REQ) begin
            m_req_a = {{2{env_sun_y[15]}}, env_sun_y};
            m_req_b = {{2{uy[15]}}, uy};
        end else if (st == ST_DOT2_REQ) begin
            m_req_a = {{2{env_sun_z[15]}}, env_sun_z};
            m_req_b = {{2{uz[15]}}, uz};
        end else begin
            m_req_a = misc_a;
            m_req_b = misc_b;
        end
    end

    wire [14:0] mp15 = m_resp_p[29:15];
    wire signed [35:0] prod32_ext = $signed({{4{m_resp_p[31]}}, m_resp_p[31:0]});
    wire signed [35:0] dot_next = dot + prod32_ext;
    wire signed [35:0] dot_sd_full = dot_next >>> 15;

    // disk lookup from sd (sstep(sd,32753,32763) precomputed)
    reg [8:0] disk_w;
    always @(*) begin
        if (sd <= 18'sd32753) disk_w = 9'd0;
        else if (sd >= 18'sd32763) disk_w = 9'd256;
        else begin
            case (sd - 18'sd32753)
                18'sd0: disk_w = 9'd0;
                18'sd1: disk_w = 9'd7;
                18'sd2: disk_w = 9'd26;
                18'sd3: disk_w = 9'd54;
                18'sd4: disk_w = 9'd90;
                18'sd5: disk_w = 9'd128;
                18'sd6: disk_w = 9'd165;
                18'sd7: disk_w = 9'd200;
                18'sd8: disk_w = 9'd229;
                18'sd9: disk_w = 9'd249;
                default: disk_w = 9'd256;
            endcase
        end
    end
    // disk_day = 102 + ((day*154)>>8) computed via shared multiplier
    wire [8:0] disk_day_svc = 9'd102 + {1'b0, mres_sr8u[7:0]};

    // glow sums via shared multiplier (p24_8*141 and p180_8*282)
    wire [7:0] p24_8 = pow24[14:7];
    wire [7:0] p180_8 = pow180[14:7];
    wire [8:0] glow_sum2 = {1'b0, g24_part} + mres_sr8u[8:0];
    wire [7:0] glow_w2 = (glow_sum2 > 9'd255) ? 8'd255 : glow_sum2[7:0];
    wire [7:0] sunadd_c = clip8($signed({13'b0, cur_c}) + $signed({{11{mres_sr8s[9]}}, mres_sr8s[9:0]}));
    wire [8:0] sunfac_w = env_day + {2'b0, env_night[8:2]};
    wire [8:0] sunfac_c = (sunfac_w > 9'd256) ? 9'd256 : sunfac_w;

    task set_cur;
        input [1:0] cc;
        input [7:0] v;
        begin
            if (cc == 2'd0) cur_r <= v;
            else if (cc == 2'd1) cur_g <= v;
            else cur_b <= v;
        end
    endtask

    always @(posedge clk) begin
        if (rst) begin
            st <= ST_IDLE; task_pix <= 0; pix_r <= 0; ux <= 0; uy <= 0; uz <= 0; ch <= 0;
            hf <= 0; dark <= 0; cur_r <= 0; cur_g <= 0; cur_b <= 0;
            sd <= 0; pp15 <= 0; pow180<=0; pow24<=0; pstep <= 0;
            glow <= 0; g24_part <= 0; sun_amt <= 0; disk_amt <= 0; dot <= 0; misc_a <= 0; misc_b <= 0; mres <= 0; mret <= 0;
            aux_req_valid <= 0; aux_addr <= 0;
            px_valid <= 0; px_rgb <= 0; ref_valid <= 0; ref_rgb <= 0;
        end else begin
            case (st)
                ST_IDLE: begin
                    px_valid <= 1'b0;
                    aux_req_valid <= 1'b0;
                    if (in_valid && in_ready) begin
                        pix_r <= in_pix; task_pix <= in_is_pix;
                        ux <= in_dx; uy <= in_dy; uz <= in_dz;
                        st <= ST_HOR_REQ;
                    end
                end
                ST_HOR_REQ: begin
                    aux_addr <= {2'b01, idx_h};
                    aux_req_valid <= 1'b1;
                    if (aux_req_valid && aux_req_ready) begin
                        aux_req_valid <= 1'b0;
                        st <= ST_HOR_WAIT;
                    end
                end
                ST_MREQ: if (m_req_ready) st <= ST_MWAIT;
                ST_MWAIT: if (m_resp_valid) begin mres <= m_resp_p; st <= mret; end
                ST_HOR_WAIT: begin
                    if (aux_resp_valid && aux_resp_port == 2'd1) begin
                        hf <= aux_resp_data[7:0];
                        misc_a <= $signed({9'b0, below_w});
                        misc_b <= 18'sd115;
                        st <= ST_DARK_REQ;
                    end
                end
                ST_DARK_REQ: if (m_req_ready) st <= ST_DARK_R;
                ST_DARK_R: if (m_resp_valid) begin
                    dark <= dark_w2;
                    ch <= 2'd0;
                    st <= ST_BASE_REQ;
                end
                ST_BASE_REQ: begin
                    misc_a <= $signed({10'b0, hor_c}) - $signed({10'b0, zen_c});
                    misc_b <= $signed({10'b0, hf});
                    mret <= ST_BASE_USE; st <= ST_MREQ;
                end
                ST_BASE_USE: begin
                    misc_a <= {{8{b1_w[8]}}, b1_w};
                    misc_b <= $signed({9'b0, dark});
                    mret <= ST_BASE2_USE; st <= ST_MREQ;
                end
                ST_BASE2_USE: begin
                    set_cur(ch, sun_mul_c);
                    if (ch != 2'd2) begin ch <= chn; st <= ST_BASE_REQ; end
                    else begin dot <= 36'sd0; st <= ST_DOT0_REQ; end
                end
                ST_DOT0_REQ: if (m_req_ready) st <= ST_DOT0_WAIT;
                ST_DOT0_WAIT: if (m_resp_valid) begin dot <= prod32_ext; st <= ST_DOT1_REQ; end
                ST_DOT1_REQ: if (m_req_ready) st <= ST_DOT1_WAIT;
                ST_DOT1_WAIT: if (m_resp_valid) begin dot <= dot_next; st <= ST_DOT2_REQ; end
                ST_DOT2_REQ: if (m_req_ready) st <= ST_DOT2_WAIT;
                ST_DOT2_WAIT: if (m_resp_valid) begin
                    sd <= dot_sd_full[17:0];
                    if (dot_sd_full <= 36'sd0) pp15 <= 15'd0;
                    else if (dot_sd_full > 36'sd32767) pp15 <= 15'd32767;
                    else pp15 <= dot_sd_full[14:0];
                    pstep <= 4'd0; st <= ST_POW_REQ;
                end
                ST_POW_REQ: if (m_req_ready) st <= ST_POW_WAIT;
                ST_POW_WAIT: if (m_resp_valid) begin
                    case (pstep)
                        4'd0: pp15 <= mp15;
                        4'd1: begin pp15 <= mp15; pow180 <= mp15; end
                        4'd2: begin pp15 <= mp15; pow24 <= mp15; end
                        4'd3: pp15 <= mp15;
                        4'd4: pow24 <= mp15;
                        4'd5: pow180 <= mp15;
                        4'd6: pp15 <= mp15;
                        4'd7: pow180 <= mp15;
                        4'd8: pp15 <= mp15;
                        4'd9: pp15 <= mp15;
                        default: pow180 <= mp15;
                    endcase
                    if (pstep == 4'd10) begin
                        misc_a <= $signed({11'b0, pow24[14:7]});  // p24_8
                        misc_b <= 18'sd141;
                        st <= ST_GLOW_REQ;
                    end else begin pstep <= pstep + 4'd1; st <= ST_POW_REQ; end
                end
                ST_GLOW_REQ: if (m_req_ready) st <= ST_GLOW_R1;
                ST_GLOW_R1: if (m_resp_valid) begin
                    g24_part <= mres_sr8u[7:0];
                    misc_a <= $signed({11'b0, pow180[14:7]}); // p180_8
                    misc_b <= 18'sd282;
                    st <= ST_GLOW_REQ2;
                end
                ST_GLOW_REQ2: if (m_req_ready) st <= ST_GLOW_R2;
                ST_GLOW_R2: if (m_resp_valid) begin
                    glow <= glow_w2;
                    misc_a <= $signed({10'b0, glow_w2});
                    misc_b <= $signed({9'b0, sunfac_c});
                    mret <= ST_SUN_AMT; st <= ST_MREQ;
                end
                ST_SUN_AMT: begin
                    sun_amt <= mres_sr8s[8:0];
                    ch <= 2'd0;
                    st <= ST_SUN_REQ;
                end
                ST_SUN_REQ: begin
                    misc_a <= $signed({10'b0, sc_c});
                    misc_b <= $signed({10'b0, sun_amt});
                    mret <= ST_SUN_USE; st <= ST_MREQ;
                end
                ST_SUN_USE: begin
                    set_cur(ch, sunadd_c);
                    if (ch != 2'd2) begin
                        ch <= chn; st <= ST_SUN_REQ;
                    end else begin
                        ch <= 2'd0;
                        misc_a <= $signed({9'b0, env_day});
                        misc_b <= 18'sd154;
                        st <= ST_DDAY_REQ;
                    end
                end
                ST_DDAY_REQ: if (m_req_ready) st <= ST_DDAY_R;
                ST_DDAY_R: if (m_resp_valid) begin
                    misc_a <= $signed({10'b0, disk_w});
                    misc_b <= $signed({10'b0, disk_day_svc});
                    mret <= ST_DISK_M2; st <= ST_MREQ;
                end
                ST_DISK_M: st <= ST_DISK_M2;
                ST_DISK_M2: begin
                    disk_amt <= (mres_sr8s > 36'sd256) ? 9'd256 : mres_sr8s[8:0];
                    ch <= 2'd0;
                    st <= ST_DISK_REQ;
                end
                ST_DISK_REQ: begin
                    misc_a <= $signed({10'b0, db_c});
                    misc_b <= $signed({10'b0, disk_amt});
                    mret <= ST_DISK_USE; st <= ST_MREQ;
                end
                ST_DISK_USE: begin
                    set_cur(ch, sunadd_c);
                    if (ch != 2'd2) begin
                        ch <= chn; st <= ST_DISK_REQ;
                    end else st <= ST_OUT;
                end
                ST_OUT: begin
                    if (task_pix) begin
                        px_rgb <= {cur_r, cur_g, cur_b};
                        px_valid <= 1'b1;
                        st <= ST_WAIT_PX;
                    end else begin
                        ref_rgb <= {cur_r, cur_g, cur_b};
                        ref_valid <= 1'b1;
                        st <= ST_WAIT_REF;
                    end
                end
                ST_WAIT_PX: if (px_ready) begin
                    px_valid <= 1'b0;
                    st <= ST_IDLE;
                end
                ST_WAIT_REF: if (ref_ready) begin
                    ref_valid <= 1'b0;
                    st <= ST_IDLE;
                end
                default: st <= ST_IDLE;
            endcase
        end
    end
endmodule
