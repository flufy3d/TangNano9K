// Shared auxiliary ROM lookup service (SIN8/HOR/FOG tables) for the shading engines.
// Three clients (0=land, 1=sky, 2=water) share one vista_rom_aux instance.  One request
// is accepted per clock round-robin; the selected ROM data is returned next cycle with
// the client port id.  req_ready is combinational (one-hot grant).
module vista_aux_srv (
    input  wire          clk,
    input  wire [2:0]    req_valid,
    output reg  [2:0]    req_ready,
    input  wire [29:0]   req_addr,          // 3 x 10-bit addresses
    output reg           resp_valid = 0,
    output reg  [1:0]    resp_port = 0,
    output wire signed [8:0] resp_data
);
    reg [1:0] rr = 0;                       // next client priority
    reg       grant = 0;
    reg [1:0] sel = 0;
    reg [9:0] addr_sel = 0;

    always @(*) begin
        req_ready = 3'b000;
        grant = 1'b0;
        sel = 2'd0;
        addr_sel = 10'd0;
        // round-robin priority starting at rr
        if (rr == 2'd0) begin
            if (req_valid[0]) begin grant=1; sel=0; end
            else if (req_valid[1]) begin grant=1; sel=1; end
            else if (req_valid[2]) begin grant=1; sel=2; end
        end else if (rr == 2'd1) begin
            if (req_valid[1]) begin grant=1; sel=1; end
            else if (req_valid[2]) begin grant=1; sel=2; end
            else if (req_valid[0]) begin grant=1; sel=0; end
        end else begin
            if (req_valid[2]) begin grant=1; sel=2; end
            else if (req_valid[0]) begin grant=1; sel=0; end
            else if (req_valid[1]) begin grant=1; sel=1; end
        end
        if (grant) begin
            req_ready[sel] = 1'b1;
            addr_sel = req_addr[sel*10 +: 10];
        end
    end

    wire signed [8:0] rom_q;
    vista_rom_aux u_rom (.clk(clk), .addr(addr_sel), .q(rom_q));
    assign resp_data = rom_q;

    always @(posedge clk) begin
        resp_valid <= grant;
        if (grant) begin
            resp_port <= sel;
            rr <= (sel == 2'd2) ? 2'd0 : (sel + 2'd1);
        end
    end
endmodule
