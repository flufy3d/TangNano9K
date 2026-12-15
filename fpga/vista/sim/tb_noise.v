`timescale 1ns/1ps
module tb_noise;
    reg clk=0; always #5 clk=~clk;
    reg rst=1;
    wire sst_we; wire [8:0] sst_waddr, sst_wdata; wire sst_ready;
    wire [5:0] aux_addr; wire [15:0] aux_pair;
    reg val_we=0; reg [5:0] val_waddr=0; reg [15:0] val_wdata=0;
    vista_height #(.TW(4)) u_h(
        .clk(clk), .rst(rst), .in_valid(1'b0), .in_x(20'sd0), .in_z(20'sd0), .in_tag(4'd0),
        .out_valid(), .out_h(), .out_tag(),
        .val_we(val_we), .val_waddr(val_waddr), .val_wdata(val_wdata), .sst_ready(sst_ready),
        .sst_we_o(sst_we), .sst_waddr_o(sst_waddr), .sst_wdata_o(sst_wdata),
        .aux_addr(aux_addr), .aux_pair(aux_pair)
    );
    reg req_valid=0; wire req_ready; reg [1:0] req_tag=0;
    reg signed [19:0] req_x=0, req_z=0; reg [2:0] req_k=0; reg [5:0] req_ox=0, req_oz=0;
    wire resp_valid; wire [1:0] resp_tag; wire [7:0] resp_n;
    wire nz_mv; wire signed [17:0] nz_ma, nz_mb;
    reg  nz_rv = 0; reg signed [35:0] nz_p = 0;
    always @(posedge clk) begin
        nz_rv <= nz_mv;
        if (nz_mv) nz_p <= nz_ma * nz_mb;
    end
    vista_noise2 u_n(
        .clk(clk), .rst(rst), .sst_we(sst_we), .sst_waddr(sst_waddr), .sst_wdata(sst_wdata),
        .aux_addr(aux_addr), .aux_pair(aux_pair),
        .req_valid(req_valid), .req_ready(req_ready), .req_tag(req_tag),
        .req_x(req_x), .req_z(req_z), .req_k(req_k), .req_ox(req_ox), .req_oz(req_oz),
        .resp_valid(resp_valid), .resp_tag(resp_tag), .resp_n(resp_n),
        .m_req_valid(nz_mv), .m_req_ready(1'b1), .m_req_a(nz_ma), .m_req_b(nz_mb),
        .m_resp_valid(nz_rv), .m_resp_p(nz_p)
    );
    localparam NN=3000;
    reg [63:0] vec [0:NN-1];
    reg [15:0] pair [0:63];
    integer i, errors=0;
    initial begin
        $readmemh("sim/noise_vecs.mem", vec);
        $readmemh("sim/val_pair_seed1.mem", pair);
        repeat(4) @(posedge clk); rst<=0;
        wait(sst_ready===1'b1);
        for(i=0;i<64;i=i+1) begin val_we<=1; val_waddr<=i; val_wdata<=pair[i]; @(posedge clk); end
        val_we<=0; repeat(2) @(posedge clk);
        for(i=0;i<NN;i=i+1) begin
            @(negedge clk);
            req_x <= vec[i][62:43]; req_z <= vec[i][42:23]; req_k <= vec[i][22:20];
            req_ox <= vec[i][19:14]; req_oz <= vec[i][13:8]; req_tag <= i[1:0]; req_valid <= 1;
            @(posedge clk); while(!req_ready) @(posedge clk);
            @(negedge clk); req_valid <= 0;
            while(!resp_valid) @(posedge clk);
            if (resp_tag !== i[1:0] || resp_n !== vec[i][7:0]) begin
                if(errors<15) $display("ERROR noise %0d x=%0d z=%0d k=%0d ox=%0d oz=%0d got %0d exp %0d",
                    i, $signed(vec[i][62:43]), $signed(vec[i][42:23]), vec[i][22:20], vec[i][19:14], vec[i][13:8], resp_n, vec[i][7:0]);
                errors=errors+1;
            end
            @(posedge clk);
        end
        if(errors==0) $display("NOISE TEST PASS"); else $display("NOISE TEST FAIL errors=%0d",errors);
        $finish;
    end
endmodule
