// Compact sequential restoring integer square root for the planet/ring layer.
// 16 iterations (two radicand bits per clock) for a 32-bit unsigned value.
module vista_sky_sqrt (
    input  wire        clk,
    input  wire        rst,
    input  wire        start,
    input  wire [31:0] n,
    output reg         done = 0,
    output reg  [15:0] q = 0
);
    reg [31:0] nsh = 0;
    reg [20:0] rem = 0;
    reg [15:0] root = 0;
    reg [3:0]  cnt = 0;
    reg        busy = 0;

    wire [20:0] op_a = {rem[18:0], nsh[31:30]};
    wire [20:0] op_b = {3'b0, root, 2'b01};
    wire [21:0] diff = {1'b0, op_a} - {1'b0, op_b};
    wire        ge = !diff[21];
    wire [20:0] rem_n = ge ? diff[20:0] : op_a;
    wire [15:0] root_n = {root[14:0], ge};

    always @(posedge clk) begin
        if (rst) begin
            done <= 0; q <= 0; nsh <= 0; rem <= 0; root <= 0; cnt <= 0; busy <= 0;
        end else begin
            done <= 1'b0;
            if (!busy) begin
                if (start) begin
                    nsh <= n; rem <= 0; root <= 0; cnt <= 0; busy <= 1;
                end
            end else begin
                nsh <= {nsh[29:0], 2'b00};
                rem <= rem_n;
                root <= root_n;
                if (cnt == 4'd15) begin
                    q <= root_n; done <= 1'b1; busy <= 0;
                end else cnt <= cnt + 4'd1;
            end
        end
    end
endmodule
