// VISTA framebuffer writer: collects a raster stream of 200 x 120 RGB888 pixels into a
// row store and pushes complete 200-word rows to the PSRAM through the shared row_xfer.
//
// The pixel stream runs whenever pix_we && pix_ready.  The rolling frame hash takes one
// byte per clock over the three clocks after each accepted pixel, so pix_ready is only
// high every fourth clock at most (the renderer / test generator is much slower anyway).
// frame_hash matches model/vista.py frame_hash: h = (h*33 + byte + 1) mod 2^32 over the
// RGB888 bytes in raster order.
module fb_writer (
    input  wire        clk,
    input  wire        rst,
    input  wire        pix_we,
    input  wire [23:0] pix_rgb,
    output wire        pix_ready,
    input  wire        frame_stb,       // pulse: display swapped, a new frame may start
    output reg         frame_ready = 0,
    output reg  [15:0] frame_no = 0,
    output reg  [31:0] frame_hash = 0,
    output wire        wr_req,
    output wire [11:0] wr_row,
    input  wire        wr_done,
    input  wire [8:0]  xa,
    output wire [31:0] m_wdata
);
    localparam W = 200, H = 120;

    reg [7:0]  wr_x = 0;
    reg [6:0]  cur_y = 0;
    reg        accepting = 1;
    reg        row_full = 0;
    reg        row_last = 0;
    reg [6:0]  row_y = 0;
    reg        frame_input_done = 0;
    reg [15:0] cur_no = 0;

    reg [31:0] hash_acc = 0;
    reg [1:0]  hphase = 0;
    reg [23:0] hbytes = 0;
    reg        h_last_pix = 0;

    reg [23:0] row_mem [0:511] /* synthesis syn_ramstyle = "block_ram" */;
    reg [23:0] row_q;

    assign pix_ready = accepting && !row_full && !frame_input_done && (hphase == 2'd0);
    assign wr_req = row_full;
    assign wr_row = {5'b0, row_y};

    wire take = pix_we && pix_ready;
    always @(posedge clk) begin
        if (take) row_mem[wr_x] <= pix_rgb;
        row_q <= row_mem[xa];
    end
    assign m_wdata = {8'b0, row_q};

    wire [7:0] hbyte = (hphase == 2'd1) ? hbytes[23:16] :
                       (hphase == 2'd2) ? hbytes[15:8] : hbytes[7:0];
    wire [31:0] hnext = (hash_acc << 5) + hash_acc + {24'b0, hbyte} + 32'd1;

    always @(posedge clk) begin
        if (rst) begin
            wr_x <= 0; cur_y <= 0; accepting <= 1; row_full <= 0; row_last <= 0;
            row_y <= 0; frame_ready <= 0; frame_no <= 0; frame_hash <= 0; cur_no <= 0;
            frame_input_done <= 0; hash_acc <= 0; hphase <= 0; hbytes <= 0; h_last_pix <= 0;
        end else begin
            if (take) begin
                hbytes <= pix_rgb;
                hphase <= 2'd1;
                h_last_pix <= (cur_y == H - 1) && (wr_x == W - 1);
                if (wr_x == W - 1) begin
                    wr_x <= 0;
                    row_full <= 1;
                    row_y <= cur_y;
                    row_last <= (cur_y == H - 1);
                    if (cur_y == H - 1) begin
                        frame_input_done <= 1;
                    end else begin
                        cur_y <= cur_y + 7'd1;
                    end
                end else begin
                    wr_x <= wr_x + 8'd1;
                end
            end
            // one hash byte per clock, three clocks per pixel
            if (hphase != 2'd0) begin
                if (hphase == 2'd3) begin
                    hphase <= 2'd0;
                    if (h_last_pix) begin
                        frame_hash <= hnext;
                        frame_no <= cur_no;
                    end else begin
                        hash_acc <= hnext;
                    end
                end else begin
                    hash_acc <= hnext;
                    hphase <= hphase + 2'd1;
                end
            end
            if (wr_done) begin
                row_full <= 0;
                if (row_last) frame_ready <= 1;
            end
            if (frame_stb) begin
                frame_ready <= 0;
                accepting <= 1;
                frame_input_done <= 0;
                hash_acc <= 0;
                cur_y <= 0;
                cur_no <= cur_no + 16'd1;
            end
        end
    end
endmodule
