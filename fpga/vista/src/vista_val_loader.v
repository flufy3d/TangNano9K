// Seed -> VAL pair table loader (bit-exact model/vista.py::make_val).
// Writes 64 pairs {VAL[(a+1)&63], VAL[a]} into vista_height's VAL pair table.
// xorshift32: x ^= x<<13; x ^= x>>17; x ^= x<<5 over 32 bits; seed 0 becomes 1.
module vista_val_loader (
    input  wire        clk,
    input  wire        rst,
    input  wire        start,
    input  wire [31:0] seed,
    output reg         val_we = 0,
    output reg  [5:0]  val_waddr = 0,
    output reg  [15:0] val_wdata = 0,
    output reg         done = 0
);
    localparam [2:0] V_IDLE=3'd0, V_FIRST=3'd1, V_NEXT=3'd2, V_WR=3'd3, V_LAST=3'd4, V_DONE=3'd5;
    reg [2:0] st = V_IDLE;
    reg [31:0] x = 0;
    reg [7:0] prev = 0, first = 0;
    reg [5:0] idx = 0;

    wire [31:0] xs1 = x ^ (x << 13);
    wire [31:0] xs2 = xs1 ^ (xs1 >> 17);
    wire [31:0] xs3 = xs2 ^ (xs2 << 5);

    always @(posedge clk) begin
        if (rst) begin
            st <= V_IDLE; val_we <= 0; val_waddr <= 0; val_wdata <= 0; done <= 0;
            x <= 0; prev <= 0; first <= 0; idx <= 0;
        end else begin
            val_we <= 1'b0; done <= 1'b0;
            case (st)
                V_IDLE: if (start) begin
                    x <= (seed == 32'd0) ? 32'd1 : seed;
                    idx <= 6'd0;
                    st <= V_FIRST;
                end
                V_FIRST: begin
                    x <= xs3;
                    first <= xs3[31:24];
                    prev <= xs3[31:24];
                    st <= V_NEXT;
                end
                V_NEXT: begin
                    x <= xs3;
                    val_we <= 1'b1; val_waddr <= idx;
                    val_wdata <= {xs3[31:24], prev};
                    prev <= xs3[31:24];
                    if (idx == 6'd62) begin
                        st <= V_LAST;
                    end else begin
                        idx <= idx + 6'd1;
                        st <= V_WR;
                    end
                end
                V_WR: st <= V_NEXT;
                V_LAST: begin
                    // idx == 63: pair {VAL[0], VAL[63]}
                    val_we <= 1'b1; val_waddr <= 6'd63;
                    val_wdata <= {first, prev};
                    st <= V_DONE;
                end
                V_DONE: begin done <= 1'b1; st <= V_IDLE; end
                default: st <= V_IDLE;
            endcase
        end
    end
endmodule
