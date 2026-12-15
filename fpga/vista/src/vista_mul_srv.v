// Single 18x18 signed multiplier service shared by five clients (round-robin).
// Clients 0=raygen, 1=sky, 2=water, 3=land, 4=noise; one request granted per
// clock, product returned in the next clock to the granted client.
module vista_mul_srv (
    input  wire               clk,
    input  wire [4:0]         req_valid,
    output wire [4:0]         req_ready,
    input  wire [5*18-1:0]    req_a,
    input  wire [5*18-1:0]    req_b,
    output wire [4:0]         resp_valid,
    output wire [5*36-1:0]    resp_p
);
    // Fixed priority (0=raygen, 1=sky, 2=water, 3=land, 4=noise) with a one-hot
    // AND-OR operand mux.  No client can issue more than three consecutive requests
    // before waiting for its responses, so lower priorities cannot starve.
    wire [4:0] g;
    assign g[0] = req_valid[0];
    assign g[1] = req_valid[1] & ~req_valid[0];
    assign g[2] = req_valid[2] & ~req_valid[1] & ~req_valid[0];
    assign g[3] = req_valid[3] & ~req_valid[2] & ~req_valid[1] & ~req_valid[0];
    assign g[4] = req_valid[4] & ~req_valid[3] & ~req_valid[2] & ~req_valid[1] & ~req_valid[0];
    wire signed [17:0] a0 = $signed(req_a[0*18 +: 18]);
    wire signed [17:0] b0 = $signed(req_b[0*18 +: 18]);
    wire signed [17:0] a1 = $signed(req_a[1*18 +: 18]);
    wire signed [17:0] b1 = $signed(req_b[1*18 +: 18]);
    wire signed [17:0] a2 = $signed(req_a[2*18 +: 18]);
    wire signed [17:0] b2 = $signed(req_b[2*18 +: 18]);
    wire signed [17:0] a3 = $signed(req_a[3*18 +: 18]);
    wire signed [17:0] b3 = $signed(req_b[3*18 +: 18]);
    wire signed [17:0] a4 = $signed(req_a[4*18 +: 18]);
    wire signed [17:0] b4 = $signed(req_b[4*18 +: 18]);
    wire signed [17:0] ina = (a0 & {18{g[0]}}) | (a1 & {18{g[1]}}) | (a2 & {18{g[2]}}) |
                             (a3 & {18{g[3]}}) | (a4 & {18{g[4]}});
    wire signed [17:0] inb = (b0 & {18{g[0]}}) | (b1 & {18{g[1]}}) | (b2 & {18{g[2]}}) |
                             (b3 & {18{g[3]}}) | (b4 & {18{g[4]}});
    // One-clock latency: the product is registered directly at the DSP/FF output
    // (no extra input register), so a request accepted in cycle N answers in N+1.
    reg signed [35:0] p = 0;
    reg v2 = 0;
    reg [2:0] tg2 = 0;
    always @(posedge clk) begin
        if (g[0]) tg2 <= 3'd0;
        else if (g[1]) tg2 <= 3'd1;
        else if (g[2]) tg2 <= 3'd2;
        else if (g[3]) tg2 <= 3'd3;
        else if (g[4]) tg2 <= 3'd4;
        p <= ina * inb;
        v2 <= |g;
    end
    assign req_ready = g;
    assign resp_valid[0] = v2 && (tg2 == 3'd0);
    assign resp_valid[1] = v2 && (tg2 == 3'd1);
    assign resp_valid[2] = v2 && (tg2 == 3'd2);
    assign resp_valid[3] = v2 && (tg2 == 3'd3);
    assign resp_valid[4] = v2 && (tg2 == 3'd4);
    assign resp_p[0*36 +: 36] = p;
    assign resp_p[1*36 +: 36] = p;
    assign resp_p[2*36 +: 36] = p;
    assign resp_p[3*36 +: 36] = p;
    assign resp_p[4*36 +: 36] = p;
endmodule
