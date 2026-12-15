// Single 18x18 signed multiplier service shared by five clients (round-robin).
// Clients 0=raygen, 1=sky, 2=water, 3=land, 4=noise; one request granted per
// clock, product returned one clock later to the granted client.
module vista_mul_srv (
    input  wire               clk,
    input  wire [4:0]         req_valid,
    output wire [4:0]         req_ready,
    input  wire [5*18-1:0]    req_a,
    input  wire [5*18-1:0]    req_b,
    output wire [4:0]         resp_valid,
    output wire [5*36-1:0]    resp_p
);
    reg [2:0] rr = 0;
    reg [4:0] g = 0;
    always @(*) begin
        g = 5'd0;
        case (rr)
            3'd0: if (req_valid[0]) g[0]=1; else if (req_valid[1]) g[1]=1;
                  else if (req_valid[2]) g[2]=1; else if (req_valid[3]) g[3]=1;
                  else if (req_valid[4]) g[4]=1;
            3'd1: if (req_valid[1]) g[1]=1; else if (req_valid[2]) g[2]=1;
                  else if (req_valid[3]) g[3]=1; else if (req_valid[4]) g[4]=1;
                  else if (req_valid[0]) g[0]=1;
            3'd2: if (req_valid[2]) g[2]=1; else if (req_valid[3]) g[3]=1;
                  else if (req_valid[4]) g[4]=1; else if (req_valid[0]) g[0]=1;
                  else if (req_valid[1]) g[1]=1;
            3'd3: if (req_valid[3]) g[3]=1; else if (req_valid[4]) g[4]=1;
                  else if (req_valid[0]) g[0]=1; else if (req_valid[1]) g[1]=1;
                  else if (req_valid[2]) g[2]=1;
            default: if (req_valid[4]) g[4]=1; else if (req_valid[0]) g[0]=1;
                  else if (req_valid[1]) g[1]=1; else if (req_valid[2]) g[2]=1;
                  else if (req_valid[3]) g[3]=1;
        endcase
    end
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
    wire signed [17:0] ina = g[0] ? a0 : g[1] ? a1 : g[2] ? a2 : g[3] ? a3 : a4;
    wire signed [17:0] inb = g[0] ? b0 : g[1] ? b1 : g[2] ? b2 : g[3] ? b3 : b4;
    reg signed [17:0] a_r = 0, b_r = 0;
    reg v1 = 0;
    reg [2:0] tg1 = 0;
    reg signed [35:0] p = 0;
    reg v2 = 0;
    reg [2:0] tg2 = 0;
    always @(posedge clk) begin
        a_r <= ina;
        b_r <= inb;
        v1 <= |g;
        if (g[0]) begin tg1 <= 3'd0; rr <= 3'd1; end
        else if (g[1]) begin tg1 <= 3'd1; rr <= 3'd2; end
        else if (g[2]) begin tg1 <= 3'd2; rr <= 3'd3; end
        else if (g[3]) begin tg1 <= 3'd3; rr <= 3'd4; end
        else if (g[4]) begin tg1 <= 3'd4; rr <= 3'd0; end
        p <= a_r * b_r;
        v2 <= v1;
        tg2 <= tg1;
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
