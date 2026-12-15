// Synthesis/PnR smoke top for Step 3b (height unit + primary march scheduler).
// Free-running counters drive the height tables, rays and camera inputs; the result stream
// is folded into LEDs so the whole scheduler is kept.  Use `build.tcl march`.
module top_march (
    input  wire       clk27,
    output wire [5:0] led_n
);
    reg [31:0] cnt = 0;
    reg [15:0] acc = 0;

    wire               h_req_valid;
    wire signed [19:0] h_req_x, h_req_z;
    wire               h_rsp_valid, sst_ready;
    wire signed [15:0] h_rsp_h;
    wire [11:0]        h_rsp_tag;

    wire               ray_ready;
    wire               res_valid;
    wire               res_hit, res_water;
    wire [14:0]        res_t, res_pix;
    wire signed [17:0] res_px, res_py, res_pz;
    wire signed [15:0] res_dx, res_dy, res_dz;

    always @(posedge clk27) begin
        cnt <= cnt + 32'd1;
        if (res_valid)
            acc <= acc + {res_hit, res_water, res_t[5:0], res_px[3:0], res_py[3:0], res_pz[3:0]}
                   + {res_dx[7:0], res_dy[7:0]} + {res_pix[7:0], res_dx[15:8]};
    end

    vista_height #(.TW(12)) u_h (
        .clk(clk27), .rst(1'b0),
        .in_valid(h_req_valid), .in_x(h_req_x), .in_z(h_req_z), .in_tag(12'd0),
        .out_valid(h_rsp_valid), .out_h(h_rsp_h), .out_tag(h_rsp_tag),
        .val_we(cnt[22] & cnt[21]), .val_waddr(cnt[11:6]), .val_wdata(cnt[27:12]),
        .sst_ready(sst_ready)
    );

    vista_march u_m (
        .clk(clk27), .rst(1'b0),
        .h_req_valid(h_req_valid), .h_req_x(h_req_x), .h_req_z(h_req_z),
        .h_rsp_valid(h_rsp_valid), .h_rsp_h(h_rsp_h),
        .cam_x($signed({cnt[17:0]})), .cam_y($signed({cnt[3:0], cnt[17:4]})),
        .cam_z($signed({cnt[11:0], cnt[23:18]})),
        .ray_valid(cnt[20] | cnt[19]), .ray_ready(ray_ready),
        .ray_dx($signed({cnt[15:0]})), .ray_dy($signed({cnt[31:16]})),
        .ray_dz($signed({cnt[7:0], cnt[23:16]})),
        .ray_pix(cnt[29:15]),
        .res_valid(res_valid), .res_ready(1'b1),
        .res_hit(res_hit), .res_water(res_water), .res_t(res_t),
        .res_px(res_px), .res_py(res_py), .res_pz(res_pz),
        .res_pix(res_pix), .res_dx(res_dx), .res_dy(res_dy), .res_dz(res_dz)
    );

    assign led_n = ~(acc[5:0] ^ {6{sst_ready}});
endmodule
