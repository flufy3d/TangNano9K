// DVI/TMDS 8b10b encoder, 2 register stages.
module tmds_enc (
    input  wire       clk,
    input  wire       de,
    input  wire [1:0] ctl,
    input  wire [7:0] d,
    output reg  [9:0] q
);
    // stage 1: transition-minimised 9-bit word
    wire [3:0] n1d = d[0] + d[1] + d[2] + d[3] + d[4] + d[5] + d[6] + d[7];
    wire use_xnor = (n1d > 4'd4) || (n1d == 4'd4 && !d[0]);
    wire [8:0] qm;
    assign qm[0] = d[0];
    genvar i;
    generate
        for (i = 1; i < 8; i = i + 1) begin : g
            assign qm[i] = use_xnor ? ~(qm[i-1] ^ d[i]) : (qm[i-1] ^ d[i]);
        end
    endgenerate
    assign qm[8] = ~use_xnor;

    reg [8:0] qm_r;
    reg       de_r;
    reg [1:0] ctl_r;
    reg signed [4:0] bal_r;   // ones - zeros of qm[7:0]
    wire [3:0] n1q = qm[0] + qm[1] + qm[2] + qm[3] + qm[4] + qm[5] + qm[6] + qm[7];
    always @(posedge clk) begin
        qm_r  <= qm;
        de_r  <= de;
        ctl_r <= ctl;
        bal_r <= $signed({1'b0, n1q, 1'b0}) - 5'sd8;
    end

    // stage 2: DC balance
    reg signed [4:0] disp = 0;
    wire bal_zero = (bal_r == 0);
    wire same_sign = (disp[4] == bal_r[4]);
    wire invert = (disp == 0 || bal_zero) ? ~qm_r[8] : same_sign;
    wire signed [4:0] adj = {3'b0, qm_r[8], 1'b0};        // 2*qm[8]
    always @(posedge clk) begin
        if (!de_r) begin
            disp <= 0;
            case (ctl_r)
                2'b00: q <= 10'b1101010100;
                2'b01: q <= 10'b0010101011;
                2'b10: q <= 10'b0101010100;
                2'b11: q <= 10'b1010101011;
            endcase
        end else begin
            q <= {invert, qm_r[8], qm_r[7:0] ^ {8{invert}}};
            if (disp == 0 || bal_zero)
                disp <= qm_r[8] ? disp + bal_r : disp - bal_r;
            else if (invert)
                disp <= disp - bal_r + adj;
            else
                disp <= disp + bal_r - 5'sd2 + adj;
        end
    end
endmodule
