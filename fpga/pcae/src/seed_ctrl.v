// Seed -> world. Hashes the 32-bit seed, decodes every world parameter from the
// hash, and writes the initial cell soup. Bit-exact with model/seedmap.py.
//
// One 32-bit Galois LFSR does all the work: it is the hash mixer, and during
// the soup it is "walked" to position 16*k for the cell with source index k.
// Mirrored cells have a source index behind the current position, so the LFSR
// is simply stepped backwards -- symmetric worlds need no memory and no reads.
module seed_ctrl #(
    parameter W = 320,
    parameter H = 180,
    parameter AW = 16,          // address bits, 2^AW >= W * H
    parameter LENIA = 0         // 1: with the soups of family 7 (needs lenia_rom.v)
) (
    input  wire        clk,
    input  wire        load,        // pulse: build the world for `seed`
    input  wire [31:0] seed,
    input  wire        resoup,      // pulse: same world rules, fresh soup
    input  wire        hold,        // engine still sweeping: do not write yet
    input  wire        pause,       // do not emit the next cell yet
    input  wire        ovr,         // take the rule from ovr_rule instead of the seed (the soup
    input  wire [63:0] ovr_rule,    //   layout and the palette stay the seed's); sampled at load.
                                    //   Bit 62: the soup covers the whole grid whatever the layout
                                    //   Family 6 (Gray-Scott, see pcae2_core): the soup is made of
                                    //   blocks of 8 x 8 cells, dens of 256 of them seeded; a seeded
                                    //   cell is 32..63 (5 random bits of its block), others are 0
                                    //   Family 7 (Lenia): cells are bytes, never mirrored; gliders one
                                    //   to a tile of 40 x 40 cells or blocks of 16 x 16 cells of noise
                                    //   (HwLenia in model/v2/world.py has the details)
    output reg         busy = 1'b0,

    output reg         iwe = 1'b0,
    output reg  [AW-1:0] iaddr,
    output reg  [7:0]  idata,       // (6 bits for all but family 7)

    // rule; the fields of ovr_rule, from bit 0 up, are fam .. speak in this order
    output reg  [2:0]  fam,
    output reg  [7:0]  nmask,
    output reg  [5:0]  nlast,
    output reg  [8:0]  bmask,
    output reg  [8:0]  smask,
    output reg         flag,
    output reg  [3:0]  thr,
    output reg  [1:0]  k1,
    output reg  [1:0]  k2,
    output reg  [5:0]  inc,
    output reg  [2:0]  ga,
    output reg  [1:0]  gs,
    output reg         fx,
    output reg         fy,
    output reg  [1:0]  fsh,
    output reg         wet,
    output reg         fp,
    output reg         speak,
    output reg  [2:0]  spd,         // frames per generation
    // palette
    output reg  [7:0]  pk,
    output reg  [7:0]  tstep,       // additive family: inc as a palette step (inc * pk)
    output reg         pstyle,      // 0 ramp, 1 triangle waves
    output reg         zblack,
    output reg  [2:0]  pperm,
    output reg  [1:0]  pcycle,
    output reg         grid,
    output reg  [7:0]  ph_r,
    output reg  [7:0]  ph_g,
    output reg  [7:0]  ph_b,
    output reg  [2:0]  pf2          // per channel: frequency x2
);
    localparam [31:0] POLY = 32'h80200003, GOLD = 32'h9E3779B9;
    localparam FAM_GEN = 2'd0, FAM_CYC = 2'd1, FAM_ADD = 2'd2, FAM_BZ = 2'd3;
    localparam [2:0] FAM_TOPO = 3'd5, FAM_GS = 3'd6;
    localparam [7:0] MOORE = 8'hFF, VN = 8'h5A, DIAG = 8'hA5, HEX = 8'h7E;

    reg [31:0] s = 0, h0 = 0, h1 = 0;
    wire [31:0] s_fwd  = {1'b0, s[31:1]} ^ (s[0] ? POLY : 32'd0);
    wire [31:0] s_x    = s ^ POLY;
    wire [31:0] s_back = s[31] ? {s_x[30:0], 1'b1} : {s[30:0], 1'b0};

    // ------------------------------------------------------------ rule ROMs
    // {B[8:0], S[8:0], N-1[5:0], blob_ok, trail}
    function [25:0] gen_rom(input [4:0] i);
        case (i)
            5'd0:  gen_rom = {9'b000000100, 9'b000000000, 6'd2,  1'b0, 1'b0}; // Brian's Brain
            5'd1:  gen_rom = {9'b000000100, 9'b000111000, 6'd3,  1'b1, 1'b0}; // Star Wars
            5'd2:  gen_rom = {9'b000001100, 9'b000001100, 6'd7,  1'b1, 1'b0}; // BelZhab
            5'd3:  gen_rom = {9'b111011000, 9'b000011100, 6'd23, 1'b1, 1'b0}; // Bloomerang
            5'd4:  gen_rom = {9'b000010100, 9'b000111000, 6'd24, 1'b0, 1'b0}; // Bombers
            5'd5:  gen_rom = {9'b001010100, 9'b001000000, 6'd2,  1'b0, 1'b0}; // Brain 6
            5'd6:  gen_rom = {9'b000000100, 9'b000001100, 6'd7,  1'b1, 1'b0}; // Cooties
            5'd7:  gen_rom = {9'b001001000, 9'b110010111, 6'd17, 1'b1, 1'b0}; // Ebb&Flow
            5'd8:  gen_rom = {9'b010001000, 9'b101010111, 6'd17, 1'b1, 1'b0}; // Ebb&Flow II
            5'd9:  gen_rom = {9'b000000100, 9'b000000100, 6'd24, 1'b0, 1'b0}; // Faders
            5'd10: gen_rom = {9'b000001010, 9'b000000100, 6'd20, 1'b1, 1'b0}; // Fireworks
            5'd11: gen_rom = {9'b000001100, 9'b010011000, 6'd7,  1'b1, 1'b0}; // Flaming Starbows
            5'd12: gen_rom = {9'b111110100, 9'b111101001, 6'd4,  1'b1, 1'b0}; // Glissergy
            5'd13: gen_rom = {9'b000001000, 9'b111110111, 6'd7,  1'b1, 1'b0}; // Meteor Guns
            5'd14: gen_rom = {9'b000011000, 9'b000111000, 6'd5,  1'b0, 1'b0}; // Prairie on Fire
            5'd15: gen_rom = {9'b000001100, 9'b000000100, 6'd7,  1'b0, 1'b0}; // RainZha
            5'd16: gen_rom = {9'b111000100, 9'b011011000, 6'd5,  1'b1, 1'b0}; // Rake
            5'd17: gen_rom = {9'b100001000, 9'b100111010, 6'd5,  1'b1, 1'b0}; // SoftFreeze
            5'd18: gen_rom = {9'b000011100, 9'b000000100, 6'd4,  1'b1, 1'b0}; // Spirals
            5'd19: gen_rom = {9'b000000100, 9'b001111000, 6'd5,  1'b0, 1'b0}; // Sticks
            5'd20: gen_rom = {9'b000011000, 9'b000011110, 6'd47, 1'b1, 1'b0}; // ThrillGrill
            5'd21: gen_rom = {9'b001000100, 9'b000111001, 6'd5,  1'b1, 1'b0}; // Transers II
            5'd22: gen_rom = {9'b111011000, 9'b000111000, 6'd4,  1'b0, 1'b0}; // Wanderers
            5'd23: gen_rom = {9'b001101100, 9'b011011000, 6'd5,  1'b1, 1'b0}; // Worms
            5'd24: gen_rom = {9'b001101100, 9'b001110010, 6'd15, 1'b1, 1'b0}; // Xtasy
            5'd25: gen_rom = {9'b000001000, 9'b000111000, 6'd5,  1'b0, 1'b0}; // Living on the Edge
            5'd26: gen_rom = {9'b000001000, 9'b000001100, 6'd1,  1'b0, 1'b1}; // Life + trails
            5'd27: gen_rom = {9'b010001000, 9'b000001100, 6'd1,  1'b0, 1'b1}; // DryLife
            5'd28: gen_rom = {9'b001001000, 9'b000100110, 6'd1,  1'b0, 1'b1}; // 2x2
            5'd29: gen_rom = {9'b010101000, 9'b100101010, 6'd1,  1'b0, 1'b1}; // Amoeba
            5'd30: gen_rom = {9'b101001000, 9'b100001100, 6'd1,  1'b0, 1'b1}; // LowDeath
            default: gen_rom = {9'b111110000, 9'b000111110, 6'd7, 1'b0, 1'b0}; // Lava
        endcase
    endfunction

    // {N-1[5:0], thr[3:0], nmask[7:0]}
    function [17:0] cyc_rom(input [3:0] i);
        case (i)
            4'd0:  cyc_rom = {6'd13, 4'd1, VN};
            4'd1:  cyc_rom = {6'd9,  4'd1, VN};
            4'd2:  cyc_rom = {6'd7,  4'd1, VN};
            4'd3:  cyc_rom = {6'd11, 4'd1, VN};
            4'd4:  cyc_rom = {6'd15, 4'd1, MOORE};
            4'd5:  cyc_rom = {6'd19, 4'd1, MOORE};
            4'd6:  cyc_rom = {6'd23, 4'd1, MOORE};
            4'd7:  cyc_rom = {6'd4,  4'd2, MOORE};
            4'd8:  cyc_rom = {6'd5,  4'd2, MOORE};
            4'd9:  cyc_rom = {6'd2,  4'd3, MOORE};
            4'd10: cyc_rom = {6'd3,  4'd3, MOORE};
            4'd11: cyc_rom = {6'd6,  4'd2, MOORE};
            4'd12: cyc_rom = {6'd15, 4'd1, HEX};
            4'd13: cyc_rom = {6'd9,  4'd1, HEX};
            4'd14: cyc_rom = {6'd3,  4'd2, HEX};
            default: cyc_rom = {6'd4, 4'd2, HEX};
        endcase
    endfunction

    // ------------------------------------------------------------ decode (h0,h1 -> d_*)
    wire [25:0] gr = gen_rom(h0[7:3]);
    wire [17:0] cr = cyc_rom(h0[6:3]);
    wire        g_trail = gr[0];
    wire        g_blob  = gr[1] & h0[12];
    reg  [1:0]  d_fam;
    always @* case (h0[2:0])
        3'd0, 3'd1, 3'd2: d_fam = FAM_GEN;
        3'd3, 3'd4:       d_fam = FAM_CYC;
        3'd5, 3'd6:       d_fam = FAM_BZ;
        default:          d_fam = FAM_ADD;
    endcase

    reg [7:0] d_nmask; reg [5:0] d_nlast; reg [8:0] d_b, d_s; reg d_flag; reg [3:0] d_thr;
    reg [1:0] d_k1, d_k2; reg [5:0] d_inc; reg [2:0] d_spd; reg d_pstyle, d_zblack;
    reg d_symx, d_symy, d_region; reg [3:0] d_hw, d_hh; reg [8:0] d_dens;
    always @* begin
        d_nmask = MOORE; d_nlast = 6'd63; d_b = 0; d_s = 0; d_flag = 0; d_thr = 4'd1;
        d_k1 = 0; d_k2 = 0; d_inc = 0; d_spd = 3'd2; d_pstyle = 0; d_zblack = 0;
        d_symx = h0[8]; d_symy = h0[8] & h0[9];
        d_region = 0; d_hw = 0; d_hh = 0; d_dens = 9'd256;
        case (d_fam)
            FAM_GEN: begin
                d_b = gr[25:17]; d_s = gr[16:8]; d_flag = g_trail;
                if (g_trail) case (h0[14:13])
                    2'd0: d_nlast = 6'd7;  2'd1: d_nlast = 6'd15;
                    2'd2: d_nlast = 6'd31; default: d_nlast = 6'd63;
                endcase else d_nlast = gr[7:2];
                if (g_blob) begin
                    d_region = 1; d_hw = 4'd12; d_hh = 4'd12; d_dens = 9'd128;
                    d_symx = 1; d_symy = 1;
                end else d_dens = {2'b0, 3'd3 + {1'b0, h0[11:10]}, 4'b0};    // 48,64,80,96
                d_spd = h0[15] ? 3'd3 : 3'd2; d_pstyle = h0[17]; d_zblack = 1;
            end
            FAM_CYC: begin
                d_nlast = cr[17:12]; d_thr = cr[11:8]; d_nmask = cr[7:0];
                d_spd = h0[15] ? 3'd3 : 3'd2; d_pstyle = |h0[18:17];
            end
            FAM_BZ: begin
                d_k1 = (h0[27:26] == 2'd3) ? 2'd1 : h0[27:26];
                d_k2 = (h0[29:28] == 2'd3) ? 2'd1 : h0[29:28];
                d_inc = 6'd3 + {2'b0, h1[27:24]} + {3'b0, h1[28], 2'b0};
                d_dens = h0[10] ? 9'd256 : 9'd64;
                d_spd = h0[15] ? 3'd2 : 3'd1; d_pstyle = h0[17];
            end
            default: begin  // ADD
                case (h1[30:29])
                    2'd0: d_nlast = 6'd1; 2'd2: d_nlast = 6'd7; default: d_nlast = 6'd3;
                endcase
                case (h0[4:3])
                    2'd1: d_nmask = VN; 2'd2: d_nmask = DIAG; default: d_nmask = MOORE;
                endcase
                d_flag = h1[31];
                d_region = 1; d_hw = 4'd2 + {2'b0, h0[6:5]}; d_hh = 4'd1 + {2'b0, h0[8:7]};
                d_symx = 1; d_symy = 1;
                d_spd = 3'd4; d_pstyle = 1; d_zblack = 1;
            end
        endcase
    end

    // ------------------------------------------------------------ soup state
    reg        symx, symy, region;
    reg [8:0]  dens, xth;
    reg [7:0]  yth;
    reg [8:0]  x, xf;
    reg [7:0]  y, yf;
    reg [AW-1:0] rbn, rbf, ia, pos, tgt;
    reg [5:0]  v;
    reg        on, dir, re;
    reg [4:0]  sc;
    reg [2:0]  rnd;
    reg [8:0]  acc;
    reg [6:0]  den;

    localparam S_IDLE = 4'd0, S_ADD = 4'd1, S_STEP = 4'd2, S_LATCH = 4'd3, S_DIV = 4'd4,
               S_WAIT = 4'd5, S_TGT = 4'd6, S_CELL = 4'd7, S_WALK = 4'd8, S_EMIT = 4'd9,
               S_MOD = 4'd10, S_WRITE = 4'd11, S_NEXT = 4'd12, S_DIV0 = 4'd13, S_ORB = 4'd14;
    reg [3:0] st = S_IDLE;

    wire [6:0] nlast1 = {1'b0, nlast} + 7'd1;
    // families whose cells are dead / alive / dying: the soup is 0 or 1, the palette runs backwards
    wire       two = (fam == {1'b0, FAM_GEN}) || (fam == FAM_TOPO);
    wire       blocks = (fam == FAM_GS);
    // Lenia: the rule word's bit 34 (smask[8]) says gliders, bits 37..35 (thr[1:0], flag) how many
    wire       lenia  = (LENIA != 0) && (fam == 3'd7);
    wire       orbs   = smask[8];
    reg [31:0] nz;                  // noise: a second LFSR, 8 steps per cell
    reg [5:0]  px, py;              // place in the tile
    reg [3:0]  tx;
    reg [2:0]  ty;
    reg [4:0]  ox, oy;              // the tile's glider: corner (less 11 if above 20),
    reg [2:0]  ori;                 //   transposed, rows turned over, columns turned over
    wire       forced = orbs ? (tx == {1'b0, h0[14:12]} && ty == {1'b0, h0[16:15]})
                             : (x[8:4] == {1'b0, h0[15:12]} && y[7:4] == {1'b0, h0[18:16]});
    wire [6:0] lx = {1'b0, px} - {2'b0, ox};
    wire [6:0] ly = {1'b0, py} - {2'b0, oy};
    wire       inside = !lx[6] && lx < 7'd20 && !ly[6] && ly < 7'd20;
    wire [4:0] fx5 = ori[2] ? 5'd19 - lx[4:0] : lx[4:0];
    wire [4:0] fy5 = ori[1] ? 5'd19 - ly[4:0] : ly[4:0];
    wire [4:0] orow = ori[0] ? fx5 : fy5;
    wire [4:0] ocol = ori[0] ? fy5 : fx5;
    reg  [8:0] orb_a;
    reg        orb_in;
    wire [7:0] orb_q;
    generate if (LENIA != 0) begin : g_orb
        lenia_orb u_orb (.clk(clk), .a(orb_a), .q(orb_q));
    end else begin : g_no_orb
        assign orb_q = 8'd0;
    end endgenerate
    function [31:0] fwd8(input [31:0] v);
        integer n;
        begin
            fwd8 = v;
            for (n = 0; n < 8; n = n + 1) fwd8 = {1'b0, fwd8[31:1]} ^ (fwd8[0] ? POLY : 32'd0);
        end
    endfunction
    wire [8:0] xe = symx ? xf : x;
    wire [7:0] ye = symy ? yf : y;

    always @(posedge clk) begin
        iwe <= 1'b0;
        case (st)
            S_IDLE: if (resoup) begin
                re <= 1'b1; busy <= 1'b1; st <= S_ADD;
            end
            S_ADD: begin
                s  <= s + ({s[24:0], s[31:25]} ^ GOLD);
                sc <= 0;
                st <= S_STEP;
            end
            S_STEP: begin
                s  <= s_fwd;
                sc <= sc + 5'd1;
                if (sc == 5'd31) begin
                    rnd <= rnd + 3'd1;
                    st  <= S_ADD;
                    if (re) begin
                        s <= s_fwd | 32'd1; st <= S_WAIT;
                    end else case (rnd)
                        3'd3: h0 <= s_fwd;
                        3'd4: h1 <= s_fwd;
                        3'd5: begin s <= s_fwd | 32'd1; st <= S_LATCH; end
                        default: ;
                    endcase
                end
            end
            S_LATCH: begin
                if (ovr) begin
                    {speak, fp, wet, fsh, fy, fx, gs, ga, inc, k2, k1, thr, flag, smask, bmask, nlast, nmask, fam}
                        <= ovr_rule[61:0];
                end else begin
                    fam <= {1'b0, d_fam}; nmask <= d_nmask; nlast <= d_nlast; bmask <= d_b; smask <= d_s;
                    flag <= d_flag; thr <= d_thr; k1 <= d_k1; k2 <= d_k2; inc <= d_inc;
                    ga <= 0; gs <= 0; fx <= 0; fy <= 0; fsh <= 0; wet <= 0; fp <= 0; speak <= 0;
                end
                spd <= d_spd;
                pstyle <= d_pstyle; zblack <= d_zblack;
                symx <= d_symx; symy <= d_symy; region <= d_region; dens <= d_dens;
                if (ovr && ovr_rule[62]) begin          // every cell for many-valued rules, the
                    region <= 1'b0;                     // Generations densities for dead / alive ones
                    dens   <= (ovr_rule[2:0] == 3'd0 || ovr_rule[2:0] == FAM_TOPO) ?
                              {2'b0, 3'd3 + {1'b0, h0[11:10]}, 4'b0} : 9'd256;
                end
                if (ovr && ovr_rule[2:0] == FAM_GS) begin
                    region <= 1'b0;
                    dens   <= 9'd4 << h0[11:10];        // 4, 8, 16, 32
                end
                if (LENIA != 0 && ovr && ovr_rule[2:0] == 3'd7) begin
                    region <= 1'b0; symx <= 1'b0; symy <= 1'b0;
                    if (ovr_rule[34]) case (ovr_rule[37:35])
                        3'd0: dens <= 9'd0;   3'd1: dens <= 9'd9;   3'd3: dens <= 9'd81;
                        3'd4: dens <= 9'd166; default: dens <= 9'd30;
                    endcase else case (ovr_rule[36:35])
                        2'd0: dens <= 9'd3;   2'd1: dens <= 9'd7;   2'd2: dens <= 9'd17;
                        default: dens <= 9'd34;
                    endcase
                end
                nz <= h1 | 32'd1;
                xth <= (W / 2) - {5'b0, d_hw}; yth <= (H / 2) - {4'b0, d_hh};
                pperm <= h0[21:19];
                case (h0[23:22])
                    2'd2: pcycle <= 2'd2; 2'd3: pcycle <= 2'd1; default: pcycle <= 2'd0;
                endcase
                grid <= &h0[25:24];
                ph_r <= {h1[5:0], 2'b0};
                ph_g <= {h1[5:0], 2'b0} + 8'd64 + {2'b0, h1[11:6]};
                ph_b <= {h1[5:0], 2'b0} + 8'd128 + {2'b0, h1[11:6]} + {2'b0, h1[17:12]};
                pf2  <= {&h1[23:22], &h1[21:20], &h1[19:18]};
                st  <= S_DIV0;
            end
            S_DIV0: begin
                acc <= two ? 9'd255 : 9'd256;
                den <= two ? ((nlast == 0) ? 7'd1 : {1'b0, nlast}) : nlast1;
                pk  <= 0;
                tstep <= 0;
                st  <= S_DIV;
            end
            S_DIV: begin
                if (acc >= {2'b0, den}) begin
                    acc <= acc - {2'b0, den}; pk <= pk + 8'd1;
                    if (fam == {1'b0, FAM_ADD}) tstep <= tstep + {2'b0, inc};
                end else st <= S_WAIT;
            end
            S_WAIT: begin
                x <= 0; xf <= 0; y <= 0; yf <= 0; rbn <= 0; rbf <= 0; ia <= 0; pos <= 0;
                px <= 0; py <= 0; tx <= 0; ty <= 0;
                if (!hold) st <= S_TGT;
            end
            S_TGT: if (!pause) begin
                tgt <= blocks ? {ye[7:3], xe[8:3]} : lenia ? (orbs ? {ty, tx} : {y[7:4], x[8:4]}) :
                       (symy ? rbf : rbn) + (symx ? xf : x);
                st  <= S_CELL;
            end
            S_CELL: begin
                dir <= (tgt > pos);
                sc  <= 0;
                st  <= (tgt == pos) ? S_EMIT : S_WALK;
            end
            S_WALK: begin
                s  <= dir ? s_fwd : s_back;
                sc <= sc + 5'd1;
                if (sc == 5'd15) begin
                    pos <= dir ? pos + 1'b1 : pos - 1'b1;
                    st  <= S_CELL;
                end
            end
            S_EMIT: begin
                v  <= s[21:16];
                on <= lenia ? ({1'b0, s[31:24]} < dens) || forced :
                              ({1'b0, s[31:24]} < dens) && (!region || (xf >= xth && yf >= yth));
                ox <= (s[20:16] > 5'd20) ? s[20:16] - 5'd11 : s[20:16];
                oy <= (s[15:11] > 5'd20) ? s[15:11] - 5'd11 : s[15:11];
                ori <= s[10:8];
                st <= S_MOD;
            end
            S_MOD: begin
                orb_in <= inside;
                orb_a  <= {orow, 4'b0} + {2'b0, orow, 2'b0} + {4'b0, ocol};       // 20 * row + column
                if (lenia) st <= S_ORB;
                else if (!two && !blocks && v > nlast) v <= v - nlast1[5:0];
                else st <= S_WRITE;
            end
            S_ORB: st <= S_WRITE;                   // the glider table answers
            S_WRITE: begin
                iwe   <= 1'b1;
                iaddr <= ia;
                idata <= lenia ? (!on ? 8'd0 : !orbs ? nz[31:24] : orb_in ? orb_q : 8'd0) :
                         !on ? 8'd0 : two ? 8'd1 : blocks ? {3'b001, v[4:0]} : {2'b0, v};
                nz    <= fwd8(nz);
                st    <= S_NEXT;
            end
            S_NEXT: begin
                ia <= ia + 1'b1;
                st <= S_TGT;
                if (x == W - 1) begin
                    px <= 0; tx <= 0;
                    if (py == 6'd39) begin py <= 0; ty <= ty + 3'd1; end else py <= py + 6'd1;
                end else if (px == 6'd39) begin px <= 0; tx <= tx + 4'd1; end
                else px <= px + 6'd1;
                if (x == W - 1) begin
                    x <= 0; xf <= 0; y <= y + 8'd1; rbn <= rbn + W;
                    if (y < H / 2 - 1)       begin yf <= yf + 8'd1; rbf <= rbf + W; end
                    else if (y > H / 2 - 1)  begin yf <= yf - 8'd1; rbf <= rbf - W; end
                    if (y == H - 1) begin st <= S_IDLE; busy <= 1'b0; end
                end else begin
                    x <= x + 9'd1;
                    if (x < W / 2 - 1)      xf <= xf + 9'd1;
                    else if (x > W / 2 - 1) xf <= xf - 9'd1;
                end
            end
            default: st <= S_IDLE;
        endcase
        if (load) begin
            s <= seed; rnd <= 0; re <= 1'b0; busy <= 1'b1; st <= S_ADD; iwe <= 1'b0;
        end
    end
endmodule
