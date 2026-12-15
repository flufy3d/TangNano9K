// Shared result queues for the three shading engines (Step 3c).
// One 512 x 144 dual-port block-RAM image (4 BSRAM blocks) partitioned into:
//   land  128 entries at 0..127
//   water 192 entries at 128..319
//   sky   192 entries at 320..511
//   all use the common record layout defined below.
// Push accepts one completed primary-march result per clock; pop grants at most one
// engine read per clock round-robin.  Data appears one cycle after a grant with a
// per-class valid pulse.
module vista_result_q (
    input  wire               clk,
    input  wire               rst,
    input  wire               clear,
    input  wire               push_valid,
    output wire               push_ready,
    input  wire               push_hit,
    input  wire               push_water,
    input  wire [14:0]        push_pix,
    input  wire [14:0]        push_t,
    input  wire signed [17:0] push_px, push_py, push_pz,
    input  wire signed [15:0] push_dx, push_dy, push_dz,
    input  wire               land_req,
    output wire               land_grant,
    output wire               land_valid,
    input  wire               water_req,
    output wire               water_grant,
    output wire               water_valid,
    input  wire               sky_req,
    output wire               sky_grant,
    output wire               sky_valid,
    output wire [143:0]       q_data
);
    reg [143:0] qmem [0:511] /* synthesis syn_ramstyle = "block_ram" */;
    reg [143:0] rq;

    reg [6:0] l_wr = 0, l_rd = 0;
    reg [7:0] l_cnt = 0;
    reg [7:0] w_wr = 0, w_rd = 0, w_cnt = 0;
    reg [7:0] s_wr = 0, s_rd = 0, s_cnt = 0;
    wire l_full = (l_cnt == 8'd128);
    wire w_full = (w_cnt == 8'd192);
    wire s_full = (s_cnt == 8'd192);

    wire push_l = push_valid && push_hit && !push_water;
    wire push_w = push_valid && push_hit && push_water;
    wire push_s = push_valid && !push_hit;
    assign push_ready = push_s ? !s_full : (push_w ? !w_full : !l_full);
    wire take = push_valid && push_ready;

    // common 144-bit record layout: pad, dz[16], dy[16], dx[16], pz[18], py[18], px[18],
    // t[15], pix[15]
    wire [143:0] push_word = {12'b0, push_dz, push_dy, push_dx, push_pz, push_py,
                              push_px, push_t, push_pix};

    wire [8:0] waddr = push_s ? (9'd320 + {1'b0, s_wr}) :
                       push_w ? (9'd128 + {1'b0, w_wr}) :
                                {2'b0, l_wr};
    wire we = take;

    // round-robin pop grant
    reg [1:0] rr = 0;
    wire rl = land_req && (l_cnt != 0);
    wire rw = water_req && (w_cnt != 0);
    wire rs = sky_req && (s_cnt != 0);
    reg gl, gw, gs;
    always @(*) begin
        gl = 0; gw = 0; gs = 0;
        if (rr == 2'd0) begin
            if (rl) gl = 1; else if (rw) gw = 1; else if (rs) gs = 1;
        end else if (rr == 2'd1) begin
            if (rw) gw = 1; else if (rs) gs = 1; else if (rl) gl = 1;
        end else begin
            if (rs) gs = 1; else if (rl) gl = 1; else if (rw) gw = 1;
        end
    end
    assign land_grant = gl; assign water_grant = gw; assign sky_grant = gs;
    wire re = gl | gw | gs;
    wire [8:0] raddr = gs ? (9'd320 + {1'b0, s_rd}) :
                       gw ? (9'd128 + {1'b0, w_rd}) :
                            {2'b0, l_rd};

    reg rd_v = 0, rd_l = 0, rd_w = 0, rd_s = 0;
    assign land_valid = rd_v && rd_l;
    assign water_valid = rd_v && rd_w;
    assign sky_valid = rd_v && rd_s;
    assign q_data = rq;

    always @(posedge clk) begin
        if (we) qmem[waddr] <= push_word;
        if (re) rq <= qmem[raddr];
    end

    always @(posedge clk) begin
        if (rst || clear) begin
            l_wr <= 0; l_rd <= 0; l_cnt <= 0;
            w_wr <= 0; w_rd <= 0; w_cnt <= 0;
            s_wr <= 0; s_rd <= 0; s_cnt <= 0;
            rr <= 0; rd_v <= 0; rd_l <= 0; rd_w <= 0; rd_s <= 0;
        end else begin
            rd_v <= re; rd_l <= gl; rd_w <= gw; rd_s <= gs;
            if (gl) rr <= 2'd1; else if (gw) rr <= 2'd2; else if (gs) rr <= 2'd0;
            // land
            if (take && push_l) l_wr <= (l_wr == 7'd127) ? 7'd0 : (l_wr + 7'd1);
            if (gl) l_rd <= (l_rd == 7'd127) ? 7'd0 : (l_rd + 7'd1);
            if ((take && push_l) && !gl) l_cnt <= l_cnt + 8'd1;
            else if (!(take && push_l) && gl) l_cnt <= l_cnt - 8'd1;
            // water
            if (take && push_w) w_wr <= (w_wr == 8'd191) ? 8'd0 : (w_wr + 8'd1);
            if (gw) w_rd <= (w_rd == 8'd191) ? 8'd0 : (w_rd + 8'd1);
            if ((take && push_w) && !gw) w_cnt <= w_cnt + 8'd1;
            else if (!(take && push_w) && gw) w_cnt <= w_cnt - 8'd1;
            // sky
            if (take && push_s) s_wr <= (s_wr == 8'd191) ? 8'd0 : (s_wr + 8'd1);
            if (gs) s_rd <= (s_rd == 8'd191) ? 8'd0 : (s_rd + 8'd1);
            if ((take && push_s) && !gs) s_cnt <= s_cnt + 8'd1;
            else if (!(take && push_s) && gs) s_cnt <= s_cnt - 8'd1;
        end
    end
endmodule
