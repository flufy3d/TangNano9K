`timescale 1ns/1ps
module tb_water;
`include "sim/water_meta.vh"
    reg clk=0; always #5 clk=~clk; reg rst=1;
    // height just for VAL/SST tables
    wire h_sst_we; wire [8:0] h_sst_wa,h_sst_wd; wire sst_ready;
    wire [5:0] nz_aux_addr; wire [15:0] aux_pair;
    reg val_we=0; reg [5:0] val_waddr=0; reg [15:0] val_wdata=0;
    vista_height #(.TW(4)) u_h(.clk(clk),.rst(rst),.in_valid(1'b0),.in_x(20'sd0),.in_z(20'sd0),.in_tag(4'd0),
        .out_valid(),.out_h(),.out_tag(),.val_we(val_we),.val_waddr(val_waddr),.val_wdata(val_wdata),
        .sst_ready(sst_ready),.sst_we_o(h_sst_we),.sst_waddr_o(h_sst_wa),.sst_wdata_o(h_sst_wd),
        .aux_addr(nz_aux_addr),.aux_pair(aux_pair));
    // noise (water client tag1)
    wire nz_req_valid,nz_req_ready; wire [1:0] nz_req_tag; wire signed [19:0] nz_x,nz_z;
    wire [2:0] nz_k; wire [5:0] nz_ox,nz_oz; wire nz_rv; wire [1:0] nz_rt; wire [7:0] nz_n;
    wire nz_mv; wire signed [17:0] nz_ma, nz_mb; wire nz_m_ready, nz_m_rv; wire signed [35:0] nz_m_p;
    vista_noise2 u_nz(.clk(clk),.rst(rst),.sst_we(h_sst_we),.sst_waddr(h_sst_wa),.sst_wdata(h_sst_wd),
        .aux_addr(nz_aux_addr),.aux_pair(aux_pair),
        .req_valid(nz_req_valid),.req_ready(nz_req_ready),.req_tag(nz_req_tag),
        .req_x(nz_x),.req_z(nz_z),.req_k(nz_k),.req_ox(nz_ox),.req_oz(nz_oz),
        .resp_valid(nz_rv),.resp_tag(nz_rt),.resp_n(nz_n),
        .m_req_valid(nz_mv),.m_req_ready(nz_m_ready),.m_req_a(nz_ma),.m_req_b(nz_mb),
        .m_resp_valid(nz_m_rv),.m_resp_p(nz_m_p));
    // norm
    wire n_req_valid,n_req_ready,n_req_sqrt; wire [1:0] n_req_tag,n_op_tag; wire [35:0] n_req_l2;
    wire signed [17:0] wh_a,wh_b,wh_c; wire n_rv; wire [1:0] n_rt;
    wire signed [15:0] n_qa,n_qb,n_qc; wire [17:0] n_sqrt;
    vista_norm u_n(.clk(clk),.rst(rst),.req_valid(n_req_valid),.req_ready(n_req_ready),.req_tag(n_req_tag),
        .req_sqrt_only(n_req_sqrt),.req_l2(n_req_l2),.op_tag(n_op_tag),
        .op_a(wh_a),.op_b(wh_b),.op_c(wh_c),
        .resp_valid(n_rv),.resp_tag(n_rt),.resp_qa(n_qa),.resp_qb(n_qb),.resp_qc(n_qc),.resp_sqrt(n_sqrt));
    // mul srv: sky client1, water client2
    wire smv,s_ready,smrv; wire signed [17:0] sma,smb; wire signed [35:0] smp;
    wire wmv,w_ready,wmrv; wire signed [17:0] wma,wmb; wire signed [35:0] wmp;
    wire [4:0] ms_rv,ms_rdy; wire [5*36-1:0] ms_rp;
    reg signed [17:0] z = 0;
    vista_mul_srv u_ms(.clk(clk),
        .req_valid({nz_mv,1'b0,wmv,smv,1'b0}),
        .req_ready(ms_rdy),
        .req_a({nz_ma,z,wma,sma,z}), .req_b({nz_mb,z,wmb,smb,z}),
        .resp_valid(ms_rv), .resp_p(ms_rp));
    assign nz_m_ready = ms_rdy[4]; assign nz_m_rv = ms_rv[4]; assign nz_m_p = ms_rp[4*36 +: 36];
    assign smrv=ms_rv[1]; assign smp=ms_rp[1*36 +: 36];
    assign wmrv=ms_rv[2]; assign wmp=ms_rp[2*36 +: 36];
    assign s_ready=ms_rdy[1]; assign w_ready=ms_rdy[2];
    // aux srv: sky port1, water port2
    wire sky_av,sky_ar; wire [9:0] sky_aa; wire wat_av,wat_ar; wire [9:0] wat_aa;
    wire aux_rv; wire [1:0] aux_rp; wire signed [8:0] aux_rd; wire [2:0] aux_rdy;
    vista_aux_srv u_aux(.clk(clk), .req_valid({wat_av,sky_av,1'b0}),
        .req_ready({aux_rdy[2],aux_rdy[1],aux_rdy[0]}),
        .req_addr({wat_aa,sky_aa,10'b0}), .resp_valid(aux_rv), .resp_port(aux_rp), .resp_data(aux_rd));
    assign sky_ar=aux_rdy[1]; assign wat_ar=aux_rdy[2];
    // sky engine (reflection tasks only)
    wire sky_in_ready; wire sky_ref_valid; wire sky_ref_ready; wire [23:0] sky_ref_rgb;
    wire px_valid_s; wire [7:0] px_x_s; wire [6:0] px_y_s; wire [23:0] px_rgb_s;
    // water
    wire w_in_ready; reg in_valid=0; reg [14:0] in_pix=0; reg signed [17:0] in_hx=0,in_hz=0;
    reg [14:0] in_t=0; reg signed [15:0] in_dx=0,in_dy=0,in_dz=0;
    wire w_px_valid; reg px_ready=1; wire [7:0] w_px_x; wire [6:0] w_px_y; wire [23:0] w_px_rgb;
    wire ref_req_valid,ref_req_ready; wire signed [15:0] ref_dx,ref_dy,ref_dz;
    wire ref_valid,ref_ready; wire [23:0] ref_rgb;
    vista_sky u_sky(.clk(clk),.rst(rst),
        .in_valid(ref_req_valid),.in_ready(ref_req_ready),.in_pix(15'd0),.in_is_pix(1'b0),
        .in_dx(ref_dx),.in_dy(ref_dy),.in_dz(ref_dz),
        .env_sun_x(W_SUNX),.env_sun_y(W_SUNY),.env_sun_z(W_SUNZ),
        .env_sun_r(W_SC_R),.env_sun_g(W_SC_G),.env_sun_b(W_SC_B),
        .env_zen_r(W_ZEN_R),.env_zen_g(W_ZEN_G),.env_zen_b(W_ZEN_B),
        .env_hor_r(W_HOR_R),.env_hor_g(W_HOR_G),.env_hor_b(W_HOR_B),
        .env_day(W_DAY),.env_night(W_NIGHT),
        .aux_req_valid(sky_av),.aux_req_ready(sky_ar),.aux_addr(sky_aa),
        .aux_resp_valid(aux_rv),.aux_resp_port(aux_rp),.aux_resp_data(aux_rd),
        .m_req_valid(smv),.m_req_ready(s_ready),.m_req_a(sma),.m_req_b(smb),
        .m_resp_valid(smrv),.m_resp_p(smp),
        .px_valid(px_valid_s),.px_ready(1'b1),.px_x(px_x_s),.px_y(px_y_s),.px_rgb(px_rgb_s),
        .ref_valid(sky_ref_valid),.ref_ready(sky_ref_ready),.ref_rgb(sky_ref_rgb));
    assign ref_valid=sky_ref_valid; assign ref_rgb=sky_ref_rgb; assign sky_ref_ready=ref_ready;
    vista_water u_w(.clk(clk),.rst(rst),.in_valid(in_valid),.in_ready(w_in_ready),.in_pix(in_pix),
        .in_hx(in_hx),.in_hz(in_hz),.in_t(in_t),.in_dx(in_dx),.in_dy(in_dy),.in_dz(in_dz),.frame_no(16'd0),
        .env_sun_x(W_SUNX),.env_sun_y(W_SUNY),.env_sun_z(W_SUNZ),
        .env_sun_r(W_SC_R),.env_sun_g(W_SC_G),.env_sun_b(W_SC_B),
        .env_deep_r(W_DEEP_R),.env_deep_g(W_DEEP_G),.env_deep_b(W_DEEP_B),
        .env_fogc_r(W_FOGC_R),.env_fogc_g(W_FOGC_G),.env_fogc_b(W_FOGC_B),.env_day(W_DAY),
        .ref_req_valid(ref_req_valid),.ref_req_ready(ref_req_ready),
        .ref_dx(ref_dx),.ref_dy(ref_dy),.ref_dz(ref_dz),
        .ref_valid(ref_valid),.ref_ready(ref_ready),.ref_rgb(ref_rgb),
        .m_req_valid(wmv),.m_req_ready(w_ready),.m_req_a(wma),.m_req_b(wmb),
        .m_resp_valid(wmrv),.m_resp_p(wmp),
        .nz_req_valid(nz_req_valid),.nz_req_ready(nz_req_ready),.nz_req_tag(nz_req_tag),
        .nz_x(nz_x),.nz_z(nz_z),.nz_k(nz_k),.nz_ox(nz_ox),.nz_oz(nz_oz),
        .nz_resp_valid(nz_rv),.nz_resp_tag(nz_rt),.nz_resp_n(nz_n),
        .n_req_valid(n_req_valid),.n_req_ready(n_req_ready),.n_req_tag(n_req_tag),.n_req_l2(n_req_l2),
        .n_req_sqrt(n_req_sqrt),.hold_a(wh_a),.hold_b(wh_b),.hold_c(wh_c),
        .n_resp_valid(n_rv),.n_resp_tag(n_rt),.n_resp_qa(n_qa),.n_resp_qb(n_qb),.n_resp_qc(n_qc),.n_resp_sqrt(n_sqrt),
        .aux_req_valid(wat_av),.aux_req_ready(wat_ar),.aux_addr(wat_aa),
        .aux_resp_valid(aux_rv),.aux_resp_port(aux_rp),.aux_resp_data(aux_rd),
        .px_valid(w_px_valid),.px_ready(px_ready),.px_x(w_px_x),.px_y(w_px_y),.px_rgb(w_px_rgb));
    reg [115:0] vec [0:WATER_NP-1];
    reg [23:0] exp [0:WATER_NP-1];
    reg [15:0] pair [0:63];
    integer i,e=0,cyc=0,got=0;
    always @(posedge clk) if(!rst) begin
        cyc=cyc+1;
        if(w_px_valid) begin
            if(w_px_rgb !== exp[got] || w_px_x !== vec[got][113:106] || w_px_y !== vec[got][105:99]) begin
                if(e<20) $display("ERROR water %0d pix=(%0d,%0d) got %06x exp %06x",got,w_px_x,w_px_y,w_px_rgb,exp[got]);
                e=e+1;
            end
            got=got+1;
        end
    end
    initial begin
        $readmemh("sim/water_vecs.mem",vec);
        $readmemh("sim/water_exp.mem",exp);
        $readmemh("sim/val_pair_seed1.mem",pair);
        repeat(4) @(posedge clk); rst<=0; wait(sst_ready===1'b1);
        for(i=0;i<64;i=i+1) begin val_we<=1; val_waddr<=i; val_wdata<=pair[i]; @(posedge clk); end
        val_we<=0; repeat(2) @(posedge clk);
        for(i=0;i<WATER_NP;i=i+1) begin
            @(negedge clk);
            in_pix <= {vec[i][105:99], vec[i][113:106]};
            in_t <= vec[i][98:84];
            in_hx <= vec[i][83:66]; in_hz <= vec[i][65:48];
            in_dx <= vec[i][47:32]; in_dy <= vec[i][31:16]; in_dz <= vec[i][15:0];
            in_valid <= 1;
            @(posedge clk); while(!w_in_ready) @(posedge clk);
            @(negedge clk); in_valid <= 0;
            while(got <= i) @(posedge clk);
            @(posedge clk);
        end
        repeat(5) @(posedge clk);
        $display("WATER n=%0d cyc=%0d cyc/px=%0d errors=%0d",got,cyc,cyc/WATER_NP,e);
        if(e==0 && got==WATER_NP) $display("WATER TEST PASS"); else $display("WATER TEST FAIL");
        $finish;
    end
    initial begin #80000000; $display("WATCHDOG i=%0d got=%0d st=%0d e=%0d",i,got,u_w.st,e); $finish; end
endmodule
