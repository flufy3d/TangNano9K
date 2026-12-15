// VISTA arbitrary value-noise engine (Step 3c) - bit-exact with model/vista.py::noise2.
//
// Shares the spare 16th read port of the height unit's replicated VAL pair table and has
// its own 257x9 SST weight table copy (loaded from the height unit's SST loader bus).
// The three interpolation products use the shared multiplier service (client 4).
module vista_noise2 (
    input  wire               clk,
    input  wire               rst,
    // SST table load bus from vista_height
    input  wire               sst_we,
    input  wire [8:0]         sst_waddr,
    input  wire [8:0]         sst_wdata,
    // spare pair-table port on vista_height
    output wire [5:0]         aux_addr,
    input  wire [15:0]        aux_pair,
    // request / response
    input  wire               req_valid,
    output wire               req_ready,
    input  wire [1:0]         req_tag,
    input  wire signed [19:0] req_x,
    input  wire signed [19:0] req_z,
    input  wire [2:0]         req_k,
    input  wire [5:0]         req_ox,
    input  wire [5:0]         req_oz,
    output reg                resp_valid = 0,
    output reg  [1:0]         resp_tag = 0,
    output reg  [7:0]         resp_n = 0,
    // shared multiplier client 4
    output wire               m_req_valid,
    input  wire               m_req_ready,
    output reg  signed [17:0] m_req_a = 0,
    output reg  signed [17:0] m_req_b = 0,
    input  wire               m_resp_valid,
    input  wire signed [35:0] m_resp_p
);
    localparam [3:0]
        S_IDLE = 4'd0, S_RD1 = 4'd1, S_RD2 = 4'd2, S_RD3 = 4'd3,
        S_MA_REQ = 4'd4, S_MA_WAIT = 4'd5,
        S_MB_REQ = 4'd6, S_MB_WAIT = 4'd7,
        S_MC_REQ = 4'd8, S_MC_WAIT = 4'd9;

    reg [3:0]  st = S_IDLE;
    reg [1:0]  tag = 0;
    reg [5:0]  ix0 = 0, a1 = 0;
    reg [7:0]  fx = 0, fz = 0;
    reg [7:0]  wx = 0, wz = 0;
    reg [7:0]  h00 = 0, h10 = 0, h01 = 0, h11 = 0;
    reg signed [9:0] aval = 0, bval = 0, pA = 0;

    wire [3:0] sh8_req = {1'b0, req_k} + 4'd8;
    wire signed [19:0] ix_req_full = (req_x >>> sh8_req) + {{14{req_ox[5]}}, req_ox};
    wire signed [19:0] iz_req_full = (req_z >>> sh8_req) + {{14{req_oz[5]}}, req_oz};
    wire [5:0] aux_a0 = (ix0 + aux_pair[5:0]) & 6'h3F;
    wire [5:0] aux_a1 = (ix0 + aux_pair[13:8]) & 6'h3F;

    assign aux_addr = (st == S_IDLE) ? iz_req_full[5:0] :
                      (st == S_RD1)  ? aux_a0 :
                      (st == S_RD2)  ? a1 : 6'd0;

    // SST weight table copy: two read ports, both written by the loader bus.
    wire [8:0] wx_q, wz_q;
    wire [8:0] sst_aa = sst_we ? sst_waddr : {1'b0, fx};
    wire [8:0] sst_ab = sst_we ? sst_waddr : {1'b0, fz};
    vista_dpram #(.DW(9)) u_sst (
        .clk(clk),
        .wea(sst_we), .aa(sst_aa), .da(sst_wdata), .qa(wx_q),
        .web(sst_we), .ab(sst_ab), .db(sst_wdata), .qb(wz_q)
    );

    wire signed [35:0] mres_sr8 = m_resp_p >>> 8;
    wire signed [9:0] msh = mres_sr8[9:0];
    assign m_req_valid = (st == S_MA_REQ) || (st == S_MB_REQ) || (st == S_MC_REQ);
    always @(*) begin
        m_req_a = 18'sd0;
        m_req_b = 18'sd0;
        case (st)
            S_MA_REQ: begin
                m_req_a = $signed({10'b0, h10}) - $signed({10'b0, h00});
                m_req_b = $signed({10'b0, wx});
            end
            S_MB_REQ: begin
                m_req_a = $signed({10'b0, h11}) - $signed({10'b0, h01});
                m_req_b = $signed({10'b0, wx});
            end
            default: begin
                m_req_a = {{8{bval[9]}}, bval} - {{8{aval[9]}}, aval};
                m_req_b = $signed({10'b0, wz});
            end
        endcase
    end

    assign req_ready = (st == S_IDLE);

    always @(posedge clk) begin
        if (rst) begin
            st <= S_IDLE; tag <= 0; ix0 <= 0; a1 <= 0; fx <= 0; fz <= 0;
            wx <= 0; wz <= 0; h00 <= 0; h10 <= 0; h01 <= 0; h11 <= 0;
            aval <= 0; bval <= 0; pA <= 0;
            resp_valid <= 0; resp_tag <= 0; resp_n <= 0;
        end else begin
            resp_valid <= 1'b0;
            case (st)
                S_IDLE: if (req_valid) begin
                    tag <= req_tag;
                    fx <= ((req_x >>> req_k) & 20'hFF);
                    fz <= ((req_z >>> req_k) & 20'hFF);
                    ix0 <= ix_req_full[5:0];
                    st <= S_RD1;
                end
                S_RD1: begin
                    a1 <= aux_a1;
                    st <= S_RD2;
                end
                S_RD2: begin
                    wx <= wx_q[8] ? 8'd255 : wx_q[7:0];
                    wz <= wz_q[8] ? 8'd255 : wz_q[7:0];
                    h00 <= aux_pair[7:0];
                    h10 <= aux_pair[15:8];
                    st <= S_RD3;
                end
                S_RD3: begin
                    h01 <= aux_pair[7:0];
                    h11 <= aux_pair[15:8];
                    st <= S_MA_REQ;
                end
                S_MA_REQ: if (m_req_ready) st <= S_MA_WAIT;
                S_MA_WAIT: if (m_resp_valid) begin
                    pA <= msh;
                    st <= S_MB_REQ;
                end
                S_MB_REQ: if (m_req_ready) st <= S_MB_WAIT;
                S_MB_WAIT: if (m_resp_valid) begin
                    aval <= $signed({2'b0, h00}) + pA;
                    bval <= $signed({2'b0, h01}) + msh;
                    st <= S_MC_REQ;
                end
                S_MC_REQ: if (m_req_ready) st <= S_MC_WAIT;
                S_MC_WAIT: if (m_resp_valid) begin
                    resp_n <= aval + msh;
                    resp_valid <= 1'b1;
                    resp_tag <= tag;
                    st <= S_IDLE;
                end
                default: st <= S_IDLE;
            endcase
        end
    end
endmodule
