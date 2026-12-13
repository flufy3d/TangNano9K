// PCAE core, second generation: the cell grid lives in the PSRAM.
//
// W x H cells (400 x 240), one 32-bit PSRAM word per cell, shown 2x on an 800 x 480 raster
// (or as 800 x 480 in a wider one, X_OFF pixels in from the left, with black beside it).
// `clk` is the memory clock, twice the pixel clock; video is produced on every other clock.
//
// The grid exists twice. A generation reads the front copy row by row into a row buffer,
// lets the v1 rule engine (ca_engine) run over it, collects the engine's output in a second
// row buffer and writes that to the back copy. The copies swap at the next vertical blank, so
// the screen never shows a half-finished generation. The display takes its rows from the
// front copy too, one row per two scan lines, into a small line store.
//
// The engine is the v1 one as it is: it only moves on `ph` ticks, so it is simply held
// whenever it would read a row that is not in the row buffer yet, or when the output row
// buffer is full and has to go to the PSRAM first.
//
// Continuous worlds have engines of their own in place of ca_engine and run one generation after
// the other without waiting for the screen. There are four grid copies, so that a pass always
// finds one to write that is neither on screen nor waiting to be shown nor being read.
//   Rule family 6, Gray-Scott (gs_engine): a cell is the whole word, {u, v} of 16 bits each. A
//   generation is several passes (the rule word's thr field), each from one copy to another. On
//   screen the world is the tone min(255, 3 * v / 256) through the seed's palette.
//   Rule family 7, Lenia (lenia_engine): a cell is a byte, which is its tone. The engine keeps the
//   27 rows it works on in a store of its own, so the rows go from the PSRAM straight to it, 13
//   rows from the far edge first and last (the grid wraps around).
module pcae2_core #(
    parameter W = 400, H = 240,
    parameter H_ACT = 800, H_FP = 210, H_SYNC = 20, H_BP = 26,
    parameter V_ACT = 480, V_FP = 22,  V_SYNC = 10, V_BP = 13,
    parameter X_OFF = 0,                                   // black pixels left of the picture (even)
    parameter SYNC_POS = 0,                                // 1: active-high sync
    parameter [31:0] BOOT_SEED = 32'd0
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        btn_prev_n,
    input  wire        btn_next_n,
    output wire [5:0]  led_n,
    output reg         pclk = 0,        // pixel clock; the video outputs change as it rises
    output reg  [23:0] rgb,
    output reg         de,
    output reg         hs,
    output reg         vs,
    output reg  [1:0]  dith,            // 2x2 ordered-dither index of the pixel on rgb

    // remote control and check: a pulse on x_prev / x_next acts like a button press, x_again
    // builds the current seed's world again, and while x_ovr is high a world takes its rule
    // from x_rule (the rule word of seed_ctrl) instead of the seed. After every generation gen_stb pulses with its number since the seed was loaded and a
    // checksum over its cells in raster order (gen_hash() in model/ca_core.py)
    input  wire        x_prev,
    input  wire        x_next,
    input  wire        x_again,
    input  wire        x_ovr,
    input  wire [63:0] x_rule,
    output wire [31:0] cur_seed,
    output reg         gen_stb = 0,
    output reg  [15:0] gen_no = 0,
    output reg  [31:0] gen_hash = 0,

    // psram.v
    input  wire        m_busy,
    output wire        m_start,
    output wire        m_rw,
    output wire [20:0] m_addr,
    output wire [6:0]  m_len,
    input  wire        m_wreq,
    output wire [31:0] m_wdata,
    input  wire [31:0] m_rdata,
    input  wire        m_rvalid
);
    localparam H_TOT = H_ACT + H_FP + H_SYNC + H_BP;
    localparam V_TOT = V_ACT + V_FP + V_SYNC + V_BP;
    // hcnt is the "fetch" coordinate: pixel X leaves on rgb when hcnt = X + LAT
    // (line store 1 clock + palette 7 clocks + output register and a clock to spare, 10 clocks = 5 pixels).
    localparam LAT = 5;

    always @(posedge clk) pclk <= ~pclk;
    wire pe = ~pclk;                          // video registers move in these clocks

    // ------------------------------------------------------------ video timing
    reg [10:0] hcnt = 0;
    reg [9:0]  vcnt = 0;
    wire h_end = (hcnt == H_TOT - 1);
    always @(posedge clk) if (pe) begin
        hcnt <= h_end ? 11'd0 : hcnt + 11'd1;
        if (h_end) vcnt <= (vcnt == V_TOT - 1) ? 10'd0 : vcnt + 10'd1;
    end
    // gx: the fetch coordinate within the picture
    wire [10:0] gx;
    generate if (X_OFF == 0) begin : g_gx0
        assign gx = hcnt;
    end else begin : g_gx
        reg [10:0] gxc = 11'd0 - X_OFF;
        always @(posedge clk) if (pe) gxc <= h_end ? 11'd0 - X_OFF : gxc + 11'd1;
        assign gx = gxc;
    end endgenerate
    wire v_act = (vcnt < V_ACT);
    always @(posedge clk) if (pe) begin
        de <= v_act && (hcnt >= LAT - 1) && (hcnt < H_ACT + LAT - 1);
        hs <= ((hcnt >= H_ACT + H_FP + LAT - 1) && (hcnt < H_ACT + H_FP + H_SYNC + LAT - 1)) ^ (SYNC_POS == 0);
        vs <= ((vcnt >= V_ACT + V_FP) && (vcnt < V_ACT + V_FP + V_SYNC)) ^ (SYNC_POS == 0);
        dith <= {~hcnt[0] ^ vcnt[0], vcnt[0]};          // LAT is odd
    end
    wire line_tick  = pe && h_end;
    reg  frame_tick = 0;                      // one clock into vertical blanking
    always @(posedge clk) frame_tick <= line_tick && (vcnt == V_ACT - 1);

    // ------------------------------------------------------------ buttons / seed
    reg [31:0] seed = BOOT_SEED;
    reg [2:0]  bp = 3'b111, bn = 3'b111;      // synchronised, active low
    reg [5:0]  hold_cnt = 0;
    reg        load = 0, booted = 0;
    reg [7:0]  osd_cnt = 0;
    wire prev = ~bp[2], next = ~bn[2];
    reg  prev_d = 0, next_d = 0;
    reg  xp = 0, xn = 0, xa = 0;
    assign cur_seed = seed;
    wire seed_down = (xp ^ xn) ? xp : prev;             // one adder for both directions
    wire [31:0] seed_step = seed + {{31{seed_down}}, 1'b1};
    always @(posedge clk) begin
        load <= 1'b0;
        if (x_prev) xp <= 1'b1;
        if (x_next) xn <= 1'b1;
        if (x_again) xa <= 1'b1;
        if (rst) begin
            booted <= 1'b0;
        end else if (!booted) begin
            booted <= 1'b1; load <= 1'b1; osd_cnt <= 8'd240;
        end else if (frame_tick) begin           // 60 Hz sampling doubles as debounce
            bp <= {bp[1:0], btn_prev_n};
            bn <= {bn[1:0], btn_next_n};
            prev_d <= prev; next_d <= next;
            if (osd_cnt != 0) osd_cnt <= osd_cnt - 8'd1;
            xp <= 1'b0; xn <= 1'b0; xa <= 1'b0;
            if (xp ^ xn) begin
                seed <= seed_step;
                load <= 1'b1; osd_cnt <= 8'd240;
            end else if (xa) begin
                load <= 1'b1; osd_cnt <= 8'd240;
            end else if (prev ^ next) begin
                hold_cnt <= (hold_cnt == 6'd39) ? 6'd32 : hold_cnt + 6'd1;
                if ((prev && !prev_d) || (next && !next_d) || hold_cnt == 6'd39) begin
                    seed <= seed_step;
                    load <= 1'b1; osd_cnt <= 8'd240;
                end
            end else hold_cnt <= 0;
        end
    end
    assign led_n = ~seed[5:0];

    // ------------------------------------------------------------ world
    wire        w_busy, iwe, eng_done, eng_we;
    wire [16:0] iaddr;
    wire [8:0]  eng_rx;
    wire [7:0]  idata;
    wire [31:0] eng_wdata, in_q;
    wire [2:0]  fam, ga;
    wire [1:0]  k1, k2, pcycle, gs, fsh;
    wire [7:0]  nmask, pk, tstep, ph_r, ph_g, ph_b;
    wire [5:0]  nlast, inc;
    wire [8:0]  bmask, smask;
    wire [3:0]  thr;
    wire [2:0]  spd, pperm, pf2;
    wire        flag, pstyle, zblack, grid, fx, fy, wet, fp, speak;
    reg         eng_start = 0;
    // a grid copy that is none of the three
    function [1:0] spare(input [1:0] a, input [1:0] b, input [1:0] c);
        spare = (a != 2'd0 && b != 2'd0 && c != 2'd0) ? 2'd0 : (a != 2'd1 && b != 2'd1 && c != 2'd1) ? 2'd1 :
                (a != 2'd2 && b != 2'd2 && c != 2'd2) ? 2'd2 : 2'd3;
    endfunction

    localparam [2:0] FAM_GS = 3'd6, FAM_LENIA = 3'd7;
    wire        is_gs  = (fam == FAM_GS), is_len = (fam == FAM_LENIA);
    wire        cont   = is_gs | is_len;                   // a continuous world
    reg  [1:0]  eng_sel = 0;          // the engine of the pass in progress: 0 ca, 1 gs, 2 lenia
    reg  [1:0]  front = 0;            // the grid copy on screen
    reg  [1:0]  newest = 0;           // the copy with the latest complete generation
    reg  [1:0]  src = 0, dst = 0;     // the pass in progress reads src and writes dst
    reg         gen_run = 0;          // a generation is under way (also between its passes)
    reg  [3:0]  sub_left = 0;         // passes of it still to start
    reg         pass_run = 0;         // a pass is being computed
    reg         flip_pending = 0;     // a generation is complete in `newest` and not on screen yet
    reg         out_full = 0;         // the output row buffer holds a whole row
    wire        idle = !w_busy && !pass_run && !out_full && !eng_start;      // a pass may start
    reg         out_soup = 0;         // the row in the output row buffer is soup: it goes to the front copy
    reg  [2:0]  fdiv = 0;
    reg  [15:0] gens = 1;             // number of the generation being computed
    reg  [31:0] hash = 0;
    reg  [15:0] frame = 0;
    // The additive family adds inc to every cell in every generation ("flow"). The colours turn
    // back by as much, so that a value keeps its colour while it travels.
    reg  [7:0]  toff = 0;             // palette steps the generation on screen has been turned

    seed_ctrl #(.W(W), .H(H), .AW(17), .LENIA(1)) u_seed (
        .clk(clk), .load(load), .seed(seed), .resoup(1'b0),
        .hold(pass_run | out_full), .pause(out_full), .ovr(x_ovr), .ovr_rule(x_rule), .busy(w_busy),
        .iwe(iwe), .iaddr(iaddr), .idata(idata),
        .fam(fam), .nmask(nmask), .nlast(nlast), .bmask(bmask), .smask(smask), .flag(flag),
        .thr(thr), .k1(k1), .k2(k2), .inc(inc),
        .ga(ga), .gs(gs), .fx(fx), .fy(fy), .fsh(fsh), .wet(wet), .fp(fp), .speak(speak), .spd(spd),
        .pk(pk), .tstep(tstep), .pstyle(pstyle), .zblack(zblack), .pperm(pperm), .pcycle(pcycle), .grid(grid),
        .ph_r(ph_r), .ph_g(ph_g), .ph_b(ph_b), .pf2(pf2)
    );

    // The engine may tick when the row it reads is in the input buffer and the output
    // buffer has room. It takes the cell at its read address one tick after it has moved on to the
    // next address (the v1 grid RAM answered that late), so the input buffer is read at the
    // address of one tick ago: rx_t is the column the next tick will take.
    reg  [8:0] rx_t = 0, rx_d = 0;
    reg        rx_t0 = 1, rx_dl = 0;  // rx_t == 0, rx_d == W - 1
    reg  [8:0] ry = 0;                // its row (H and above: nothing real)
    reg  [7:0] in_row = 0;
    reg        in_ok = 0;
    // Lenia: ry counts the rows handed to its store, of the H + 26 a pass takes; prow is the
    // next one's row in the grid. The store has room for 32 from the row the engine is making.
    reg  [7:0] prow = 0;
    wire [8:0] len_row;
    wire [8:0] len_ahead = ry - len_row;
    // Registered: it may be a clock behind ry, so it asks for a row only while fewer than 31
    // are held, and the one row it can then be late by still fits.
    reg        len_need = 0;
    always @(posedge clk) len_need <= (ry < H + 26) && (len_ahead < 9'd31);
    wire       need_in = pass_run && (eng_sel[1] ? len_need
                                                 : (ry < H) && !(in_ok && in_row == ry[7:0]));
    // `go` is decided one clock ahead, from what the tick just taken is about to change:
    // the read position wrapping into the next row, the output buffer filling up.
    wire       wrap_now = rx_t0 && rx_dl;
    wire [8:0] ry_p1    = ry + 9'd1;
    wire [8:0] ry_nx    = wrap_now ? ry_p1 : ry;
    wire       in_cur   = (ry >= H)    || (in_ok && in_row == ry[7:0]);
    wire       in_inc   = (ry_p1 >= H) || (in_ok && in_row == ry_p1[7:0]);
    wire       in_nx    = wrap_now ? in_inc : in_cur;
    wire       o_we, o_last;
    reg        go = 0;
    always @(posedge clk) go <= pass_run && !eng_sel[1] && in_nx && !out_full && !(o_we && o_last);
    wire       ph = pe && go;

    // row transfers (further down): what the one in progress is for, and its column
    localparam [1:0] K_DISP = 2'd0, K_IN = 2'd1, K_OUT = 2'd2;
    reg  [1:0]  xf_kind = 0;
    wire [8:0]  xf_x, xf_xa;

    wire        ca_done, ca_we, gs_done, gs_we, len_done, len_we;
    wire [8:0]  ca_rx, gs_rx;
    wire [5:0]  ca_wdata;
    wire [31:0] gs_wdata;
    wire [7:0]  len_wdata;
    ca_engine #(.W(W), .H(H), .AW(17)) u_eng (
        .clk(clk), .ph(ph), .start(eng_start && eng_sel == 2'd0), .busy(), .done(ca_done), .changed(),
        .fam(fam), .nmask(nmask), .nlast(nlast), .bmask(bmask), .smask(smask), .flag(flag),
        .thr(thr), .k1(k1), .k2(k2), .inc(inc),
        .ga(ga), .gs(gs), .fx(fx), .fy(fy), .fsh(fsh), .wet(wet), .fp(fp), .speak(speak),
        .raddr(), .rx(ca_rx), .rdata(in_q[5:0]), .we(ca_we), .waddr(), .wdata(ca_wdata)
    );
    // Gray-Scott: F in the fields nmask and nlast, K in bmask and smask, wind in k1, grad in k2
    gs_engine #(.W(W), .H(H)) u_gs (
        .clk(clk), .ph(ph), .start(eng_start && eng_sel == 2'd1), .busy(), .done(gs_done),
        .f_in({nlast, nmask}), .k_in({smask[4:0], bmask}), .wind_in(k1), .grad_in(k2),
        .rx(gs_rx), .rdata(in_q), .we(gs_we), .wdata(gs_wdata)
    );
    // Lenia: mu, 1 / sigma, dt and the kernel in the rule word's bits 3 to 33
    wire [36:0] rule_f = {thr, flag, smask, bmask, nlast, nmask};
    wire        xf_in_len = (xf_kind == K_IN) && eng_sel[1];
    lenia_engine #(.W(W), .H(H)) u_len (
        .clk(clk), .start(eng_start && eng_sel[1]), .done(len_done), .hold(out_full),
        .kern(rule_f[30:27]), .mu(rule_f[9:0]), .isig(rule_f[20:10]), .dt(rule_f[26:21]),
        .in_we(m_rvalid && xf_in_len), .in_slot(ry[4:0]), .in_x(xf_x), .in_d(m_rdata[7:0]),
        .loaded(ry), .row(len_row), .we(len_we), .wdata(len_wdata)
    );
    assign eng_rx    = eng_sel[0] ? gs_rx : ca_rx;
    assign eng_we    = eng_sel[1] ? len_we : eng_sel[0] ? gs_we : ca_we;
    assign eng_done  = eng_sel[1] ? len_done : eng_sel[0] ? gs_done : ca_done;
    assign eng_wdata = eng_sel[1] ? {24'b0, len_wdata} : eng_sel[0] ? gs_wdata : {26'b0, ca_wdata};

    // ------------------------------------------------------------ row buffers and the PSRAM
    reg         xf_go = 0, xf_active = 0;
    reg         xf_rw = 0;
    reg  [11:0] xf_row = 0;
    wire        xf_busy, xf_done;
    row_xfer #(.W(W)) u_xfer (
        .clk(clk), .go(xf_go), .rw(xf_rw), .row(xf_row), .busy(xf_busy), .done(xf_done),
        .x(xf_x), .x_ahead(xf_xa),
        .m_busy(m_busy), .m_start(m_start), .m_rw(m_rw), .m_addr(m_addr), .m_len(m_len),
        .m_wreq(m_wreq), .m_rvalid(m_rvalid)
    );

    // input row buffer: PSRAM -> engine
    reg [31:0] in_mem [0:511] /* synthesis syn_ramstyle = "block_ram" */;
    reg [31:0] in_q_r;
    always @(posedge clk) begin
        if (m_rvalid && xf_kind == K_IN) in_mem[xf_x] <= m_rdata;
        in_q_r <= in_mem[rx_t];
    end
    assign in_q = in_q_r;

    // output row buffer: engine or soup -> PSRAM
    assign      o_we    = w_busy ? iwe : eng_we;
    wire        o_first = w_busy && iwe && (iaddr == 0);      // a soup starts over
    reg  [8:0]  wx = 0;
    reg  [7:0]  wy = 0;
    wire [8:0]  o_x = o_first ? 9'd0 : wx;
    assign      o_last = (o_x == W - 1);
    // a seeded cell of a continuous world: u = 1/2, v = 1/4 + 5 random bits; the others u = 1, v = 0
    wire [31:0] soup_w = is_len ? {24'b0, idata} : !is_gs ? {26'b0, idata[5:0]} :
                         idata[5] ? {16'h8000, 2'b01, idata[4:0], 9'b0} : 32'hFFFF0000;
    reg [31:0] out_mem [0:511] /* synthesis syn_ramstyle = "block_ram" */;
    reg [31:0] out_q;
    always @(posedge clk) begin
        if (o_we) out_mem[o_x] <= w_busy ? soup_w : eng_wdata;
        out_q <= out_mem[xf_xa];
    end
    assign m_wdata = out_q;

    // display line store: two rows, so one can be fetched while the other is shown
    reg         disp_req = 0;
    reg  [7:0]  disp_row = 0;
    wire [9:0]  nline = (vcnt == V_TOT - 1) ? 10'd0 : vcnt + 10'd1;   // the line about to start
    // (a continuous world is kept there as its tone)
    wire [17:0] v3_w   = {2'b0, m_rdata[15:0]} + {1'b0, m_rdata[15:0], 1'b0};
    wire [7:0]  tone_w = (|v3_w[17:16]) ? 8'd255 : v3_w[15:8];
    reg [7:0] line_mem [0:1023] /* synthesis syn_ramstyle = "block_ram" */;
    reg [7:0] line_q;
    reg       lm_we = 0;                // a clock between the memory and the store
    reg [9:0] lm_a;
    reg [7:0] lm_d;
    always @(posedge clk) begin
        lm_we <= m_rvalid && xf_kind == K_DISP;
        lm_a  <= {xf_row[0], xf_x};
        lm_d  <= is_gs ? tone_w : is_len ? m_rdata[7:0] : {2'b0, m_rdata[5:0]};
        if (lm_we) line_mem[lm_a] <= lm_d;
        line_q <= line_mem[{vcnt[1], gx[9:1]}];
    end

    always @(posedge clk) begin
        xf_go     <= 1'b0;
        eng_start <= 1'b0;
        if (ph) begin rx_t <= eng_rx; rx_t0 <= (eng_rx == 9'd0); end
        rx_d      <= rx_t;
        rx_dl     <= (rx_t == W - 1);
        if (!eng_sel[1]) ry <= ry_nx;

        if (o_we) begin
            wx <= o_last ? 9'd0 : o_x + 9'd1;
            if (o_first) wy <= 0;
            if (o_last) begin out_full <= 1'b1; out_soup <= w_busy; end
        end

        // row r goes to the half of the line store that row r-2 has just left: it is asked
        // for when line 2r-2 starts and is shown from line 2r on. Row 0 comes late in the
        // vertical blank, after the copies have swapped.
        if (line_tick) begin
            if (nline == V_TOT - 3) begin disp_req <= 1'b1; disp_row <= 0; end
            else if (!nline[0] && nline <= 2 * (H - 2)) begin
                disp_req <= 1'b1; disp_row <= nline[8:1] + 8'd1;
            end
        end

        // one row transfer at a time; the display must never wait long
        if (!xf_active && !xf_go) begin
            if (disp_req) begin
                xf_kind <= K_DISP; xf_rw <= 1'b1; xf_row <= {2'b0, front, disp_row};
                xf_go <= 1'b1; xf_active <= 1'b1; disp_req <= 1'b0;
            end else if (out_full) begin
                xf_kind <= K_OUT; xf_rw <= 1'b0; xf_row <= {2'b0, out_soup ? front : dst, wy};
                xf_go <= 1'b1; xf_active <= 1'b1;
            end else if (need_in) begin
                xf_kind <= K_IN; xf_rw <= 1'b1; xf_row <= {2'b0, src, eng_sel[1] ? prow : ry[7:0]};
                xf_go <= 1'b1; xf_active <= 1'b1;
            end
        end
        if (xf_done) begin
            xf_active <= 1'b0;
            if (xf_kind == K_IN)  begin
                in_ok <= 1'b1; in_row <= xf_row[7:0];
                if (eng_sel[1]) begin ry <= ry + 9'd1; prow <= (prow == H - 1) ? 8'd0 : prow + 8'd1; end
            end
            if (xf_kind == K_OUT) begin out_full <= 1'b0; wy <= wy + 8'd1; end
        end

        // Generations. A discrete world starts one on a frame boundary, every spd frames; it is
        // finished well inside the frame and goes on screen at the next boundary. A continuous
        // world starts the next one as soon as the last is done. A world that stops changing
        // simply stays as it is.
        gen_stb <= 1'b0;
        if (eng_start) hash <= 32'hFFFFFFFF;
        else if (eng_we) hash <= {hash[30:0], 1'b0} ^ (hash[31] ? 32'h04C11DB7 : 32'd0) ^ eng_wdata;
        if (eng_done) begin
            pass_run <= 1'b0;
            if (!w_busy && sub_left == 0) begin
                gen_run <= 1'b0; newest <= dst; flip_pending <= 1'b1;
                gen_stb <= 1'b1; gen_no <= gens; gen_hash <= hash; gens <= gens + 16'd1;
            end
        end
        if (frame_tick) begin
            frame <= frame + 16'd1;
            if (flip_pending && !w_busy) begin
                front <= newest; flip_pending <= 1'b0; toff <= toff + tstep;
            end
        end
        if (idle && !gen_run) begin
            // The first pass reads the newest copy: dst is where the pass before it wrote.
            if (cont) begin
                gen_run <= 1'b1; sub_left <= (is_len || thr == 4'd0) ? 4'd1 : thr; dst <= newest;
            end else if (frame_tick) begin
                if (fdiv + 3'd1 >= spd) begin
                    fdiv <= 0; gen_run <= 1'b1; sub_left <= 4'd1; dst <= newest;
                end else fdiv <= fdiv + 3'd1;
            end
        end
        // The last pass of a generation waits until the generation before it is on screen.
        if (idle && gen_run && (sub_left != 4'd1 || !flip_pending)) begin
            eng_start <= 1'b1; pass_run <= 1'b1; eng_sel <= {is_len, is_gs};
            ry <= 0; in_ok <= 1'b0; wx <= 0; wy <= 0; prow <= H - 13;
            src <= dst; dst <= spare(front, newest, dst); sub_left <= sub_left - 4'd1;
        end
        if (load) begin
            fdiv <= 0; frame <= 0; flip_pending <= 1'b0; gens <= 16'd1; toff <= 0;
            gen_run <= 1'b0; newest <= front;
        end
    end
    // ------------------------------------------------------------ display path
    wire [7:0] cyc = (pcycle == 2'd0) ? 8'd0 : (pcycle == 2'd1) ? frame[8:1] : frame[9:2];
    reg  [7:0]  cyc_r = 0;                // (changes between frames only)
    always @(posedge clk) cyc_r <= (pstyle ? cyc : 8'd0) - toff;
    wire [23:0] pal_rgb;
    palette #(.TONE(1)) u_pal (
        .clk(clk), .c(line_q[5:0]), .tone_en(cont), .tone(line_q),
        .is_gen(fam == 3'd0 || fam == 3'd5), .pk(pk), .pstyle(pstyle), .zblack(zblack && !cont),
        .pperm(pperm), .ph_r(ph_r), .ph_g(ph_g), .ph_b(ph_b), .pf2(pf2), .cyc(cyc_r), .rgb(pal_rgb)
    );

    // seed read-out: 8 hex digits, 3x5 font, 8-pixel dots, shown for 4 s after a change
    function [14:0] font(input [3:0] d);     // rows top..bottom, 3 bits each, MSB = left
        case (d)
            4'h0: font = 15'b111_101_101_101_111;  4'h1: font = 15'b010_110_010_010_111;
            4'h2: font = 15'b111_001_111_100_111;  4'h3: font = 15'b111_001_111_001_111;
            4'h4: font = 15'b101_101_111_001_001;  4'h5: font = 15'b111_100_111_001_111;
            4'h6: font = 15'b111_100_111_101_111;  4'h7: font = 15'b111_001_010_010_010;
            4'h8: font = 15'b111_101_111_101_111;  4'h9: font = 15'b111_101_111_001_111;
            4'hA: font = 15'b111_101_111_101_101;  4'hB: font = 15'b110_101_110_101_110;
            4'hC: font = 15'b111_100_100_100_111;  4'hD: font = 15'b110_101_101_101_110;
            4'hE: font = 15'b111_100_111_100_111;  default: font = 15'b111_100_111_100_100;
        endcase
    endfunction
    wire [5:0]  tx = gx[10:5] - 6'd1;                   // digit index, 32-pixel pitch from x=32
    wire [6:0]  ty = vcnt[9:3] - 7'd4;                  // font row from y=32
    // What follows from the line alone is registered: it has settled long before the picture starts.
    reg         ty_ok = 0, box_v = 0;
    reg  [3:0]  ty3 = 0;                                // font row * 3
    always @(posedge clk) begin
        ty_ok <= (osd_cnt != 0) && (ty < 7'd5);
        ty3   <= {ty[2:0], 1'b0} + ty[2:0];
        box_v <= (osd_cnt != 0) && (vcnt >= 10'd24) && (vcnt < 10'd80);
    end
    reg  [3:0]  nib;                                    // a clock of its own: gx only moves every other clock
    always @(posedge clk) nib <= seed[{~tx[2:0], 2'b00} +: 4];
    wire [14:0] glyph = font(nib);
    wire [3:0]  gbit = ty3 + {2'b0, gx[4:3]};           // row*3 + col
    wire osd_px = ty_ok && (tx < 6'd8) && (gx[4:3] != 2'd3) && glyph[4'd14 - gbit];
    wire osd_box = box_v && (gx >= 11'd24) && (gx < 11'd288);

    reg [LAT-2:0] px_sr = 0, box_sr = 0, dim_sr = 0, in_sr = 0;
    wire dim_now = grid && !cont && (gx[0] || vcnt[0]);     // the cell's last column and last line
    always @(posedge clk) if (pe) begin
        px_sr  <= {px_sr[LAT-3:0], osd_px};
        box_sr <= {box_sr[LAT-3:0], osd_box};
        dim_sr <= {dim_sr[LAT-3:0], dim_now};
        in_sr  <= {in_sr[LAT-3:0], gx < 2 * W};
    end

    wire [23:0] half = {1'b0, pal_rgb[23:17], 1'b0, pal_rgb[15:9], 1'b0, pal_rgb[7:1]};
    always @(posedge clk) if (pe) begin
        if (w_busy)               rgb <= 24'd0;
        else if (px_sr[LAT-2])    rgb <= 24'hFFFFFF;
        else if (!in_sr[LAT-2])   rgb <= 24'd0;
        else if (box_sr[LAT-2])   rgb <= {2'b0, pal_rgb[23:18], 2'b0, pal_rgb[15:10], 2'b0, pal_rgb[7:2]};
        else if (dim_sr[LAT-2])   rgb <= half;
        else                      rgb <= pal_rgb;
    end
endmodule
