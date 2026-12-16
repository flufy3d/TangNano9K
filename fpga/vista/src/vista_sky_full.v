// VISTA full-sky engine wrapper: sky_base (existing vista_sky) followed by the four
// Step 3d layers: stars -> planet/ring -> clouds -> aurora, sharing external resources.
module vista_sky_full (
    input  wire               clk,
    input  wire               rst,
    input  wire               in_valid,
    output wire               in_ready,
    input  wire [14:0]        in_pix,
    input  wire               in_is_pix,
    input  wire signed [15:0] in_dx, in_dy, in_dz,
    input  wire [15:0]        in_frame,
    input  wire signed [15:0] env_sun_x, env_sun_y, env_sun_z,
    input  wire [7:0]         env_sun_r, env_sun_g, env_sun_b,
    input  wire [7:0]         env_zen_r, env_zen_g, env_zen_b,
    input  wire [7:0]         env_hor_r, env_hor_g, env_hor_b,
    input  wire [8:0]         env_day, env_night,
    input  wire               val_we,
    input  wire [5:0]         val_waddr,
    input  wire [15:0]        val_wdata,
    // shared multiplier
    output wire               m_req_valid,
    input  wire               m_req_ready,
    output wire signed [17:0] m_req_a, m_req_b,
    input  wire               m_resp_valid,
    input  wire signed [35:0] m_resp_p,
    // aux ROM port 1
    output wire               aux_req_valid,
    input  wire               aux_req_ready,
    output wire [9:0]         aux_addr,
    input  wire               aux_resp_valid,
    input  wire [1:0]         aux_resp_port,
    input  wire signed [8:0]  aux_resp_data,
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
    // outputs
    output wire               px_valid,
    input  wire               px_ready,
    output wire [7:0]         px_x,
    output wire [6:0]         px_y,
    output wire [23:0]        px_rgb,
    output wire               ref_valid,
    input  wire               ref_ready,
    output wire [23:0]        ref_rgb
);
    reg [14:0] task_pix = 0;
    reg [15:0] task_frame = 0;
    reg signed [15:0] task_ux = 0, task_uy = 0, task_uz = 0;

    // base engine
    wire base_in_ready, base_px_valid, base_ref_valid;
    wire [7:0] base_px_x; wire [6:0] base_px_y; wire [23:0] base_px_rgb, base_ref_rgb;
    wire base_m_valid; wire signed [17:0] base_m_a, base_m_b;
    wire base_aux_valid; wire [9:0] base_aux_addr;

    // stars
    wire stars_busy, stars_in_ready, stars_ov, stars_out_ready;
    wire [23:0] stars_rgb;
    wire stars_mv; wire signed [17:0] stars_ma, stars_mb;
    wire stars_ds; wire signed [35:0] stars_da; wire signed [26:0] stars_db;
    // planet
    wire planet_busy, planet_in_ready, planet_ov;
    wire [23:0] planet_rgb;
    wire planet_mv; wire signed [17:0] planet_ma, planet_mb;
    wire planet_ds; wire signed [35:0] planet_da; wire signed [26:0] planet_db;
    wire planet_aux_valid; wire [9:0] planet_aux_addr;
    wire pl_nz_valid; wire [1:0] pl_nz_tag; wire signed [19:0] pl_nz_x, pl_nz_z;
    wire [2:0] pl_nz_k; wire [5:0] pl_nz_ox, pl_nz_oz;
    // clouds
    wire clouds_busy, clouds_in_ready, clouds_ov;
    wire [23:0] clouds_rgb;
    wire clouds_mv; wire signed [17:0] clouds_ma, clouds_mb;
    wire clouds_ds; wire signed [35:0] clouds_da; wire signed [26:0] clouds_db;
    wire clouds_nz_valid; wire [1:0] clouds_nz_tag; wire signed [19:0] clouds_nz_x, clouds_nz_z;
    wire [2:0] clouds_nz_k; wire [5:0] clouds_nz_ox, clouds_nz_oz;
    wire clouds_aux_valid; wire [9:0] clouds_aux_addr;
    // aurora
    wire aur_busy, aur_in_ready, aur_ov;
    wire [23:0] aur_rgb;
    wire aur_mv; wire signed [17:0] aur_ma, aur_mb;
    wire aur_ds; wire signed [35:0] aur_da; wire signed [26:0] aur_db;
    wire aur_nz_valid; wire [1:0] aur_nz_tag; wire signed [19:0] aur_nz_x, aur_nz_z;
    wire [2:0] aur_nz_k; wire [5:0] aur_nz_ox, aur_nz_oz;
    wire aur_aux_valid; wire [9:0] aur_aux_addr;

    wire layer_busy = stars_busy | planet_busy | clouds_busy | aur_busy;
    wire use_stars  = stars_busy;
    wire use_planet = planet_busy & ~use_stars;
    wire use_clouds = clouds_busy & ~use_stars & ~use_planet;
    wire use_aur    = aur_busy & ~use_stars & ~use_planet & ~use_clouds;

    // multiplier mux
    wire lm_valid = use_stars ? stars_mv :
                    use_planet ? planet_mv :
                    use_clouds ? clouds_mv :
                    use_aur ? aur_mv : 1'b0;
    wire signed [17:0] lm_a = use_stars ? stars_ma :
                              use_planet ? planet_ma :
                              use_clouds ? clouds_ma : aur_ma;
    wire signed [17:0] lm_b = use_stars ? stars_mb :
                              use_planet ? planet_mb :
                              use_clouds ? clouds_mb : aur_mb;
    assign m_req_valid = layer_busy ? lm_valid : base_m_valid;
    assign m_req_a = layer_busy ? lm_a : base_m_a;
    assign m_req_b = layer_busy ? lm_b : base_m_b;

    // aux mux
    wire laux_valid = use_planet ? planet_aux_valid :
                      use_clouds ? clouds_aux_valid :
                      use_aur ? aur_aux_valid : 1'b0;
    wire [9:0] laux_addr = use_planet ? planet_aux_addr :
                           use_clouds ? clouds_aux_addr : aur_aux_addr;
    assign aux_req_valid = layer_busy ? laux_valid : base_aux_valid;
    assign aux_addr = layer_busy ? laux_addr : base_aux_addr;

    // noise mux (layers only)
    assign nz_req_valid = use_clouds ? clouds_nz_valid :
                          use_planet ? pl_nz_valid :
                          use_aur ? aur_nz_valid : 1'b0;
    assign nz_req_tag = 2'd2;
    assign nz_x = use_clouds ? clouds_nz_x : use_planet ? pl_nz_x : aur_nz_x;
    assign nz_z = use_clouds ? clouds_nz_z : use_planet ? pl_nz_z : aur_nz_z;
    assign nz_k = use_clouds ? clouds_nz_k : use_planet ? pl_nz_k : aur_nz_k;
    assign nz_ox = use_clouds ? clouds_nz_ox : use_planet ? pl_nz_ox : aur_nz_ox;
    assign nz_oz = use_clouds ? clouds_nz_oz : use_planet ? pl_nz_oz : aur_nz_oz;

    // divider mux (instantiate shared divider)
    wire ldiv_start = use_stars ? stars_ds :
                      use_planet ? planet_ds :
                      use_clouds ? clouds_ds :
                      use_aur ? aur_ds : 1'b0;
    wire signed [35:0] ldiv_a = use_stars ? stars_da :
                                use_planet ? planet_da :
                                use_clouds ? clouds_da : aur_da;
    wire signed [26:0] ldiv_b = use_stars ? stars_db :
                                use_planet ? planet_db :
                                use_clouds ? clouds_db : aur_db;
    wire ldiv_go = layer_busy ? ldiv_start : 1'b0;
    wire signed [35:0] ldiv_ain = layer_busy ? ldiv_a : 36'sd0;
    wire signed [26:0] ldiv_bin = layer_busy ? ldiv_b : 27'sd0;
    wire ldiv_done; wire signed [25:0] ldiv_q;
    vista_sky_div u_div (.clk(clk), .rst(rst), .start(ldiv_go), .a(ldiv_ain), .b(ldiv_bin),
                         .done(ldiv_done), .q(ldiv_q));

    // task latches and input gating
    assign in_ready = base_in_ready && !layer_busy;
    wire base_in_valid = in_valid && !layer_busy;
    always @(posedge clk) begin
        if (in_valid && in_ready) begin
            task_pix <= in_pix;
            task_frame <= in_frame;
            task_ux <= in_dx; task_uy <= in_dy; task_uz <= in_dz;
        end
    end

    // base engine: pixel output feeds layer chain; reflection output goes straight out
    vista_sky u_base (
        .clk(clk), .rst(rst), .in_valid(base_in_valid), .in_ready(base_in_ready),
        .in_pix(in_pix), .in_is_pix(in_is_pix),
        .in_dx(in_dx), .in_dy(in_dy), .in_dz(in_dz),
        .env_sun_x(env_sun_x), .env_sun_y(env_sun_y), .env_sun_z(env_sun_z),
        .env_sun_r(env_sun_r), .env_sun_g(env_sun_g), .env_sun_b(env_sun_b),
        .env_zen_r(env_zen_r), .env_zen_g(env_zen_g), .env_zen_b(env_zen_b),
        .env_hor_r(env_hor_r), .env_hor_g(env_hor_g), .env_hor_b(env_hor_b),
        .env_day(env_day), .env_night(env_night),
        .aux_req_valid(base_aux_valid), .aux_req_ready(aux_req_ready), .aux_addr(base_aux_addr),
        .aux_resp_valid(aux_resp_valid), .aux_resp_port(aux_resp_port), .aux_resp_data(aux_resp_data),
        .m_req_valid(base_m_valid), .m_req_ready(m_req_ready), .m_req_a(base_m_a), .m_req_b(base_m_b),
        .m_resp_valid(m_resp_valid), .m_resp_p(m_resp_p),
        .px_valid(base_px_valid), .px_ready(stars_in_ready), .px_x(base_px_x), .px_y(base_px_y), .px_rgb(base_px_rgb),
        .ref_valid(base_ref_valid), .ref_ready(ref_ready), .ref_rgb(base_ref_rgb)
    );
    assign ref_valid = base_ref_valid;
    assign ref_rgb = base_ref_rgb;

    // chain: base px -> stars -> planet -> clouds -> aurora -> px output
    vista_sky_stars u_stars (
        .clk(clk), .rst(rst), .in_valid(base_px_valid), .in_ready(stars_in_ready),
        .in_rgb(base_px_rgb), .ux(task_ux), .uy(task_uy), .uz(task_uz),
        .frame(task_frame), .env_night(env_night),
        .val_we(val_we), .val_waddr(val_waddr), .val_wdata(val_wdata),
        .m_req_valid(stars_mv), .m_req_ready(m_req_ready), .m_req_a(stars_ma), .m_req_b(stars_mb),
        .m_resp_valid(m_resp_valid), .m_resp_p(m_resp_p),
        .div_start(stars_ds), .div_a(stars_da), .div_b(stars_db), .div_done(ldiv_done), .div_q(ldiv_q),
        .out_valid(stars_ov), .out_ready(planet_in_ready), .out_rgb(stars_rgb), .busy(stars_busy)
    );

    vista_sky_planet u_planet (
        .clk(clk), .rst(rst), .in_valid(stars_ov), .in_ready(planet_in_ready),
        .in_rgb(stars_rgb), .ux(task_ux), .uy(task_uy), .uz(task_uz),
        .env_sun_r(env_sun_r), .env_sun_g(env_sun_g), .env_sun_b(env_sun_b),
        .env_day(env_day), .env_night(env_night),
        .m_req_valid(planet_mv), .m_req_ready(m_req_ready), .m_req_a(planet_ma), .m_req_b(planet_mb),
        .m_resp_valid(m_resp_valid), .m_resp_p(m_resp_p),
        .div_start(planet_ds), .div_a(planet_da), .div_b(planet_db), .div_done(ldiv_done), .div_q(ldiv_q),
        .aux_req_valid(planet_aux_valid), .aux_req_ready(aux_req_ready), .aux_addr(planet_aux_addr),
        .aux_resp_valid(aux_resp_valid), .aux_resp_port(aux_resp_port), .aux_resp_data(aux_resp_data),
        .nz_req_valid(pl_nz_valid), .nz_req_ready(nz_req_ready), .nz_req_tag(pl_nz_tag),
        .nz_x(pl_nz_x), .nz_z(pl_nz_z), .nz_k(pl_nz_k), .nz_ox(pl_nz_ox), .nz_oz(pl_nz_oz),
        .nz_resp_valid(nz_resp_valid), .nz_resp_tag(nz_resp_tag), .nz_resp_n(nz_resp_n),
        .out_valid(planet_ov), .out_ready(clouds_in_ready), .out_rgb(planet_rgb), .busy(planet_busy)
    );

    vista_sky_clouds u_clouds (
        .clk(clk), .rst(rst), .in_valid(planet_ov), .in_ready(clouds_in_ready),
        .in_rgb(planet_rgb), .ux(task_ux), .uy(task_uy), .uz(task_uz), .frame(task_frame),
        .env_sun_r(env_sun_r), .env_sun_g(env_sun_g), .env_sun_b(env_sun_b),
        .env_hor_r(env_hor_r), .env_hor_g(env_hor_g), .env_hor_b(env_hor_b),
        .env_zen_r(env_zen_r), .env_zen_g(env_zen_g), .env_zen_b(env_zen_b),
        .env_day(env_day), .env_night(env_night),
        .m_req_valid(clouds_mv), .m_req_ready(m_req_ready), .m_req_a(clouds_ma), .m_req_b(clouds_mb),
        .m_resp_valid(m_resp_valid), .m_resp_p(m_resp_p),
        .nz_req_valid(clouds_nz_valid), .nz_req_ready(nz_req_ready), .nz_req_tag(clouds_nz_tag),
        .nz_x(clouds_nz_x), .nz_z(clouds_nz_z), .nz_k(clouds_nz_k), .nz_ox(clouds_nz_ox), .nz_oz(clouds_nz_oz),
        .nz_resp_valid(nz_resp_valid), .nz_resp_tag(nz_resp_tag), .nz_resp_n(nz_resp_n),
        .aux_req_valid(clouds_aux_valid), .aux_req_ready(aux_req_ready), .aux_addr(clouds_aux_addr),
        .aux_resp_valid(aux_resp_valid), .aux_resp_port(aux_resp_port), .aux_resp_data(aux_resp_data),
        .div_start(clouds_ds), .div_a(clouds_da), .div_b(clouds_db), .div_done(ldiv_done), .div_q(ldiv_q),
        .out_valid(clouds_ov), .out_ready(aur_in_ready), .out_rgb(clouds_rgb), .busy(clouds_busy)
    );

    vista_sky_aurora u_aurora (
        .clk(clk), .rst(rst), .in_valid(clouds_ov), .in_ready(aur_in_ready),
        .in_rgb(clouds_rgb), .ux(task_ux), .uy(task_uy), .uz(task_uz), .frame(task_frame),
        .env_night(env_night),
        .m_req_valid(aur_mv), .m_req_ready(m_req_ready), .m_req_a(aur_ma), .m_req_b(aur_mb),
        .m_resp_valid(m_resp_valid), .m_resp_p(m_resp_p),
        .nz_req_valid(aur_nz_valid), .nz_req_ready(nz_req_ready), .nz_req_tag(aur_nz_tag),
        .nz_x(aur_nz_x), .nz_z(aur_nz_z), .nz_k(aur_nz_k), .nz_ox(aur_nz_ox), .nz_oz(aur_nz_oz),
        .nz_resp_valid(nz_resp_valid), .nz_resp_tag(nz_resp_tag), .nz_resp_n(nz_resp_n),
        .aux_req_valid(aur_aux_valid), .aux_req_ready(aux_req_ready), .aux_addr(aur_aux_addr),
        .aux_resp_valid(aux_resp_valid), .aux_resp_port(aux_resp_port), .aux_resp_data(aux_resp_data),
        .div_start(aur_ds), .div_a(aur_da), .div_b(aur_db), .div_done(ldiv_done), .div_q(ldiv_q),
        .out_valid(aur_ov), .out_ready(px_ready), .out_rgb(aur_rgb), .busy(aur_busy)
    );

    assign px_valid = aur_ov;
    assign px_rgb = aur_rgb;
    assign px_x = task_pix[7:0];
    assign px_y = task_pix[14:8];
endmodule
