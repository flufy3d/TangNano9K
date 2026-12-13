// PCAE core -- Programmable Cellular Automata Engine, display-independent part.
//
// W x H cells of 6 bit in block RAM, shown SCALE x on any raster described by
// the timing parameters (H total must be even). Produces RGB888 + DE/HS/VS in
// the pixel clock domain; a board top adds the PLL and the LCD or HDMI output.
//
// The grid RAM read port alternates every clock between the CA sweep (even
// hcnt) and the display (odd hcnt). A sweep starts at the top of vertical
// blanking and stays ahead of the display raster, so every frame shows exactly
// one generation.
module pcae_core #(
    parameter W = 266, H = 160, SCALE = 3,
    parameter X_OFF = 1,                                   // left border, pixels
    parameter H_ACT = 800, H_FP = 210, H_SYNC = 20, H_BP = 26,
    parameter V_ACT = 480, V_FP = 22,  V_SYNC = 10, V_BP = 13,
    parameter SYNC_POS = 0,                                // 1: active-high sync
    parameter [31:0] BOOT_SEED = 32'd0
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        btn_prev_n,
    input  wire        btn_next_n,
    output wire [5:0]  led_n,
    output reg  [23:0] rgb,
    output reg         de,
    output reg         hs,
    output reg         vs,
    output reg  [1:0]  dith             // 2x2 ordered-dither index of the pixel on rgb
);
    localparam H_TOT = H_ACT + H_FP + H_SYNC + H_BP;
    localparam V_TOT = V_ACT + V_FP + V_SYNC + V_BP;
    // hcnt is the "fetch" coordinate: pixel X leaves on rgb when hcnt = X + LAT
    // (5 clocks RAM fetch + 5 palette + 1 output mux).
    localparam LAT = 11;

    // ------------------------------------------------------------ video timing
    reg [10:0] hcnt = 0;
    reg [9:0]  vcnt = 0;
    wire h_end = (hcnt == H_TOT - 1);
    always @(posedge clk) begin
        hcnt <= h_end ? 11'd0 : hcnt + 11'd1;
        if (h_end) vcnt <= (vcnt == V_TOT - 1) ? 10'd0 : vcnt + 10'd1;
    end
    wire v_act = (vcnt < V_ACT);
    always @(posedge clk) begin
        de <= v_act && (hcnt >= LAT - 1) && (hcnt < H_ACT + LAT - 1);
        hs <= ((hcnt >= H_ACT + H_FP + LAT - 1) && (hcnt < H_ACT + H_FP + H_SYNC + LAT - 1)) ^ (SYNC_POS == 0);
        vs <= ((vcnt >= V_ACT + V_FP) && (vcnt < V_ACT + V_FP + V_SYNC)) ^ (SYNC_POS == 0);
        dith <= {hcnt[0] ^ vcnt[0], vcnt[0]};
    end
    wire ph = ~hcnt[0];                       // 1: CA sweep slot, 0: display slot
    wire frame_tick = h_end && (vcnt == V_ACT - 1);     // entering vertical blanking

    // ------------------------------------------------------------ buttons / seed
    reg [31:0] seed = BOOT_SEED;
    reg [2:0]  bp = 3'b111, bn = 3'b111;      // synchronised, active low
    reg [5:0]  hold_cnt = 0;
    reg        load = 0, booted = 0;
    reg [7:0]  osd_cnt = 0;
    wire prev = ~bp[2], next = ~bn[2];
    reg  prev_d = 0, next_d = 0;
    always @(posedge clk) begin
        load <= 1'b0;
        if (rst) begin
            booted <= 1'b0;
        end else if (!booted) begin
            booted <= 1'b1; load <= 1'b1; osd_cnt <= 8'd240;
        end else if (frame_tick) begin           // 60 Hz sampling doubles as debounce
            bp <= {bp[1:0], btn_prev_n};
            bn <= {bn[1:0], btn_next_n};
            prev_d <= prev; next_d <= next;
            if (osd_cnt != 0) osd_cnt <= osd_cnt - 8'd1;
            if (prev ^ next) begin
                hold_cnt <= (hold_cnt == 6'd39) ? 6'd32 : hold_cnt + 6'd1;
                if ((prev && !prev_d) || (next && !next_d) || hold_cnt == 6'd39) begin
                    seed <= next ? seed + 32'd1 : seed - 32'd1;
                    load <= 1'b1; osd_cnt <= 8'd240;
                end
            end else hold_cnt <= 0;
        end
    end
    assign led_n = ~seed[5:0];

    // ------------------------------------------------------------ world
    wire        w_busy, iwe, eng_busy, eng_done, eng_we;
    wire [15:0] iaddr, eng_raddr, eng_waddr, changed;
    wire [5:0]  eng_wdata, ram_q;
    wire [7:0]  idata;
    wire [2:0]  fam;
    wire [1:0]  k1, k2, pcycle;
    wire [7:0]  nmask, pk, ph_r, ph_g, ph_b;
    wire [5:0]  nlast, inc;
    wire [8:0]  bmask, smask;
    wire [3:0]  thr;
    wire [2:0]  spd, pperm, pf2;
    wire        flag, pstyle, zblack, grid;
    reg         resoup = 0, eng_start = 0;

    seed_ctrl #(.W(W), .H(H)) u_seed (
        .clk(clk), .load(load), .seed(seed), .resoup(resoup), .hold(eng_busy), .pause(1'b0),
        .ovr(1'b0), .ovr_rule(64'd0), .busy(w_busy),
        .iwe(iwe), .iaddr(iaddr), .idata(idata),
        .fam(fam), .nmask(nmask), .nlast(nlast), .bmask(bmask), .smask(smask), .flag(flag),
        .thr(thr), .k1(k1), .k2(k2), .inc(inc),
        .ga(), .gs(), .fx(), .fy(), .fsh(), .wet(), .fp(), .speak(), .spd(spd),
        .pk(pk), .tstep(), .pstyle(pstyle), .zblack(zblack), .pperm(pperm), .pcycle(pcycle), .grid(grid),
        .ph_r(ph_r), .ph_g(ph_g), .ph_b(ph_b), .pf2(pf2)
    );

    ca_engine #(.W(W), .H(H)) u_eng (
        .clk(clk), .ph(ph), .start(eng_start), .busy(eng_busy), .done(eng_done), .changed(changed),
        .fam(fam), .nmask(nmask), .nlast(nlast), .bmask(bmask), .smask(smask), .flag(flag),
        .thr(thr), .k1(k1), .k2(k2), .inc(inc),
        .ga(3'd0), .gs(2'd0), .fx(1'b0), .fy(1'b0), .fsh(2'd0), .wet(1'b0), .fp(1'b0), .speak(1'b0),
        .raddr(eng_raddr), .rx(), .rdata(ram_q), .we(eng_we), .waddr(eng_waddr), .wdata(eng_wdata)
    );

    // generation pacing. A world that stops changing simply stays as it is: `resoup`
    // (seed_ctrl can still lay a fresh soup under the same rules) is never raised.
    reg [2:0]  fdiv = 0;
    reg [15:0] frame = 0;
    always @(posedge clk) begin
        eng_start <= 1'b0;
        if (load) begin
            fdiv <= 0; frame <= 0;
        end else if (frame_tick) begin
            frame <= frame + 16'd1;
            if (!w_busy) begin
                if (fdiv + 3'd1 >= spd) begin fdiv <= 0; eng_start <= 1'b1; end
                else fdiv <= fdiv + 3'd1;
            end
        end
    end

    // ------------------------------------------------------------ grid RAM
    // cell column / sub-pixel counters in fetch coordinates
    reg [8:0] kx = 0;
    reg [2:0] px = 0, py = 0;
    reg       in_row = 0;
    wire g_start = (X_OFF == 0) ? h_end : (hcnt == X_OFF - 1);
    always @(posedge clk) begin
        if (g_start) begin kx <= 0; px <= 0; in_row <= 1'b1; end
        else if (px == SCALE - 1) begin
            px <= 0; kx <= kx + 9'd1;
            if (kx == W - 1) in_row <= 1'b0;
        end else px <= px + 3'd1;
    end

    reg  [15:0] row_base = 0;
    wire [15:0] row_base_nx = (!v_act || vcnt == V_ACT - 1) ? 16'd0 :
                              (py == SCALE - 1) ? row_base + W : row_base;
    always @(posedge clk) if (h_end) begin
        row_base <= row_base_nx;
        if (!v_act || vcnt == V_ACT - 1 || py == SCALE - 1) py <= 0;
        else py <= py + 3'd1;
    end
    // The display read address, row_base + kx, kept as a counter of its own: an adder in front
    // of the RAM address is on the longest path of the HDMI build.
    reg  [15:0] disp_addr = 0;
    always @(posedge clk) begin
        if (g_start) disp_addr <= h_end ? row_base_nx : row_base;
        else if (px == SCALE - 1) disp_addr <= disp_addr + 16'd1;
    end

    grid_ram u_grid (
        .clk(clk),
        .we(w_busy ? iwe : eng_we),
        .waddr(w_busy ? iaddr : eng_waddr),
        .wdata(w_busy ? idata[5:0] : eng_wdata),
        .raddr(ph ? eng_raddr : disp_addr),
        .rdata(ram_q)
    );

    // ------------------------------------------------------------ display path
    // Any display slot in the first two clocks of a cell reads that cell; the
    // data is back in `nxt` at most 4 clocks into the cell and is taken then.
    reg [5:0] nxt, cell_q;
    always @(posedge clk) begin
        if (!ph) nxt <= ram_q;
        if (px == (4 % SCALE)) cell_q <= nxt;
    end

    wire [7:0] cyc = (pcycle == 2'd0) ? 8'd0 : (pcycle == 2'd1) ? frame[8:1] : frame[9:2];
    wire [23:0] pal_rgb;
    palette u_pal (
        .clk(clk), .c(cell_q), .tone_en(1'b0), .tone(8'd0), .is_gen(fam == 3'd0), .pk(pk), .pstyle(pstyle), .zblack(zblack),
        .pperm(pperm), .ph_r(ph_r), .ph_g(ph_g), .ph_b(ph_b), .pf2(pf2), .cyc(pstyle ? cyc : 8'd0), .rgb(pal_rgb)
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
    wire [5:0]  tx = hcnt[10:5] - 6'd1;                 // digit index, 32-pixel pitch from x=32
    wire [6:0]  ty = vcnt[9:3] - 7'd4;                  // font row from y=32
    wire [3:0]  nib = seed[{~tx[2:0], 2'b00} +: 4];
    wire [14:0] glyph = font(nib);
    wire [3:0]  gbit = {ty[2:0], 1'b0} + ty[2:0] + {2'b0, hcnt[4:3]};   // row*3 + col
    wire osd_px = (osd_cnt != 0) && (tx < 6'd8) && (ty < 7'd5) && (hcnt[4:3] != 2'd3) && glyph[4'd14 - gbit];
    wire osd_box = (osd_cnt != 0) && (hcnt >= 11'd24) && (hcnt < 11'd288) && (vcnt >= 10'd24) && (vcnt < 10'd80);

    reg [LAT-2:0] px_sr = 0, box_sr = 0, dim_sr = 0, in_sr = 0;
    wire dim_now = grid && (px == SCALE - 1 || py == SCALE - 1);
    always @(posedge clk) begin
        px_sr  <= {px_sr[LAT-3:0], osd_px};
        box_sr <= {box_sr[LAT-3:0], osd_box};
        dim_sr <= {dim_sr[LAT-3:0], dim_now};
        in_sr  <= {in_sr[LAT-3:0], in_row};
    end

    wire [23:0] half = {1'b0, pal_rgb[23:17], 1'b0, pal_rgb[15:9], 1'b0, pal_rgb[7:1]};
    always @(posedge clk) begin
        if (w_busy)               rgb <= 24'd0;
        else if (px_sr[LAT-2])    rgb <= 24'hFFFFFF;
        else if (!in_sr[LAT-2])   rgb <= 24'd0;
        else if (box_sr[LAT-2])   rgb <= {2'b0, pal_rgb[23:18], 2'b0, pal_rgb[15:10], 2'b0, pal_rgb[7:2]};
        else if (dim_sr[LAT-2])   rgb <= half;
        else                      rgb <= pal_rgb;
    end
endmodule
