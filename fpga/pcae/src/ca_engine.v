// Streaming in-place cellular automaton sweep.
//
// One pass reads the grid in raster order (one cell per `ph` tick), keeps two
// rows in a delay line to form a 3x3 window, and writes each new cell back to
// its own address ~323 ticks after the read pointer has passed it. Nothing
// later in the pass still needs the old value from the grid RAM, so a second
// frame buffer is not required. Edges mirror (x=-1 is x=1, y=-1 is y=1).
//
// One shared neighbourhood unit (masked match count, sum, non-zero count,
// saturated count) feeds four rule families:
//   0 GEN  Generations / Life-like  (B/S masks, N states, optional trails)
//   1 CYC  cyclic                   (N states, threshold)
//   2 ADD  additive mod 2^k         (fractal quilts)
//   3 BZ   hodgepodge excitable medium (division-free variant)
module ca_engine #(
    parameter W = 320,
    parameter H = 180
) (
    input  wire        clk,
    input  wire        ph,          // sweep slot: all state advances only when ph=1
    input  wire        start,       // 1-clock pulse, any phase
    output wire        busy,
    output reg         done,        // 1-clock pulse after the last write
    output reg  [15:0] changed,     // cells that changed in the last pass

    input  wire [1:0]  fam,
    input  wire [7:0]  nmask,       // NW N NE W E SW S SE = bits 0..7
    input  wire [5:0]  nlast,       // N-1 (GEN/CYC), 2^k-1 (ADD)
    input  wire [8:0]  bmask,
    input  wire [8:0]  smask,
    input  wire        flag,        // GEN: trails, ADD: include self
    input  wire [3:0]  thr,         // CYC threshold
    input  wire [1:0]  k1,
    input  wire [1:0]  k2,
    input  wire [5:0]  inc,

    output wire [15:0] raddr,       // grid read (data returns 1 tick later)
    input  wire [5:0]  rdata,
    output reg         we,
    output reg  [15:0] waddr,
    output reg  [5:0]  wdata
);
    localparam FAM_GEN = 2'd0, FAM_CYC = 2'd1, FAM_ADD = 2'd2, FAM_BZ = 2'd3;
    localparam [15:0] CEN_START = W + 2;           // p value whose tick loads the first centre

    // ------------------------------------------------------------ control
    reg        start_l = 0;
    reg        run = 0, run_d = 0;
    reg [15:0] p = 0;
    reg [8:0]  xin = 0, xin_d = 0;
    reg        cen = 0;
    reg [8:0]  cx = 0;
    reg [7:0]  cy = 0;
    wire       last_c = cen && (cx == W - 1) && (cy == H - 1);

    assign raddr = p;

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
                p   <= p + 16'd1;
                xin <= (xin == W - 1) ? 9'd0 : xin + 9'd1;
                if (p == CEN_START) cen <= 1'b1;
                if (cen) begin
                    if (cx == W - 1) begin cx <= 0; cy <= cy + 8'd1; end
                    else cx <= cx + 9'd1;
                end
                if (last_c) begin run <= 1'b0; cen <= 1'b0; end
            end
        end
    end

    // ------------------------------------------------------------ window
    wire [11:0] lbq;
    line_ram u_lb (.clk(clk), .we(ph & run_d), .addr(xin_d),
                   .wdata({lbq[5:0], rdata}), .rdata(lbq));

    reg [5:0] t0, t1, t2, m0, m1, m2, b0, b1, b2;   // *2 = left, *0 = right (newest)
    always @(posedge clk) if (ph && run_d) begin
        b2 <= b1; b1 <= b0; b0 <= rdata;
        m2 <= m1; m1 <= m0; m0 <= lbq[5:0];
        t2 <= t1; t1 <= t0; t0 <= lbq[11:6];
    end

    // ------------------------------------------------------------ S1: mirror edges
    wire xl = (cx == 0), xr = (cx == W - 1), yt = (cy == 0), yb = (cy == H - 1);
    wire [5:0] tl = xl ? t0 : t2, tr = xr ? t2 : t0;
    wire [5:0] ml = xl ? m0 : m2, mr = xr ? m2 : m0;
    wire [5:0] bl = xl ? b0 : b2, br = xr ? b2 : b0;

    reg [5:0] n [0:7];
    reg [5:0] c1, succ1;
    reg       v1 = 0;
    always @(posedge clk) if (ph) begin
        n[0] <= yt ? bl : tl;  n[1] <= yt ? b1 : t1;  n[2] <= yt ? br : tr;
        n[3] <= ml;                                   n[4] <= mr;
        n[5] <= yb ? tl : bl;  n[6] <= yb ? t1 : b1;  n[7] <= yb ? tr : br;
        c1    <= m1;
        succ1 <= (m1 == nlast) ? 6'd0 : m1 + 6'd1;
        v1    <= cen;
    end

    // ------------------------------------------------------------ S2: per-neighbour tests
    wire [5:0] target = (fam == FAM_CYC) ? succ1 : 6'd1;
    reg [7:0] hit, nzb, illb;
    reg [6:0] ps [0:3];
    reg [5:0] c2, succ2;
    reg       v2 = 0;
    integer i;
    wire [5:0] nm [0:7];
    genvar gi;
    generate for (gi = 0; gi < 8; gi = gi + 1) begin : g_nm
        assign nm[gi] = nmask[gi] ? n[gi] : 6'd0;
    end endgenerate
    always @(posedge clk) if (ph) begin
        for (i = 0; i < 8; i = i + 1) begin
            hit[i]  <= nmask[i] && (n[i] == target);
            nzb[i]  <= nmask[i] && (n[i] != 6'd0);
            illb[i] <= nmask[i] && (n[i] == 6'd63);
        end
        ps[0] <= nm[0] + nm[1];  ps[1] <= nm[2] + nm[3];
        ps[2] <= nm[4] + nm[5];  ps[3] <= nm[6] + nm[7];
        c2 <= c1; succ2 <= succ1; v2 <= v1;
    end

    // ------------------------------------------------------------ S3: reduce
    function [3:0] pop8(input [7:0] b);
        pop8 = b[0] + b[1] + b[2] + b[3] + b[4] + b[5] + b[6] + b[7];
    endfunction
    reg [3:0] cnt, infc, illc;        // matches, infected (non-zero, not ill), ill
    reg [9:0] tot;
    reg [5:0] c3, succ3;
    reg       v3 = 0;
    always @(posedge clk) if (ph) begin
        cnt  <= pop8(hit);
        infc <= pop8(nzb & ~illb);
        illc <= pop8(illb);
        tot  <= (ps[0] + ps[1]) + (ps[2] + ps[3]) + ((fam == FAM_BZ || flag) ? c2 : 6'd0);
        c3 <= c2; succ3 <= succ2; v3 <= v2;
    end

    // ------------------------------------------------------------ S4: rule
    wire       bhit = bmask[cnt];           // cnt <= 8
    wire       shit = smask[cnt];
    wire [4:0] heal = (infc >> k1) + (illc >> k2);
    wire [7:0] inf  = tot[9:3] + inc;
    reg  [5:0] nv;
    always @* begin
        case (fam)
            FAM_GEN:
                if (c3 == 6'd1)      nv = shit ? 6'd1 : succ3;
                else if (c3 == 6'd0) nv = bhit ? 6'd1 : 6'd0;
                else                 nv = (flag && bhit) ? 6'd1 : succ3;
            FAM_CYC: nv = (cnt >= thr) ? succ3 : c3;
            FAM_ADD: nv = tot[5:0] & nlast;
            default:
                if (c3 == 6'd0)       nv = {1'b0, heal};
                else if (c3 == 6'd63) nv = 6'd0;
                else                  nv = (inf > 8'd63) ? 6'd63 : inf[5:0];
        endcase
    end

    reg        v4 = 0, v5 = 0;
    reg [5:0]  c4;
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
            if (v4) waddr <= waddr + 16'd1;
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
