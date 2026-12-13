// Carries the pixel stream of pcae2_core (changing every second clk, as pclk rises) over to a
// pixel clock of exactly the same rate but unknown phase: four registers used in turn.
module pix_xing #(
    parameter N = 27
) (
    input  wire         clk,
    input  wire         pclk,       // pcae2_core's: d changes as it rises
    input  wire [N-1:0] d,
    input  wire         clk_pix,
    input  wire         prst,       // of clk_pix; the read pointer is set when it ends
    output reg  [N-1:0] q = 0
);
    // Written with clk: slot wp takes each pixel one clock after it appears, when it is steady.
    reg [N-1:0] slot [0:3];
    reg [1:0]   wp = 0;
    reg [1:0]   wp_gray = 0 /* synthesis syn_preserve = 1 */;
    wire [1:0]  wp_nx = wp + 2'd1;
    always @(posedge clk) if (pclk) begin
        slot[wp] <= d;
        wp       <= wp_nx;
        wp_gray  <= {wp_nx[1], wp_nx[1] ^ wp_nx[0]};
    end

    // Read with clk_pix. The read pointer is set once, from the write pointer as it was two to
    // three pixels before: the slot it then names was written two to three pixels before it is
    // read and will be written again one to two pixels after. As the two clocks never drift, it
    // stays so.
    reg [1:0] ws1 = 0, ws2 = 0, rp = 0;
    reg       aligned = 0;
    always @(posedge clk_pix) begin
        ws1 <= wp_gray;
        ws2 <= ws1;
        if (prst) aligned <= 1'b0;
        else if (!aligned) begin rp <= {ws2[1], ws2[1] ^ ws2[0]}; aligned <= 1'b1; end
        else rp <= rp + 2'd1;
        q <= slot[rp];
    end
endmodule
