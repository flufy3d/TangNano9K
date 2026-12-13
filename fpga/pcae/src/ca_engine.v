// Streaming in-place cellular automaton sweep.
//
// One pass reads the grid in raster order (one cell per `ph` tick), keeps two
// rows in a delay line to form a 3x3 window, and writes each new cell back to
// its own address ~323 ticks after the read pointer has passed it. Nothing
// later in the pass still needs the old value from the grid RAM, so a second
// frame buffer is not required. Edges mirror (x=-1 is x=1, y=-1 is y=1).
//
// With `wet` the row above a cell is taken as this pass has already left it: the new values
// of that row, not the old ones. A change can then run down the whole grid in one generation.
// (Above the first row lies the old second row, below the last row the new one before it.)
//
// The neighbourhood mask can turn with the cell (the "gaze" of a cell): it is rotated clockwise
// by  ((cell >> gs) & 7) * ga + (fx ? x >> (fsh + 3) : 0) + (fy ? y >> (fsh + 3) : 0)  eighths
// of a turn, so a cell's own state and its place on the grid decide which neighbours it sees.
// With `fp` the place gives, instead of the bands, the direction away from the middle of the grid
// (0 = up, clockwise; a diagonal where neither |dx| nor |dy| is more than twice the other).
// With `speak` it is the neighbours that turn: each neighbour's own state (and the centre's place)
// turns the mask, and the neighbour counts if that mask, seen from the neighbour, covers the centre.
//
// One shared neighbourhood unit (masked match count, sum, non-zero count,
// saturated count) feeds the rule families:
//   0 GEN  Generations / Life-like  (B/S masks, N states, optional trails)
//   1 CYC  cyclic                   (N states, threshold)
//   2 ADD  additive mod 2^k, plus inc (fractal quilts; with a single turning mask bit the
//          sum is the one neighbour the cell points at: "flow")
//   3 BZ   hodgepodge excitable medium (division-free variant)
//   4 TUG  cyclic with a pull both ways: bmask[neighbours one state ahead] moves the cell
//          forward, smask[neighbours one state behind] moves it back, flag: backward wins
//   5 TOPO Generations with bmask / smask indexed by the shape of the live neighbours:
//          2 * (number of arcs they form around the cell) + (four or more of them); 8 for four arcs
module ca_engine #(
    parameter W = 320,
    parameter H = 180,
    parameter AW = 16           // address bits, 2^AW >= W * H
) (
    input  wire        clk,
    input  wire        ph,          // sweep slot: all state advances only when ph=1
    input  wire        start,       // 1-clock pulse, any phase
    output wire        busy,
    output reg         done,        // 1-clock pulse after the last write
    output reg  [15:0] changed,     // cells that changed in the last pass

    input  wire [2:0]  fam,
    input  wire [7:0]  nmask,       // NW N NE W E SW S SE = bits 0..7, before it is turned
    input  wire [5:0]  nlast,       // N-1 (GEN/CYC), 2^k-1 (ADD)
    input  wire [8:0]  bmask,
    input  wire [8:0]  smask,
    input  wire        flag,        // GEN: trails, ADD: include self, TUG: backward wins
    input  wire [3:0]  thr,         // CYC threshold
    input  wire [1:0]  k1,
    input  wire [1:0]  k2,
    input  wire [5:0]  inc,
    input  wire [2:0]  ga,          // mask turning: state multiplier,
    input  wire [1:0]  gs,          //   state shift,
    input  wire        fx,          //   bands along x,
    input  wire        fy,          //   bands along y,
    input  wire [1:0]  fsh,         //   band width 8 << fsh cells
    input  wire        fp,          //   instead of the bands: the direction away from the centre
    input  wire        speak,       // a neighbour counts when its own turned mask covers this cell
    input  wire        wet,         // the row above is already new

    output wire [AW-1:0] raddr,     // grid read (data returns 1 tick later)
    output wire [8:0]  rx,          // column of raddr
    input  wire [5:0]  rdata,
    output reg         we,
    output reg  [AW-1:0] waddr,
    output reg  [5:0]  wdata
);
    localparam [2:0] FAM_GEN = 3'd0, FAM_CYC = 3'd1, FAM_ADD = 3'd2, FAM_BZ = 3'd3,
                     FAM_TUG = 3'd4, FAM_TOPO = 3'd5;
    // The family only changes between worlds. A copy of its own keeps the long way from where it
    // is decoded out of the engine's paths.
    reg [2:0] fam_r = 0;
    reg [1:0] k1_r = 0, k2_r = 0;
    always @(posedge clk) begin fam_r <= fam; k1_r <= k1; k2_r <= k2; end
    wire is_tug  = fam_r[2] && !fam_r[0];
    wire is_topo = fam_r[2] &&  fam_r[0];
    localparam [AW-1:0] CEN_START = W + 2;         // p value whose tick loads the first centre

    // ------------------------------------------------------------ control
    reg        start_l = 0;
    reg        run = 0, run_d = 0;
    reg [AW-1:0] p = 0;
    reg [8:0]  xin = 0, xin_d = 0;
    reg        cen = 0;
    reg [8:0]  cx = 0;
    reg [7:0]  cy = 0;
    wire       last_c = cen && (cx == W - 1) && (cy == H - 1);
    // the centre of the next tick
    wire [8:0] cx_nx = !cen ? cx : (cx == W - 1) ? 9'd0 : cx + 9'd1;
    wire [7:0] cy_nx = (cen && cx == W - 1) ? cy + 8'd1 : cy;

    assign raddr = p;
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
                p   <= p + 1'b1;
                xin <= (xin == W - 1) ? 9'd0 : xin + 9'd1;
                if (p == CEN_START) cen <= 1'b1;
                cx <= cx_nx; cy <= cy_nx;
                if (last_c) begin run <= 1'b0; cen <= 1'b0; end
            end
        end
    end

    // ------------------------------------------------------------ window
    // The delay line gives, for the column of the cell just read, the cell one row up and the
    // cell two rows up. It takes the pair back six ticks later, when the cell that goes from
    // "one row up" to "two rows up" has been through the rule: its old value (c4) and its new
    // one (wdata) are both there then, and `wet` keeps the new one. The cell just read waits
    // those six ticks in b0..b2, d3..d5. Entries are addressed by the low bits of the read
    // pointer; a pair is written LB_OFF = W - 6 places ahead of where the pointer is, which is
    // where the pointer will be one row after its cell was read.
    localparam [8:0] LB_OFF = (W - 6) % 512;        // needs 8 <= W <= 506
    wire [11:0] lbq;
    reg  [5:0]  c4, d3, d4, d5;
    line_ram u_lb (.clk(clk), .we(ph), .waddr(p[8:0] + LB_OFF), .wdata({wet ? wdata : c4, d5}),
                   .raddr(p[8:0]), .rdata(lbq));

    reg [5:0] t0, t1, t2, m0, m1, m2, b0, b1, b2;   // *2 = left, *0 = right (newest)
    // how far each cell's own state turns the mask, worked out once as the cell enters the window
    function [2:0] turn(input [5:0] v, input [1:0] sh, input [2:0] mul);
        reg [2:0] s;
        begin
            s = (sh == 2'd0) ? v[2:0] : (sh == 2'd1) ? v[3:1] : (sh == 2'd2) ? v[4:2] : v[5:3];
            turn = (mul[0] ? s : 3'd0) + (mul[1] ? {s[1:0], 1'b0} : 3'd0) + (mul[2] ? {s[0], 2'b0} : 3'd0);
        end
    endfunction
    reg [2:0] tt0, tt1, tt2, tm0, tm1, tm2, tb0, tb1, tb2;
    always @(posedge clk) if (ph && run_d) begin
        d5 <= d4; d4 <= d3; d3 <= b2;
        b2 <= b1; b1 <= b0; b0 <= rdata;
        m2 <= m1; m1 <= m0; m0 <= lbq[5:0];
        t2 <= t1; t1 <= t0; t0 <= lbq[11:6];
        tb2 <= tb1; tb1 <= tb0; tb0 <= turn(rdata, gs, ga);
        tm2 <= tm1; tm1 <= tm0; tm0 <= turn(lbq[5:0], gs, ga);
        tt2 <= tt1; tt1 <= tt0; tt0 <= turn(lbq[11:6], gs, ga);
    end

    // ------------------------------------------------------------ S1: mirror edges
    wire xl = (cx == 0), xr = (cx == W - 1), yt = (cy == 0), yb = (cy == H - 1);
    wire [5:0] tl = xl ? t0 : t2, tr = xr ? t2 : t0;
    wire [5:0] ml = xl ? m0 : m2, mr = xr ? m2 : m0;
    wire [5:0] bl = xl ? b0 : b2, br = xr ? b2 : b0;

    reg [5:0] n [0:7];
    reg [5:0] c1, succ1, pred1;
    reg       v1 = 0;
    // The mask clockwise from north, turned for the centre: by its place and, unless the
    // neighbours do the turning (speak), by its own state.
    wire [7:0]  mring = {nmask[0], nmask[3], nmask[5], nmask[6], nmask[7], nmask[4], nmask[2], nmask[1]};
    wire [2:0]  hturn = (speak ? 3'd0 : tm1) + fld1;
    wire [15:0] mturn = {mring, mring} << hturn;
    reg  [7:0]  vring;
    // speak: the neighbours' turns for S2. Not speaking, every neighbour gets 4 there, which
    // selects the mask bit of its own place.
    wire [2:0] ttl = xl ? tt0 : tt2, ttr = xr ? tt2 : tt0;
    wire [2:0] tml = xl ? tm0 : tm2, tmr = xr ? tm2 : tm0;
    wire [2:0] tbl = xl ? tb0 : tb2, tbr = xr ? tb2 : tb0;
    reg  [2:0] nt [0:7];
    integer j;
    initial for (j = 0; j < 8; j = j + 1) nt[j] = 3'd4;
    // What the place of a cell adds to its turn, worked out one tick ahead: fld1 is that of the
    // centre. Bands, or the direction away from the middle of the grid. For the latter qx, qy say
    // how many cells the next centre lies from the two middle columns / rows (0 for those); W and
    // H must be even.
    wire [2:0] hx   = (fsh == 2'd0) ? cx_nx[5:3] : (fsh == 2'd1) ? cx_nx[6:4] : cx_nx[7:5];
    wire [2:0] hy   = (fsh == 2'd0) ? cy_nx[5:3] : (fsh == 2'd1) ? cy_nx[6:4] : cy_nx[7:5];
    reg [8:0] qx;
    reg [7:0] qy;
    reg       qr, qb;                 // right half, bottom half
    reg [2:0] fld1;
    wire      up_down = qy > {qx, 1'b0}, sideways = qx > {qy, 1'b0};
    wire [2:0] away = up_down ? {qb, 2'b00} : sideways ? {~qr, 2'b10} : {~qr, qb ~^ qr, 1'b1};
    // (what it depends on only changes on a tick, and ticks are at least two clocks apart)
    reg  [2:0] fld0;
    always @(posedge clk) fld0 <= fp ? away : (fx ? hx : 3'd0) + (fy ? hy : 3'd0);
    always @(posedge clk) if (ph) begin
        if (!run) begin
            qx <= W / 2 - 1; qy <= H / 2 - 1; qr <= 1'b0; qb <= 1'b0;
        end else if (p == CEN_START || cen) begin
            fld1 <= fld0;
            if (!qr) begin
                if (qx == 0) qr <= 1'b1; else qx <= qx - 9'd1;
            end else if (qx == W / 2 - 1) begin
                qr <= 1'b0;
                if (!qb) begin
                    if (qy == 0) qb <= 1'b1; else qy <= qy - 8'd1;
                end else qy <= qy + 8'd1;
            end else qx <= qx + 9'd1;
        end
    end

    always @(posedge clk) if (ph) begin
        n[0] <= yt ? bl : tl;  n[1] <= yt ? b1 : t1;  n[2] <= yt ? br : tr;
        n[3] <= ml;                                   n[4] <= mr;
        n[5] <= yb ? tl : bl;  n[6] <= yb ? t1 : b1;  n[7] <= yb ? tr : br;
        c1    <= m1;
        succ1 <= (m1 == nlast) ? 6'd0 : m1 + 6'd1;
        pred1 <= (m1 == 6'd0) ? nlast : m1 - 6'd1;
        vring <= mturn[15:8];
        if (!speak) for (j = 0; j < 8; j = j + 1) nt[j] <= 3'd4;
        else begin
            nt[0] <= yt ? tbl : ttl;  nt[1] <= yt ? tb1 : tt1;  nt[2] <= yt ? tbr : ttr;
            nt[3] <= tml;                                       nt[4] <= tmr;
            nt[5] <= yb ? ttl : tbl;  nt[6] <= yb ? tt1 : tb1;  nt[7] <= yb ? ttr : tbr;
        end
        v1    <= cen;
    end

    // ------------------------------------------------------------ S2: per-neighbour tests
    wire [5:0] target  = (fam_r == FAM_CYC || is_tug) ? succ1 : 6'd1;
    wire [5:0] target2 = is_tug ? pred1 : 6'd63;      // BZ: ill neighbours, TUG: one state behind
    reg [7:0] hit, nzb, illb;
    reg [6:0] ps [0:3];
    reg [5:0] c2, succ2, pred2;
    reg       v2 = 0;
    integer i;
    // The turned mask back in neighbour order. Neighbour i sits at place PLACE[i] of the ring;
    // when speaking it counts if the mask turned by its own turn too reaches from it to the
    // centre, which is bit (PLACE[i] + 4 - turn) of the ring.
    localparam [23:0] PLACE = {3'd3, 3'd4, 3'd5, 3'd2, 3'd6, 3'd1, 3'd0, 3'd7};
    wire [7:0]  vis;
    wire [5:0] nm [0:7];
    genvar gi, gk;
    generate for (gi = 0; gi < 8; gi = gi + 1) begin : g_vis
        wire [7:0] opt;
        for (gk = 0; gk < 8; gk = gk + 1) begin : g_opt
            assign opt[gk] = vring[(PLACE[3 * gi +: 3] + 4 - gk) & 7];
        end
        assign vis[gi] = opt[nt[gi]];
    end endgenerate
    generate for (gi = 0; gi < 8; gi = gi + 1) begin : g_nm
        assign nm[gi] = vis[gi] ? n[gi] : 6'd0;
    end endgenerate
    // Equality two bits at a time: three 4-input terms per comparison. Left to itself the
    // synthesiser builds each comparison as a 6-cell carry chain instead.
    wire [2:0] eqa [0:7] /* synthesis syn_keep = 1 */;
    wire [2:0] eqb [0:7] /* synthesis syn_keep = 1 */;
    generate for (gi = 0; gi < 8; gi = gi + 1) begin : g_eq
        assign eqa[gi] = {n[gi][5:4] == target[5:4],  n[gi][3:2] == target[3:2],  n[gi][1:0] == target[1:0]};
        assign eqb[gi] = {n[gi][5:4] == target2[5:4], n[gi][3:2] == target2[3:2], n[gi][1:0] == target2[1:0]};
    end endgenerate
    wire [7:0] hit_w;
    generate for (gi = 0; gi < 8; gi = gi + 1) begin : g_hw
        assign hit_w[gi] = vis[gi] && (&eqa[gi]);
    end endgenerate
    // TOPO: the matches clockwise from north, and where a match borders a non-match. Those
    // borders (twice the number of arcs) take the place of the second comparison.
    wire [7:0] hring = {hit_w[0], hit_w[3], hit_w[5], hit_w[6], hit_w[7], hit_w[4], hit_w[2], hit_w[1]};
    wire [7:0] edges_w = hring ^ {hring[0], hring[7:1]};
    always @(posedge clk) if (ph) begin
        for (i = 0; i < 8; i = i + 1) begin
            hit[i]  <= hit_w[i];
            nzb[i]  <= vis[i] && (n[i] != 6'd0);
            illb[i] <= is_topo ? edges_w[i] : vis[i] && (&eqb[i]);
        end
        ps[0] <= nm[0] + nm[1];  ps[1] <= nm[2] + nm[3];
        ps[2] <= nm[4] + nm[5];  ps[3] <= nm[6] + nm[7];
        c2 <= c1; succ2 <= succ1; pred2 <= pred1; v2 <= v1;
    end

    // ------------------------------------------------------------ S3: reduce
    function [3:0] pop8(input [7:0] b);
        pop8 = b[0] + b[1] + b[2] + b[3] + b[4] + b[5] + b[6] + b[7];
    endfunction
    reg [3:0] cnt, infc, illc;        // matches (TOPO: their shape), infected (non-zero, not ill), ill
    reg [3:0] scnt;                   // the index into smask: cnt, TUG: neighbours behind
    reg [9:0] tot;
    reg [5:0] c3, succ3, pred3;
    reg       v3 = 0;
    wire [3:0] cnt_w = pop8(hit), ill_w = pop8(illb);
    // TOPO: ill_w counts the borders
    wire [3:0] shape = {ill_w[3:1], (cnt_w[3] | cnt_w[2]) & ~ill_w[3]};
    always @(posedge clk) if (ph) begin
        cnt  <= is_topo ? shape : cnt_w;
        scnt <= is_topo ? shape : is_tug ? ill_w : cnt_w;
        infc <= pop8(nzb & ~illb);
        illc <= ill_w;
        tot  <= (ps[0] + ps[1]) + (ps[2] + ps[3]) + ((fam_r[1:0] == 2'd3 || flag) ? c2 : 6'd0);
        c3 <= c2; succ3 <= succ2; pred3 <= pred2; v3 <= v2;
    end

    // ------------------------------------------------------------ S4: rule
    wire       bhit = bmask[cnt];           // cnt <= 8
    wire       shit = smask[scnt];
    wire [4:0] heal = (infc >> k1_r) + (illc >> k2_r);
    wire [7:0] inf  = tot[9:3] + inc;
    reg  [5:0] nv;
    always @* begin
        casez (fam_r)
            FAM_GEN, 3'b1?1:            // and TOPO
                if (c3 == 6'd1)      nv = shit ? 6'd1 : succ3;
                else if (c3 == 6'd0) nv = bhit ? 6'd1 : 6'd0;
                else                 nv = (flag && bhit) ? 6'd1 : succ3;
            FAM_CYC: nv = (cnt >= thr) ? succ3 : c3;
            FAM_ADD: nv = (tot[5:0] + inc) & nlast;
            FAM_BZ:
                if (c3 == 6'd0)       nv = {1'b0, heal};
                else if (c3 == 6'd63) nv = 6'd0;
                else                  nv = (inf > 8'd63) ? 6'd63 : inf[5:0];
            default:                    // 3'b1?0, TUG
                if (flag) nv = shit ? pred3 : bhit ? succ3 : c3;
                else      nv = bhit ? succ3 : shit ? pred3 : c3;
        endcase
    end

    reg        v4 = 0, v5 = 0;
    reg [15:0] chg = 0;
    always @(posedge clk) begin
        done <= 1'b0;
        if (ph) begin
            we    <= v3;
            wdata <= nv;
            c4    <= c3;
            v4    <= v3;
            v5    <= v4;
            if (v4 && wdata != c4) chg <= chg + 16'd1;
            if (v4) waddr <= waddr + 1'b1;
            if (v5 && !v4) begin            // last cell has been written and counted
                done <= 1'b1; changed <= chg; chg <= 0; waddr <= 0;
            end
        end else begin
            we <= 1'b0;
        end
        if (!busy_r) waddr <= 0;
    end

    reg busy_r = 0;
    always @(posedge clk) busy_r <= run | run_d | cen | v1 | v2 | v3 | v4 | v5 | we;
    assign busy = run | busy_r;
endmodule
