`timescale 1ns/1ps
module tb_sky;
    reg clk=0; always #5 clk=~clk; reg rst=1;
    reg in_valid=0; wire in_ready; reg [14:0] in_pix=0;
    reg signed [15:0] dx=0,dy=0,dz=0;
    localparam signed [15:0] SUNX=-18237, SUNY=7927, SUNZ=26045;
    localparam [7:0] SCR=255, SCG=211, SCB=174;
    localparam [7:0] ZR=41,ZG=97,ZB=184, HR=230,HG=161,HB=113;
    wire m_req_valid, m_req_ready, m_resp_valid; wire signed [17:0] m_req_a, m_req_b; wire signed [35:0] m_resp_p;
    wire [4:0] ms_rv; wire [5*36-1:0] ms_rp; wire ms_rdy0, ms_rdy2, ms_rdy3, ms_rdy4;
    reg signed [17:0] m_zero = 0;
    vista_mul_srv u_ms(.clk(clk), .req_valid({3'b000, m_req_valid, 1'b0}),
        .req_ready({ms_rdy4, ms_rdy3, ms_rdy2, m_req_ready, ms_rdy0}),
        .req_a({m_zero,m_zero,m_zero,m_req_a,m_zero}),
        .req_b({m_zero,m_zero,m_zero,m_req_b,m_zero}),
        .resp_valid(ms_rv), .resp_p(ms_rp));
    assign m_resp_valid = ms_rv[1]; assign m_resp_p = ms_rp[1*36 +: 36];
    wire aux_req_valid, aux_req_ready; wire [9:0] aux_addr;
    wire aux_resp_valid; wire [1:0] aux_resp_port; wire signed [8:0] aux_resp_data;
    wire px_valid; reg px_ready=1; wire [7:0] px_x; wire [6:0] px_y; wire [23:0] px_rgb;
    vista_sky u(.clk(clk),.rst(rst),.in_valid(in_valid),.in_ready(in_ready),.in_pix(in_pix),.in_is_pix(1'b1),
        .in_dx(dx),.in_dy(dy),.in_dz(dz),
        .env_sun_x(SUNX),.env_sun_y(SUNY),.env_sun_z(SUNZ),
        .env_sun_r(SCR),.env_sun_g(SCG),.env_sun_b(SCB),
        .env_zen_r(ZR),.env_zen_g(ZG),.env_zen_b(ZB),
        .env_hor_r(HR),.env_hor_g(HG),.env_hor_b(HB),
        .env_day(9'd256),.env_night(9'd0),
        .aux_req_valid(aux_req_valid),.aux_req_ready(aux_req_ready),.aux_addr(aux_addr),
        .aux_resp_valid(aux_resp_valid),.aux_resp_port(aux_resp_port),.aux_resp_data(aux_resp_data),
        .m_req_valid(m_req_valid),.m_req_ready(m_req_ready),.m_req_a(m_req_a),.m_req_b(m_req_b),
        .m_resp_valid(m_resp_valid),.m_resp_p(m_resp_p),
        .px_valid(px_valid),.px_ready(px_ready),.px_x(px_x),.px_y(px_y),.px_rgb(px_rgb),.ref_valid(),.ref_ready(1'b1),.ref_rgb());
    // simple 1-cycle aux ROM service (port 1)
    assign aux_req_ready = 1'b1;
    wire signed [8:0] rom_q;
    vista_rom_aux u_rom(.clk(clk), .addr(aux_req_valid ? aux_addr : 10'd0), .q(rom_q));
    reg rv=0;
    always @(posedge clk) rv<=aux_req_valid;
    assign aux_resp_valid=rv; assign aux_resp_port=2'd1; assign aux_resp_data=rom_q;
    localparam NN=2200;
    reg [71:0] vec[0:NN-1];
    integer i,e=0,cyc=0;
    always @(posedge clk) cyc=cyc+1;
    initial begin
        $readmemh("sim/sky_vecs.mem",vec);
        repeat(4) @(posedge clk); rst<=0; repeat(2) @(posedge clk);
        for(i=0;i<NN;i=i+1) begin
            @(negedge clk);
            dx<=vec[i][71:56]; dy<=vec[i][55:40]; dz<=vec[i][39:24];
            in_pix<=((i%200) | (((i/200)%120)<<8)); in_valid<=1;
            @(posedge clk); while(!in_ready) @(posedge clk);
            @(negedge clk); in_valid<=0;
            while(!px_valid) @(posedge clk);
            if(px_rgb !== vec[i][23:0] || px_x !== (i%200) || px_y !== ((i/200)%120)) begin
                if(e<12) $display("ERROR sky %0d dir %0d,%0d,%0d got %06x exp %06x",i,$signed(vec[i][71:56]),$signed(vec[i][55:40]),$signed(vec[i][39:24]),px_rgb,vec[i][23:0]);
                e=e+1;
            end
            @(posedge clk);
        end
        $display("SKY cyc=%0d cyc/px=%0d errors=%0d",cyc,cyc/NN,e);
        if(e==0) $display("SKY TEST PASS"); else $display("SKY TEST FAIL");
        $finish;
    end
    initial begin #20000000; $display("WATCHDOG i=%0d st=%0d",i,u.st); $finish; end
endmodule
