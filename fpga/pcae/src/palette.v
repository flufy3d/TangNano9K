// Procedural palette: 6-bit cell state -> RGB888, 5 register stages, no ROM.
//   style 0: black -> colour -> white "heat" ramp, channel order permuted by pperm
//   style 1: three triangle waves with seeded phase / frequency (optionally cycling)
// Bit-exact with palette_lut() in model/ca_core.py.
//
// With TONE = 1 there are seven stages and a second way in: while tone_en is high the 8-bit `tone`
// (given together with c) is the position on the palette itself, state scaling and rotation are
// left out, and the colour fades to black below a tone of 32: rgb * tone / 32. This is how the
// continuous worlds are shown (HwGs.image() in model/v2/world.py).
module palette #(
    parameter TONE = 0
) (
    input  wire        clk,
    input  wire [5:0]  c,
    input  wire        tone_en,
    input  wire [7:0]  tone,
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
    reg  [7:0] td1, td2, td3;
    always @(posedge clk) begin td1 <= tone; td2 <= td1; td3 <= td2; end
    wire       toned = (TONE != 0) && tone_en;
    wire [7:0] t_w = toned ? td3 : (is_gen ? ~m : m) + cyc;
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

    wire [23:0] rgb_w = (zblack && z2) ? 24'd0 : (pstyle ? wave : ramp);
    generate if (TONE != 0) begin : g_fade
        // rgb * tone[4:0] / 32 as two partial products, like the state scaling above
        reg  [23:0] rgb5, rgb6;
        reg  [7:0]  t5;
        reg         f6;
        wire [10:0] ar_w /* synthesis syn_dspstyle = "logic" */;
        wire [10:0] ag_w /* synthesis syn_dspstyle = "logic" */;
        wire [10:0] ab_w /* synthesis syn_dspstyle = "logic" */;
        wire [9:0]  br_w /* synthesis syn_dspstyle = "logic" */;
        wire [9:0]  bg_w /* synthesis syn_dspstyle = "logic" */;
        wire [9:0]  bb_w /* synthesis syn_dspstyle = "logic" */;
        assign ar_w = rgb5[23:16] * t5[2:0];
        assign ag_w = rgb5[15:8]  * t5[2:0];
        assign ab_w = rgb5[7:0]   * t5[2:0];
        assign br_w = rgb5[23:16] * t5[4:3];
        assign bg_w = rgb5[15:8]  * t5[4:3];
        assign bb_w = rgb5[7:0]   * t5[4:3];
        reg  [10:0] ar, ag, ab;
        reg  [9:0]  br, bg, bb;
        wire [12:0] fr_w = {2'b0, ar} + {br, 3'b0};
        wire [12:0] fg_w = {2'b0, ag} + {bg, 3'b0};
        wire [12:0] fb_w = {2'b0, ab} + {bb, 3'b0};
        always @(posedge clk) begin
            rgb5 <= rgb_w;
            t5   <= t;
            ar <= ar_w; ag <= ag_w; ab <= ab_w;
            br <= br_w; bg <= bg_w; bb <= bb_w;
            rgb6 <= rgb5;
            f6   <= toned && (t5[7:5] == 3'd0);
            rgb  <= f6 ? {fr_w[12:5], fg_w[12:5], fb_w[12:5]} : rgb6;
        end
    end else begin : g_plain
        always @(posedge clk) rgb <= rgb_w;
    end endgenerate
endmodule
