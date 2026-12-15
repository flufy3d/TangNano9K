// VISTA LCD scanout: 800x480 RGB888 at 33.75 MHz pixel clock from the 200x120 framebuffer
// in PSRAM (each internal pixel shown 4x4).  Row r is fetched once into one half of a
// two-row block-RAM line store while the other half is being shown; the fetch is requested
// during the LCD line before the 4-line group that needs it, and moved by the shared
// row_xfer through the PSRAM arbiter in vista_sys.
//
// Video timing is the same 800x480 DE-mode raster as PCAE's lcd2 build (1056x525 total,
// active-low syncs, pixel clock = clk/2, 60.9 Hz).
module fb_display (
    input  wire        clk,
    input  wire        rst,
    input  wire        front,          // framebuffer currently shown (0/1)
    input  wire        front_valid,    // at least one complete frame has been swapped in
    // row fetch handshake with the arbiter in vista_sys
    output reg         disp_req = 0,  // level: please read disp_row
    output reg  [6:0]  disp_row = 0,
    input  wire        disp_ack,       // pulse: row_xfer started for us
    input  wire        disp_done,      // pulse: row_xfer finished
    input  wire [8:0]  xfer_x,         // row_xfer word counter
    input  wire        m_rvalid,
    input  wire [31:0] m_rdata,
    // video signals in the same convention as pcae2_core (change as pclk rises)
    output reg         pclk = 0,
    output reg  [23:0] rgb = 0,
    output reg         de = 0,
    output reg         hs = 0,
    output reg         vs = 0,
    output reg  [1:0]  dith = 0,
    output reg         frame_tick = 0, // one clock into vertical blanking
    output wire        line_tick_o
);
    localparam H_ACT = 800, H_FP = 210, H_SYNC = 20, H_BP = 26;
    localparam V_ACT = 480, V_FP = 22,  V_SYNC = 10, V_BP = 13;
    localparam H_TOT = H_ACT + H_FP + H_SYNC + H_BP;   // 1056
    localparam V_TOT = V_ACT + V_FP + V_SYNC + V_BP;   // 525
    localparam LAT = 5;

    always @(posedge clk) pclk <= ~pclk;
    wire pe = ~pclk;

    reg [10:0] hcnt = 0;
    reg [9:0]  vcnt = 0;
    wire h_end = (hcnt == H_TOT - 1);
    always @(posedge clk) if (pe) begin
        hcnt <= h_end ? 11'd0 : hcnt + 11'd1;
        if (h_end) vcnt <= (vcnt == V_TOT - 1) ? 10'd0 : vcnt + 10'd1;
    end
    wire line_tick = pe && h_end;
    assign line_tick_o = line_tick;
    always @(posedge clk) frame_tick <= line_tick && (vcnt == V_ACT - 1);

    // fetch coordinate inside the 800-pixel active line
    wire [10:0] gx_full = hcnt - (LAT - 1);
    wire [7:0]  xi = gx_full[9:2];                 // 0..199
    wire        disp_half = vcnt[2];               // row r = vcnt>>2, r&1 = vcnt[2]

    // ------------------------------------------------------------ line store (two rows)
    reg [23:0] line_mem [0:511] /* synthesis syn_ramstyle = "block_ram" */;
    reg [23:0] line_q;
    reg [6:0]  fetch_row_r = 0;
    reg        fetching = 0;
    wire [8:0] line_raddr = {disp_half, xi};
    always @(posedge clk) begin
        if (m_rvalid && fetching)
            line_mem[{fetch_row_r[0], xfer_x[7:0]}] <= m_rdata[23:0];
        line_q <= line_mem[line_raddr];
    end

    // ------------------------------------------------------------ video timing registers
    wire de_w = (vcnt < V_ACT) && (hcnt >= LAT - 1) && (hcnt < H_ACT + LAT - 1);
    wire hs_w = (hcnt >= H_ACT + H_FP + LAT - 1) && (hcnt < H_ACT + H_FP + H_SYNC + LAT - 1);
    wire vs_w = (vcnt >= V_ACT + V_FP) && (vcnt < V_ACT + V_FP + V_SYNC);
    always @(posedge clk) if (pe) begin
        de <= de_w;
        hs <= ~hs_w;
        vs <= ~vs_w;
        dith <= {~hcnt[0] ^ vcnt[0], vcnt[0]};
        rgb <= (de_w && front_valid) ? line_q : 24'd0;
    end

    // ------------------------------------------------------------ row fetch scheduling
    wire [9:0] nline = (vcnt == V_TOT - 1) ? 10'd0 : vcnt + 10'd1;
    wire [7:0] r_from_line = {2'b0, nline[8:2]} + 8'd1;   // (nline>>2)+1 for nline=4r-1
    always @(posedge clk) begin
        if (rst) begin
            disp_req <= 0; disp_row <= 0; fetching <= 0; fetch_row_r <= 0;
        end else begin
            if (line_tick) begin
                // row 0: late in vertical blanking (line V_TOT-1 = 524), after the swap
                if (nline == V_TOT - 1) begin
                    disp_req <= 1'b1; disp_row <= 7'd0;
                end else if (nline[1:0] == 2'd3 && nline <= 10'd475) begin
                    // row r = (nline>>2)+1, fetched during line 4r-1, shown from line 4r on
                    disp_req <= 1'b1; disp_row <= r_from_line[6:0];
                end
            end
            if (disp_ack) begin
                disp_req <= 1'b0;
                fetching <= 1'b1;
                fetch_row_r <= disp_row;
            end
            if (disp_done) fetching <= 1'b0;
        end
    end
endmodule
