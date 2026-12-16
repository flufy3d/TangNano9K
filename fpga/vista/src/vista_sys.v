// VISTA system shell for the Tang Nano 9K + 5-inch 800x480 RGB LCD:
//   * 27 MHz -> 33.75 / 67.5 / 54 MHz core/PSRAM clock (rPLL, parameter FAST = 0 / 1 / 2);
//     the LCD pixel clock is half of it
//   * in-package 8 MB PSRAM controller (psram.v, shared through row_xfer)
//   * framebuffer display: 200x120 RGB888 stored 1 pixel per 32-bit word, rows of 512
//     words, buffer b at row address 128*b .. 128*b + 119
//   * framebuffer writer (EXT = 0): raster pixel stream -> row store -> PSRAM, double
//     buffered, swapped at vertical blanking; the writer computes the frame hash
//   * external renderer (EXT = 1): single-word writes into the buffer back_buf, three
//     buffers: a finished frame waits for the vertical blanking while the renderer already
//     draws the next one into the third buffer
//   * seed keys, LEDs and USB serial (line "seed frame hash" for every frame)
//
// The LCD and HDMI top levels differ only in what feeds the pixel stream (pix_we/pix_rgb):
// top_fbtest drives a test pattern, top_lcd will drive the procedural renderer.
module vista_sys #(
    parameter integer EXT = 0,         // 1: external renderer frame ready/hash + direct writes
    parameter [31:0] BOOT_SEED = 32'd0,
    parameter integer FAST = 0,        // core / PSRAM clock: 0 = 33.75 MHz, 1 = 67.5 MHz, 2 = 54 MHz
    parameter integer LINE_LATCH = 1   // 0: the values of a serial line stay put while it is sent
                                       // (EXT, while line_busy), so they are not copied
) (
    input  wire        clk27,
    input  wire        btn_prev_n,    // S1
    input  wire        btn_next_n,    // S2
    output wire [5:0]  led_n,
    output wire        clk,           // 67.5 MHz, twice the pixel clock
    output wire        rst,
    output wire        pclk,          // pixel clock as a signal of clk (33.75 MHz)
    output wire [23:0] rgb,
    output wire        de,
    output wire        hs,
    output wire        vs,
    output wire [1:0]  dith,          // 2x2 ordered-dither index of the pixel on rgb
    output reg         uart_tx = 1'b1,
    input  wire        uart_rx,
    // pixel stream from the renderer / test pattern (raster order 200x120)
    input  wire        pix_we,
    input  wire [23:0] pix_rgb,
    output wire        pix_ready,
    // status to the pixel-stream client
    output wire        swap_stb,      // pulse: the shown frame was swapped
    output wire [15:0] frame_no,
    output wire [31:0] frame_hash,
    output wire        frame_tick,    // 60 Hz vertical blanking tick
    output wire [31:0] seed_out,
    output wire        load_out,
    // external renderer direct pixel write (single 32-bit PSRAM word)
    input  wire        dw_valid,
    input  wire [20:0] dw_addr,
    input  wire [31:0] dw_data,
    output wire        dw_ready,
    output wire        dw_idle,
    // external renderer framebuffer row read (hash readback)
    input  wire        hr_req,
    input  wire [11:0] hr_row,
    output wire        hr_done,
    output wire        hr_rvalid,
    output wire [8:0]  hr_x,
    output wire [31:0] hr_data,
    // external renderer: frame completion and report
    input  wire        ext_frame_ready,   // level: the frame in back_buf is complete
    output wire        ext_taken,         // with ext_frame_ready: queued for display; back_buf
                                          // names the next buffer from the next clock on
    input  wire        ext_line_stb,      // pulse: send the line "seed frame hash" below
    input  wire [31:0] ext_frame_hash,
    input  wire [15:0] ext_frame_no,
    input  wire [31:0] ext_frame_seed,
    output wire        line_busy,         // the serial line is being sent
    output wire [1:0]  back_buf,
    // debug line: dbg_stb sends "dbg_a dbg_b dbg_c" in the same format as a frame line
    input  wire        dbg_stb,
    input  wire [31:0] dbg_a,
    input  wire [15:0] dbg_b,
    input  wire [31:0] dbg_c,
    // in-package PSRAM: the tools connect these six ports by name
    output wire [1:0]  O_psram_ck,
    output wire [1:0]  O_psram_ck_n,
    inout  wire [1:0]  IO_psram_rwds,
    inout  wire [15:0] IO_psram_dq,
    output wire [1:0]  O_psram_reset_n,
    output wire [1:0]  O_psram_cs_n
);
    // ------------------------------------------------------------ PLL (same as pcae2_sys)
    wire clk_i, clk_p, pll_lock;
    rPLL #(
        .FCLKIN("27"), .IDIV_SEL((FAST == 2) ? 0 : (FAST == 1) ? 1 : 3), .FBDIV_SEL((FAST == 2) ? 1 : 4),
        .ODIV_SEL((FAST == 0) ? 16 : 8),
        .DYN_IDIV_SEL("false"), .DYN_FBDIV_SEL("false"), .DYN_ODIV_SEL("false"),
        .PSDA_SEL("0100"), .DYN_DA_EN("true"), .DUTYDA_SEL("1000"),
        .CLKOUT_FT_DIR(1'b1), .CLKOUTP_FT_DIR(1'b1), .CLKOUT_DLY_STEP(0), .CLKOUTP_DLY_STEP(0),
        .CLKFB_SEL("internal"), .CLKOUT_BYPASS("false"), .CLKOUTP_BYPASS("false"),
        .CLKOUTD_BYPASS("false"), .DYN_SDIV_SEL(2), .CLKOUTD_SRC("CLKOUT"), .CLKOUTD3_SRC("CLKOUT"),
        .DEVICE("GW1NR-9C")
    ) u_pll (
        .CLKOUT(clk_i), .LOCK(pll_lock), .CLKOUTP(clk_p), .CLKOUTD(), .CLKOUTD3(),
        .RESET(1'b0), .RESET_P(1'b0), .CLKIN(clk27), .CLKFB(1'b0),
        .FBDSEL(6'b0), .IDSEL(6'b0), .ODSEL(6'b0),
        .PSDA(4'd4), .DUTYDA(4'd12), .FDLY(4'b1111)
    );
    assign clk = clk_i;

    reg [7:0] rst_sr = 8'hFF;
    always @(posedge clk_i or negedge pll_lock)
        if (!pll_lock) rst_sr <= 8'hFF; else rst_sr <= {rst_sr[6:0], 1'b0};
    wire rst_pll = rst_sr[7];
    assign O_psram_reset_n = {2{~rst_pll}};

    // ------------------------------------------------------------ PSRAM controller
    wire        m_busy, m_start, m_rw, m_wreq, m_rvalid;
    wire [20:0] m_addr;
    wire [6:0]  m_len;
    wire [31:0] m_rdata, m_wdata;
    psram u_ram (
        .clk(clk), .clk_p(clk_p), .resetn(~rst_pll), .busy(m_busy),
        .start(m_start), .rw(m_rw), .addr(m_addr), .len(m_len),
        .wreq(m_wreq), .wdata(m_wdata), .rdata(m_rdata), .rvalid(m_rvalid),
        .diag_clr(1'b0), .diag_early(), .diag_late(), .diag_timeout(), .diag_split(), .diag_lat1x(),
        .O_psram_ck(O_psram_ck), .O_psram_ck_n(O_psram_ck_n),
        .IO_psram_rwds(IO_psram_rwds), .IO_psram_dq(IO_psram_dq), .O_psram_cs_n(O_psram_cs_n)
    );

    reg boot_wait = 1;
    always @(posedge clk) if (rst_pll) boot_wait <= 1'b1; else if (!m_busy) boot_wait <= 1'b0;
    assign rst = rst_pll | boot_wait;

    // ------------------------------------------------------------ framebuffer swap state
    reg [1:0] front = 2'd0, back = 2'd1;      // buffer shown, buffer being drawn
    reg       front_valid = 1'b0;
    reg       pend_valid = 1'b0;              // EXT: a finished frame waits for the blanking
    reg [1:0] pend_buf = 2'd0;
    reg swap_stb_r = 1'b0;
    wire frame_ready;
    wire disp_req;
    wire [6:0] disp_row;
    assign back_buf = back;
    wire [31:0] frame_hash_eff = EXT ? ext_frame_hash : frame_hash;
    wire [15:0] frame_no_eff = EXT ? ext_frame_no : frame_no;

    // ------------------------------------------------------------ arbiter + row_xfer (W=200)
    localparam [1:0] K_NONE = 2'd0, K_DISP = 2'd1, K_WR = 2'd2, K_HR = 2'd3;
    localparam [1:0] DW_IDLE = 2'd0, DW_GO = 2'd1, DW_ACK = 2'd2, DW_RUN = 2'd3;
    reg  [1:0]  xf_kind = K_NONE;
    reg         xf_go = 0, xf_rw = 0, xf_active = 0;
    reg  [11:0] xf_row = 0;
    wire        xf_busy, xf_done;
    wire [8:0]  xf_x, xf_xa;
    wire        wr_req;
    wire [11:0] wr_row;
    wire [31:0] wr_wdata;
    reg         wr_done = 0;
    reg         hr_done_r = 0;
    wire        disp_ack_r;
    wire        wr_req_eff = (EXT != 0) ? 1'b0 : wr_req;

    // row_xfer gets its own internal PSRAM request bus, muxed with direct word writes
    wire        xf_m_start, xf_m_rw;
    wire [20:0] xf_m_addr;
    wire [6:0]  xf_m_len;
    row_xfer #(.W(200)) u_xfer (
        .clk(clk), .go(xf_go), .rw(xf_rw), .row(xf_row), .busy(xf_busy), .done(xf_done),
        .x(xf_x), .x_ahead(xf_xa),
        .m_busy(m_busy), .m_start(xf_m_start), .m_rw(xf_m_rw), .m_addr(xf_m_addr), .m_len(xf_m_len),
        .m_wreq(m_wreq), .m_rvalid(m_rvalid)
    );

    // direct single-word write engine
    reg  [1:0]  dw_st = DW_IDLE;
    reg  [20:0] dw_addr_r = 0;
    reg  [31:0] dw_data_r = 0;
    wire        use_dw = (dw_st != DW_IDLE);
    assign dw_idle = (dw_st == DW_IDLE);
    assign dw_ready = (EXT != 0) && !rst && (dw_st == DW_IDLE) && !xf_active &&
                      !disp_req && !hr_req && !wr_req_eff;
    wire        take_dw = dw_valid && dw_ready;
    assign m_start = use_dw ? ((dw_st == DW_GO) && !m_busy) : xf_m_start;
    assign m_rw    = use_dw ? 1'b0 : xf_m_rw;
    assign m_addr  = use_dw ? dw_addr_r : xf_m_addr;
    assign m_len   = use_dw ? 7'd1 : xf_m_len;
    assign m_wdata = use_dw ? dw_data_r : wr_wdata;
    always @(posedge clk) begin
        if (rst) begin
            dw_st <= DW_IDLE; dw_addr_r <= 0; dw_data_r <= 0;
        end else begin
            case (dw_st)
                DW_IDLE: if (take_dw) begin
                    dw_addr_r <= dw_addr; dw_data_r <= dw_data; dw_st <= DW_GO;
                end
                DW_GO:  if (!m_busy) dw_st <= DW_ACK;
                DW_ACK: dw_st <= DW_RUN;
                DW_RUN: if (!m_busy) dw_st <= DW_IDLE;
                default: dw_st <= DW_IDLE;
            endcase
        end
    end

    // hash row read snoop
    assign hr_rvalid = m_rvalid && xf_active && (xf_kind == K_HR);
    assign hr_x = xf_x;
    assign hr_data = m_rdata;
    assign hr_done = hr_done_r;

    reg disp_ack = 0, disp_done_r = 0;
    always @(posedge clk) begin
        xf_go <= 1'b0;
        disp_ack <= 1'b0;
        disp_done_r <= 1'b0;
        wr_done <= 1'b0;
        hr_done_r <= 1'b0;
        if (rst) begin
            xf_kind <= K_NONE; xf_active <= 1'b0; xf_row <= 12'd0; xf_rw <= 1'b0;
        end else if (xf_done) begin
            if (xf_kind == K_DISP) disp_done_r <= 1'b1;
            else if (xf_kind == K_WR) wr_done <= 1'b1;
            else if (xf_kind == K_HR) hr_done_r <= 1'b1;
            xf_kind <= K_NONE;
            xf_active <= 1'b0;
        end else if (!xf_active && (dw_st == DW_IDLE)) begin
            if (disp_req) begin
                xf_kind <= K_DISP; xf_rw <= 1'b1;
                xf_row <= {3'b0, front, disp_row};
                xf_go <= 1'b1; xf_active <= 1'b1;
                disp_ack <= 1'b1;
            end else if (wr_req_eff) begin
                xf_kind <= K_WR; xf_rw <= 1'b0;
                xf_row <= {3'b0, back, wr_row[6:0]};
                xf_go <= 1'b1; xf_active <= 1'b1;
            end else if (hr_req && !hr_done_r) begin
                xf_kind <= K_HR; xf_rw <= 1'b1;
                xf_row <= hr_row;
                xf_go <= 1'b1; xf_active <= 1'b1;
            end
        end
    end
    assign disp_ack_r = disp_ack;

    // ------------------------------------------------------------ display
    wire disp_done_w = disp_done_r;
    wire line_tick_unused;
    fb_display u_disp (
        .clk(clk), .rst(rst), .front(front[0]), .front_valid(front_valid),
        .disp_req(disp_req), .disp_row(disp_row), .disp_ack(disp_ack_r),
        .disp_done(disp_done_w), .xfer_x(xf_x), .m_rvalid(m_rvalid), .m_rdata(m_rdata),
        .pclk(pclk), .rgb(rgb), .de(de), .hs(hs), .vs(vs), .dith(dith),
        .frame_tick(frame_tick), .line_tick_o(line_tick_unused)
    );

    // ------------------------------------------------------------ writer
    wire swap_stb_w = swap_stb_r;
    generate
        if (EXT == 0) begin : g_writer
            fb_writer u_wr (
                .clk(clk), .rst(rst), .pix_we(pix_we), .pix_rgb(pix_rgb), .pix_ready(pix_ready),
                .frame_stb(swap_stb_w), .frame_ready(frame_ready), .frame_no(frame_no),
                .frame_hash(frame_hash), .wr_req(wr_req), .wr_row(wr_row), .wr_done(wr_done),
                .xa(xf_xa), .m_wdata(wr_wdata)
            );
        end else begin : g_nowriter
            assign pix_ready = 1'b0;
            assign frame_ready = 1'b0;
            assign frame_no = 16'd0;
            assign frame_hash = 32'd0;
            assign wr_req = 1'b0;
            assign wr_row = 12'd0;
            assign wr_wdata = 32'd0;
        end
    endgenerate
    assign swap_stb = swap_stb_r;

    // EXT: front, pend_buf (while pend_valid) and back are three different buffers.  The
    // frame tick comes four lines after the last row fetch of a frame and 45 lines before
    // the first of the next, so `front` may change there whatever the PSRAM is doing.
    wire       take  = (EXT != 0) && ext_frame_ready && !pend_valid;
    wire [1:0] third = 2'd3 - front - back;
    assign ext_taken = take;
    always @(posedge clk) begin
        swap_stb_r <= 1'b0;
        if (rst) begin
            front <= 2'd0; back <= 2'd1; front_valid <= 1'b0; pend_valid <= 1'b0; pend_buf <= 2'd0;
        end else if (EXT != 0) begin
            if (take) begin
                pend_valid <= 1'b1; pend_buf <= back; back <= third;
            end else if (frame_tick && pend_valid) begin
                front <= pend_buf; pend_valid <= 1'b0;
                front_valid <= 1'b1;
                swap_stb_r <= 1'b1;
            end
        end else if (frame_tick && frame_ready && !xf_active && (dw_st == DW_IDLE)) begin
            front <= {1'b0, ~front[0]};
            back <= {1'b0, ~back[0]};
            front_valid <= 1'b1;
            swap_stb_r <= 1'b1;
        end
    end

    // ------------------------------------------------------------ buttons / seed / LEDs
    // serial byte receiver (same 115200 8N1 timing as pcae2_sys)
    localparam integer UART_DIV = (FAST == 2) ? 469 : (FAST == 1) ? 586 : 293;      // clock / 115200
    reg  [2:0]  rxs = 3'b111;
    reg  [9:0]  rdiv = 0;
    reg  [3:0]  rbits = 0;
    reg  [7:0]  rx_byte = 0;
    reg         rx_stb = 0;
    always @(posedge clk) begin
        rxs <= {rxs[1:0], uart_rx};
        rx_stb <= 1'b0;
        if (rbits == 0) begin
            if (!rxs[2]) begin rbits <= 4'd9; rdiv <= UART_DIV + UART_DIV / 2 - 1; end
        end else if (rdiv != 0) rdiv <= rdiv - 10'd1;
        else begin
            rdiv <= UART_DIV - 1; rbits <= rbits - 4'd1;
            if (rbits == 4'd1) rx_stb <= rxs[2];
            else rx_byte <= {rxs[2], rx_byte[7:1]};
        end
    end
    wire [31:0] seed;
    wire        load;
    seed_keys #(.BOOT_SEED(BOOT_SEED)) u_keys (
        .clk(clk), .rst(rst), .frame_tick(frame_tick),
        .btn_prev_n(btn_prev_n), .btn_next_n(btn_next_n),
        .x_prev(rx_stb && rx_byte == 8'h2D),       // '-'
        .x_next(rx_stb && rx_byte == 8'h2B),       // '+'
        .x_again(rx_stb && rx_byte == 8'h52),      // 'R'
        .x_home(rx_stb && rx_byte == 8'h5A),       // 'Z'
        .x_rand(rx_stb && rx_byte == 8'h3F),       // '?'
        .seed(seed), .load(load)
    );
    wire [31:0] frame_seed_eff = EXT ? ext_frame_seed : seed;
    assign seed_out = seed;
    assign load_out = load;
    assign led_n = ~seed[5:0];

    // ------------------------------------------------------------ serial line: seed frame hash
    function [7:0] hex(input [3:0] n);
        hex = (n < 10) ? (8'h30 + {4'b0, n}) : (8'h37 + {4'b0, n});
    endfunction
    localparam integer LEN = 24;
    reg  [31:0] l_seed = 0, l_hash = 0;
    reg  [15:0] l_gen = 0;
    reg  [4:0]  ci = 0;
    reg         sending = 0;
    reg  [9:0]  sh = 10'h3FF, bdiv = 0;
    reg  [3:0]  bits = 0;
    reg  [3:0]  tx_nib;
    reg  [7:0]  tx_char;
    wire [31:0] t_seed = (LINE_LATCH != 0) ? l_seed : frame_seed_eff;
    wire [15:0] t_gen  = (LINE_LATCH != 0) ? l_gen  : frame_no_eff;
    wire [31:0] t_hash = (LINE_LATCH != 0) ? l_hash : frame_hash_eff;
    assign line_busy = sending || (bits != 0);
    always @(*) begin
        case (ci)
            5'd0:  tx_nib = t_seed[31:28];
            5'd1:  tx_nib = t_seed[27:24];
            5'd2:  tx_nib = t_seed[23:20];
            5'd3:  tx_nib = t_seed[19:16];
            5'd4:  tx_nib = t_seed[15:12];
            5'd5:  tx_nib = t_seed[11:8];
            5'd6:  tx_nib = t_seed[7:4];
            5'd7:  tx_nib = t_seed[3:0];
            5'd9:  tx_nib = t_gen[15:12];
            5'd10: tx_nib = t_gen[11:8];
            5'd11: tx_nib = t_gen[7:4];
            5'd12: tx_nib = t_gen[3:0];
            5'd14: tx_nib = t_hash[31:28];
            5'd15: tx_nib = t_hash[27:24];
            5'd16: tx_nib = t_hash[23:20];
            5'd17: tx_nib = t_hash[19:16];
            5'd18: tx_nib = t_hash[15:12];
            5'd19: tx_nib = t_hash[11:8];
            5'd20: tx_nib = t_hash[7:4];
            default: tx_nib = t_hash[3:0];
        endcase
        if (ci == 5'd8 || ci == 5'd13) tx_char = 8'h20;
        else if (ci == 5'd22) tx_char = 8'h0D;
        else if (ci == 5'd23) tx_char = 8'h0A;
        else tx_char = hex(tx_nib);
    end
    wire line_stb = (EXT != 0) ? ext_line_stb : swap_stb_r;
    always @(posedge clk) begin
        if (line_stb && !sending && bits == 0) begin
            l_seed <= frame_seed_eff; l_gen <= frame_no_eff; l_hash <= frame_hash_eff;
            sending <= 1'b1; ci <= 0;
        end else if (dbg_stb && !sending && bits == 0) begin
            l_seed <= dbg_a; l_gen <= dbg_b; l_hash <= dbg_c;
            sending <= 1'b1; ci <= 0;
        end
        if (bits != 0) begin
            if (bdiv == UART_DIV - 1) begin
                bdiv <= 0; bits <= bits - 4'd1; uart_tx <= sh[1]; sh <= {1'b1, sh[9:1]};
            end else bdiv <= bdiv + 10'd1;
        end else if (sending) begin
            sh <= {1'b1, tx_char, 1'b0}; uart_tx <= 1'b0; bits <= 4'd10; bdiv <= 0;
            if (ci == LEN - 1) sending <= 1'b0; else ci <= ci + 5'd1;
        end
    end
endmodule
