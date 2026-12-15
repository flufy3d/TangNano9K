// Synthesis/PnR smoke top for the VISTA height unit (Step 3a resource and timing check).
// A free-running counter drives height requests and VAL table writes; the outputs are
// folded into the LED register so none of the arithmetic is optimized away.  Use the
// `height` target of build.tcl.
module top_height (
    input  wire       clk27,
    output wire [5:0] led_n
);
    reg [31:0] cnt = 0;
    reg [15:0] acc = 0;
    wire [11:0] out_tag;
    wire signed [15:0] out_h;
    wire out_valid, sst_ready;

    always @(posedge clk27) begin
        cnt <= cnt + 32'd1;
        if (out_valid)
            acc <= acc + {out_h[7:0], out_tag[7:0]} + out_h[15:8];
    end

    vista_height #(.TW(12)) u_h (
        .clk(clk27), .rst(1'b0),
        .in_valid(cnt[20]),
        .in_x($signed({cnt[19:16], cnt[15:0]})),
        .in_z($signed({cnt[3:0], cnt[19:4]})),
        .in_tag(cnt[31:20]),
        .out_valid(out_valid), .out_h(out_h), .out_tag(out_tag),
        .val_we(cnt[22] & cnt[21]),
        .val_waddr(cnt[11:6]),
        .val_wdata(cnt[27:12]),
        .sst_ready(sst_ready)
    );
    assign led_n = ~(acc[5:0] ^ {6{sst_ready}});
endmodule
