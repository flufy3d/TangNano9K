// Writes the smoothstep table SST[0..256] into the replicated 9-bit table copies.
// SST[k] = (k*k*(384-k) + 16384) >> 15 (bit-exact with model/vista.py::_make_tables).
// Both products share one 26-bit bit-serial accumulator/adder (no multiplier/ROM).
module vista_sst_loader (
    input  wire        clk,
    input  wire        rst,
    output reg         we = 0,
    output reg  [8:0]  waddr = 0,
    output reg  [8:0]  wdata = 0,
    output reg         ready = 0
);
    localparam [2:0]
        L_M1      = 3'd0,
        L_M2_LOAD = 3'd1,
        L_M2      = 3'd2,
        L_WR      = 3'd3,
        L_NEXT    = 3'd4,
        L_DONE    = 3'd5;

    reg [2:0]  st = L_M1;
    reg [8:0]  k = 0;
    reg [3:0]  cnt = 0;
    reg [25:0] acc = 0, mcand = 0;
    reg [8:0]  mult = 0;

    wire [25:0] acc_round = acc + 26'd16384;
    wire [8:0]  sst_value = acc_round[24:15];

    always @(posedge clk) begin
        if (rst) begin
            st <= L_M1; k <= 0; cnt <= 0;
            acc <= 0; mcand <= 0; mult <= 0;
            we <= 0; waddr <= 0; wdata <= 0; ready <= 0;
        end else begin
            case (st)
                L_M1: begin
                    we <= 0;
                    if (mult[0]) acc <= acc + mcand;
                    mcand <= mcand << 1;
                    mult  <= mult >> 1;
                    if (cnt == 4'd8) st <= L_M2_LOAD; else cnt <= cnt + 4'd1;
                end
                L_M2_LOAD: begin
                    mcand <= acc;
                    acc   <= 0;
                    mult  <= 9'd384 - k;
                    cnt   <= 0;
                    st    <= L_M2;
                end
                L_M2: begin
                    if (mult[0]) acc <= acc + mcand;
                    mcand <= mcand << 1;
                    mult  <= mult >> 1;
                    if (cnt == 4'd8) st <= L_WR; else cnt <= cnt + 4'd1;
                end
                L_WR: begin
                    we    <= 1'b1;
                    waddr <= k;
                    wdata <= sst_value;
                    st    <= L_NEXT;
                end
                L_NEXT: begin
                    we <= 1'b0;
                    if (k == 9'd256) begin
                        ready <= 1'b1;
                        st    <= L_DONE;
                    end else begin
                        k      <= k + 9'd1;
                        acc    <= 0;
                        mcand  <= {17'b0, k + 9'd1};
                        mult   <= k + 9'd1;
                        cnt    <= 0;
                        st     <= L_M1;
                    end
                end
                default: begin
                    we <= 1'b0;
                end
            endcase
        end
    end
endmodule
