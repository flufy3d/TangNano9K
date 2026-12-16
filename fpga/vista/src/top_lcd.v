// VISTA LCD renderer top: the procedural world on the 5-inch 800x480 LCD.
//
//   vsp_nd      ray generator (+ normalise / divide unit of the shading processor)
//   vista_march primary height-field march, 20 rays in flight, one height per clock
//   vsp_core    microcoded shading processor: sky, land and water pixels, and the per-frame
//               setup (camera flight, sun, colours) on the same instruction set
//   vsp_shadow  soft shadow marches of the land pixels, beside the processor
//   vista_sys   PSRAM frame buffer, LCD scan-out, seed keys, serial line "seed frame hash"
//
// A frame: [seed changed: reload the VAL table] -> setup program (thread 0) -> 24000 rays
// -> all pixels written -> the buffer is queued for the next vertical blanking and the next
// frame starts at once in another buffer (three buffers); the finished buffer is read back
// meanwhile for the hash on the serial line.
// The animation clock counts core clocks (30 steps a second, 10800 steps a loop) and is
// sampled when a frame's setup starts, so the picture moves in real time whatever the
// rendering speed is; a step is rendered once (a faster renderer waits for the next step:
// 30 frames a second).  The serial line reports the animation step of every frame.  A new seed, or the same seed asked for again ('R'), starts at step 0 (after the
// serial line of the last frame of the old world has gone out).
module top_lcd (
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
    parameter integer FAST = 2;                 // clock: 0 = 33.75 MHz, 1 = 67.5 MHz, 2 = 54 MHz
    parameter ROM_FILE = "src/vsp_rom.mem";
    parameter RF_FILE  = "src/vsp_rf.mem";
    parameter [13:0] ANIM_START = 14'd0;        // animation step a new world starts at
    parameter integer DEBUG = 0;                // 1: status lines on the serial port
    localparam [13:0] ANIM_LOOP = 14'd10800;
    // core clocks per animation step (30 steps a second)
    localparam [21:0] ANIM_DIV = (FAST == 2) ? 22'd1800000 : (FAST == 1) ? 22'd2250000 : 22'd1125000;

    wire        clk, rst, pclk, de, hs, vs;
    wire [23:0] rgb;
    wire [1:0]  dith;
    wire        pix_ready, swap_stb, frame_tick, load_out;
    wire [15:0] frame_no;
    wire [31:0] frame_hash, seed_out;
    wire [1:0]  back_buf;
    wire        ext_taken;
    wire        dw_valid, dw_ready, dw_idle;
    wire [20:0] dw_addr;
    wire [31:0] dw_data;
    wire        hr_req, hr_done, hr_rvalid;
    wire [11:0] hr_row;
    wire [8:0]  hr_x;
    wire [31:0] hr_data;
    wire        ext_ready, hash_done;
    wire [31:0] hash_out;
    reg  [31:0] loaded_seed = 32'd1;
    reg  [15:0] frame_cur = 0;
    // the frame being hashed: buffer and animation step for the serial line
    reg  [1:0]  hash_buf = 0;
    reg  [15:0] rep_frame = 0;
    wire        line_busy;
    reg         hash_busy = 0;
    reg         reload_pend = 0;
    // debug status line (see the end of the module)
    reg         dbg_stb = 0;
    reg  [7:0]  dbg_cnt = 0;
    reg  [15:0] dbg_rays = 0, dbg_res = 0;
    wire [31:0] dbg_a;
    wire [15:0] dbg_b = dbg_rays;
    wire        dbg_timeout = (DEBUG != 0) && (dbg_cnt == 8'd255) && frame_tick;
    wire [31:0] dbg_c;
    wire [10:0] dbg_pc0;
    wire [3:0]  dbg_flags;

    vista_sys #(.EXT(1), .BOOT_SEED(32'd1), .FAST(FAST), .LINE_LATCH(DEBUG)) u_sys (
        .clk27(clk27), .btn_prev_n(btn_prev_n), .btn_next_n(btn_next_n), .led_n(led_n),
        .clk(clk), .rst(rst), .pclk(pclk), .rgb(rgb), .de(de), .hs(hs), .vs(vs), .dith(dith),
        .uart_tx(uart_tx), .uart_rx(uart_rx),
        .pix_we(1'b0), .pix_rgb(24'd0), .pix_ready(pix_ready),
        .swap_stb(swap_stb), .frame_no(frame_no), .frame_hash(frame_hash),
        .frame_tick(frame_tick), .seed_out(seed_out), .load_out(load_out),
        .dw_valid(dw_valid), .dw_addr(dw_addr), .dw_data(dw_data), .dw_ready(dw_ready), .dw_idle(dw_idle),
        .hr_req(hr_req), .hr_row(hr_row), .hr_done(hr_done), .hr_rvalid(hr_rvalid), .hr_x(hr_x), .hr_data(hr_data),
        .ext_frame_ready(ext_ready), .ext_taken(ext_taken), .ext_line_stb(hash_done),
        .ext_frame_hash(hash_out), .ext_frame_no(rep_frame), .ext_frame_seed(loaded_seed),
        .line_busy(line_busy), .back_buf(back_buf),
        .dbg_stb(dbg_stb), .dbg_a(dbg_a), .dbg_b(dbg_b), .dbg_c(dbg_c),
        .O_psram_ck(O_psram_ck), .O_psram_ck_n(O_psram_ck_n), .IO_psram_rwds(IO_psram_rwds),
        .IO_psram_dq(IO_psram_dq), .O_psram_reset_n(O_psram_reset_n), .O_psram_cs_n(O_psram_cs_n)
    );

    // ------------------------------------------------------------ seed -> VAL table
    reg  val_start = 0;
    wire val_done, val_we;
    wire [5:0]  val_waddr;
    wire [15:0] val_wdata;
    vista_val_loader u_vl (
        .clk(clk), .rst(rst), .start(val_start), .seed(loaded_seed),
        .val_we(val_we), .val_waddr(val_waddr), .val_wdata(val_wdata), .done(val_done)
    );

    // ------------------------------------------------------------ frame control
    localparam [2:0] FS_INIT = 3'd0, FS_LOAD = 3'd1, FS_SETUP = 3'd2, FS_RENDER = 3'd3,
                     FS_DONE = 3'd4, FS_SEED = 3'd5, FS_WAIT = 3'd6;
    reg [2:0]  fs = FS_INIT;
    reg        val_loaded = 0;
    reg        setup_req = 0, ray_start = 0, hash_start = 0;
    reg [14:0] pix_written = 0;
    reg [13:0] anim = 0;
    reg [21:0] anim_cnt = 0;
    wire       new_world = (seed_out != loaded_seed) || reload_pend;
    wire       sst_ready;
    wire       out_stb;
    wire [3:0] out_port;
    wire signed [17:0] out_data;
    wire       setup_end = out_stb && (out_port == 4'd12);

    always @(posedge clk) begin
        if (rst) begin
            fs <= FS_INIT; val_start <= 0; val_loaded <= 0; setup_req <= 0; ray_start <= 0;
            hash_start <= 0; pix_written <= 0; loaded_seed <= 32'd1;
            frame_cur <= 0; anim <= 0; anim_cnt <= 0;
            hash_buf <= 0; rep_frame <= 0; hash_busy <= 0; reload_pend <= 0;
        end else begin
            ray_start <= 1'b0; hash_start <= 1'b0; val_start <= 1'b0;
            if (hash_done) hash_busy <= 1'b0;
            // the same seed asked for again: start its world again after this frame
            if (load_out && fs != FS_INIT && fs != FS_LOAD && fs != FS_SEED) reload_pend <= 1'b1;
            // animation clock: 30 steps a second
            if (anim_cnt == ANIM_DIV - 22'd1) begin
                anim_cnt <= 22'd0;
                anim <= (anim == ANIM_LOOP - 14'd1) ? 14'd0 : anim + 14'd1;
            end else anim_cnt <= anim_cnt + 22'd1;
            case (fs)
                FS_INIT: begin                       // the VAL table of the seed
                    loaded_seed <= seed_out;
                    val_start <= 1'b1; val_loaded <= 1'b0;
                    fs <= FS_LOAD;
                end
                FS_LOAD: begin                       // a new world: time 0
                    if (val_done) val_loaded <= 1'b1;
                    if (val_loaded && sst_ready) begin
                        anim <= ANIM_START; anim_cnt <= 22'd0;
                        frame_cur <= {2'b00, ANIM_START};
                        setup_req <= 1'b1;
                        fs <= FS_SETUP;
                    end
                end
                FS_SETUP: if (setup_end) begin       // thread 0 has computed the frame's parameters
                    setup_req <= 1'b0;
                    ray_start <= 1'b1;
                    pix_written <= 15'd0;
                    fs <= FS_RENDER;
                end
                FS_RENDER: begin
                    if (dw_valid && dw_ready) pix_written <= pix_written + 15'd1;
                    // (debug builds show a frame that stalls for about 4 s as it is)
                    if (((pix_written == 15'd24000) || dbg_timeout) && dw_idle) fs <= FS_DONE;
                end
                FS_DONE: if (ext_taken) begin        // queued for display; back_buf moves on
                    hash_buf <= back_buf; rep_frame <= frame_cur;
                    hash_start <= 1'b1; hash_busy <= 1'b1;
                    fs <= new_world ? FS_SEED : FS_WAIT;
                end
                // the next frame: the current animation step, once
                FS_WAIT: if (new_world) fs <= FS_SEED;
                else if (anim != frame_cur[13:0]) begin
                    frame_cur <= {2'b00, anim};
                    setup_req <= 1'b1;
                    fs <= FS_SETUP;
                end
                // another world: the serial line of the frame just finished still shows
                // loaded_seed, so wait for it
                FS_SEED: if (!hash_busy && !line_busy) begin
                    reload_pend <= 1'b0;
                    fs <= FS_INIT;
                end
                default: fs <= FS_INIT;
            endcase
        end
    end
    assign ext_ready = (fs == FS_DONE) && !hash_busy;

    // ------------------------------------------------------------ frame parameters (OUT ports)
    reg signed [17:0] cam_x = 0, cam_y = 0, cam_z = 0;
    reg signed [15:0] bf_x = 0, bf_y = 0, bf_z = 0, br_x = 0, br_y = 0, br_z = 0,
                      bu_x = 0, bu_y = 0, bu_z = 0;
    always @(posedge clk) if (out_stb) begin
        case (out_port)
            4'd0: cam_x <= out_data;
            4'd1: cam_y <= out_data;
            4'd2: cam_z <= out_data;
            4'd3: bf_x <= out_data[15:0];
            4'd4: bf_y <= out_data[15:0];
            4'd5: bf_z <= out_data[15:0];
            4'd6: br_x <= out_data[15:0];
            4'd7: br_y <= out_data[15:0];
            4'd8: br_z <= out_data[15:0];
            4'd9: bu_x <= out_data[15:0];
            4'd10: bu_y <= out_data[15:0];
            4'd11: bu_z <= out_data[15:0];
            default: ;                              // 12: start, 13..15: sun (shadow unit)
        endcase
    end

    // ------------------------------------------------------------ height unit
    // one request a clock: the march first, then the processor, then the shadow unit
    wire        march_h_req_valid;
    wire signed [19:0] march_h_req_x, march_h_req_z;
    wire        core_h_req_valid;
    wire signed [19:0] core_h_req_x, core_h_req_z;
    wire [2:0]  core_h_req_thr;
    wire        core_h_req_ready = !march_h_req_valid;
    wire        sh_h_req_valid;
    wire signed [19:0] sh_h_req_x, sh_h_req_z;
    wire [2:0]  sh_h_req_ctx;
    wire        sh_h_req_ready = !march_h_req_valid && !core_h_req_valid;
    wire        h_out_valid;
    wire signed [15:0] h_out_h;
    wire [4:0]  h_out_tag, h_pre_tag;           // {client: 0 march, 1 processor, 2 shadow; thread}
    wire        h_pre_valid;
    wire        h_sst_we;
    wire [8:0]  h_sst_wa, h_sst_wd;
    wire [5:0]  nz_pair_addr;
    wire [15:0] nz_pair_q;
    vista_height #(.TW(5)) u_h (
        .clk(clk), .rst(rst),
        .in_valid(march_h_req_valid | core_h_req_valid | sh_h_req_valid),
        .in_x(march_h_req_valid ? march_h_req_x : core_h_req_valid ? core_h_req_x : sh_h_req_x),
        .in_z(march_h_req_valid ? march_h_req_z : core_h_req_valid ? core_h_req_z : sh_h_req_z),
        .in_tag(march_h_req_valid ? 5'b00000 :
                core_h_req_valid ? {2'b01, core_h_req_thr} : {2'b10, sh_h_req_ctx}),
        .out_valid(h_out_valid), .out_h(h_out_h), .out_tag(h_out_tag),
        .pre_valid(h_pre_valid), .pre_tag(h_pre_tag),
        .val_we(val_we), .val_waddr(val_waddr), .val_wdata(val_wdata), .sst_ready(sst_ready),
        .sst_we_o(h_sst_we), .sst_waddr_o(h_sst_wa), .sst_wdata_o(h_sst_wd),
        .aux_addr(nz_pair_addr), .aux_pair(nz_pair_q)
    );
    wire march_h_rsp_valid = h_out_valid && (h_out_tag[4:3] == 2'b00);
    wire core_h_rsp_pre    = h_pre_valid && (h_pre_tag[4:3] == 2'b01);
    wire sh_h_rsp_valid    = h_out_valid && (h_out_tag[4:3] == 2'b10);

    // ------------------------------------------------------------ lookup ROMs
    wire [10:0] aux_addr, nz_sst_addr;
    wire [8:0]  aux_q, nz_sst_q;
    wire [9:0]  scr_addr;
    wire [15:0] scr_q, qsin_q;
    wire [8:0]  qsin_addr;
    vsp_rom_aux u_aux (.clk(clk), .addr_a(aux_addr), .q_a(aux_q), .addr_b(nz_sst_addr), .q_b(nz_sst_q));
    vsp_rom16 u_r16 (.clk(clk), .addr_a(scr_addr), .q_a(scr_q), .addr_b({1'b1, qsin_addr}), .q_b(qsin_q));

    // ------------------------------------------------------------ rays + norm / divide unit
    wire        ray_valid, ray_ready, ray_busy;
    wire signed [15:0] ray_dx, ray_dy, ray_dz;
    wire [14:0] ray_pix;
    wire        c_req_valid, c_req_ready, c_rsp_valid;
    wire [2:0]  c_req_kind, c_req_thr, c_rsp_thr;
    wire signed [35:0] c_req_a, c_req_b;
    wire signed [17:0] c_req_y, c_rsp_q0, c_rsp_q1, c_rsp_q2;
    vsp_nd u_nd (
        .clk(clk), .rst(rst), .ray_start(ray_start), .ray_busy(ray_busy),
        .f_x(bf_x), .f_y(bf_y), .f_z(bf_z), .r_x(br_x), .r_y(br_y), .r_z(br_z),
        .u_x(bu_x), .u_y(bu_y), .u_z(bu_z),
        .scr_addr(scr_addr), .scr_q(scr_q),
        .ray_valid(ray_valid), .ray_ready(ray_ready),
        .ray_dx(ray_dx), .ray_dy(ray_dy), .ray_dz(ray_dz), .ray_pix(ray_pix),
        .c_req_valid(c_req_valid), .c_req_ready(c_req_ready), .c_req_kind(c_req_kind),
        .c_req_a(c_req_a), .c_req_b(c_req_b), .c_req_y(c_req_y), .c_req_thr(c_req_thr),
        .c_rsp_valid(c_rsp_valid), .c_rsp_thr(c_rsp_thr),
        .c_rsp_q0(c_rsp_q0), .c_rsp_q1(c_rsp_q1), .c_rsp_q2(c_rsp_q2)
    );

    // ------------------------------------------------------------ primary march
    wire        res_valid, res_ready, res_hit, res_water;
    wire [14:0] res_t, res_pix;
    wire signed [17:0] res_px, res_py, res_pz;
    wire signed [15:0] res_dx, res_dy, res_dz;
    vista_march u_march (
        .clk(clk), .rst(rst),
        .h_req_valid(march_h_req_valid), .h_req_x(march_h_req_x), .h_req_z(march_h_req_z),
        .h_rsp_valid(march_h_rsp_valid), .h_rsp_h(h_out_h),
        .cam_x(cam_x), .cam_y(cam_y), .cam_z(cam_z),
        .ray_valid(ray_valid), .ray_ready(ray_ready),
        .ray_dx(ray_dx), .ray_dy(ray_dy), .ray_dz(ray_dz), .ray_pix(ray_pix),
        .res_valid(res_valid), .res_ready(res_ready),
        .res_hit(res_hit), .res_water(res_water), .res_t(res_t),
        .res_px(res_px), .res_py(res_py), .res_pz(res_pz), .res_pix(res_pix),
        .res_dx(res_dx), .res_dy(res_dy), .res_dz(res_dz)
    );

    // ------------------------------------------------------------ value noise unit
    wire        nz_req_valid, nz_req_ready, nz_rsp_valid;
    wire signed [19:0] nz_req_x, nz_req_z;
    wire [3:0]  nz_req_cfg;
    wire [2:0]  nz_req_thr, nz_rsp_thr;
    wire [7:0]  nz_rsp_n;
    vsp_noise u_noise (
        .clk(clk), .rst(rst),
        .req_valid(nz_req_valid), .req_ready(nz_req_ready), .req_thr(nz_req_thr),
        .req_cfg(nz_req_cfg), .req_x(nz_req_x), .req_z(nz_req_z),
        .rsp_valid(nz_rsp_valid), .rsp_thr(nz_rsp_thr), .rsp_n(nz_rsp_n),
        .pair_addr(nz_pair_addr), .pair_q(nz_pair_q), .sst_addr(nz_sst_addr), .sst_q(nz_sst_q)
    );

    // ------------------------------------------------------------ soft shadow unit
    wire        s_req_valid, s_req_ready, s_rsp_valid;
    wire [2:0]  s_rsp_thr;
    wire [7:0]  s_rsp_gmin;
    vsp_shadow u_shadow (
        .clk(clk), .rst(rst),
        .sun_we(out_stb && (out_port[3:2] == 2'b11) && (out_port[1:0] != 2'b00)),
        .sun_wa(out_port[1:0]), .sun_wd(out_data[15:0]),
        .req_valid(s_req_valid), .req_ready(s_req_ready), .req_thr(c_req_thr),
        .req_x(c_req_a[17:0]), .req_y(c_req_y[14:0]), .req_z(c_req_b[17:0]),
        .h_req_valid(sh_h_req_valid), .h_req_x(sh_h_req_x), .h_req_z(sh_h_req_z),
        .h_req_ctx(sh_h_req_ctx), .h_req_ready(sh_h_req_ready),
        .h_rsp_valid(sh_h_rsp_valid), .h_rsp_ctx(h_out_tag[2:0]), .h_rsp_h(h_out_h),
        .rsp_valid(s_rsp_valid), .rsp_thr(s_rsp_thr), .rsp_gmin(s_rsp_gmin)
    );

    // ------------------------------------------------------------ shading processor
    wire        px_valid, px_ready;
    wire [14:0] px_pix;
    wire [23:0] px_rgb;
    vsp_core #(.ROM_FILE(ROM_FILE), .RF_FILE(RF_FILE), .NZ_LAT(9), .H_LAT(12)) u_core (
        .clk(clk), .rst(rst),
        .setup_req(setup_req), .in_frame(frame_cur), .in_seed(loaded_seed),
        .out_stb(out_stb), .out_port(out_port), .out_data(out_data),
        .res_valid(res_valid), .res_ready(res_ready), .res_hit(res_hit), .res_water(res_water),
        .res_pix(res_pix), .res_t(res_t),
        .res_px(res_px), .res_py(res_py), .res_pz(res_pz),
        .res_dx(res_dx), .res_dy(res_dy), .res_dz(res_dz),
        .h_req_valid(core_h_req_valid), .h_req_x(core_h_req_x), .h_req_z(core_h_req_z),
        .h_req_thr(core_h_req_thr), .h_req_ready(core_h_req_ready),
        .h_rsp_pre(core_h_rsp_pre), .h_rsp_thr(h_pre_tag[2:0]), .h_rsp_h(h_out_h),
        .nz_req_valid(nz_req_valid), .nz_req_x(nz_req_x), .nz_req_z(nz_req_z),
        .nz_req_cfg(nz_req_cfg), .nz_req_thr(nz_req_thr), .nz_req_ready(nz_req_ready),
        .nz_rsp_valid(nz_rsp_valid), .nz_rsp_thr(nz_rsp_thr), .nz_rsp_n(nz_rsp_n),
        .c_req_valid(c_req_valid), .c_req_kind(c_req_kind), .c_req_a(c_req_a), .c_req_b(c_req_b),
        .c_req_y(c_req_y), .c_req_thr(c_req_thr), .c_req_ready(c_req_ready),
        .c_rsp_valid(c_rsp_valid), .c_rsp_thr(c_rsp_thr),
        .c_rsp_q0(c_rsp_q0), .c_rsp_q1(c_rsp_q1), .c_rsp_q2(c_rsp_q2),
        .s_req_valid(s_req_valid), .s_req_ready(s_req_ready),
        .s_rsp_valid(s_rsp_valid), .s_rsp_thr(s_rsp_thr), .s_rsp_gmin(s_rsp_gmin),
        .aux_addr(aux_addr), .aux_q(aux_q), .qsin_addr(qsin_addr), .qsin_q(qsin_q),
        .dbg_pc0(dbg_pc0), .dbg_flags(dbg_flags),
        .px_valid(px_valid), .px_pix(px_pix), .px_rgb(px_rgb), .px_ready(px_ready)
    );

    // ------------------------------------------------------------ pixel -> PSRAM word
    assign dw_valid = px_valid;
    assign px_ready = dw_ready;
    assign dw_addr  = {3'b0, back_buf, px_pix[14:8], 1'b0, px_pix[7:0]};
    assign dw_data  = {8'b0, px_rgb};

    // ------------------------------------------------------------ frame hash (read back)
    vista_hash u_hash (
        .clk(clk), .rst(rst), .start(hash_start), .buf_sel(hash_buf),
        .hr_req(hr_req), .hr_row(hr_row), .hr_done(hr_done),
        .hr_rvalid(hr_rvalid), .hr_x(hr_x), .hr_data(hr_data),
        .done(hash_done), .hash(hash_out)
    );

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

    // ------------------------------------------------------------ debug status line
    //   "SSSSSSSS RRRR HHHHHHHH": S = {fs, rst, 0, sst_ready, val_loaded, setup_req, ray_busy,
    //   hand-off valid / loading / loaded, pixel waiting, writer idle, 000, pixels written},
    //   R = rays handed to the march, H = {thread 0 PC, 00000, march results taken}
    assign dbg_a = {fs, rst, 1'b0, sst_ready, val_loaded, setup_req,
                    ray_busy, dbg_flags, dw_idle, 2'b00, 1'b0, pix_written};
    assign dbg_c = {dbg_pc0, 5'd0, dbg_res};
    always @(posedge clk) begin
        if (ray_start) dbg_cnt <= 8'd0;
        else if (frame_tick) dbg_cnt <= dbg_cnt + 8'd1;
        dbg_stb <= (DEBUG != 0) && frame_tick && (dbg_cnt[4:0] == 5'd0);
        if (ray_start) begin dbg_rays <= 16'd0; dbg_res <= 16'd0; end
        else begin
            if (ray_valid && ray_ready) dbg_rays <= dbg_rays + 16'd1;
            if (res_valid && res_ready) dbg_res <= dbg_res + 16'd1;
        end
    end

    wire unused_ok = &{1'b0, pix_ready, frame_no, frame_hash, swap_stb, ray_busy, h_sst_we,
                       h_sst_wa, h_sst_wd, 1'b0};
endmodule
