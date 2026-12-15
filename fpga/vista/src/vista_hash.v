// Frame-hash readback engine (Step 3c): reads rows 0..119 of the back framebuffer
// through vista_sys's auxiliary row-read port, buffers one 200-pixel row in BSRAM and
// computes the same rolling hash as fb_writer/frame_hash:
//   h = (h*33 + byte + 1) mod 2^32   over R,G,B bytes in raster order.
module vista_hash (
    input  wire        clk,
    input  wire        rst,
    input  wire        start,
    input  wire        back_buf,
    output reg         hr_req = 0,
    output reg  [11:0] hr_row = 0,
    input  wire        hr_done,
    input  wire        hr_rvalid,
    input  wire [8:0]  hr_x,
    input  wire [31:0] hr_data,
    output reg         done = 0,
    output reg  [31:0] hash = 0
);
    localparam [2:0]
        H_IDLE=3'd0, H_FETCH=3'd1, H_RD=3'd2, H_B0=3'd3, H_B1=3'd4, H_B2=3'd5;
    reg [2:0] st = H_IDLE;
    reg [6:0] row_y = 0;
    reg [7:0] idx = 0;
    reg [31:0] acc = 0;

    reg [23:0] rowbuf [0:511] /* synthesis syn_ramstyle = "block_ram" */;
    reg [23:0] rb_q;
    wire [8:0] rb_raddr = {1'b0, idx};
    always @(posedge clk) begin
        if (hr_rvalid) rowbuf[hr_x[7:0]] <= hr_data[23:0];
        rb_q <= rowbuf[rb_raddr];
    end

    function [31:0] hstep;
        input [31:0] h;
        input [7:0] b;
        begin hstep = (h << 5) + h + {24'b0, b} + 32'd1; end
    endfunction
    wire [7:0] hbyte = (st == H_B0) ? rb_q[23:16] :
                       (st == H_B1) ? rb_q[15:8] : rb_q[7:0];
    wire [31:0] hnext = hstep(acc, hbyte);

    always @(posedge clk) begin
        if (rst) begin
            st <= H_IDLE; hr_req <= 0; hr_row <= 0; done <= 0; hash <= 0;
            row_y <= 0; idx <= 0; acc <= 0;
        end else begin
            done <= 1'b0;
            case (st)
                H_IDLE: if (start) begin
                    acc <= 0; row_y <= 0; idx <= 0;
                    hr_req <= 1'b1;
                    hr_row <= {4'b0, back_buf, 7'd0};
                    st <= H_FETCH;
                end
                H_FETCH: if (hr_done) begin
                    hr_req <= 1'b0;
                    idx <= 0;
                    st <= H_RD;
                end
                H_RD: st <= H_B0;
                H_B0: begin acc <= hnext; st <= H_B1; end
                H_B1: begin acc <= hnext; st <= H_B2; end
                H_B2: begin
                    if (idx == 8'd199) begin
                        if (row_y == 7'd119) begin
                            hash <= hnext;
                            done <= 1'b1;
                            st <= H_IDLE;
                        end else begin
                            acc <= hnext;
                            row_y <= row_y + 7'd1;
                            hr_req <= 1'b1;
                            hr_row <= {4'b0, back_buf, row_y + 7'd1};
                            st <= H_FETCH;
                        end
                    end else begin
                        acc <= hnext;
                        idx <= idx + 8'd1;
                        st <= H_RD;
                    end
                end
                default: st <= H_IDLE;
            endcase
        end
    end
endmodule
