`timescale 1ns/1ps
module tb_land;
`include "sim/land_meta.vh"
    reg clk=0; always #5 clk=~clk; reg rst=1;
    // height
    wire h_req_valid; wire h_req_ready; wire signed [19:0] h_req_x,h_req_z;
    wire h_rsp_valid; wire signed [15:0] h_rsp_h; wire [3:0] h_out_tag; wire h_out_valid;
    wire sst_we; wire [8:0] sst_wa,sst_wd; wire sst_ready;
    reg val_we=0; reg [5:0] val_waddr=0; reg [15:0] val_wdata=0;
    wire [5:0] aux_addr; wire [15:0] aux_pair;
    vista_height #(.TW(4)) u_h(.clk(clk),.rst(rst),
        .in_valid(h_req_valid),.in_x(h_req_x),.in_z(h_req_z),.in_tag(4'd1),
        .out_valid(h_out_valid),.out_h(h_rsp_h),.out_tag(h_out_tag),
        .val_we(val_we),.val_waddr(val_waddr),.val_wdata(val_wdata),.sst_ready(sst_ready),
        .sst_we_o(sst_we),.sst_waddr_o(sst_wa),.sst_wdata_o(sst_wd),
        .aux_addr(aux_addr),.aux_pair(aux_pair));
    assign h_req_ready = 1'b1;
    assign h_rsp_valid = h_out_valid && (h_out_tag == 4'd1);
    // noise
    wire nz_req_valid, nz_req_ready; wire [1:0] nz_req_tag; wire signed [19:0] nz_x,nz_z;
    wire [2:0] nz_k; wire [5:0] nz_ox,nz_oz; wire nz_rv; wire [1:0] nz_rt; wire [7:0] nz_n;
    wire aux_noise_addr; // unused
    reg nz_resp_v=0; // we need two noise engines? only land uses; connect direct
    wire [5:0] nz_aux_addr; wire [15:0] nz_aux_pair;
    // NB: height aux port currently connected to aux_addr below; noise engine shares same port.
    // We route noise's aux_addr into height aux port instead (land doesn't use pair table).
    wire [5:0] h_aux_addr = nz_aux_addr;
    assign aux_addr = nz_aux_addr;
    wire nz_mv; wire signed [17:0] nz_ma, nz_mb; wire nz_m_ready;
    wire nz_m_rv; wire signed [35:0] nz_m_p;
    vista_noise2 u_nz(.clk(clk),.rst(rst),.sst_we(sst_we),.sst_waddr(sst_wa),.sst_wdata(sst_wd),
        .aux_addr(nz_aux_addr),.aux_pair(aux_pair),
        .req_valid(nz_req_valid),.req_ready(nz_req_ready),.req_tag(nz_req_tag),
        .req_x(nz_x),.req_z(nz_z),.req_k(nz_k),.req_ox(nz_ox),.req_oz(nz_oz),
        .resp_valid(nz_rv),.resp_tag(nz_rt),.resp_n(nz_n),
        .m_req_valid(nz_mv),.m_req_ready(nz_m_ready),.m_req_a(nz_ma),.m_req_b(nz_mb),
        .m_resp_valid(nz_m_rv),.m_resp_p(nz_m_p));
    // norm
    wire n_req_valid,n_req_ready,n_req_sqrt; wire [1:0] n_req_tag,n_op_tag; wire [35:0] n_req_l2;
    wire signed [17:0] hold_a,hold_b,hold_c;
    wire n_rv; wire [1:0] n_rt; wire signed [15:0] n_qa,n_qb,n_qc; wire [17:0] n_sqrt;
    vista_norm u_n(.clk(clk),.rst(rst),.req_valid(n_req_valid),.req_ready(n_req_ready),
        .req_tag(n_req_tag),.req_sqrt_only(n_req_sqrt),.req_l2(n_req_l2),
        .op_tag(n_op_tag),.op_a(hold_a),.op_b(hold_b),.op_c(hold_c),
        .resp_valid(n_rv),.resp_tag(n_rt),.resp_qa(n_qa),.resp_qb(n_qb),.resp_qc(n_qc),.resp_sqrt(n_sqrt));
    // mul srv client3
    wire m_req_valid,m_req_ready,m_resp_valid; wire signed [17:0] m_req_a,m_req_b; wire signed [35:0] m_resp_p;
    wire [4:0] ms_rv,ms_rdy; wire [5*36-1:0] ms_rp;
    reg signed [17:0] mzero=0;
    vista_mul_srv u_ms(.clk(clk),.req_valid({nz_mv,m_req_valid,3'b000}),.req_ready(ms_rdy),
        .req_a({nz_ma,m_req_a,mzero,mzero,mzero}),.req_b({nz_mb,m_req_b,mzero,mzero,mzero}),
        .resp_valid(ms_rv),.resp_p(ms_rp));
    assign nz_m_ready=ms_rdy[4]; assign nz_m_rv=ms_rv[4]; assign nz_m_p=ms_rp[4*36 +: 36];
    assign m_req_ready=ms_rdy[3]; assign m_resp_valid=ms_rv[3]; assign m_resp_p=ms_rp[3*36 +: 36];
    // aux srv
    wire aux_req_valid,aux_req_ready; wire [9:0] aux_laddr; wire aux_resp_valid; wire [1:0] aux_resp_port;
    wire signed [8:0] aux_resp_data; wire [2:0] aux_ready;
    reg [29:0] aux_addrs = 0;
    vista_aux_srv u_aux(.clk(clk),.req_valid({2'b00,aux_req_valid}),.req_ready({aux_rdy2,aux_rdy1,aux_req_ready}),
        .req_addr({20'b0,aux_laddr}),.resp_valid(aux_resp_valid),.resp_port(aux_resp_port),.resp_data(aux_resp_data));
    // land
    wire in_ready; reg in_valid=0; reg [14:0] in_pix=0; reg signed [17:0] in_hx=0,in_hy=0,in_hz=0; reg [14:0] in_t=0;
    wire px_valid; reg px_ready=1; wire [7:0] px_x; wire [6:0] px_y; wire [23:0] px_rgb;
    vista_land u_l(.clk(clk),.rst(rst),.in_valid(in_valid),.in_ready(in_ready),.in_pix(in_pix),
        .in_hx(in_hx),.in_hy(in_hy),.in_hz(in_hz),.in_t(in_t),
        .env_sun_x(L_SUNX),.env_sun_y(L_SUNY),.env_sun_z(L_SUNZ),
        .env_amb_r(L_AMB_R),.env_amb_g(L_AMB_G),.env_amb_b(L_AMB_B),
        .env_sunterm_r(L_SUNTERM_R),.env_sunterm_g(L_SUNTERM_G),.env_sunterm_b(L_SUNTERM_B),
        .env_fogc_r(L_FOGC_R),.env_fogc_g(L_FOGC_G),.env_fogc_b(L_FOGC_B),
        .env_zen_r(L_ZEN_R),.env_zen_g(L_ZEN_G),.env_zen_b(L_ZEN_B),.env_day(L_DAY),
        .h_req_valid(h_req_valid),.h_req_ready(h_req_ready),.h_req_x(h_req_x),.h_req_z(h_req_z),
        .h_rsp_valid(h_rsp_valid),.h_rsp_h(h_rsp_h),
        .n_req_valid(n_req_valid),.n_req_ready(n_req_ready),.n_req_tag(n_req_tag),.n_req_l2(n_req_l2),
        .n_req_sqrt(n_req_sqrt),.hold_a(hold_a),.hold_b(hold_b),.hold_c(hold_c),
        .n_resp_valid(n_rv),.n_resp_tag(n_rt),.n_resp_qa(n_qa),.n_resp_qb(n_qb),.n_resp_qc(n_qc),.n_resp_sqrt(n_sqrt),
        .m_req_valid(m_req_valid),.m_req_ready(m_req_ready),.m_req_a(m_req_a),.m_req_b(m_req_b),
        .m_resp_valid(m_resp_valid),.m_resp_p(m_resp_p),
        .nz_req_valid(nz_req_valid),.nz_req_ready(nz_req_ready),.nz_req_tag(nz_req_tag),
        .nz_x(nz_x),.nz_z(nz_z),.nz_k(nz_k),.nz_ox(nz_ox),.nz_oz(nz_oz),
        .nz_resp_valid(nz_rv),.nz_resp_tag(nz_rt),.nz_resp_n(nz_n),
        .aux_req_valid(aux_req_valid),.aux_req_ready(aux_req_ready),.aux_addr(aux_laddr),
        .aux_resp_valid(aux_resp_valid),.aux_resp_port(aux_resp_port),.aux_resp_data(aux_resp_data),
        .sst_we(sst_we),.sst_waddr(sst_wa),.sst_wdata(sst_wd),
        .px_valid(px_valid),.px_ready(px_ready),.px_x(px_x),.px_y(px_y),.px_rgb(px_rgb));
    reg [87:0] vec [0:LAND_NP-1];
    reg [23:0] exp [0:LAND_NP-1];
    reg [15:0] pair [0:63];
    integer i,e=0,cyc=0,got=0;
    always @(posedge clk) if(!rst) begin
        cyc=cyc+1;
        if(px_valid) begin
            if(px_rgb !== exp[got] || px_x !== vec[got][84:77] || px_y !== vec[got][76:70]) begin
                if(e<20) $display("ERROR land %0d pix=(%0d,%0d) got %06x exp %06x",got,px_x,px_y,px_rgb,exp[got]);
                e=e+1;
            end
            got=got+1;
        end
    end
    initial begin
        $readmemh("sim/land_vecs.mem",vec);
        $readmemh("sim/land_exp.mem",exp);
        $readmemh("sim/val_pair_seed1.mem",pair);
        repeat(4) @(posedge clk); rst<=0;
        wait(sst_ready===1'b1);
        for(i=0;i<64;i=i+1) begin val_we<=1; val_waddr<=i; val_wdata<=pair[i]; @(posedge clk); end
        val_we<=0; repeat(2) @(posedge clk);
        for(i=0;i<LAND_NP;i=i+1) begin
            @(negedge clk);
            in_pix <= {vec[i][76:70], vec[i][84:77]};
            in_t <= vec[i][69:55];
            in_hx <= vec[i][54:37]; in_hy <= vec[i][36:19]; in_hz <= vec[i][17:0];
            in_valid <= 1;
            @(posedge clk); while(!in_ready) @(posedge clk);
            @(negedge clk); in_valid <= 0;
            while(got <= i) @(posedge clk);
            @(posedge clk);
        end
        repeat(5) @(posedge clk);
        $display("LAND n=%0d cyc=%0d cyc/px=%0d errors=%0d",got,cyc,cyc/LAND_NP,e);
        if(e==0 && got==LAND_NP) $display("LAND TEST PASS"); else $display("LAND TEST FAIL");
        $finish;
    end
    initial begin #60000000; $display("WATCHDOG i=%0d got=%0d st=%0d e=%0d",i,got,u_l.st,e); $finish; end
endmodule
