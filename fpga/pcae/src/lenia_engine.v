// Lenia, one generation per pass. Bit-exact with HwLenia.step() in model/v2/world.py.
//
// A cell is 0..255. Its neighbourhood level is the sum U of the 27 x 27 cells around it, each times
// a 4-bit kernel weight; the grid wraps around at all four edges. Then
//   idx   = min(U * inv >> 26, 1023)                     inv scales the kernel's full sum to 1024
//   z     = min(|idx - mu| * isig >> 8, 255)
//   cell' = clip(cell + (BELL[z] * dt + 64 >> 7), 0, 255)
// which is the model's 1024-entry growth table, worked out per cell.
//
// The rows a pass needs come from the PSRAM in the order H-13 .. H-1, 0 .. H-1, 0 .. 12 ("sequence
// rows" 0 .. H+25) into a store of 32 rows; row q of the result is made from sequence rows
// q .. q+26 while the next rows are already coming in. Sequence row r sits in slot r mod 32.
//
// A row is made column by column, W + 26 of them, starting 13 columns to the left of the grid
// (that is, at its right edge). A column costs 15 clocks: one read of the centre cell of the result
// that this column completes, then 14 reads of two cells each, i rows above and below the centre
// row. Their sum goes through 14 multiply-accumulate units, one per column distance of the kernel
// (the kernels are symmetric); two weights share one 18-bit multiplier. At the end of a column the
// 14 sums go into a chain of 26 running totals, one for each result still short of columns.
module lenia_engine #(
    parameter W = 400,
    parameter H = 240
) (
    input  wire        clk,
    input  wire        start,       // 1-clock pulse: a pass begins
    output reg         done = 0,    // 1-clock pulse: every row has been handed over
    input  wire        hold,        // the taker of the results cannot take a row now

    input  wire [3:0]  kern,        // index of the kernel
    input  wire [9:0]  mu,
    input  wire [10:0] isig,
    input  wire [5:0]  dt,

    // the row store is filled from outside
    input  wire        in_we,
    input  wire [4:0]  in_slot,
    input  wire [8:0]  in_x,
    input  wire [7:0]  in_d,
    input  wire [8:0]  loaded,      // sequence rows complete in the store
    output wire [8:0]  row,         // the row of the result being made

    output reg         we = 0,      // results, row by row, left to right
    output reg  [7:0]  wdata
);
    // ------------------------------------------------------------ control
    localparam [2:0] S_IDLE = 3'd0, S_WAIT = 3'd1, S_COL = 3'd2, S_DRAIN = 3'd3, S_GAP = 3'd4;
    reg [2:0] st = S_IDLE;
    reg [8:0] q = 0;                // row of the result
    reg [8:0] c = 0;                // column step, 0 .. W+25
    reg [8:0] xcol = 0;             // its grid column, (c - 13) mod W
    reg [8:0] xout = 0;             // the column of the result it completes, c - 26
    reg [3:0] sl = 0;               // 0: centre read, 1..14: rows i = sl - 1
    reg [8:0] ocnt = 0;             // results of this row handed over
    reg [1:0] gap = 0;
    assign row = q;

    wire [8:0] cen  = q + 9'd13;                    // sequence row of the centre
    wire [3:0] i    = sl - 4'd1;
    wire       step = (st == S_COL) && !in_we;      // the store's first port is busy during a write
    wire       outc = (c >= 9'd26);
    wire [13:0] adr_a = (sl == 4'd0) ? {cen[4:0], xout} : {cen[4:0] - {1'b0, i}, xcol};
    wire [13:0] adr_b = {cen[4:0] + {1'b0, i}, xcol};

    always @(posedge clk) begin
        done <= 1'b0;
        case (st)
            S_IDLE: if (start) begin q <= 0; st <= S_WAIT; end
            S_WAIT: if (!hold) begin
                if (q == H) begin done <= 1'b1; st <= S_IDLE; end
                else if (loaded >= q + 9'd27) begin
                    c <= 0; xcol <= W - 13; xout <= 0; sl <= 0; ocnt <= 0; st <= S_COL;
                end
            end
            S_COL: if (step) begin
                if (sl == 4'd14) begin
                    sl <= 0;
                    c  <= c + 9'd1;
                    xcol <= (xcol == W - 1) ? 9'd0 : xcol + 9'd1;
                    if (outc) xout <= xout + 9'd1;
                    if (c == W + 25) st <= S_DRAIN;
                end else sl <= sl + 4'd1;
            end
            S_DRAIN: if (ocnt == W) begin q <= q + 9'd1; gap <= 2'd3; st <= S_GAP; end
            S_GAP: begin                             // time for `hold` to rise
                gap <= gap - 2'd1;
                if (gap == 0) st <= S_WAIT;
            end
            default: st <= S_IDLE;
        endcase
        if (we) ocnt <= ocnt + 9'd1;
    end

    // ------------------------------------------------------------ row store: 32 rows of 512 cells
    wire [13:0] aa = in_we ? {in_slot, in_x} : adr_a;
    wire [7:0]  qa_blk [0:7];
    wire [7:0]  qb_blk [0:7];
    // (the blocks register their outputs: a cell is there two clocks after its address)
    reg  [2:0]  blk_a0 = 0, blk_b0 = 0, blk_a = 0, blk_b = 0;
    always @(posedge clk) begin
        blk_a0 <= aa[13:11]; blk_b0 <= adr_b[13:11];
        blk_a  <= blk_a0;    blk_b  <= blk_b0;
    end
    genvar g;
    generate for (g = 0; g < 8; g = g + 1) begin : g_store
        wire [15:0] doa, dob;
        DPB #(
            .READ_MODE0(1'b1), .READ_MODE1(1'b1), .WRITE_MODE0(2'b00), .WRITE_MODE1(2'b00),
            .BIT_WIDTH_0(8), .BIT_WIDTH_1(8), .BLK_SEL_0(g), .BLK_SEL_1(g), .RESET_MODE("SYNC")
        ) u_ram (
            .CLKA(clk), .CEA(1'b1), .OCEA(1'b1), .RESETA(1'b0), .WREA(in_we), .BLKSELA(aa[13:11]),
            .ADA({aa[10:0], 3'b000}), .DIA({8'b0, in_d}), .DOA(doa),
            .CLKB(clk), .CEB(1'b1), .OCEB(1'b1), .RESETB(1'b0), .WREB(1'b0), .BLKSELB(adr_b[13:11]),
            .ADB({adr_b[10:0], 3'b000}), .DIB(16'b0), .DOB(dob)
        );
        assign qa_blk[g] = doa[7:0];
        assign qb_blk[g] = dob[7:0];
    end endgenerate
    wire [7:0] qa = qa_blk[blk_a], qb = qb_blk[blk_b];

    wire [55:0] kq;
    wire [17:0] inv;
    lenia_kern u_kern (.clk(clk), .kern(kern), .i(i), .w(kq), .inv(inv));

    // ------------------------------------------------------------ the sums of a column
    // stage 1: the store and the kernel table answer, two clocks after the address
    reg f0_v = 0, f0_first = 0, f0_last = 0, f0_cen = 0, f0_out = 0;
    reg f1_v = 0, f1_first = 0, f1_last = 0, f1_cen = 0, f1_out = 0;
    reg [55:0] kq1;
    always @(posedge clk) begin
        f0_v     <= step && (sl != 4'd0);
        f0_first <= (sl == 4'd1);
        f0_last  <= (sl == 4'd14);
        f0_cen   <= step && (sl == 4'd0);
        f0_out   <= outc;
        f1_v <= f0_v; f1_first <= f0_first; f1_last <= f0_last; f1_cen <= f0_cen; f1_out <= f0_out;
        kq1  <= kq;
    end
    // stage 2: the two rows together (the centre row only once)
    reg [8:0]  s2;
    reg [55:0] k2;
    reg [7:0]  cen_new;             // the centre cell of the column in the making
    reg f2_v = 0, f2_first = 0, f2_last = 0, f2_out = 0;
    always @(posedge clk) begin
        s2 <= f1_first ? {1'b0, qa} : {1'b0, qa} + {1'b0, qb};
        k2 <= kq1;
        if (f1_cen) cen_new <= qa;
        f2_v <= f1_v; f2_first <= f1_first; f2_last <= f1_last; f2_out <= f1_out;
    end
    // stage 3: times the weights, two to a multiplier
    reg [25:0] p3 [0:6];
    reg f3_v = 0, f3_first = 0, f3_last = 0, f3_out = 0;
    integer u;
    always @(posedge clk) begin
        for (u = 0; u < 7; u = u + 1) p3[u] <= s2 * {k2[8 * u + 4 +: 4], 9'b0, k2[8 * u +: 4]};
        f3_v <= f2_v; f3_first <= f2_first; f3_last <= f2_last; f3_out <= f2_out;
    end
    // stage 4: accumulate. `fin` is the clock in which the sums of a column are complete.
    reg [16:0] acc [0:13];
    reg [7:0]  cen_cur;
    reg        fin = 0, fin_out = 0;
    integer j;
    always @(posedge clk) begin
        for (j = 0; j < 14; j = j + 1) begin
            if (fin) acc[j] <= 17'd0;
            else if (f3_v) acc[j] <= acc[j] + (j[0] ? p3[j >> 1][25:13] : p3[j >> 1][12:0]);
        end
        if (f3_v && f3_first) cen_cur <= cen_new;
        fin     <= f3_v && f3_last;
        fin_out <= f3_out;
    end
    initial for (j = 0; j < 14; j = j + 1) acc[j] = 17'd0;

    // ------------------------------------------------------------ the running totals
    // tot[k] is, of the result k + 1 columns behind the newest, the part that the columns so far
    // have brought. A column with sums acc[d] (d = column distance) completes the oldest result and
    // adds acc[|k + 1 - 13|] to the others as they move one place on.
    reg [19:0] tot [0:25];
    reg [19:0] U;
    reg [7:0]  g1_a;
    reg        g1_v = 0;
    integer k;
    always @(posedge clk) begin
        if (fin) begin
            U <= tot[0] + acc[13];
            for (k = 0; k < 25; k = k + 1) tot[k] <= tot[k + 1] + acc[(k < 12) ? 12 - k : k - 12];
            tot[25] <= acc[13];
            g1_a <= cen_cur;
        end
        g1_v <= fin && fin_out;
    end

    // ------------------------------------------------------------ growth
    reg [27:0] ph2, pl2;
    reg [7:0]  g2_a; reg g2_v = 0;
    wire [38:0] ui_w = {1'b0, ph2, 10'b0} + {11'b0, pl2};
    reg [9:0]  idx3;
    reg [7:0]  g3_a; reg g3_v = 0;
    reg [9:0]  d4;
    reg [7:0]  g4_a; reg g4_v = 0;
    reg [20:0] pz5;
    reg [7:0]  g5_a; reg g5_v = 0;
    wire [7:0] z_w = (|pz5[20:16]) ? 8'd255 : pz5[15:8];
    wire signed [7:0] bell;
    lenia_bell u_bell (.clk(clk), .a(z_w), .q(bell));
    reg [7:0]  g6_a; reg g6_v = 0;
    reg signed [7:0]  bell6b;
    reg [7:0]  g6b_a; reg g6b_v = 0;
    reg signed [14:0] gm6c;
    reg [7:0]  g6c_a; reg g6c_v = 0;
    wire signed [6:0]  dt_s = {1'b0, dt};
    wire signed [14:0] gr_w = gm6c + 15'sd64;
    reg signed [7:0] gr7;
    reg [7:0]  g7_a; reg g7_v = 0;
    wire signed [9:0] na_w = $signed({2'b0, g7_a}) + gr7;
    always @(posedge clk) begin
        ph2 <= U[19:10] * inv;   pl2 <= U[9:0] * inv;                   g2_a <= g1_a; g2_v <= g1_v;
        idx3 <= (|ui_w[38:36]) ? 10'd1023 : ui_w[35:26];                g3_a <= g2_a; g3_v <= g2_v;
        d4  <= (idx3 > mu) ? idx3 - mu : mu - idx3;                     g4_a <= g3_a; g4_v <= g3_v;
        pz5 <= d4 * isig;                                               g5_a <= g4_a; g5_v <= g4_v;
        /* the bell table answers */                                    g6_a <= g5_a; g6_v <= g5_v;
        bell6b <= bell;                                                 g6b_a <= g6_a; g6b_v <= g6_v;
        gm6c <= bell6b * dt_s;                                          g6c_a <= g6b_a; g6c_v <= g6b_v;
        gr7 <= gr_w[14:7];                                              g7_a <= g6c_a; g7_v <= g6c_v;
        wdata <= na_w[9] ? 8'd0 : na_w[8] ? 8'd255 : na_w[7:0];
        we    <= g7_v;
    end
endmodule
