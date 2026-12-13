// Procedural palette: 6-bit cell state -> RGB888, 5 register stages, no ROM.
//   style 0: black -> colour -> white "heat" ramp, channel order permuted by pperm
//   style 1: three triangle waves with seeded phase / frequency (optionally cycling)
// Bit-exact with palette_lut() in model/ca_core.py.
module palette (
    input  wire        clk,
    input  wire [5:0]  c,
    input  wire        is_gen,      // Generations family: state 1 is the hot end
    input  wire [7:0]  pk,
    input  wire        pstyle,
    input  wire        zblack,
    input  wire [2:0]  pperm,
    input  wire [7:0]  ph_r,
    input  wire [7:0]  ph_g,
    input  wire [7:0]  ph_b,
    input  wire [2:0]  pf2,
    input  wire [7:0]  cyc,         // palette rotation offset, added to the scaled state
    output reg  [23:0] rgb
);
    // P1: scale state to 0..255
    reg  [5:0]  cm;
    reg         z0;
    always @(posedge clk) begin
        cm <= is_gen ? c - 6'd1 : c;
        z0 <= (c == 6'd0);
    end
    // (cm * pk) mod 256 as two 3-bit partial products in LUTs -- no DSP block
    wire [10:0] pa_w /* synthesis syn_dspstyle = "logic" */;
    wire [10:0] pb_w /* synthesis syn_dspstyle = "logic" */;
    assign pa_w = cm[2:0] * pk;
    assign pb_w = cm[5:3] * pk;
    reg  [7:0]  pa, m;
    reg  [4:0]  pb;
    reg         za, z1;
    always @(posedge clk) begin
        pa <= pa_w[7:0];
        pb <= pb_w[4:0];
        za <= z0;
        m  <= pa + {pb, 3'b000};
        z1 <= za;
    end

    // P2: t, and 3 * t for the ramp (worked out here so that the last stage is only selection)
    wire [7:0] t_w = (is_gen ? ~m : m) + cyc;
    reg [7:0] t;
    reg [9:0] t3;
    reg       z2;
    always @(posedge clk) begin
        t  <= t_w;
        t3 <= {2'b0, t_w} + {1'b0, t_w, 1'b0};
        z2 <= z1;
    end

    // P3
    reg  [7:0] v0, v1, v2;
    always @* case (t3[9:8])
        2'd0:    begin v0 = t3[7:0]; v1 = 8'd0;    v2 = 8'd0;    end
        2'd1:    begin v0 = 8'd255;  v1 = t3[7:0]; v2 = 8'd0;    end
        default: begin v0 = 8'd255;  v1 = 8'd255;  v2 = t3[7:0]; end
    endcase
    reg [23:0] ramp;
    always @* case (pperm)
        3'd0, 3'd6: ramp = {v0, v1, v2};
        3'd1, 3'd7: ramp = {v0, v2, v1};
        3'd2:       ramp = {v1, v0, v2};
        3'd3:       ramp = {v2, v0, v1};
        3'd4:       ramp = {v1, v2, v0};
        default:    ramp = {v2, v1, v0};
    endcase

    wire [7:0] u_r = (pf2[0] ? {t[6:0], 1'b0} : t) + ph_r;
    wire [7:0] u_g = (pf2[1] ? {t[6:0], 1'b0} : t) + ph_g;
    wire [7:0] u_b = (pf2[2] ? {t[6:0], 1'b0} : t) + ph_b;
    wire [23:0] wave = {u_r[6:0] ^ {7{u_r[7]}}, 1'b0, u_g[6:0] ^ {7{u_g[7]}}, 1'b0, u_b[6:0] ^ {7{u_b[7]}}, 1'b0};

    always @(posedge clk)
        rgb <= (zblack && z2) ? 24'd0 : (pstyle ? wave : ramp);
endmodule
