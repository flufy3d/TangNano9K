`timescale 1ns/1ps
module tb_frame_march;
`include "sim/ray_meta.vh"
    reg clk=0; always #5 clk=~clk; reg rst=1, start=0;
    wire done_r;
    wire n_req_valid,n_req_ready,n_req_sqrt; wire [1:0] n_req_tag; wire signed [17:0] n_req_a,n_req_b,n_req_c;
    wire n_rv; wire [1:0] n_rt; wire signed [15:0] n_qa,n_qb,n_qc; wire [17:0] n_sqrt;
    vista_norm u_n(.clk(clk),.rst(rst),.req_valid(n_req_valid),.req_ready(n_req_ready),.req_tag(n_req_tag),
        .req_sqrt_only(n_req_sqrt),.req_a(n_req_a),.req_b(n_req_b),.req_c(n_req_c),.req_rad(18'd0),
        .resp_valid(n_rv),.resp_tag(n_rt),.resp_qa(n_qa),.resp_qb(n_qb),.resp_qc(n_qc),.resp_sqrt(n_sqrt));
    wire ray_valid; wire signed [15:0] ray_dx,ray_dy,ray_dz; wire [14:0] ray_pix;
    wire m_ray_ready;
    vista_raygen u_rg(.clk(clk),.rst(rst),.start(start),.done(done_r),
        .f_x(FX),.f_y(FY),.f_z(FZ),.r_x(RX),.r_y(RY),.r_z(RZ),.u_x(UX),.u_y(UY),.u_z(UZ),
        .n_req_valid(n_req_valid),.n_req_ready(n_req_ready),.n_req_tag(n_req_tag),
        .n_req_a(n_req_a),.n_req_b(n_req_b),.n_req_c(n_req_c),.n_req_sqrt(n_req_sqrt),
        .n_resp_valid(n_rv),.n_resp_tag(n_rt),.n_resp_qa(n_qa),.n_resp_qb(n_qb),.n_resp_qc(n_qc),
        .ray_valid(ray_valid),.ray_ready(m_ray_ready),.ray_dx(ray_dx),.ray_dy(ray_dy),.ray_dz(ray_dz),.ray_pix(ray_pix));
    // height
    wire sst_we; wire [8:0] sst_wa,sst_wd; wire sst_ready;
    reg val_we=0; reg [5:0] val_waddr=0; reg [15:0] val_wdata=0;
    wire h_req_valid; wire signed [19:0] h_req_x,h_req_z; wire h_rsp_valid; wire signed [15:0] h_rsp_h;
    vista_height #(.TW(4)) u_h(.clk(clk),.rst(rst),.in_valid(h_req_valid),.in_x(h_req_x),.in_z(h_req_z),.in_tag(4'd0),
        .out_valid(h_rsp_valid),.out_h(h_rsp_h),.out_tag(),.val_we(val_we),.val_waddr(val_waddr),.val_wdata(val_wdata),
        .sst_ready(sst_ready),.sst_we_o(sst_we),.sst_waddr_o(sst_wa),.sst_wdata_o(sst_wd),.aux_addr(6'd0),.aux_pair());
    wire res_valid,res_hit,res_water; wire [14:0] res_t,res_pix; wire signed [17:0] res_px,res_py,res_pz; wire signed [15:0] res_dx,res_dy,res_dz;
    vista_march u_m(.clk(clk),.rst(rst),.h_req_valid(h_req_valid),.h_req_x(h_req_x),.h_req_z(h_req_z),
        .h_rsp_valid(h_rsp_valid),.h_rsp_h(h_rsp_h),.cam_x(R_CAMX),.cam_y(R_CAMY),.cam_z(R_CAMZ),
        .ray_valid(ray_valid),.ray_ready(m_ray_ready),.ray_dx(ray_dx),.ray_dy(ray_dy),.ray_dz(ray_dz),.ray_pix(ray_pix),
        .res_valid(res_valid),.res_ready(1'b1),.res_hit(res_hit),.res_water(res_water),.res_t(res_t),
        .res_px(res_px),.res_py(res_py),.res_pz(res_pz),.res_pix(res_pix),
        .res_dx(res_dx),.res_dy(res_dy),.res_dz(res_dz));
    localparam NP=24000;
    reg [71:0] exp[0:NP-1];
    reg [71:0] got[0:NP-1];
    reg seen[0:NP-1];
    reg [15:0] pair[0:63];
    integer i,recv=0,errors=0,cyc=0,last_cyc=0;
    always @(posedge clk) if(!rst) begin
        cyc=cyc+1;
        if(res_valid) begin
            if(res_pix[14:8]>=120 || res_pix[7:0]>=200) begin $display("ERROR res_pix %0d",res_pix); errors=errors+1; end
            else begin : idxblk
                integer li; li = res_pix[14:8]*200 + res_pix[7:0];
                if(seen[li]) begin $display("ERROR dup %0d",li); errors=errors+1; end
                seen[li]=1'b1;
                got[li]={1'b0,res_hit,res_water,res_t,res_px,res_py,res_pz};
                recv=recv+1; last_cyc=cyc;
            end
        end
    end
    initial begin
        $readmemh("sim/frame_march_seed1.mem",exp);
        $readmemh("sim/val_pair_seed1.mem",pair);
        for(i=0;i<NP;i=i+1) begin seen[i]=0; got[i]=0; end
        repeat(4) @(posedge clk); rst<=0;
        wait(sst_ready===1'b1);
        for(i=0;i<64;i=i+1) begin val_we<=1; val_waddr<=i; val_wdata<=pair[i]; @(posedge clk); end
        val_we<=0; repeat(2) @(posedge clk);
        start<=1; @(posedge clk); start<=0;
        wait(recv==NP); repeat(20) @(posedge clk);
        for(i=0;i<NP;i=i+1) begin
            if(got[i]!==exp[i]) begin
                if(errors<10) $display("ERROR pix%0d got %018x exp %018x",i,got[i],exp[i]);
                errors=errors+1;
            end
        end
        $display("FRAME MARCH recv=%0d last_cyc=%0d errors=%0d",recv,last_cyc,errors);
        if(errors==0) $display("FRAME MARCH TEST PASS"); else $display("FRAME MARCH TEST FAIL");
        $finish;
    end
    initial begin #30000000; $display("WATCHDOG recv=%0d cyc=%0d",recv,cyc); $finish; end
endmodule
