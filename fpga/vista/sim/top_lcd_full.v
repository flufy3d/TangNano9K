// VISTA full LCD renderer top with the complete Step 3d sky chain (sky_base -> stars ->
// planet/ring -> clouds -> aurora), bit-exact full-frame reference for hash 13419BC3.
// This variant is used for full-frame simulation (sim/tb_lcd_full.v); the placeable
// board build in top_lcd.v still uses the compact 3c simple-sky path because the
// unrefactored full-sky chain exceeds the GW1NR-9C logic/CLS budget (13.2k vs 8.64k).
module top_lcd_full (
    input  wire        clk27,
    input  wire        btn_prev_n,
    input  wire        btn_next_n,
    output wire [5:0]  led_n,
    output wire        lcd_clk,
    output wire        lcd_de,
    output wire        lcd_hs,
    output wire        lcd_vs,
    output reg  [4:0]  lcd_r,
    output reg  [5:0]  lcd_g,
    output reg  [4:0]  lcd_b,
    output wire        uart_tx,
    input  wire        uart_rx,
    output wire [1:0]  O_psram_ck,
    output wire [1:0]  O_psram_ck_n,
    inout  wire [1:0]  IO_psram_rwds,
    inout  wire [15:0] IO_psram_dq,
    output wire [1:0]  O_psram_reset_n,
    output wire [1:0]  O_psram_cs_n
);
    // ------------------------------------------------------------ fixed look-dev constants (t=0, seed 1)
    localparam signed [17:0] CAM_X = -18'sd6912;
    localparam signed [17:0] CAM_Z = 18'sd4608;
    localparam signed [15:0] FX = 16'sd27061, FY = 16'sd2854, FZ = -16'sd18257;
    localparam signed [15:0] RX = -16'sd18326, RY = 16'sd0, RZ = -16'sd27165;
    localparam signed [15:0] UX = -16'sd2367, UY = 16'sd32643, UZ = 16'sd1595;
    localparam signed [15:0] SUNX = -16'sd18237, SUNY = 16'sd7927, SUNZ = 16'sd26045;
    localparam [7:0] SCR=8'd255, SCG=8'd211, SCB=8'd174;
    localparam [7:0] ZR=8'd41, ZG=8'd97, ZB=8'd184;
    localparam [7:0] HR=8'd230, HG=8'd161, HB=8'd113;
    localparam [7:0] FOGC_R=8'd209, FOGC_G=8'd180, FOGC_B=8'd185;
    localparam [7:0] DEEP_R=8'd4, DEEP_G=8'd14, DEEP_B=8'd19;
    localparam [7:0] AMB_R=8'd35, AMB_G=8'd45, AMB_B=8'd66;
    localparam [7:0] STM_R=8'd246, STM_G=8'd203, STM_B=8'd167;
    localparam [8:0] DAY=9'd256, NIGHT=9'd0;

    wire        clk, rst, pclk, de, hs, vs;
    wire [23:0] rgb;
    wire [1:0]  dith;
    wire        pix_ready, swap_stb, frame_tick, load_out;
    wire [15:0] frame_no;
    wire [31:0] frame_hash, seed_out;
    wire        back_buf;
    wire        dw_valid, dw_ready, dw_idle;
    wire [20:0] dw_addr;
    wire [31:0] dw_data;
    wire        hr_req, hr_done, hr_rvalid;
    wire [11:0] hr_row;
    wire [8:0]  hr_x;
    wire [31:0] hr_data;
    wire        ext_ready;
    wire [31:0] hash_val;
    reg  [15:0] gen_count = 0;
    reg  [31:0] loaded_seed = 32'd1;
    wire h_out_valid; wire signed [15:0] h_out_h; wire [0:0] h_out_tag;

    vista_sys #(.EXT(1), .BOOT_SEED(32'd1)) u_sys (
        .clk27(clk27), .btn_prev_n(btn_prev_n), .btn_next_n(btn_next_n), .led_n(led_n),
        .clk(clk), .rst(rst), .pclk(pclk), .rgb(rgb), .de(de), .hs(hs), .vs(vs), .dith(dith),
        .uart_tx(uart_tx), .uart_rx(uart_rx),
        .pix_we(1'b0), .pix_rgb(24'd0), .pix_ready(pix_ready),
        .swap_stb(swap_stb), .frame_no(frame_no), .frame_hash(frame_hash),
        .frame_tick(frame_tick), .seed_out(seed_out), .load_out(load_out),
        .dw_valid(dw_valid), .dw_addr(dw_addr), .dw_data(dw_data), .dw_ready(dw_ready), .dw_idle(dw_idle),
        .hr_req(hr_req), .hr_row(hr_row), .hr_done(hr_done), .hr_rvalid(hr_rvalid), .hr_x(hr_x), .hr_data(hr_data),
        .ext_frame_ready(ext_ready), .ext_frame_hash(hash_val), .ext_frame_no(gen_count), .ext_frame_seed(loaded_seed), .back_buf(back_buf),
        .O_psram_ck(O_psram_ck), .O_psram_ck_n(O_psram_ck_n), .IO_psram_rwds(IO_psram_rwds),
        .IO_psram_dq(IO_psram_dq), .O_psram_reset_n(O_psram_reset_n), .O_psram_cs_n(O_psram_cs_n)
    );

    // ------------------------------------------------------------ seed -> VAL loader
    reg val_start = 0;
    wire val_done;
    wire val_we; wire [5:0] val_waddr; wire [15:0] val_wdata;
    vista_val_loader u_vl (
        .clk(clk), .rst(rst), .start(val_start), .seed(seed_out),
        .val_we(val_we), .val_waddr(val_waddr), .val_wdata(val_wdata), .done(val_done)
    );

    // ------------------------------------------------------------ frame control / world controller
    localparam [2:0] FS_INIT=3'd0, FS_LOAD=3'd1, FS_HEIGHT=3'd2, FS_CLEAR=3'd3,
                     FS_RENDER=3'd4, FS_HASH=3'd5, FS_SWAP=3'd6;
    reg [2:0] fs = FS_INIT;
    reg frame_clear = 0, ray_start = 0, hash_start = 0;
    reg [14:0] pix_written = 0;
    wire sst_ready;
    wire [14:0] march_ray_pix; // unused
    wire [31:0] hash_out;
    wire hash_done;
    assign hash_val = hash_out;
    reg val_loaded = 0;
    reg ctrl_h_req = 0, ctrl_h_sent = 0;
    reg signed [17:0] cam_y = 18'sd589;
    wire signed [17:0] ctrl_h_ext = {{2{h_out_h[15]}}, h_out_h};
    wire signed [17:0] ctrl_h_lift = ctrl_h_ext + 18'sd768;
    wire signed [17:0] ctrl_cam_y = (ctrl_h_lift > 18'sd589) ? ctrl_h_lift : 18'sd589;

    always @(posedge clk) begin
        if (rst) begin
            fs <= FS_INIT; frame_clear <= 0; ray_start <= 0; hash_start <= 0;
            pix_written <= 0; gen_count <= 0; val_start <= 0; val_loaded <= 0;
            ctrl_h_req <= 0; ctrl_h_sent <= 0; cam_y <= 18'sd589; loaded_seed <= 32'd1;
        end else begin
            ray_start <= 1'b0; hash_start <= 1'b0; frame_clear <= 1'b0;
            case (fs)
                FS_INIT: begin
                    val_start <= 1'b1; val_loaded <= 1'b0;
                    fs <= FS_LOAD;
                end
                FS_LOAD: begin
                    val_start <= 1'b0;
                    ctrl_h_req <= 1'b0;
                    if (val_done) val_loaded <= 1'b1;
                    if (val_loaded && sst_ready) begin
                        ctrl_h_sent <= 1'b0;
                        fs <= FS_HEIGHT;
                    end
                end
                FS_HEIGHT: begin
                    if (!ctrl_h_sent) begin
                        ctrl_h_req <= 1'b1; ctrl_h_sent <= 1'b1;
                    end else begin
                        ctrl_h_req <= 1'b0;
                        if (h_out_valid && !h_out_tag[0]) begin
                            cam_y <= ctrl_cam_y;
                            loaded_seed <= seed_out;
                            frame_clear <= 1'b1;
                            fs <= FS_CLEAR;
                        end
                    end
                end
                FS_CLEAR: begin
                    ray_start <= 1'b1;
                    pix_written <= 15'd0;
                    fs <= FS_RENDER;
                end
                FS_RENDER: begin
                    if (dw_valid && dw_ready) pix_written <= pix_written + 15'd1;
                    if ((pix_written == 15'd24000) && dw_idle) begin
                        hash_start <= 1'b1;
                        fs <= FS_HASH;
                    end
                end
                FS_HASH: if (hash_done) fs <= FS_SWAP;
                FS_SWAP: if (swap_stb) begin
                    gen_count <= gen_count + 16'd1;
                    if (seed_out != loaded_seed) begin
                        val_start <= 1'b1; val_loaded <= 1'b0;
                        fs <= FS_LOAD;
                    end else begin
                        frame_clear <= 1'b1;
                        fs <= FS_CLEAR;
                    end
                end
                default: fs <= FS_INIT;
            endcase
        end
    end

    wire [31:0] frame_hash_unused = frame_hash;
    wire [15:0] frame_no_unused = frame_no;

    // ------------------------------------------------------------ height unit + shared SST load bus
    wire march_h_req_valid; wire signed [19:0] march_h_req_x, march_h_req_z;
    wire land_h_req_valid, land_h_req_ready; wire signed [19:0] land_h_req_x, land_h_req_z;
    wire h_sst_we; wire [8:0] h_sst_wa, h_sst_wd;
    wire [5:0] nz_aux_addr; wire [15:0] aux_pair;
    wire ctrl_h_mode = (fs == FS_HEIGHT);
    wire h_sel_ctrl = ctrl_h_mode && ctrl_h_req;
    wire h_sel_march = !ctrl_h_mode && march_h_req_valid;
    wire h_sel_land = !ctrl_h_mode && !march_h_req_valid && land_h_req_valid;
    wire march_h_rsp_valid = !ctrl_h_mode && h_out_valid && !h_out_tag[0];
    assign land_h_req_ready = !ctrl_h_mode && !march_h_req_valid;
    wire h_in_valid = h_sel_ctrl | h_sel_march | h_sel_land;
    wire signed [19:0] h_in_x = h_sel_ctrl ? -20'sd6912 : (h_sel_march ? march_h_req_x : land_h_req_x);
    wire signed [19:0] h_in_z = h_sel_ctrl ? 20'sd4608 : (h_sel_march ? march_h_req_z : land_h_req_z);
    wire h_in_tag = (h_sel_ctrl || h_sel_march) ? 1'b0 : 1'b1;
    wire land_h_rsp_valid = !ctrl_h_mode && h_out_valid && h_out_tag[0];
    vista_height #(.TW(1)) u_h (
        .clk(clk), .rst(rst),
        .in_valid(h_in_valid), .in_x(h_in_x), .in_z(h_in_z), .in_tag(h_in_tag),
        .out_valid(h_out_valid), .out_h(h_out_h), .out_tag(h_out_tag),
        .val_we(val_we), .val_waddr(val_waddr), .val_wdata(val_wdata), .sst_ready(sst_ready),
        .sst_we_o(h_sst_we), .sst_waddr_o(h_sst_wa), .sst_wdata_o(h_sst_wd),
        .aux_addr(nz_aux_addr), .aux_pair(aux_pair)
    );

    // ------------------------------------------------------------ shared resources
    // multiplier clients: 0 raygen, 1 sky, 2 water, 3 land
    wire [4:0] mv_req, mv_rdy, mv_rsp;
    wire signed [17:0] rg_ma, rg_mb, sky_ma, sky_mb, wat_ma, wat_mb, lnd_ma, lnd_mb, nz_ma, nz_mb;
    wire nz_mv;
    wire signed [35:0] rg_mp, sky_mp, wat_mp, lnd_mp;
    wire rg_mv, sky_mv, wat_mv, lnd_mv;
    wire rg_mready, sky_mready, wat_mready, lnd_mready;
    wire rg_mrv, sky_mrv, wat_mrv, lnd_mrv;
    wire [5*36-1:0] ms_p;
    vista_mul_srv u_ms (
        .clk(clk),
        .req_valid({nz_mv, lnd_mv, wat_mv, sky_mv, rg_mv}),
        .req_ready(mv_rdy),
        .req_a({nz_ma, lnd_ma, wat_ma, sky_ma, rg_ma}),
        .req_b({nz_mb, lnd_mb, wat_mb, sky_mb, rg_mb}),
        .resp_valid(mv_rsp), .resp_p(ms_p)
    );
    assign rg_mready = mv_rdy[0]; assign sky_mready = mv_rdy[1];
    assign wat_mready = mv_rdy[2]; assign lnd_mready = mv_rdy[3];
    assign rg_mrv = mv_rsp[0]; assign sky_mrv = mv_rsp[1];
    assign wat_mrv = mv_rsp[2]; assign lnd_mrv = mv_rsp[3];
    assign rg_mp = ms_p[0*36 +: 36]; assign sky_mp = ms_p[1*36 +: 36];
    assign wat_mp = ms_p[2*36 +: 36]; assign lnd_mp = ms_p[3*36 +: 36];

    // norm unit with 3-client arbiter (tags 0 raygen, 1 land, 2 water)
    wire rg_nv, lnd_nv, wat_nv;
    wire rg_nr, lnd_nr, wat_nr;
    wire [35:0] rg_nl2, lnd_nl2, wat_nl2;
    wire lnd_nsq, wat_nsq;
    wire signed [17:0] rg_ha, rg_hb, rg_hc, lnd_ha, lnd_hb, lnd_hc, wat_ha, wat_hb, wat_hc;
    wire norm_req_valid, norm_req_ready, norm_sqrt;
    wire [1:0] norm_req_tag, norm_op_tag, norm_resp_tag;
    wire [35:0] norm_l2;
    wire signed [17:0] norm_op_a, norm_op_b, norm_op_c;
    wire norm_resp_valid;
    wire signed [15:0] norm_qa, norm_qb, norm_qc;
    wire [17:0] norm_sqrt_r;
    wire gn_rg = rg_nv;
    wire gn_lnd = lnd_nv && !rg_nv;
    wire gn_wat = wat_nv && !rg_nv && !lnd_nv;
    assign norm_req_valid = gn_rg | gn_lnd | gn_wat;
    assign norm_req_tag = gn_rg ? 2'd0 : gn_lnd ? 2'd1 : 2'd2;
    assign norm_l2 = gn_rg ? rg_nl2 : gn_lnd ? lnd_nl2 : wat_nl2;
    assign norm_sqrt = gn_rg ? 1'b0 : gn_lnd ? lnd_nsq : wat_nsq;
    assign rg_nr = gn_rg && norm_req_ready;
    assign lnd_nr = gn_lnd && norm_req_ready;
    assign wat_nr = gn_wat && norm_req_ready;
    assign norm_op_a = (norm_op_tag == 2'd0) ? rg_ha : (norm_op_tag == 2'd1) ? lnd_ha : wat_ha;
    assign norm_op_b = (norm_op_tag == 2'd0) ? rg_hb : (norm_op_tag == 2'd1) ? lnd_hb : wat_hb;
    assign norm_op_c = (norm_op_tag == 2'd0) ? rg_hc : (norm_op_tag == 2'd1) ? lnd_hc : wat_hc;
    vista_norm u_norm (
        .clk(clk), .rst(rst),
        .req_valid(norm_req_valid), .req_ready(norm_req_ready), .req_tag(norm_req_tag),
        .req_sqrt_only(norm_sqrt), .req_l2(norm_l2),
        .op_tag(norm_op_tag), .op_a(norm_op_a), .op_b(norm_op_b), .op_c(norm_op_c),
        .resp_valid(norm_resp_valid), .resp_tag(norm_resp_tag),
        .resp_qa(norm_qa), .resp_qb(norm_qb), .resp_qc(norm_qc), .resp_sqrt(norm_sqrt_r)
    );

    // noise engine with 3-client arbiter (tags 0 land, 1 water, 2 full-sky)
    wire lnd_nzv, wat_nzv, sky_nzv, nz_ready;
    wire [1:0] nz_req_tag, nz_req_tag_out, nz_resp_tag;
    wire signed [19:0] lnd_nzx, lnd_nzz, wat_nzx, wat_nzz, sky_nzx, sky_nzz;
    wire [2:0] lnd_nzk, wat_nzk, sky_nzk;
    wire [5:0] lnd_nzox, lnd_nzoz, wat_nzox, wat_nzoz, sky_nzox, sky_nzoz;
    wire nz_req_valid, nz_resp_valid;
    wire [7:0] nz_resp_n;
    reg [1:0] nz_rr = 0;
    reg gz_lnd, gz_wat, gz_sky;
    always @(*) begin
        gz_lnd = 0; gz_wat = 0; gz_sky = 0;
        if (nz_rr == 2'd0) begin
            if (lnd_nzv) gz_lnd = 1; else if (wat_nzv) gz_wat = 1; else if (sky_nzv) gz_sky = 1;
        end else if (nz_rr == 2'd1) begin
            if (wat_nzv) gz_wat = 1; else if (sky_nzv) gz_sky = 1; else if (lnd_nzv) gz_lnd = 1;
        end else begin
            if (sky_nzv) gz_sky = 1; else if (lnd_nzv) gz_lnd = 1; else if (wat_nzv) gz_wat = 1;
        end
    end
    always @(posedge clk) begin
        if (rst || frame_clear) nz_rr <= 2'd0;
        else if (nz_req_valid && nz_ready) nz_rr <= gz_lnd ? 2'd1 : (gz_wat ? 2'd2 : 2'd0);
    end
    assign nz_req_valid = gz_lnd | gz_wat | gz_sky;
    assign nz_req_tag_out = gz_lnd ? 2'd0 : gz_wat ? 2'd1 : 2'd2;
    wire signed [19:0] nz_x_mux = gz_lnd ? lnd_nzx : gz_wat ? wat_nzx : sky_nzx;
    wire signed [19:0] nz_z_mux = gz_lnd ? lnd_nzz : gz_wat ? wat_nzz : sky_nzz;
    wire [2:0] nz_k_mux = gz_lnd ? lnd_nzk : gz_wat ? wat_nzk : sky_nzk;
    wire [5:0] nz_ox_mux = gz_lnd ? lnd_nzox : gz_wat ? wat_nzox : sky_nzox;
    wire [5:0] nz_oz_mux = gz_lnd ? lnd_nzoz : gz_wat ? wat_nzoz : sky_nzoz;
    vista_noise2 u_noise (
        .clk(clk), .rst(rst), .sst_we(h_sst_we), .sst_waddr(h_sst_wa), .sst_wdata(h_sst_wd),
        .aux_addr(nz_aux_addr), .aux_pair(aux_pair),
        .req_valid(nz_req_valid), .req_ready(nz_ready), .req_tag(nz_req_tag_out),
        .req_x(nz_x_mux), .req_z(nz_z_mux), .req_k(nz_k_mux), .req_ox(nz_ox_mux), .req_oz(nz_oz_mux),
        .resp_valid(nz_resp_valid), .resp_tag(nz_resp_tag), .resp_n(nz_resp_n),
        .m_req_valid(nz_mv), .m_req_ready(mv_rdy[4]), .m_req_a(nz_ma), .m_req_b(nz_mb),
        .m_resp_valid(mv_rsp[4]), .m_resp_p(ms_p[4*36 +: 36])
    );

    // aux ROM service (0 land, 1 sky, 2 water)
    wire lnd_av, sky_av, wat_av;
    wire [9:0] lnd_aa, sky_aa, wat_aa;
    wire [2:0] aux_ready;
    wire aux_rv; wire [1:0] aux_rp; wire signed [8:0] aux_rd;
    vista_aux_srv u_aux (
        .clk(clk), .req_valid({wat_av, sky_av, lnd_av}),
        .req_ready(aux_ready),
        .req_addr({wat_aa, sky_aa, lnd_aa}),
        .resp_valid(aux_rv), .resp_port(aux_rp), .resp_data(aux_rd)
    );

    // ------------------------------------------------------------ rays + primary march
    wire rg_ray_valid, rg_done;
    wire rg_ray_ready;
    wire signed [15:0] rg_dx, rg_dy, rg_dz;
    wire [14:0] rg_pix;
    vista_raygen u_rg (
        .clk(clk), .rst(rst), .start(ray_start), .done(rg_done),
        .f_x(FX), .f_y(FY), .f_z(FZ), .r_x(RX), .r_y(RY), .r_z(RZ),
        .u_x(UX), .u_y(UY), .u_z(UZ),
        .m_req_valid(rg_mv), .m_req_ready(rg_mready), .m_req_a(rg_ma), .m_req_b(rg_mb),
        .m_resp_valid(rg_mrv), .m_resp_p(rg_mp),
        .n_req_valid(rg_nv), .n_req_ready(rg_nr), .n_req_tag(), .n_req_l2(rg_nl2),
        .hold_x(rg_ha), .hold_y(rg_hb), .hold_z(rg_hc),
        .n_resp_valid(norm_resp_valid), .n_resp_tag(norm_resp_tag),
        .n_resp_qa(norm_qa), .n_resp_qb(norm_qb), .n_resp_qc(norm_qc),
        .ray_valid(rg_ray_valid), .ray_ready(rg_ray_ready),
        .ray_dx(rg_dx), .ray_dy(rg_dy), .ray_dz(rg_dz), .ray_pix(rg_pix)
    );
    // connect raygen norm sqrt port constant (raygen has no n_req_sqrt output? it does; named .n_req_sqrt)
    wire rg_nsq_w;
    // march result wires
    wire res_valid, res_ready, res_hit, res_water;
    wire [14:0] res_t, res_pix;
    wire signed [17:0] res_px, res_py, res_pz;
    wire signed [15:0] res_dx, res_dy, res_dz;
    wire march_rst = rst | frame_clear;
    vista_march u_march (
        .clk(clk), .rst(march_rst),
        .h_req_valid(march_h_req_valid), .h_req_x(march_h_req_x), .h_req_z(march_h_req_z),
        .h_rsp_valid(march_h_rsp_valid), .h_rsp_h(h_out_h),
        .cam_x(CAM_X), .cam_y(cam_y), .cam_z(CAM_Z),
        .ray_valid(rg_ray_valid), .ray_ready(rg_ray_ready),
        .ray_dx(rg_dx), .ray_dy(rg_dy), .ray_dz(rg_dz), .ray_pix(rg_pix),
        .res_valid(res_valid), .res_ready(res_ready),
        .res_hit(res_hit), .res_water(res_water), .res_t(res_t),
        .res_px(res_px), .res_py(res_py), .res_pz(res_pz), .res_pix(res_pix),
        .res_dx(res_dx), .res_dy(res_dy), .res_dz(res_dz)
    );

    // ------------------------------------------------------------ result queues
    wire q_push_ready;
    wire lnd_q_req, wat_q_req, sky_q_req;
    wire lnd_q_grant, wat_q_grant, sky_q_grant;
    wire lnd_q_valid, wat_q_valid, sky_q_valid;
    wire [143:0] q_data;
    vista_result_q u_q (
        .clk(clk), .rst(rst), .clear(frame_clear),
        .push_valid(res_valid), .push_ready(q_push_ready),
        .push_hit(res_hit), .push_water(res_water),
        .push_pix(res_pix), .push_t(res_t),
        .push_px(res_px), .push_py(res_py), .push_pz(res_pz),
        .push_dx(res_dx), .push_dy(res_dy), .push_dz(res_dz),
        .land_req(lnd_q_req), .land_grant(lnd_q_grant), .land_valid(lnd_q_valid),
        .water_req(wat_q_req), .water_grant(wat_q_grant), .water_valid(wat_q_valid),
        .sky_req(sky_q_req), .sky_grant(sky_q_grant), .sky_valid(sky_q_valid),
        .q_data(q_data)
    );
    assign res_ready = q_push_ready;

    // ------------------------------------------------------------ land engine
    wire lnd_in_ready; wire lnd_px_valid; wire [7:0] lnd_px_x; wire [6:0] lnd_px_y; wire [23:0] lnd_px_rgb;
    reg lnd_wait = 0;
    assign lnd_q_req = lnd_in_ready && !lnd_wait;
    wire lnd_in_valid = lnd_q_valid;
    always @(posedge clk) begin
        if (rst || frame_clear) lnd_wait <= 0;
        else if (lnd_q_grant) lnd_wait <= 1;
        else if (lnd_q_valid) lnd_wait <= 0;
    end
    wire signed [17:0] lnd_in_hx = q_data[47:30];
    wire signed [17:0] lnd_in_hy = q_data[65:48];
    wire signed [17:0] lnd_in_hz = q_data[83:66];
    wire [14:0] lnd_in_t = q_data[29:15];
    wire [14:0] lnd_in_pix = q_data[14:0];
    wire lnd_px_ready;
    wire lnd_nz_req_ready = nz_ready && gz_lnd;
    wire lnd_m_ready = lnd_mready;
    wire [17:0] lnd_nsq_dummy;
    vista_land u_land (
        .clk(clk), .rst(rst),
        .in_valid(lnd_in_valid), .in_ready(lnd_in_ready), .in_pix(lnd_in_pix),
        .in_hx(lnd_in_hx), .in_hy(lnd_in_hy), .in_hz(lnd_in_hz), .in_t(lnd_in_t),
        .env_sun_x(SUNX), .env_sun_y(SUNY), .env_sun_z(SUNZ),
        .env_amb_r(AMB_R), .env_amb_g(AMB_G), .env_amb_b(AMB_B),
        .env_sunterm_r(STM_R), .env_sunterm_g(STM_G), .env_sunterm_b(STM_B),
        .env_fogc_r(FOGC_R), .env_fogc_g(FOGC_G), .env_fogc_b(FOGC_B),
        .env_zen_r(ZR), .env_zen_g(ZG), .env_zen_b(ZB), .env_day(DAY),
        .h_req_valid(land_h_req_valid), .h_req_ready(land_h_req_ready),
        .h_req_x(land_h_req_x), .h_req_z(land_h_req_z),
        .h_rsp_valid(land_h_rsp_valid), .h_rsp_h(h_out_h),
        .n_req_valid(lnd_nv), .n_req_ready(lnd_nr), .n_req_tag(), .n_req_l2(lnd_nl2),
        .n_req_sqrt(lnd_nsq), .hold_a(lnd_ha), .hold_b(lnd_hb), .hold_c(lnd_hc),
        .n_resp_valid(norm_resp_valid), .n_resp_tag(norm_resp_tag),
        .n_resp_qa(norm_qa), .n_resp_qb(norm_qb), .n_resp_qc(norm_qc), .n_resp_sqrt(norm_sqrt_r),
        .m_req_valid(lnd_mv), .m_req_ready(lnd_m_ready), .m_req_a(lnd_ma), .m_req_b(lnd_mb),
        .m_resp_valid(lnd_mrv), .m_resp_p(lnd_mp),
        .nz_req_valid(lnd_nzv), .nz_req_ready(lnd_nz_req_ready), .nz_req_tag(),
        .nz_x(lnd_nzx), .nz_z(lnd_nzz), .nz_k(lnd_nzk), .nz_ox(lnd_nzox), .nz_oz(lnd_nzoz),
        .nz_resp_valid(nz_resp_valid), .nz_resp_tag(nz_resp_tag), .nz_resp_n(nz_resp_n),
        .aux_req_valid(lnd_av), .aux_req_ready(aux_ready[0]), .aux_addr(lnd_aa),
        .aux_resp_valid(aux_rv), .aux_resp_port(aux_rp), .aux_resp_data(aux_rd),
        .sst_we(h_sst_we), .sst_waddr(h_sst_wa), .sst_wdata(h_sst_wd),
        .px_valid(lnd_px_valid), .px_ready(lnd_px_ready), .px_x(lnd_px_x), .px_y(lnd_px_y), .px_rgb(lnd_px_rgb)
    );

    // ------------------------------------------------------------ water engine
    wire wat_in_ready; wire wat_px_valid; wire [7:0] wat_px_x; wire [6:0] wat_px_y; wire [23:0] wat_px_rgb;
    reg wat_wait = 0;
    assign wat_q_req = wat_in_ready && !wat_wait;
    wire wat_in_valid = wat_q_valid;
    always @(posedge clk) begin
        if (rst || frame_clear) wat_wait <= 0;
        else if (wat_q_grant) wat_wait <= 1;
        else if (wat_q_valid) wat_wait <= 0;
    end
    wire signed [17:0] wat_in_hx = q_data[47:30];
    wire signed [17:0] wat_in_hz = q_data[83:66];
    wire [14:0] wat_in_t = q_data[29:15];
    wire [14:0] wat_in_pix = q_data[14:0];
    wire signed [15:0] wat_in_dx = q_data[99:84];
    wire signed [15:0] wat_in_dy = q_data[115:100];
    wire signed [15:0] wat_in_dz = q_data[131:116];
    wire wat_px_ready;
    wire wat_ref_req_valid, wat_ref_req_ready;
    wire signed [15:0] wat_ref_dx, wat_ref_dy, wat_ref_dz;
    wire wat_ref_valid, wat_ref_ready; wire [23:0] wat_ref_rgb;
    wire wat_nz_req_ready = nz_ready && gz_wat;
    vista_water u_water (
        .clk(clk), .rst(rst),
        .in_valid(wat_in_valid), .in_ready(wat_in_ready), .in_pix(wat_in_pix),
        .in_hx(wat_in_hx), .in_hz(wat_in_hz), .in_t(wat_in_t),
        .in_dx(wat_in_dx), .in_dy(wat_in_dy), .in_dz(wat_in_dz), .frame_no(16'd0),
        .env_sun_x(SUNX), .env_sun_y(SUNY), .env_sun_z(SUNZ),
        .env_sun_r(SCR), .env_sun_g(SCG), .env_sun_b(SCB),
        .env_deep_r(DEEP_R), .env_deep_g(DEEP_G), .env_deep_b(DEEP_B),
        .env_fogc_r(FOGC_R), .env_fogc_g(FOGC_G), .env_fogc_b(FOGC_B), .env_day(DAY),
        .ref_req_valid(wat_ref_req_valid), .ref_req_ready(wat_ref_req_ready),
        .ref_dx(wat_ref_dx), .ref_dy(wat_ref_dy), .ref_dz(wat_ref_dz),
        .ref_valid(wat_ref_valid), .ref_ready(wat_ref_ready), .ref_rgb(wat_ref_rgb),
        .m_req_valid(wat_mv), .m_req_ready(wat_mready), .m_req_a(wat_ma), .m_req_b(wat_mb),
        .m_resp_valid(wat_mrv), .m_resp_p(wat_mp),
        .nz_req_valid(wat_nzv), .nz_req_ready(wat_nz_req_ready), .nz_req_tag(),
        .nz_x(wat_nzx), .nz_z(wat_nzz), .nz_k(wat_nzk), .nz_ox(wat_nzox), .nz_oz(wat_nzoz),
        .nz_resp_valid(nz_resp_valid), .nz_resp_tag(nz_resp_tag), .nz_resp_n(nz_resp_n),
        .n_req_valid(wat_nv), .n_req_ready(wat_nr), .n_req_tag(), .n_req_l2(wat_nl2),
        .n_req_sqrt(wat_nsq), .hold_a(wat_ha), .hold_b(wat_hb), .hold_c(wat_hc),
        .n_resp_valid(norm_resp_valid), .n_resp_tag(norm_resp_tag),
        .n_resp_qa(norm_qa), .n_resp_qb(norm_qb), .n_resp_qc(norm_qc), .n_resp_sqrt(norm_sqrt_r),
        .aux_req_valid(wat_av), .aux_req_ready(aux_ready[2]), .aux_addr(wat_aa),
        .aux_resp_valid(aux_rv), .aux_resp_port(aux_rp), .aux_resp_data(aux_rd),
        .px_valid(wat_px_valid), .px_ready(wat_px_ready), .px_x(wat_px_x), .px_y(wat_px_y), .px_rgb(wat_px_rgb)
    );

    // ------------------------------------------------------------ sky engine + water reflection mux
    wire sky_in_ready; wire sky_px_valid; wire [7:0] sky_px_x; wire [6:0] sky_px_y; wire [23:0] sky_px_rgb;
    reg sky_wait = 0;
    wire sky_engine_idle = sky_in_ready;
    assign sky_q_req = sky_engine_idle && !sky_wait && !wat_ref_req_valid;
    assign wat_ref_req_ready = sky_engine_idle && !sky_wait && wat_ref_req_valid;
    wire sky_accept_ref = wat_ref_req_valid && wat_ref_req_ready;
    wire sky_accept_q = sky_q_valid && sky_wait;
    wire sky_in_valid = sky_accept_ref | sky_accept_q;
    wire sky_in_is_pix = sky_accept_q;
    wire [14:0] sky_task_pix = sky_accept_q ? q_data[14:0] : 15'd0;
    wire signed [15:0] sky_task_dx = sky_accept_q ? q_data[99:84] : wat_ref_dx;
    wire signed [15:0] sky_task_dy = sky_accept_q ? q_data[115:100] : wat_ref_dy;
    wire signed [15:0] sky_task_dz = sky_accept_q ? q_data[131:116] : wat_ref_dz;
    always @(posedge clk) begin
        if (rst || frame_clear) sky_wait <= 0;
        else if (sky_q_grant) sky_wait <= 1;
        else if (sky_q_valid) sky_wait <= 0;
    end
    wire sky_ref_valid_s; wire [23:0] sky_ref_rgb_s;
    wire sky_ref_ready_s = wat_ref_ready;
    wire sky_in_ready_unused;
    assign wat_ref_valid = sky_ref_valid_s;
    assign wat_ref_rgb = sky_ref_rgb_s;
    wire sky_px_ready;
    wire sky_nz_req_ready = nz_ready && gz_sky;
    wire [1:0] sky_nz_tag_unused;
    vista_sky_full u_sky (
        .clk(clk), .rst(rst),
        .in_valid(sky_in_valid), .in_ready(sky_in_ready), .in_pix(sky_task_pix),
        .in_is_pix(sky_in_is_pix),
        .in_dx(sky_task_dx), .in_dy(sky_task_dy), .in_dz(sky_task_dz),
        .in_frame(16'd0),
        .env_sun_x(SUNX), .env_sun_y(SUNY), .env_sun_z(SUNZ),
        .env_sun_r(SCR), .env_sun_g(SCG), .env_sun_b(SCB),
        .env_zen_r(ZR), .env_zen_g(ZG), .env_zen_b(ZB),
        .env_hor_r(HR), .env_hor_g(HG), .env_hor_b(HB),
        .env_day(DAY), .env_night(NIGHT),
        .val_we(val_we), .val_waddr(val_waddr), .val_wdata(val_wdata),
        .aux_req_valid(sky_av), .aux_req_ready(aux_ready[1]), .aux_addr(sky_aa),
        .aux_resp_valid(aux_rv), .aux_resp_port(aux_rp), .aux_resp_data(aux_rd),
        .m_req_valid(sky_mv), .m_req_ready(sky_mready), .m_req_a(sky_ma), .m_req_b(sky_mb),
        .m_resp_valid(sky_mrv), .m_resp_p(sky_mp),
        .nz_req_valid(sky_nzv), .nz_req_ready(sky_nz_req_ready), .nz_req_tag(sky_nz_tag_unused),
        .nz_x(sky_nzx), .nz_z(sky_nzz), .nz_k(sky_nzk), .nz_ox(sky_nzox), .nz_oz(sky_nzoz),
        .nz_resp_valid(nz_resp_valid), .nz_resp_tag(nz_resp_tag), .nz_resp_n(nz_resp_n),
        .px_valid(sky_px_valid), .px_ready(sky_px_ready), .px_x(sky_px_x), .px_y(sky_px_y), .px_rgb(sky_px_rgb),
        .ref_valid(sky_ref_valid_s), .ref_ready(sky_ref_ready_s), .ref_rgb(sky_ref_rgb_s)
    );

    // ------------------------------------------------------------ pixel write arbiter to PSRAM
    wire ps_l = lnd_px_valid;
    wire ps_w = wat_px_valid && !lnd_px_valid;
    wire ps_s = sky_px_valid && !lnd_px_valid && !wat_px_valid;
    wire [7:0] sel_x = ps_l ? lnd_px_x : ps_w ? wat_px_x : sky_px_x;
    wire [6:0] sel_y = ps_l ? lnd_px_y : ps_w ? wat_px_y : sky_px_y;
    wire [23:0] sel_rgb = ps_l ? lnd_px_rgb : ps_w ? wat_px_rgb : sky_px_rgb;
    assign dw_valid = ps_l | ps_w | ps_s;
    assign dw_addr = {4'b0, back_buf, sel_y, 1'b0, sel_x};
    assign dw_data = {8'b0, sel_rgb};
    assign lnd_px_ready = ps_l && dw_ready;
    assign wat_px_ready = ps_w && dw_ready;
    assign sky_px_ready = ps_s && dw_ready;

    // ------------------------------------------------------------ hash readback engine
    vista_hash u_hash (
        .clk(clk), .rst(rst), .start(hash_start), .back_buf(back_buf),
        .hr_req(hr_req), .hr_row(hr_row), .hr_done(hr_done),
        .hr_rvalid(hr_rvalid), .hr_x(hr_x), .hr_data(hr_data),
        .done(hash_done), .hash(hash_out)
    );
    assign ext_ready = (fs == FS_SWAP);

    // ------------------------------------------------------------ LCD RGB565 dither output
    wire [8:0] r9 = {1'b0, rgb[23:16]} + {6'b0, dith, 1'b0};
    wire [8:0] g9 = {1'b0, rgb[15:8]}  + {7'b0, dith};
    wire [8:0] b9 = {1'b0, rgb[7:0]}   + {6'b0, dith, 1'b0};
    reg de_r, hs_r, vs_r;
    always @(posedge clk) begin
        if (!pclk) begin
            lcd_r <= r9[8] ? 5'h1F : r9[7:3];
            lcd_g <= g9[8] ? 6'h3F : g9[7:2];
            lcd_b <= b9[8] ? 5'h1F : b9[7:3];
            de_r <= de; hs_r <= hs; vs_r <= vs;
        end
    end
    assign lcd_de = de_r;
    assign lcd_hs = hs_r;
    assign lcd_vs = vs_r;
    reg pclk_pin = 0 /* synthesis syn_preserve = 1 */;
    always @(posedge clk) pclk_pin <= ~pclk;
    reg lcd_clk_r = 0;
    always @(negedge clk) lcd_clk_r <= ~pclk_pin;
    assign lcd_clk = lcd_clk_r;
endmodule
