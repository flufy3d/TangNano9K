// Moves one grid row between the PSRAM (psram.v) and a row buffer.
//
// A row lives in the PSRAM at word address {row, x} with 9 bits of x, so every row starts on
// a 64-word block and is moved as whole blocks, which is the only kind of burst the dies do.
//   read  (rw=1): word `x` of the row is on the PSRAM's rdata whenever m_rvalid is high
//   write (rw=0): the PSRAM takes word `x` whenever m_wreq is high. A row buffer that answers
//                 one clock after its address gets `x_ahead` as address and feeds m_wdata.
module row_xfer #(
    parameter W = 400                 // words per row, at most 512
) (
    input  wire        clk,
    input  wire        go,            // pulse while not busy
    input  wire        rw,
    input  wire [11:0] row,           // {buffer, row number}
    output reg         busy = 0,
    output reg         done = 0,      // pulse: the row has been moved
    output reg  [8:0]  x = 0,
    output wire [8:0]  x_ahead,

    input  wire        m_busy,
    output wire        m_start,
    output reg         m_rw = 0,
    output wire [20:0] m_addr,
    output wire [6:0]  m_len,
    input  wire        m_wreq,
    input  wire        m_rvalid
);
    localparam integer NB   = (W + 63) / 64;          // blocks per row
    localparam integer LAST = W - 64 * (NB - 1);      // words in the last one

    localparam [1:0] X_IDLE = 2'd0, X_GO = 2'd1, X_ACK = 2'd2, X_RUN = 2'd3;
    reg [1:0]  st = X_IDLE;
    reg [2:0]  k = 0;
    reg [11:0] row_r = 0;

    assign m_start = (st == X_GO) && !m_busy;
    assign m_addr  = {row_r, k, 6'b0};
    assign m_len   = (k == NB - 1) ? LAST : 7'd64;
    assign x_ahead = x + {8'b0, m_wreq};

    always @(posedge clk) begin
        done <= 1'b0;
        if (m_wreq | m_rvalid) x <= x + 9'd1;
        case (st)
            X_IDLE: if (go) begin
                busy <= 1'b1; k <= 0; x <= 0; row_r <= row; m_rw <= rw; st <= X_GO;
            end
            X_GO:  if (m_start) st <= X_ACK;
            X_ACK: st <= X_RUN;                       // the PSRAM shows busy from here on
            X_RUN: if (!m_busy) begin
                if (k == NB - 1) begin st <= X_IDLE; busy <= 1'b0; done <= 1'b1; end
                else begin k <= k + 3'd1; st <= X_GO; end
            end
        endcase
    end
endmodule
