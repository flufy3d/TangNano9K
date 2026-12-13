// Gray-Scott reaction-diffusion, one step per pass. Bit-exact with gs_step() in model/v2/world.py.
//
// A cell is two 16-bit chemicals, {u, v}, 0..65535 for 0..1. The sweep is that of ca_engine: the
// grid comes in raster order, one cell per `ph` tick, two rows wait in a delay line to make the
// 3x3 window, and the new cells leave in the same order. Edges mirror (x=-1 is x=1, y=-1 is y=1).
//
//   avg_u = (12 * (N + S + W + E) + 4 * (the four diagonals)) / 64            likewise avg_v, but with
//   avg_v's W weighing 12 + wind and its E 12 - wind: the v chemical drifts to the right
//   uvv   = ((u * v) >> 16) * v >> 16
//   u'    = avg_u - uvv + (F * (65535 - u) >> 16)                             u diffuses fully,
//   v'    = (avg_v + v) / 2 + uvv - ((F + K) * v >> 16)                       v by half
// both clipped to 0..65535. F and K are scaled by 65536 and can drift across the grid:
//   grad 1: F + 2 * (x - W/2)
//   grad 2: F + (13 * (x - W/2) >> 2),  K + (13 * (y - H/2) >> 3)
// F and F + K must stay inside 1..16383 and 1..32767 over the whole grid.
//
// Four multipliers (DSP), four register stages behind the window. `ph` ticks must be at least two clocks apart: the
// delay line is read in the clock between them.
module gs_engine #(
    parameter W = 400,
    parameter H = 240
) (
    input  wire        clk,
    input  wire        ph,          // sweep slot: all state advances only when ph=1
    input  wire        start,       // 1-clock pulse, any phase
    output wire        busy,
    output reg         done = 0,    // 1-clock pulse after the last write

    input  wire [13:0] f_in,        // the rule; it only changes between worlds
    input  wire [13:0] k_in,
    input  wire [1:0]  wind_in,     // 0, 1, 2
    input  wire [1:0]  grad_in,

    output wire [8:0]  rx,          // column to read (the cell is taken one tick later, as in ca_engine)
    input  wire [31:0] rdata,
    output reg         we = 0,
    output reg  [31:0] wdata
);
    localparam [9:0] CEN_START = W + 2;            // p value whose tick loads the first centre

    // a copy of the rule close by: it comes a long way. Kept by name, or the synthesiser takes the
    // registers of another engine that hold the same bits, which are a long way off too.
    reg [13:0] f = 0 /* synthesis syn_preserve = 1 */;
    reg [13:0] k = 0 /* synthesis syn_preserve = 1 */;
    reg [1:0]  wind = 0 /* synthesis syn_preserve = 1 */;
    reg [1:0]  grad = 0 /* synthesis syn_preserve = 1 */;
    always @(posedge clk) begin f <= f_in; k <= k_in; wind <= wind_in; grad <= grad_in; end

    // ------------------------------------------------------------ control (as in ca_engine)
    reg        start_l = 0;
    reg        run = 0, run_d = 0;
    reg [9:0]  p = 0;                              // ticks since the start; stops at 1023
    reg [8:0]  xin = 0, xin_d = 0;
    reg        cen = 0;
    reg [8:0]  cx = 0;
    reg [7:0]  cy = 0;
    wire       last_c = cen && (cx == W - 1) && (cy == H - 1);
    wire [8:0] cx_nx = !cen ? cx : (cx == W - 1) ? 9'd0 : cx + 9'd1;     // the centre of the next tick
    wire [7:0] cy_nx = (cen && cx == W - 1) ? cy + 8'd1 : cy;
    assign rx = xin;

    always @(posedge clk) begin
        if (start) start_l <= 1'b1;
        if (ph) begin
            run_d <= run;
            xin_d <= xin;
            if (!run) begin
                if (start_l && !busy) begin
                    run <= 1'b1; start_l <= 1'b0;
                end
                p <= 0; xin <= 0; cen <= 0; cx <= 0; cy <= 0;
            end else begin
                if (p != 10'h3FF) p <= p + 10'd1;
                xin <= (xin == W - 1) ? 9'd0 : xin + 9'd1;
                if (p == CEN_START) cen <= 1'b1;
                cx <= cx_nx; cy <= cy_nx;
                if (last_c) begin run <= 1'b0; cen <= 1'b0; end
            end
        end
    end

    // ------------------------------------------------------------ window
    // The delay line holds, per column, the cell one row up and the cell two rows up. The entry
    // of the column whose cell arrives at the next tick is read in between; that tick puts the
    // arriving cell in its place.
    reg [63:0] lb [0:511] /* synthesis syn_ramstyle = "block_ram" */;
    reg [63:0] lbq;
    always @(posedge clk) begin
        if (ph && run_d) lb[xin_d] <= {rdata, lbq[63:32]};
        lbq <= lb[xin_d];
    end

    // A column enters the window as its middle cell and the sum of the cells above and below it,
    // mirrored at the top and bottom edge. er is the row of that middle cell: one less than the
    // row being read (511 during the first).
    reg  [8:0]  er = 9'h1FF;
    wire        yt = (er == 9'd0), yb = (er == H - 1);
    wire [31:0] ca = yt ? rdata : lbq[31:0];        // above
    wire [31:0] cb = yb ? lbq[31:0] : rdata;        // below
    reg  [16:0] pu0, pu1, pu2, pv0, pv1, pv2;       // *2 = left, *0 = right (newest)
    reg  [31:0] m0, m1, m2;
    always @(posedge clk) if (ph) begin
        if (!run) er <= 9'h1FF;
        else if (run_d && xin_d == W - 1) er <= er + 9'd1;
        if (run_d) begin
            pu2 <= pu1; pu1 <= pu0; pu0 <= ca[31:16] + cb[31:16];
            pv2 <= pv1; pv1 <= pv0; pv0 <= ca[15:0] + cb[15:0];
            m2  <= m1;  m1  <= m0;  m0  <= lbq[63:32];
        end
    end

    // ------------------------------------------------------------ S0: what follows from the place
    // Kept in step with the centre (cx, cy): whether it is at the left or right edge, and the
    // gradient terms x - W/2, 13 * (x - W/2) and 13 * (y - H/2), counted rather than multiplied.
    reg               xl = 1, xr = 0;
    reg signed [9:0]  dxc = 0;
    reg signed [13:0] dx13 = 0;
    reg signed [12:0] dy13 = 0;
    always @(posedge clk) if (ph) begin
        xl <= (cx_nx == 0);
        xr <= (cx_nx == W - 1);
        if (!run) begin
            dxc <= -(W / 2); dx13 <= -13 * (W / 2); dy13 <= -13 * (H / 2);
        end else if (cen) begin
            if (cx == W - 1) begin
                dxc <= -(W / 2); dx13 <= -13 * (W / 2); dy13 <= dy13 + 13'sd13;
            end else begin
                dxc <= dxc + 10'sd1; dx13 <= dx13 + 14'sd13;
            end
        end
    end
    wire signed [11:0] gf0 = (grad == 2'd1) ? {dxc[9], dxc, 1'b0} : (grad == 2'd2) ? dx13[13:2] : 12'sd0;
    wire signed [9:0]  gk0 = (grad == 2'd2) ? dy13[12:3] : 10'sd0;

    // ------------------------------------------------------------ S1: mirror left and right, sums
    wire [16:0] pul = xl ? pu0 : pu2, pur = xr ? pu2 : pu0;
    wire [16:0] pvl = xl ? pv0 : pv2, pvr = xr ? pv2 : pv0;
    wire [31:0] ml  = xl ? m0 : m2,   mr  = xr ? m2 : m0;

    reg [17:0] u_side, u_diag, v_side, v_diag;      // N + S + W + E, the four diagonals
    reg signed [16:0] v_wme;                        // W - E
    reg [15:0] uc1, vc1;
    reg [13:0] fc1;
    reg [14:0] fk1;
    reg        v1 = 0;
    wire signed [15:0] f_s = {2'b0, f};
    wire signed [15:0] k_s = {2'b0, k};
    wire signed [15:0] fc_w = f_s + gf0;
    wire signed [15:0] fk_w = f_s + gf0 + k_s + gk0;
    // The place only changes on a tick and ticks are at least two clocks apart, so these are
    // ready for the next tick; they keep the adders out of the path into the multipliers.
    reg [13:0] fc_r;
    reg [14:0] fk_r;
    always @(posedge clk) begin fc_r <= fc_w[13:0]; fk_r <= fk_w[14:0]; end
    always @(posedge clk) if (ph) begin
        u_side <= pu1 + ml[31:16] + mr[31:16];
        u_diag <= pul + pur;
        v_side <= pv1 + ml[15:0] + mr[15:0];
        v_diag <= pvl + pvr;
        v_wme  <= $signed({1'b0, ml[15:0]}) - $signed({1'b0, mr[15:0]});
        uc1 <= m1[31:16];
        vc1 <= m1[15:0];
        fc1 <= fc_r;
        fk1 <= fk_r;
        v1  <= cen;
    end

    // ------------------------------------------------------------ S2: the means, first products
    // (12 * side + 4 * diag + drift) >> 6  =  (3 * side + diag + (drift >> 2)) >> 4
    wire [15:0] nu1 = ~uc1;                         // 65535 - u
    wire signed [17:0] v_drift = wind[1] ? {v_wme, 1'b0} : wind[0] ? {v_wme[16], v_wme} : 18'sd0;
    wire [19:0] su_w = {u_side, 1'b0} + u_side + u_diag;
    wire signed [21:0] sv_w = $signed({3'b0, v_side, 1'b0}) + $signed({4'b0, v_side}) + $signed({4'b0, v_diag})
                              + $signed({{6{v_drift[17]}}, v_drift[17:2]});
    reg [15:0] au, av, vc2;
    reg [31:0] p_uv;
    reg [29:0] p_fu;
    reg [30:0] p_kv;
    reg        v2 = 0;
    always @(posedge clk) if (ph) begin
        au   <= su_w[19:4];
        av   <= sv_w[19:4];
        p_uv <= uc1 * vc1;
        p_fu <= fc1 * nu1;
        p_kv <= fk1 * vc1;
        vc2  <= vc1;
        v2   <= v1;
    end

    // ------------------------------------------------------------ S3: u * v * v, all but it
    wire [16:0] hv_w = av + vc2;
    reg [31:0] p_uvv;
    reg [16:0] a_u;
    reg signed [16:0] a_vk;
    reg        v3 = 0;
    always @(posedge clk) if (ph) begin
        p_uvv <= p_uv[31:16] * vc2;
        a_u   <= au + p_fu[29:16];
        a_vk  <= $signed({1'b0, hv_w[16:1]}) - $signed({2'b0, p_kv[30:16]});
        v3    <= v2;
    end

    // ------------------------------------------------------------ S4: the new cell
    wire signed [18:0] nu_w = $signed({2'b0, a_u}) - $signed({3'b0, p_uvv[31:16]});
    wire signed [18:0] nv_w = a_vk + $signed({3'b0, p_uvv[31:16]});
    wire [15:0] nu = nu_w[18] ? 16'd0 : (|nu_w[17:16]) ? 16'hFFFF : nu_w[15:0];
    wire [15:0] nv = nv_w[18] ? 16'd0 : (|nv_w[17:16]) ? 16'hFFFF : nv_w[15:0];
    reg v4 = 0, v5 = 0;
    always @(posedge clk) begin
        done <= 1'b0;
        if (ph) begin
            we    <= v3;
            wdata <= {nu, nv};
            v4    <= v3;
            v5    <= v4;
            if (v5 && !v4) done <= 1'b1;          // the last cell has been written
        end else begin
            we <= 1'b0;
        end
    end

    reg busy_r = 0;
    always @(posedge clk) busy_r <= run | run_d | cen | v1 | v2 | v3 | v4 | v5 | we;
    assign busy = run | busy_r;
endmodule
