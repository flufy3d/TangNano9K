`timescale 1ns/1ps
module tb_skyfull;
`include "sim/skyfull_meta.vh"
    reg clk=0; always #5 clk=~clk; reg rst=1;
    wire h_sst_we; wire [8:0] h_sst_wa,h_sst_wd; wire sst_ready;
    wire [5:0] nz_aux_addr; wire [15:0] aux_pair;
    reg val_we=0; reg [5:0] val_waddr=0; reg [15:0] val_wdata=0;
    vista_height #(.TW(4)) u_h(.clk(clk),.rst(rst),.in_valid(1'b0),.in_x(20'sd0),.in_z(20'sd0),.in_tag(4'd0),
        .out_valid(),.out_h(),.out_tag(),.val_we(val_we),.val_waddr(val_waddr),.val_wdata(val_wdata),
        .sst_ready(sst_ready),.sst_we_o(h_sst_we),.sst_waddr_o(h_sst_wa),.sst_wdata_o(h_sst_wd),
        .aux_addr(nz_aux_addr),.aux_pair(aux_pair));
    wire nz_req_valid,nz_req_ready; wire [1:0] nz_req_tag; wire signed [19:0] nz_x,nz_z;
    wire [2:0] nz_k; wire [5:0] nz_ox,nz_oz; wire nz_rv; wire [1:0] nz_rt; wire [7:0] nz_n;
    wire nz_mv; wire signed [17:0] nz_ma,nz_mb; wire nz_m_ready,nz_m_rv; wire signed [35:0] nz_m_p;
    vista_noise2 u_nz(.clk(clk),.rst(rst),.sst_we(h_sst_we),.sst_waddr(h_sst_wa),.sst_wdata(h_sst_wd),
        .aux_addr(nz_aux_addr),.aux_pair(aux_pair),
        .req_valid(nz_req_valid),.req_ready(nz_req_ready),.req_tag(nz_req_tag),
        .req_x(nz_x),.req_z(nz_z),.req_k(nz_k),.req_ox(nz_ox),.req_oz(nz_oz),
        .resp_valid(nz_rv),.resp_tag(nz_rt),.resp_n(nz_n),
        .m_req_valid(nz_mv),.m_req_ready(nz_m_ready),.m_req_a(nz_ma),.m_req_b(nz_mb),
        .m_resp_valid(nz_m_rv),.m_resp_p(nz_m_p));
    wire mv,m_ready,mrv; wire signed [17:0] ma,mb; wire signed [35:0] mp;
    wire [4:0] ms_rv,ms_rdy; wire [5*36-1:0] ms_rp;
    reg signed [17:0] z18=0;
    vista_mul_srv u_ms(.clk(clk),.req_valid({nz_mv,1'b0,1'b0,mv,1'b0}),.req_ready(ms_rdy),
        .req_a({nz_ma,z18,z18,ma,z18}),.req_b({nz_mb,z18,z18,mb,z18}),
        .resp_valid(ms_rv),.resp_p(ms_rp));
    assign m_ready=ms_rdy[1]; assign mrv=ms_rv[1]; assign mp=ms_rp[1*36 +: 36];
    assign nz_m_ready=ms_rdy[4]; assign nz_m_rv=ms_rv[4]; assign nz_m_p=ms_rp[4*36 +: 36];
    wire aux_req_valid,aux_req_ready; wire [2:0] aux_ready; wire [9:0] aux_addr;
    wire aux_resp_valid; wire [1:0] aux_resp_port; wire signed [8:0] aux_resp_data;
    assign aux_req_ready = aux_ready[1];
    vista_aux_srv u_aux(.clk(clk),.req_valid({1'b0,aux_req_valid,1'b0}),.req_ready(aux_ready),
        .req_addr({10'b0,aux_addr,10'b0}),.resp_valid(aux_resp_valid),.resp_port(aux_resp_port),.resp_data(aux_resp_data));

    wire in_ready; reg in_valid=0; reg [14:0] in_pix=0; reg in_is_pix=1;
    reg signed [15:0] ux=0,uy=0,uz=0; reg [15:0] frame=0; reg [1:0] cfg=0;
    reg signed [15:0] env_sun_x=0,env_sun_y=0,env_sun_z=0;
    reg [7:0] env_sun_r=0,env_sun_g=0,env_sun_b=0, env_zen_r=0,env_zen_g=0,env_zen_b=0, env_hor_r=0,env_hor_g=0,env_hor_b=0;
    reg [8:0] env_day=0, env_night=0;
    wire px_valid; wire [7:0] px_x; wire [6:0] px_y; wire [23:0] px_rgb;
    wire ref_valid; wire [23:0] ref_rgb;
    assign px_ready=1'b1;
    assign ref_ready=1'b1;
    vista_sky_full u_dut(.clk(clk),.rst(rst),.in_valid(in_valid),.in_ready(in_ready),
        .in_pix(in_pix),.in_is_pix(in_is_pix),.in_dx(ux),.in_dy(uy),.in_dz(uz),.in_frame(frame),
        .env_sun_x(env_sun_x),.env_sun_y(env_sun_y),.env_sun_z(env_sun_z),
        .env_sun_r(env_sun_r),.env_sun_g(env_sun_g),.env_sun_b(env_sun_b),
        .env_zen_r(env_zen_r),.env_zen_g(env_zen_g),.env_zen_b(env_zen_b),
        .env_hor_r(env_hor_r),.env_hor_g(env_hor_g),.env_hor_b(env_hor_b),
        .env_day(env_day),.env_night(env_night),
        .val_we(val_we),.val_waddr(val_waddr),.val_wdata(val_wdata),
        .m_req_valid(mv),.m_req_ready(m_ready),.m_req_a(ma),.m_req_b(mb),.m_resp_valid(mrv),.m_resp_p(mp),
        .aux_req_valid(aux_req_valid),.aux_req_ready(aux_req_ready),.aux_addr(aux_addr),
        .aux_resp_valid(aux_resp_valid),.aux_resp_port(aux_resp_port),.aux_resp_data(aux_resp_data),
        .nz_req_valid(nz_req_valid),.nz_req_ready(nz_req_ready),.nz_req_tag(nz_req_tag),
        .nz_x(nz_x),.nz_z(nz_z),.nz_k(nz_k),.nz_ox(nz_ox),.nz_oz(nz_oz),
        .nz_resp_valid(nz_rv),.nz_resp_tag(nz_rt),.nz_resp_n(nz_n),
        .px_valid(px_valid),.px_ready(px_ready),.px_x(px_x),.px_y(px_y),.px_rgb(px_rgb),
        .ref_valid(ref_valid),.ref_ready(ref_ready),.ref_rgb(ref_rgb));
    reg [95:0] vec[0:SKYFULL_NN-1];
    reg [15:0] pair[0:63];
    integer i,e=0,cyc=0,got=0,j;
    always @(posedge clk) if(!rst) begin
        cyc=cyc+1;
        if(px_valid) begin
            if(px_rgb !== vec[got][29:6]) begin
                if(e<15) $display("ERR sf %0d cfg=%0d fr=%0d dir=%0d,%0d,%0d got=%06x exp=%06x",got,vec[got][95:94],vec[got][93:78],$signed(vec[got][77:62]),$signed(vec[got][61:46]),$signed(vec[got][45:30]),px_rgb,vec[got][29:6]);
                e=e+1;
            end
            got=got+1;
        end
    end
    task set_env; input [1:0] c; input [15:0] fr; begin
        case(c)
        0: begin env_sun_x=CF0_SUNX;env_sun_y=CF0_SUNY;env_sun_z=CF0_SUNZ;env_sun_r=CF0_SC_R;env_sun_g=CF0_SC_G;env_sun_b=CF0_SC_B;env_hor_r=CF0_HOR_R;env_hor_g=CF0_HOR_G;env_hor_b=CF0_HOR_B;env_zen_r=CF0_ZEN_R;env_zen_g=CF0_ZEN_G;env_zen_b=CF0_ZEN_B;env_day=CF0_DAY;env_night=CF0_NIGHT; end
        1: begin env_sun_x=CF1_SUNX;env_sun_y=CF1_SUNY;env_sun_z=CF1_SUNZ;env_sun_r=CF1_SC_R;env_sun_g=CF1_SC_G;env_sun_b=CF1_SC_B;env_hor_r=CF1_HOR_R;env_hor_g=CF1_HOR_G;env_hor_b=CF1_HOR_B;env_zen_r=CF1_ZEN_R;env_zen_g=CF1_ZEN_G;env_zen_b=CF1_ZEN_B;env_day=CF1_DAY;env_night=CF1_NIGHT; end
        2: begin env_sun_x=CF2_SUNX;env_sun_y=CF2_SUNY;env_sun_z=CF2_SUNZ;env_sun_r=CF2_SC_R;env_sun_g=CF2_SC_G;env_sun_b=CF2_SC_B;env_hor_r=CF2_HOR_R;env_hor_g=CF2_HOR_G;env_hor_b=CF2_HOR_B;env_zen_r=CF2_ZEN_R;env_zen_g=CF2_ZEN_G;env_zen_b=CF2_ZEN_B;env_day=CF2_DAY;env_night=CF2_NIGHT; end
        default: begin env_sun_x=CF3_SUNX;env_sun_y=CF3_SUNY;env_sun_z=CF3_SUNZ;env_sun_r=CF3_SC_R;env_sun_g=CF3_SC_G;env_sun_b=CF3_SC_B;env_hor_r=CF3_HOR_R;env_hor_g=CF3_HOR_G;env_hor_b=CF3_HOR_B;env_zen_r=CF3_ZEN_R;env_zen_g=CF3_ZEN_G;env_zen_b=CF3_ZEN_B;env_day=CF3_DAY;env_night=CF3_NIGHT; end
        endcase
        frame = fr;
    end endtask
    initial begin
        $readmemh("sim/skyfull_vecs.mem",vec);
        $readmemh("sim/val_pair_seed1.mem",pair);
        repeat(4) @(posedge clk); rst<=0; wait(sst_ready===1'b1);
        for(j=0;j<64;j=j+1) begin val_we<=1; val_waddr<=j; val_wdata<=pair[j]; @(posedge clk); end
        val_we<=0; repeat(2) @(posedge clk);
        for(i=0;i<SKYFULL_NN;i=i+1) begin
            @(negedge clk);
            cfg<=vec[i][95:94];
            set_env(vec[i][95:94], vec[i][93:78]);
            ux<=vec[i][77:62]; uy<=vec[i][61:46]; uz<=vec[i][45:30];
            in_pix<=15'd0; in_is_pix<=1'b1;
            in_valid<=1;
            @(posedge clk); while(!in_ready) @(posedge clk);
            @(negedge clk); in_valid<=0;
            while(got<=i) @(posedge clk);
        end
        repeat(5) @(posedge clk);
        $display("SKYFULL n=%0d cyc=%0d cyc/px=%0d errors=%0d",got,cyc,cyc/SKYFULL_NN,e);
        if(e==0 && got==SKYFULL_NN) $display("SKYFULL TEST PASS"); else $display("SKYFULL TEST FAIL");
        $finish;
    end
    initial begin #2000000000; $display("WATCHDOG i=%0d got=%0d e=%0d",i,got,e); $finish; end
endmodule
