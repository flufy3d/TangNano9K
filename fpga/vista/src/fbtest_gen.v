// VISTA LCD-shell test pattern: 200 x 120 RGB888 frames with 8 colour bars (each 25
// pixels wide), a vertical brightness ramp, a moving white block and a 1-pixel white
// border.  The pattern is computed into a register and offered to fb_writer with a
// simple valid/ready handshake (only comparators and adders, no multipliers).
module fbtest_gen (
    input  wire        clk,
    input  wire        rst,
    input  wire        pix_ready,
    input  wire        swap_stb,
    output reg         pix_we = 0,
    output reg  [23:0] pix_rgb = 0
);
    reg [7:0]  x = 0;
    reg [6:0]  y = 0;
    reg [15:0] frame = 0;
    reg        waiting = 0;

    reg [7:0]  br, bg, bb;
    reg [7:0]  rmp, bx, by;
    reg [23:0] pat;
    always @(*) begin
        if (x < 8'd25)       begin br = 8'd235; bg = 8'd235; bb = 8'd235; end  // white
        else if (x < 8'd50)  begin br = 8'd235; bg = 8'd235; bb = 8'd30;  end  // yellow
        else if (x < 8'd75)  begin br = 8'd30;  bg = 8'd235; bb = 8'd235; end  // cyan
        else if (x < 8'd100) begin br = 8'd30;  bg = 8'd235; bb = 8'd30;  end  // green
        else if (x < 8'd125) begin br = 8'd235; bg = 8'd30;  bb = 8'd235; end  // magenta
        else if (x < 8'd150) begin br = 8'd235; bg = 8'd30;  bb = 8'd30;  end  // red
        else if (x < 8'd175) begin br = 8'd30;  bg = 8'd30;  bb = 8'd235; end  // blue
        else                 begin br = 8'd20;  bg = 8'd20;  bb = 8'd24;  end  // near black
        // vertical ramp: bright bars get darker downward, dark bars brighter
        rmp = {1'b0, y[6:1]};
        br = (br > 8'd128) ? (br - rmp) : (br + rmp);
        bg = (bg > 8'd128) ? (bg - rmp) : (bg + rmp);
        bb = (bb > 8'd128) ? (bb - rmp) : (bb + rmp);
        // moving 16 x 10 white block
        bx = {1'b0, frame[4:0], 2'b00};
        by = {1'b0, frame[2:0], 4'b0};
        if (x >= bx && x < bx + 8'd16 && y >= by && y < by + 8'd10) begin
            br = 8'd255; bg = 8'd255; bb = 8'd255;
        end
        // 1-pixel white border to check the 4x4 upscale edges
        if (x == 8'd0 || x == 8'd199 || y == 7'd0 || y == 7'd119) begin
            br = 8'd255; bg = 8'd255; bb = 8'd255;
        end
        pat = {br, bg, bb};
    end

    always @(posedge clk) begin
        if (rst) begin
            x <= 0; y <= 0; frame <= 0; waiting <= 0; pix_we <= 0; pix_rgb <= 0;
        end else if (waiting) begin
            pix_we <= 0;
            if (swap_stb) begin
                waiting <= 0; x <= 0; y <= 0; frame <= frame + 16'd1;
            end
        end else if (pix_we && pix_ready) begin
            pix_we <= 0;
            if (x == 8'd199) begin
                x <= 0;
                if (y == 7'd119) begin
                    y <= 0; waiting <= 1;
                end else begin
                    y <= y + 7'd1;
                end
            end else begin
                x <= x + 8'd1;
            end
        end else if (!pix_we) begin
            pix_rgb <= pat;
            pix_we <= 1;
        end
    end
endmodule
