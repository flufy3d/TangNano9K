// VSP - VISTA shading processor core (see model/vsp.py for the instruction set).
//
// A barrel processor: 8 pixel threads rotate through an 8-stage pipeline, so every clock
// one instruction of one thread is in each stage and a thread never sees its own previous
// instruction in flight (no forwarding, no flush; a branch simply decides the next PC).
// An instruction that cannot complete (unit busy, result not there yet, no pixel) keeps its
// PC and is executed again on the thread's next turn.
//
//   T7  write-back (register file, ACC); the next PC goes straight to the microcode ROM
//   T0  instruction word -> register file read addresses
//   T1  register file access (registered output)
//   T2  operands a, b, acc: multiplier operands, unit requests
//   T3  multiply; post-adder operands
//   T4  post-adder  S = U + V
//   T5  shift / select -> R0, unit results, branch condition
//   T6  result select, saturation flags
//
// Storage: microcode ROM 2048 x 36 (4 BSRAM), register file 512 x 36 in two copies (one per
// read port; words 0..255 = 8 threads x 32 private registers, 256..511 = constants and
// per-frame globals).  ACC, the noise result and the unit answers of a thread live in small
// distributed RAMs addressed by the thread number.  Unit latencies:
//   NZ_LAT  clocks from the T2 clock of an accepted NOISE to the clock nz_rsp_valid is high:
//           at most 10, so that the NGET right after a NOISE finds the answer (T5)
//   H_LAT   the same for HEIGHT and the height answer (11 or 12): it is not stored at all,
//           HGET is always the instruction right after its HEIGHT and meets the answer in
//           its own T5 (H_LAT 11) or T6 (H_LAT 12).
module vsp_core #(
    parameter ROM_FILE = "src/vsp_rom.mem",
    parameter RF_FILE  = "src/vsp_rf.mem",
    parameter integer NZ_LAT = 7,
    parameter integer H_LAT = 11
) (
    input  wire               clk,
    input  wire               rst,
    // frame setup: thread 0 leaves its GETPIX for the setup program while this is high
    input  wire               setup_req,
    input  wire [15:0]        in_frame,
    input  wire [31:0]        in_seed,
    // OUT instruction: external registers
    output reg                out_stb = 0,
    output reg  [3:0]         out_port = 0,
    output reg  signed [17:0] out_data = 0,
    // primary march results (one record per pixel)
    input  wire               res_valid,
    output wire               res_ready,
    input  wire               res_hit,
    input  wire               res_water,
    input  wire [14:0]        res_pix,
    input  wire [14:0]        res_t,
    input  wire signed [17:0] res_px, res_py, res_pz,
    input  wire signed [15:0] res_dx, res_dy, res_dz,
    // terrain height unit (shared with the march; request granted combinationally)
    output wire               h_req_valid,
    output wire signed [19:0] h_req_x,
    output wire signed [19:0] h_req_z,
    output wire [2:0]         h_req_thr,
    input  wire               h_req_ready,
    input  wire               h_rsp_pre,      // one clock before the answer is on h_rsp_h
    input  wire [2:0]         h_rsp_thr,      // (with h_rsp_pre; simulation check only)
    input  wire signed [15:0] h_rsp_h,
    // value noise unit
    output wire               nz_req_valid,
    output wire signed [19:0] nz_req_x,
    output wire signed [19:0] nz_req_z,
    output wire [3:0]         nz_req_cfg,
    output wire [2:0]         nz_req_thr,
    input  wire               nz_req_ready,
    input  wire               nz_rsp_valid,
    input  wire [2:0]         nz_rsp_thr,
    input  wire [7:0]         nz_rsp_n,
    // normalise / square root / divide unit
    output wire               c_req_valid,
    output wire [2:0]         c_req_kind,
    output wire signed [35:0] c_req_a,
    output wire signed [35:0] c_req_b,
    output wire signed [17:0] c_req_y,
    output wire [2:0]         c_req_thr,
    input  wire               c_req_ready,
    input  wire               c_rsp_valid,
    input  wire [2:0]         c_rsp_thr,
    input  wire signed [17:0] c_rsp_q0,
    input  wire signed [17:0] c_rsp_q1,
    input  wire signed [17:0] c_rsp_q2,
    // soft shadow unit: CREQ kind 5 (origin on c_req_a / c_req_y / c_req_b, thread on
    // c_req_thr); the answer is read with CQ 3
    output wire               s_req_valid,
    input  wire               s_req_ready,
    input  wire               s_rsp_valid,
    input  wire [2:0]         s_rsp_thr,
    input  wire [7:0]         s_rsp_gmin,
    // lookup ROM ports: address in T3, data two clocks later (registered ROM output)
    output wire [10:0]        aux_addr,
    input  wire [8:0]         aux_q,
    output wire [8:0]         qsin_addr,
    input  wire [15:0]        qsin_q,
    // debug: PC of thread 0 and hand-off state
    output reg  [10:0]        dbg_pc0 = 0,
    output wire [3:0]         dbg_flags,
    // finished pixels
    output reg                px_valid = 0,
    output reg  [14:0]        px_pix = 0,
    output reg  [23:0]        px_rgb = 0,
    input  wire               px_ready
);
    // ------------------------------------------------------------ opcodes (vsp.py OPS)
    localparam [4:0]
        OP_ADD = 5'd0,  OP_SUB = 5'd1,  OP_ABS = 5'd2,  OP_MIN = 5'd3,  OP_MAX = 5'd4,
        OP_AND = 5'd5,  OP_MUL = 5'd6,  OP_MAC = 5'd7,  OP_MADD = 5'd8,
        OP_VADD = 5'd9, OP_VSUB = 5'd10, OP_VMUL = 5'd11, OP_VMULV = 5'd12,
        OP_LERP = 5'd13, OP_ADDC = 5'd14, OP_VEXT = 5'd15, OP_VINS = 5'd16,
        OP_LUT = 5'd17, OP_SST = 5'd18, OP_SSDIV = 5'd19, OP_NOISE = 5'd20,
        OP_NGET = 5'd21, OP_HEIGHT = 5'd22, OP_HGET = 5'd23, OP_CREQ = 5'd24,
        OP_CQ = 5'd25, OP_GETPIX = 5'd26, OP_PUT = 5'd27, OP_OUT = 5'd28,
        OP_IN = 5'd29, OP_BR = 5'd30, OP_JMP = 5'd31;
    localparam [10:0] SETUP_ENTRY = 11'd2;

    // ------------------------------------------------------------ thread numbers
    // thrN = number of the thread whose instruction is in stage TN.  One counter per use,
    // kept apart so that each stays next to its logic.
    reg [2:0] thr0a = 3'd0 /* synthesis syn_preserve = 1 */;
    reg [2:0] thr0b = 3'd0 /* synthesis syn_preserve = 1 */;
    reg [2:0] thr2 = 3'd6 /* synthesis syn_preserve = 1 */;
    reg [2:0] thr4 = 3'd4 /* synthesis syn_preserve = 1 */;
    reg [2:0] thr5 = 3'd3 /* synthesis syn_preserve = 1 */;
    reg [2:0] thr7 = 3'd1 /* synthesis syn_preserve = 1 */;
    always @(posedge clk) begin
        if (rst) begin
            thr0a <= 3'd0; thr0b <= 3'd0; thr2 <= 3'd6; thr4 <= 3'd4; thr5 <= 3'd3; thr7 <= 3'd1;
        end else begin
            thr0a <= thr0a + 3'd1; thr0b <= thr0b + 3'd1; thr2 <= thr2 + 3'd1;
            thr4 <= thr4 + 3'd1; thr5 <= thr5 + 3'd1; thr7 <= thr7 + 3'd1;
        end
    end

    // ------------------------------------------------------------ PC / valid pipeline
    reg [10:0] pc_0 = 0, pc_1 = 0, pc_2 = 0, pc_3 = 0, pc_4 = 0, pc_5 = 0, pc_6 = 0, pc_7 = 0;
    reg        v_0 = 0, v_1 = 0, v_2 = 0, v_3 = 0, v_4 = 0, v_5 = 0, v_6 = 0, v_7 = 0;
    wire [10:0] pc_next;

    // ------------------------------------------------------------ T7 -> T0: microcode ROM
    reg [35:0] rom [0:2047] /* synthesis syn_ramstyle = "block_ram" */;
    initial $readmemh(ROM_FILE, rom);
    reg [35:0] rom_q = 0;
    always @(posedge clk) rom_q <= rom[pc_next];

    // ------------------------------------------------------------ T0/T1: register file
    wire [8:0] fa_0 = rom_q[17:9];
    wire [8:0] fb_0 = rom_q[8:0];
    wire [8:0] rfa_addr = fa_0[8] ? {1'b1, fa_0[7:0]} : {1'b0, thr0a, fa_0[4:0]};
    wire [8:0] rfb_addr = fb_0[8] ? {1'b1, fb_0[7:0]} : {1'b0, thr0b, fb_0[4:0]};
    reg  [35:0] rfa [0:511] /* synthesis syn_ramstyle = "block_ram" */;
    reg  [35:0] rfb [0:511] /* synthesis syn_ramstyle = "block_ram" */;
    initial begin
        $readmemh(RF_FILE, rfa);
        $readmemh(RF_FILE, rfb);
    end
    reg  [35:0] rfa_m = 0, rfb_m = 0, rfa_q = 0, rfb_q = 0;
    wire        rf_we;
    wire [8:0]  rf_waddr;
    wire [35:0] rf_wdata_a, rf_wdata_b;
    always @(posedge clk) begin
        if (rf_we) begin
            rfa[rf_waddr] <= rf_wdata_a;
            rfb[rf_waddr] <= rf_wdata_b;
        end
        rfa_m <= rfa[rfa_addr];
        rfb_m <= rfb[rfb_addr];
        rfa_q <= rfa_m;
        rfb_q <= rfb_m;
    end

    // ------------------------------------------------------------ per-thread ACC and noise result
    // ACC: written in T7, read in T2 (and passed on to T3); noise: written when the unit
    // answers, read in T5
    reg [35:0] acc_ram [0:15] /* synthesis syn_ramstyle = "distributed_ram" */;
    reg [7:0]  nz_ram [0:15] /* synthesis syn_ramstyle = "distributed_ram" */;
    integer rj;
    initial for (rj = 0; rj < 16; rj = rj + 1) begin
        acc_ram[rj] = 0; nz_ram[rj] = 0;
    end
    reg signed [35:0] acc_3 = 0;
    // the height answer is on the unit's output in clock (2 + H_LAT) of its HEIGHT: it belongs
    // to the thread in stage (2 + H_LAT) mod 8
    localparam integer H_ST  = (2 + H_LAT) % 8;
    reg         acc_we = 0;
    wire signed [35:0] r_7w;
    always @(posedge clk) begin
        if (acc_we) acc_ram[{1'b0, thr7}] <= r_7w;
        if (nz_rsp_valid) nz_ram[{1'b0, nz_rsp_thr}] <= nz_rsp_n;
    end

    // height answer strobe, registered here so that only the data crosses from the height unit
    reg         h_rsp_valid = 0 /* synthesis syn_preserve = 1 */;
    reg         h_rsp_valid_b = 0 /* synthesis syn_preserve = 1 */;
    always @(posedge clk) begin
        h_rsp_valid <= h_rsp_pre && !rst;
        h_rsp_valid_b <= h_rsp_pre && !rst;
    end

    // ------------------------------------------------------------ T2: decode and operands
    reg [35:0] ir_1 = 0, ir_2 = 0;
    wire        k_2  = ir_2[35];
    wire [4:0]  op_2 = ir_2[34:30];
    wire [3:0]  m_2  = ir_2[29:26];
    wire [7:0]  d_2  = ir_2[25:18];
    wire [8:0]  fb_2 = ir_2[8:0];
    wire signed [35:0] a_2 = rfa_q;
    wire signed [35:0] braw_2 = rfb_q;
    // decoded one stage early (from ir_1) so that only data multiplexers sit in T2
    wire [4:0]  op_1 = ir_1[34:30];
    reg         imm_2 = 0, is_vec_2 = 0, x_b_2 = 0, y_acc_2 = 0, vmulv_2 = 0, lerp_2 = 0;
    wire signed [35:0] b_2 = imm_2 ? {28'd0, fb_2[7:0]} : rfb_q;
    wire signed [35:0] acc_2 = acc_ram[{1'b0, thr2}];

    wire use_mul_2 = (op_2 == OP_MUL) || (op_2 == OP_MAC) || (op_2 == OP_MADD) ||
                     (op_2 == OP_VMUL) || (op_2 == OP_VMULV) || (op_2 == OP_LERP) ||
                     (op_2 == OP_ADDC);
    // U: 0 zero, 1 acc, 2 a, 3 a << sh
    wire [1:0] usel_2 = (op_2 == OP_MUL || op_2 == OP_VMUL || op_2 == OP_VMULV || op_2 == OP_ABS) ? 2'd0 :
                        (op_2 == OP_MAC) ? 2'd1 :
                        (op_2 == OP_MADD) ? 2'd3 : 2'd2;
    wire sub_2     = (op_2 == OP_SUB) || (op_2 == OP_VSUB) || (op_2 == OP_MIN) ||
                     (op_2 == OP_MAX) || (op_2 == OP_BR);
    wire abs_2     = (op_2 == OP_ABS);
    wire sh_en_2   = (op_2 == OP_ADD) || (op_2 == OP_SUB) || (op_2 == OP_ABS) ||
                     (op_2 == OP_MUL) || (op_2 == OP_MAC) || (op_2 == OP_MADD);
    wire [1:0] sh_2 = sh_en_2 ? m_2[1:0] : 2'd0;
    // saturation: 0 none, 1..3 scalar 255/256/32767, 4 vector lanes 0..255
    wire sat_sc_2  = sh_en_2 || (op_2 == OP_MIN) || (op_2 == OP_MAX) || (op_2 == OP_VEXT) ||
                     (op_2 == OP_SST) || (op_2 == OP_NGET) || (op_2 == OP_HGET) || (op_2 == OP_CQ);
    wire [2:0] sat_2 = is_vec_2 ? ((m_2[3:2] != 2'd0) ? 3'd4 : 3'd0) :
                       sat_sc_2 ? {1'b0, m_2[3:2]} : 3'd0;
    // R0 select: 0 adder/shift, 1 min/max, 2 and, 3 vext, 4 vins
    wire [2:0] r0sel_2 = (op_2 == OP_MIN || op_2 == OP_MAX) ? 3'd1 :
                         (op_2 == OP_AND) ? 3'd2 :
                         (op_2 == OP_VEXT) ? 3'd3 :
                         (op_2 == OP_VINS) ? 3'd4 : 3'd0;
    // unit result select: 0 none, 1 LUT9, 2 QSIN, 3 noise, 4 height, 5 CQ, 6 class, 7 IN
    wire [2:0] spec_2 = (op_2 == OP_LUT) ? ((m_2[2:0] == 3'd5) ? 3'd2 : 3'd1) :
                        (op_2 == OP_SST) ? 3'd1 :
                        (op_2 == OP_NOISE || op_2 == OP_NGET) ? 3'd3 :
                        (op_2 == OP_HGET) ? 3'd4 :
                        (op_2 == OP_CQ) ? 3'd5 :
                        (op_2 == OP_GETPIX) ? 3'd6 :
                        (op_2 == OP_IN) ? 3'd7 : 3'd0;
    wire has_res_2 = !((op_2 == OP_SSDIV) || (op_2 == OP_HEIGHT) || (op_2 == OP_CREQ) ||
                       (op_2 == OP_PUT) || (op_2 == OP_OUT) || (op_2 == OP_BR) || (op_2 == OP_JMP));

    // multiplier operands
    wire [35:0] lsub_2 = {braw_2[35:24] - a_2[35:24], braw_2[23:12] - a_2[23:12],
                          braw_2[11:0] - a_2[11:0]};
    wire [35:0] x_2 = lerp_2 ? lsub_2 : (x_b_2 ? braw_2 : a_2);
    wire [17:0] ys_2 = y_acc_2 ? acc_2[17:0] : b_2[17:0];
    // multiplier operand registers: kept in fabric (not packed into the DSP blocks)
    reg signed [17:0] ma0 = 0 /* synthesis syn_preserve = 1 */;
    reg signed [17:0] ma1 = 0 /* synthesis syn_preserve = 1 */;
    reg signed [17:0] ma2 = 0 /* synthesis syn_preserve = 1 */;
    reg signed [17:0] mb0 = 0 /* synthesis syn_preserve = 1 */;
    reg signed [17:0] mb1 = 0 /* synthesis syn_preserve = 1 */;
    reg signed [17:0] mb2 = 0 /* synthesis syn_preserve = 1 */;
    reg signed [35:0] a_3 = 0, b_3 = 0;

    // ------------------------------------------------------------ T2: unit requests
    // (request strobes decoded one stage early, like the other T2 controls)
    reg req_height_2 = 0, req_noise_2 = 0, req_creq_2 = 0, req_sreq_2 = 0, req_put_2 = 0,
        req_getpix_2 = 0, req_out_2 = 0, req_ssdiv_2 = 0;
    wire ss_ready;
    assign h_req_valid = req_height_2;
    assign h_req_x = a_2[19:0];
    assign h_req_z = braw_2[19:0];
    assign h_req_thr = thr2;
    assign nz_req_valid = req_noise_2;
    assign nz_req_x = a_2[19:0];
    assign nz_req_z = braw_2[19:0];
    assign nz_req_cfg = m_2;
    assign nz_req_thr = thr2;
    assign c_req_valid = req_creq_2;
    assign c_req_kind = m_2[2:0];
    assign c_req_a = a_2;
    assign c_req_b = braw_2;
    assign c_req_y = acc_2[17:0];
    assign c_req_thr = thr2;
    assign s_req_valid = req_sreq_2;

    // pixel output holding register
    wire put_ok_2 = !px_valid || px_ready;

    // march result hand-off: one record waits in hb_*; the thread whose GETPIX claims it
    // becomes the owner, the loader copies the fields its class needs into the owner's
    // r0..r7 in clocks without a write-back, and the owner's next GETPIX turn takes it
    reg        hb_valid = 0;
    reg [1:0]  hb_cls = 0;
    reg [14:0] hb_pix = 0, hb_t = 0;
    reg signed [17:0] hb_px = 0, hb_py = 0, hb_pz = 0;
    reg signed [15:0] hb_dx = 0, hb_dy = 0, hb_dz = 0;
    reg        ld_busy = 0, ld_done = 0;
    reg [2:0]  ld_thr = 0;
    reg [7:0]  ld_mask = 0;
    assign res_ready = !hb_valid;
    assign dbg_flags = {hb_valid, ld_busy, ld_done, px_valid};
    always @(posedge clk) if (thr0a == 3'd0) dbg_pc0 <= pc_0;

    wire own_2        = (ld_thr == thr2);
    wire setup_take_2 = req_getpix_2 && (thr2 == 3'd0) && setup_req && !((ld_busy || ld_done) && own_2);
    wire gp_claim_2   = req_getpix_2 && !setup_take_2 && hb_valid && !ld_busy && !ld_done;
    wire gp_done_2    = req_getpix_2 && ld_done && own_2;

    wire retry_2 = (req_height_2 && !h_req_ready) || (req_noise_2 && !nz_req_ready) ||
                   (req_creq_2 && !c_req_ready) || (req_sreq_2 && !s_req_ready) ||
                   (req_ssdiv_2 && !ss_ready) ||
                   (req_put_2 && !put_ok_2) ||
                   (req_getpix_2 && !setup_take_2 && !gp_done_2);

    // loader: stage A picks the next field (lowest set bit of ld_mask) into ldr_*, stage B
    // writes it in a clock without a write-back
    wire [2:0] ld_k = ld_mask[0] ? 3'd0 : ld_mask[1] ? 3'd1 : ld_mask[2] ? 3'd2 : ld_mask[3] ? 3'd3 :
                      ld_mask[4] ? 3'd4 : ld_mask[5] ? 3'd5 : ld_mask[6] ? 3'd6 : 3'd7;
    reg signed [17:0] ld_field;
    always @(*) begin
        case (ld_k)
            3'd0: ld_field = {3'b0, hb_pix};
            3'd1: ld_field = {{2{hb_dx[15]}}, hb_dx};
            3'd2: ld_field = {{2{hb_dy[15]}}, hb_dy};
            3'd3: ld_field = {{2{hb_dz[15]}}, hb_dz};
            3'd4: ld_field = hb_px;
            3'd5: ld_field = hb_pz;
            3'd6: ld_field = hb_py;
            default: ld_field = {3'b0, hb_t};
        endcase
    end
    reg        ldr_valid = 0;
    reg [2:0]  ldr_k = 0;
    reg signed [17:0] ldr_field = 0;
    reg        wb_we = 0 /* synthesis syn_preserve = 1 */;
    reg        wb_sel_a = 0 /* synthesis syn_preserve = 1 */;
    reg        wb_sel_b = 0 /* synthesis syn_preserve = 1 */;
    reg [8:0]  wb_addr = 0;
    wire        ld_we = ldr_valid && !wb_we;
    wire [7:0]  ld_mask_n = ld_mask & ~(8'd1 << ld_k);
    assign rf_we = wb_we | ld_we;
    assign rf_waddr = wb_we ? wb_addr : {1'b0, ld_thr, 2'b00, ldr_k};
    wire [35:0] ld_wdata = {{18{ldr_field[17]}}, ldr_field};
    assign rf_wdata_a = wb_sel_a ? r_7w : ld_wdata;
    assign rf_wdata_b = wb_sel_b ? r_7w : ld_wdata;

    // ------------------------------------------------------------ smoothstep index divider
    wire [8:0] ss_q;
    vsp_ssdiv u_ssdiv (
        .clk(clk), .rst(rst), .start(req_ssdiv_2 && ss_ready), .ready(ss_ready),
        .a(a_2[18:0]), .lo(braw_2[17:0]), .r(braw_2[35:18]), .q(ss_q)
    );

    // ------------------------------------------------------------ pipeline control registers
    reg [4:0] op_3 = 0, op_4 = 0, op_5 = 0, op_6 = 0, op_7 = 0;
    reg       k_3 = 0, k_4 = 0, k_5 = 0, k_6 = 0, k_7 = 0;
    reg [3:0] m_3 = 0, m_4 = 0, m_5 = 0;
    reg [7:0] d_3 = 0, d_4 = 0, d_5 = 0, d_6 = 0, d_7 = 0;
    reg [10:0] tgt_3 = 0, tgt_4 = 0, tgt_5 = 0, tgt_6 = 0, tgt_7 = 0, pcinc_7 = 0;
    reg       vec_3 = 0, vec_4 = 0;
    reg       usemul_3 = 0, usemul_4 = 0;
    reg [1:0] usel_3 = 0;
    reg       sub_3 = 0, abs_3 = 0, cin_4 = 0;
    reg [1:0] sh_3 = 0, sh_4 = 0, sh_5 = 0;
    reg [2:0] sat_3 = 0, sat_4 = 0, sat_5 = 0, sat_6 = 0, sat_7 = 0;
    reg [2:0] r0sel_3 = 0, r0sel_4 = 0, r0sel_5 = 0;
    reg [2:0] spec_3 = 0, spec_4 = 0, spec_5 = 0;
    reg       hasres_3 = 0, hasres_4 = 0, hasres_5 = 0, hasres_6 = 0, hasres_7 = 0;
    reg       retry_3 = 0, retry_4 = 0, retry_5 = 0, retry_6 = 0, retry_7 = 0;
    reg       stake_3 = 0, stake_4 = 0, stake_5 = 0, stake_6 = 0, stake_7 = 0;
    reg [1:0] cls_3 = 0, cls_4 = 0, cls_5 = 0;
    reg [17:0] imm18_3 = 0, imm18_4 = 0, imm18_5 = 0;
    reg [8:0] lut_idx_3 = 0;
    reg [2:0] lut_tbl_3 = 0;
    reg       lut_sst_3 = 0;

    // branch / jump target: BR = pc + signed offset, JMP = absolute
    wire [10:0] br_tgt_2 = pc_2 + {{2{ir_2[26]}}, ir_2[26:18]};
    wire [10:0] tgt_2 = (op_2 == OP_JMP) ? ir_2[10:0] : br_tgt_2;

    // ------------------------------------------------------------ T3: multipliers, adder operands
    wire signed [35:0] p0, p1, p2;
    vista_mult18r u_m0 (.clk(clk), .a(ma0), .b(mb0), .p(p0));
    vista_mult18r u_m1 (.clk(clk), .a(ma1), .b(mb1), .p(p1));
    vista_mult18r u_m2 (.clk(clk), .a(ma2), .b(mb2), .p(p2));
    wire        binv_3 = sub_3 | (abs_3 & b_3[35]);
    wire [35:0] ash_3 = (sh_3 == 2'd0) ? a_3 : (sh_3 == 2'd1) ? {a_3[27:0], 8'd0} :
                        (sh_3 == 2'd2) ? {a_3[20:0], 15'd0} : {a_3[19:0], 16'd0};
    wire [35:0] u_3w = (usel_3 == 2'd0) ? 36'd0 : (usel_3 == 2'd1) ? acc_3 :
                       (usel_3 == 2'd2) ? a_3 : ash_3;
    reg  [35:0] u_4 = 0, vb_4 = 0;
    reg signed [35:0] a_4 = 0, b_4 = 0;

    // lookup ROM addresses (T3): table bases SIN8 0, HOR 256, FOG 512, SST 1024, SH8 1536
    assign aux_addr = lut_sst_3 ? {2'b10, ss_q} :
                      (lut_tbl_3 == 3'd0) ? {3'b000, lut_idx_3[7:0]} :
                      (lut_tbl_3 == 3'd1) ? {3'b001, lut_idx_3[7:0]} :
                      (lut_tbl_3 == 3'd2) ? {3'b010, lut_idx_3[7:0]} :
                      (lut_tbl_3 == 3'd3) ? {2'b10, lut_idx_3} : {2'b11, lut_idx_3};
    assign qsin_addr = lut_idx_3;

    // ------------------------------------------------------------ T4: post-adder
    wire [35:0] v_4w = !usemul_4 ? vb_4 : (vec_4 ? {p2[19:8], p1[19:8], p0[19:8]} : p0);
    // one 38-bit carry chain; the guard bits between the 12-bit lanes either pass the carry
    // (scalar: 1 + 0) or cut it and inject the lane carry-in (vector: cin + cin)
    wire        g_u = vec_4 ? cin_4 : 1'b1;
    wire        g_v = vec_4 ? cin_4 : 1'b0;
    wire [37:0] add_ua = {u_4[35:24], g_u, u_4[23:12], g_u, u_4[11:0]};
    wire [37:0] add_vb = {v_4w[35:24], g_v, v_4w[23:12], g_v, v_4w[11:0]};
    wire [37:0] add_sum = add_ua + add_vb + {37'd0, cin_4};
    wire [35:0] s_4w = {add_sum[37:26], add_sum[24:13], add_sum[11:0]};
    reg signed [35:0] s_5 = 0, ua_5 = 0, vb_5 = 0;

    // norm / divide results: per-thread slots written when the unit answers, read in T4
    reg [17:0] cres0 [0:15] /* synthesis syn_ramstyle = "distributed_ram" */;
    reg [17:0] cres1 [0:15] /* synthesis syn_ramstyle = "distributed_ram" */;
    reg [17:0] cres2 [0:15] /* synthesis syn_ramstyle = "distributed_ram" */;
    integer ri;
    initial for (ri = 0; ri < 16; ri = ri + 1) begin
        cres0[ri] = 0; cres1[ri] = 0; cres2[ri] = 0;
    end
    always @(posedge clk) begin
        if (c_rsp_valid) begin
            cres0[{1'b0, c_rsp_thr}] <= c_rsp_q0;
            cres1[{1'b0, c_rsp_thr}] <= c_rsp_q1;
            cres2[{1'b0, c_rsp_thr}] <= c_rsp_q2;
        end
    end
    // shadow answers (CQ 3): the smallest gap of the thread's last march
    reg [7:0] sres [0:15] /* synthesis syn_ramstyle = "distributed_ram" */;
    initial for (ri = 0; ri < 16; ri = ri + 1) sres[ri] = 0;
    always @(posedge clk) if (s_rsp_valid) sres[{1'b0, s_rsp_thr}] <= s_rsp_gmin;
    reg [7:0] cpend = 0, spend = 0;
    wire [17:0] cres_4w = (m_4[1:0] == 2'd0) ? cres0[{1'b0, thr4}] :
                          (m_4[1:0] == 2'd1) ? cres1[{1'b0, thr4}] :
                          (m_4[1:0] == 2'd2) ? cres2[{1'b0, thr4}] : {10'd0, sres[{1'b0, thr4}]};
    wire        cwait_4w = (op_4 == OP_CQ) && ((m_4[1:0] == 2'd3) ? spend[thr4] : cpend[thr4]);
    reg signed [17:0] cq_5 = 0;

    // ------------------------------------------------------------ T5: shift / select
    wire signed [35:0] ssh_5 = (sh_5 == 2'd0) ? s_5 : (sh_5 == 2'd1) ? (s_5 >>> 8) :
                               (sh_5 == 2'd2) ? (s_5 >>> 15) : (s_5 >>> 16);
    wire        lt_5 = s_5[35];
    wire        zero_5 = (s_5 == 36'sd0);
    wire        pick_a_5 = (op_5 == OP_MIN) ? lt_5 : !lt_5;
    wire [1:0]  lane_5 = m_5[1:0];
    wire [11:0] vext_5 = (lane_5 == 2'd0) ? vb_5[11:0] : (lane_5 == 2'd1) ? vb_5[23:12] : vb_5[35:24];
    wire [35:0] vins_5 = {(lane_5 == 2'd2) ? vb_5[11:0] : ua_5[35:24],
                          (lane_5 == 2'd1) ? vb_5[11:0] : ua_5[23:12],
                          (lane_5 == 2'd0) ? vb_5[11:0] : ua_5[11:0]};
    reg signed [35:0] r0_5w;
    always @(*) begin
        case (r0sel_5)
            3'd1: r0_5w = pick_a_5 ? ua_5 : vb_5;
            3'd2: r0_5w = ua_5 & vb_5;
            3'd3: r0_5w = {{24{vext_5[11]}}, vext_5};
            3'd4: r0_5w = vins_5;
            default: r0_5w = ssh_5;
        endcase
    end
    // unit results; a height answer arriving in this very clock is taken directly
    wire signed [15:0] hres_5 = h_rsp_h;             // (used when H_ST == 5)
    // IN ports: 0 frame, 1 seed[17:0], 2 seed[31:18], 3 the 18-bit immediate of the word (LDI)
    wire [17:0] in_5 = (lane_5 == 2'd0) ? {2'b0, in_frame} :
                       (lane_5 == 2'd1) ? in_seed[17:0] :
                       (lane_5 == 2'd2) ? {4'b0, in_seed[31:18]} : imm18_5;
    // lookup data: SIN8 is signed, the other 9-bit tables are 0..256, QSIN is 16-bit signed
    wire        lut_signed_5 = (op_5 == OP_LUT) && (m_5[2:0] == 3'd0);
    reg signed [17:0] sp_5w;
    always @(*) begin
        case (spec_5)
            3'd1: sp_5w = {{9{lut_signed_5 & aux_q[8]}}, aux_q};
            3'd2: sp_5w = {{2{qsin_q[15]}}, qsin_q};
            3'd3: sp_5w = {10'd0, nz_ram[{1'b0, thr5}]};
            3'd4: sp_5w = {{2{hres_5[15]}}, hres_5};
            3'd5: sp_5w = cq_5;
            3'd6: sp_5w = {16'd0, cls_5};
            default: sp_5w = in_5;
        endcase
    end
    wire [2:0] cc_5 = m_5[3:1];
    reg        take_5w;
    always @(*) begin
        case (cc_5)
            3'd0: take_5w = zero_5;
            3'd1: take_5w = !zero_5;
            3'd2: take_5w = lt_5;
            3'd3: take_5w = !lt_5;
            3'd4: take_5w = lt_5 | zero_5;
            3'd5: take_5w = !lt_5 & !zero_5;
            3'd7: take_5w = 1'b1;
            default: take_5w = 1'b0;
        endcase
    end
    reg signed [35:0] r0_6 = 0;
    reg signed [17:0] sp_6 = 0;
    reg        issp_6 = 0;
    reg        take_6 = 0, take_7 = 0;

    // ------------------------------------------------------------ T6: result select, saturation flags
    // with H_LAT = 12 the height answer for an HGET right after its HEIGHT arrives here
    // (HGET saturates to 0..32767 or not at all: only the sign of the late value matters)
    wire        h_late_6 = (H_ST == 6) && (op_6 == OP_HGET);
    wire signed [35:0] r1l_6w = issp_6 ? {{18{sp_6[17]}}, sp_6} : r0_6;
    wire signed [35:0] r1_6w = h_late_6 ? {{20{h_rsp_h[15]}}, h_rsp_h} : r1l_6w;
    wire neg_6 = r1l_6w[35];
    wire ov255_6 = !neg_6 && (|r1l_6w[34:8]);
    wire ov256_6 = !neg_6 && ((|r1l_6w[34:9]) || (r1l_6w[8] && (|r1l_6w[7:0])));
    wire ov32k_6 = !neg_6 && (|r1l_6w[34:15]);
    // per lane {force 0, force maximum}; scalar modes use the same flags for all lanes
    wire [2:0] lz_n6w = (sat_6 == 3'd4) ? {r1l_6w[35], r1l_6w[23], r1l_6w[11]} :
                        (sat_6 == 3'd0) ? 3'b000 : {3{neg_6}};
    wire [2:0] lm_n6w = (sat_6 == 3'd4) ? {!r1l_6w[35] && (|r1l_6w[34:32]), !r1l_6w[23] && (|r1l_6w[22:20]),
                                           !r1l_6w[11] && (|r1l_6w[10:8])} :
                        (sat_6 == 3'd1) ? {3{ov255_6}} :
                        (sat_6 == 3'd2) ? {3{ov256_6}} :
                        (sat_6 == 3'd3) ? {3{ov32k_6}} : 3'b000;
    wire [2:0] lz_6w = h_late_6 ? {3{h_rsp_h[15] && (sat_6 != 3'd0)}} : lz_n6w;
    wire [2:0] lm_6w = h_late_6 ? 3'b000 : lm_n6w;
    reg signed [35:0] r_7 = 0;
    reg [2:0]  lz_7 = 0, lm_7 = 0;

    // ------------------------------------------------------------ T7: saturation, write-back, next PC
    // maximum: 255 per lane, or the scalar 255 / 256 / 32767
    wire [35:0] smax_7 = (sat_7 == 3'd4) ? {12'd255, 12'd255, 12'd255} :
                         (sat_7 == 3'd2) ? 36'd256 :
                         (sat_7 == 3'd3) ? 36'd32767 : 36'd255;
    assign r_7w = {lz_7[2] ? 12'd0 : (lm_7[2] ? smax_7[35:24] : r_7[35:24]),
                   lz_7[1] ? 12'd0 : (lm_7[1] ? smax_7[23:12] : r_7[23:12]),
                   lz_7[0] ? 12'd0 : (lm_7[0] ? smax_7[11:0]  : r_7[11:0])};
    // the write enables and the address are prepared in T6 (wb_we, wb_sel_*, wb_addr, acc_we)
    wire commit_6w = v_6 && !retry_6 && hasres_6 && !stake_6;
    wire wb_we_6w = commit_6w && (d_6[7] || !d_6[6]);
    wire [2:0] thr6w = thr7 + 3'd1;
    wire jump_7 = (op_7 == OP_JMP) || ((op_7 == OP_BR) && take_7);
    assign pc_next = !v_7 ? 11'd0 :
                     retry_7 ? pc_7 :
                     stake_7 ? SETUP_ENTRY :
                     jump_7 ? tgt_7 : pcinc_7;

    // ------------------------------------------------------------ sequential
    always @(posedge clk) begin
        if (rst) begin
            pc_0 <= 0; pc_1 <= 0; pc_2 <= 0; pc_3 <= 0; pc_4 <= 0; pc_5 <= 0; pc_6 <= 0; pc_7 <= 0;
            v_0 <= 0; v_1 <= 0; v_2 <= 0; v_3 <= 0; v_4 <= 0; v_5 <= 0; v_6 <= 0; v_7 <= 0;
            cpend <= 0; spend <= 0;
            hb_valid <= 0; ld_busy <= 0; ld_done <= 0; ld_mask <= 0; ld_thr <= 0; ldr_valid <= 0;
            wb_we <= 0; wb_sel_a <= 0; wb_sel_b <= 0; acc_we <= 0;
            px_valid <= 0; out_stb <= 0;
            retry_3 <= 0; retry_4 <= 0; retry_5 <= 0; retry_6 <= 0; retry_7 <= 0;
            req_height_2 <= 0; req_noise_2 <= 0; req_creq_2 <= 0; req_sreq_2 <= 0; req_put_2 <= 0;
            req_getpix_2 <= 0; req_out_2 <= 0; req_ssdiv_2 <= 0;
            stake_3 <= 0; stake_4 <= 0; stake_5 <= 0; stake_6 <= 0; stake_7 <= 0;
        end else begin
            // PC / valid
            pc_0 <= pc_next; v_0 <= 1'b1;
            pc_1 <= pc_0; v_1 <= v_0;
            pc_2 <= pc_1; v_2 <= v_1;
            pc_3 <= pc_2; v_3 <= v_2;
            pc_4 <= pc_3; v_4 <= v_3;
            pc_5 <= pc_4; v_5 <= v_4;
            pc_6 <= pc_5; v_6 <= v_5;
            pc_7 <= pc_6; v_7 <= v_6;

            // ---- T2 side effects
            out_stb <= req_out_2;
            if (req_out_2) begin
                out_port <= d_2[3:0];
                out_data <= b_2[17:0];
            end
            if (px_valid && px_ready) px_valid <= 1'b0;
            if (req_put_2 && put_ok_2) begin
                px_valid <= 1'b1;
                px_pix <= braw_2[14:0];
                px_rgb <= {a_2[31:24], a_2[19:12], a_2[7:0]};
            end
            if (req_creq_2 && c_req_ready) cpend[thr2] <= 1'b1;
            if (c_rsp_valid) cpend[c_rsp_thr] <= 1'b0;
            if (s_rsp_valid) spend[s_rsp_thr] <= 1'b0;
            if (req_sreq_2 && s_req_ready) spend[thr2] <= 1'b1;     // (a new march wins over an old answer)

            // march result -> hand-off buffer
            if (res_valid && res_ready) begin
                hb_valid <= 1'b1;
                hb_cls <= !res_hit ? 2'd0 : (res_water ? 2'd2 : 2'd1);
                hb_pix <= res_pix; hb_t <= res_t;
                hb_px <= res_px; hb_py <= res_py; hb_pz <= res_pz;
                hb_dx <= res_dx; hb_dy <= res_dy; hb_dz <= res_dz;
            end
            // GETPIX: claim the record; the loader copies the fields the class needs
            if (gp_claim_2) begin
                ld_busy <= 1'b1;
                ld_thr <= thr2;
                ld_mask <= (hb_cls == 2'd0) ? 8'b0000_1111 :
                           (hb_cls == 2'd1) ? 8'b1111_0001 : 8'b1011_1111;
            end
            if (ld_busy && !ldr_valid && (ld_mask != 8'd0)) begin
                ldr_valid <= 1'b1;
                ldr_k <= ld_k;
                ldr_field <= ld_field;
                ld_mask <= ld_mask_n;
            end
            if (ld_we) begin
                ldr_valid <= 1'b0;
                if (ld_mask == 8'd0) begin
                    ld_busy <= 1'b0;
                    ld_done <= 1'b1;
                end
            end
            if (gp_done_2) begin
                ld_done <= 1'b0;
                hb_valid <= 1'b0;
            end

            retry_3 <= retry_2; stake_3 <= setup_take_2;
            req_height_2 <= v_1 && (op_1 == OP_HEIGHT);
            req_noise_2  <= v_1 && (op_1 == OP_NOISE);
            req_creq_2   <= v_1 && (op_1 == OP_CREQ) && (ir_1[28:26] != 3'd5);
            req_sreq_2   <= v_1 && (op_1 == OP_CREQ) && (ir_1[28:26] == 3'd5);
            req_put_2    <= v_1 && (op_1 == OP_PUT);
            req_getpix_2 <= v_1 && (op_1 == OP_GETPIX);
            req_out_2    <= v_1 && (op_1 == OP_OUT);
            req_ssdiv_2  <= v_1 && (op_1 == OP_SSDIV);
            retry_4 <= retry_3; stake_4 <= stake_3;
            retry_5 <= retry_4 | cwait_4w; stake_5 <= stake_4;
            retry_6 <= retry_5; stake_6 <= stake_5;
            retry_7 <= retry_6; stake_7 <= stake_6;
            wb_we <= wb_we_6w; wb_sel_a <= wb_we_6w; wb_sel_b <= wb_we_6w;
            acc_we <= commit_6w && !k_6;
        end

        // ---- data path registers (no reset needed)
        ir_1 <= rom_q;
        ir_2 <= ir_1;
        imm_2 <= !ir_1[8] && (ir_1[7:5] != 3'd0);
        is_vec_2 <= (op_1 == OP_VADD) || (op_1 == OP_VSUB) || (op_1 == OP_VMUL) ||
                    (op_1 == OP_VMULV) || (op_1 == OP_LERP) || (op_1 == OP_ADDC);
        x_b_2 <= (op_1 == OP_MADD) || (op_1 == OP_ADDC);
        y_acc_2 <= (op_1 == OP_MADD) || (op_1 == OP_LERP) || (op_1 == OP_ADDC);
        vmulv_2 <= (op_1 == OP_VMULV);
        lerp_2 <= (op_1 == OP_LERP);
        // T2 -> T3
        ma0 <= is_vec_2 ? {{6{x_2[11]}}, x_2[11:0]} : x_2[17:0];
        ma1 <= {{6{x_2[23]}}, x_2[23:12]};
        ma2 <= {{6{x_2[35]}}, x_2[35:24]};
        mb0 <= vmulv_2 ? {{6{braw_2[11]}}, braw_2[11:0]} : ys_2;
        mb1 <= vmulv_2 ? {{6{braw_2[23]}}, braw_2[23:12]} : ys_2;
        mb2 <= vmulv_2 ? {{6{braw_2[35]}}, braw_2[35:24]} : ys_2;
        a_3 <= a_2; b_3 <= b_2; acc_3 <= acc_2;
        op_3 <= op_2; k_3 <= k_2; m_3 <= m_2; d_3 <= d_2; tgt_3 <= tgt_2;
        vec_3 <= is_vec_2; usemul_3 <= use_mul_2; usel_3 <= usel_2;
        sub_3 <= sub_2; abs_3 <= abs_2; sh_3 <= sh_2; sat_3 <= sat_2;
        r0sel_3 <= r0sel_2; spec_3 <= spec_2; hasres_3 <= has_res_2;
        cls_3 <= hb_cls;
        imm18_3 <= ir_2[17:0];
        lut_idx_3 <= braw_2[8:0]; lut_tbl_3 <= m_2[2:0]; lut_sst_3 <= (op_2 == OP_SST);
        // T3 -> T4
        u_4 <= u_3w;
        vb_4 <= b_3 ^ {36{binv_3}};
        cin_4 <= binv_3 & !usemul_3;
        a_4 <= a_3; b_4 <= b_3;
        op_4 <= op_3; k_4 <= k_3; m_4 <= m_3; d_4 <= d_3; tgt_4 <= tgt_3;
        vec_4 <= vec_3; usemul_4 <= usemul_3; sh_4 <= sh_3; sat_4 <= sat_3;
        r0sel_4 <= r0sel_3; spec_4 <= spec_3; hasres_4 <= hasres_3; cls_4 <= cls_3;
        imm18_4 <= imm18_3;
        // T4 -> T5
        s_5 <= s_4w; ua_5 <= a_4; vb_5 <= b_4;
        cq_5 <= cres_4w;
        op_5 <= op_4; k_5 <= k_4; m_5 <= m_4; d_5 <= d_4; tgt_5 <= tgt_4;
        sh_5 <= vec_4 ? 2'd0 : sh_4; sat_5 <= sat_4;
        r0sel_5 <= r0sel_4; spec_5 <= spec_4; hasres_5 <= hasres_4; cls_5 <= cls_4;
        imm18_5 <= imm18_4;
        // T5 -> T6
        r0_6 <= r0_5w;
        sp_6 <= sp_5w;
        issp_6 <= (spec_5 != 3'd0);
        take_6 <= take_5w;
        op_6 <= op_5; k_6 <= k_5; d_6 <= d_5; tgt_6 <= tgt_5;
        sat_6 <= sat_5; hasres_6 <= hasres_5;
        // T6 -> T7
        r_7 <= r1_6w;
        lz_7 <= lz_6w; lm_7 <= lm_6w; sat_7 <= sat_6;
        pcinc_7 <= pc_6 + 11'd1;
        take_7 <= take_6;
        op_7 <= op_6; k_7 <= k_6; d_7 <= d_6; tgt_7 <= tgt_6;
        hasres_7 <= hasres_6;
        wb_addr <= d_6[7] ? {2'b11, d_6[6:0]} : {1'b0, thr6w, d_6[4:0]};

    end

`ifdef VSP_SIM_CHECK
    // the height answer is taken in a fixed stage: check the thread tags in simulation
    reg [2:0] chk_thr [0:7];
    integer ci;
    always @(posedge clk) begin
        chk_thr[0] <= thr7;
        for (ci = 1; ci < 8; ci = ci + 1) chk_thr[ci] <= chk_thr[ci-1];
        if (!rst && nz_rsp_valid && (NZ_LAT > 10))
            $display("VSP ERROR: the noise unit is too slow for NGET right after NOISE");
        if (!rst && h_rsp_pre && (h_rsp_thr !== chk_thr[(H_ST + 7) % 8]))
            $display("VSP ERROR: height answer for thread %0d in the slot of thread %0d", h_rsp_thr, chk_thr[(H_ST + 7) % 8]);
        if (!rst && v_6 && !retry_6 && (op_6 == OP_HGET) && !((H_ST == 6) ? h_rsp_valid_b : h_rsp_valid))
            $display("VSP ERROR: HGET without a height answer (HGET must follow its HEIGHT directly)");
    end
`endif

    wire unused_ok = &{1'b0, k_2, d_2, h_rsp_thr, 1'b0};
endmodule

// Smoothstep index: t = 0 if d <= 0, 256 if d >= r, else floor(d * 256 / r) with d = a - lo.
// One division at a time: `start` (only while `ready`) takes the operands, q is valid in the
// ninth clock after it - the T3 of the SST that follows the SSDIV in its thread - and the
// next division may start in that same clock.
module vsp_ssdiv (
    input  wire        clk,
    input  wire        rst,
    input  wire        start,
    output wire        ready,
    input  wire signed [18:0] a,
    input  wire signed [17:0] lo,
    input  wire [17:0] r,
    output wire [8:0]  q
);
    reg signed [19:0] d_i = 0;
    reg [17:0] r_i = 0;
    reg        busy = 0;
    reg [2:0]  cnt = 0;
    reg [19:0] rem = 0;
    reg [6:0]  qq = 0;
    reg        zero = 0, full = 0;
    assign ready = !busy;
    // 8 non-restoring steps; the first one also decides the two clamps
    wire signed [19:0] d_m_r = d_i - {2'b00, r_i};
    wire [19:0] rem_n = rem[19] ? ({rem[18:0], 1'b0} + {2'b00, r_i}) : ({rem[18:0], 1'b0} - {2'b00, r_i});
    always @(posedge clk) begin
        if (rst) busy <= 1'b0;
        else if (start) begin
            busy <= 1'b1; cnt <= 3'd0;
        end else if (busy) begin
            cnt <= cnt + 3'd1;
            if (cnt == 3'd7) busy <= 1'b0;
        end
        if (start) begin
            d_i <= {a[18], a} - {{2{lo[17]}}, lo};
            r_i <= r;
        end
        if (busy) begin
            if (cnt == 3'd0) begin
                rem <= {d_i[18:0], 1'b0} - {2'b00, r_i};
                qq <= 7'd0;
                zero <= (d_i <= 20'sd0);
                full <= !d_m_r[19];
            end else begin
                rem <= rem_n;
                qq <= {qq[5:0], !rem[19]};
            end
        end
    end
    wire [7:0] q8 = {qq, !rem[19]};
    assign q = zero ? 9'd0 : (full ? 9'd256 : {1'b0, q8});
endmodule
