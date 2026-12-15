# sys: serialize UART hex line through shared nibble selector + hex
p='src/vista_sys.v'; s=open(p).read()
old="""    function [7:0] hex(input [3:0] n);
        hex = (n < 10) ? (8'h30 + {4'b0, n}) : (8'h37 + {4'b0, n});
    endfunction
    localparam integer LEN = 24;
    reg  [31:0] l_seed = 0, l_hash = 0;
    reg  [15:0] l_gen = 0;
    wire [8*LEN-1:0] line = {
        hex(l_seed[31:28]), hex(l_seed[27:24]), hex(l_seed[23:20]), hex(l_seed[19:16]),
        hex(l_seed[15:12]), hex(l_seed[11:8]), hex(l_seed[7:4]), hex(l_seed[3:0]), 8'h20,
        hex(l_gen[15:12]), hex(l_gen[11:8]), hex(l_gen[7:4]), hex(l_gen[3:0]), 8'h20,
        hex(l_hash[31:28]), hex(l_hash[27:24]), hex(l_hash[23:20]), hex(l_hash[19:16]),
        hex(l_hash[15:12]), hex(l_hash[11:8]), hex(l_hash[7:4]), hex(l_hash[3:0]), 8'h0D, 8'h0A
    };
    reg  [4:0]  ci = 0;
    reg         sending = 0;
    reg  [9:0]  sh = 10'h3FF, bdiv = 0;
    reg  [3:0]  bits = 0;
    always @(posedge clk) begin
        if (swap_stb_r && !sending && bits == 0) begin
            l_seed <= seed; l_gen <= frame_no_eff; l_hash <= frame_hash_eff;
            sending <= 1'b1; ci <= 0;
        end
        if (bits != 0) begin
            if (bdiv == UART_DIV - 1) begin
                bdiv <= 0; bits <= bits - 4'd1; uart_tx <= sh[1]; sh <= {1'b1, sh[9:1]};
            end else bdiv <= bdiv + 10'd1;
        end else if (sending) begin
            sh <= {1'b1, line[8*(LEN-1-ci) +: 8], 1'b0}; uart_tx <= 1'b0; bits <= 4'd10; bdiv <= 0;
            if (ci == LEN - 1) sending <= 1'b0; else ci <= ci + 5'd1;
        end
    end"""
new="""    function [7:0] hex(input [3:0] n);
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
    always @(*) begin
        case (ci)
            5'd0:  tx_nib = l_seed[31:28];
            5'd1:  tx_nib = l_seed[27:24];
            5'd2:  tx_nib = l_seed[23:20];
            5'd3:  tx_nib = l_seed[19:16];
            5'd4:  tx_nib = l_seed[15:12];
            5'd5:  tx_nib = l_seed[11:8];
            5'd6:  tx_nib = l_seed[7:4];
            5'd7:  tx_nib = l_seed[3:0];
            5'd9:  tx_nib = l_gen[15:12];
            5'd10: tx_nib = l_gen[11:8];
            5'd11: tx_nib = l_gen[7:4];
            5'd12: tx_nib = l_gen[3:0];
            5'd14: tx_nib = l_hash[31:28];
            5'd15: tx_nib = l_hash[27:24];
            5'd16: tx_nib = l_hash[23:20];
            5'd17: tx_nib = l_hash[19:16];
            5'd18: tx_nib = l_hash[15:12];
            5'd19: tx_nib = l_hash[11:8];
            5'd20: tx_nib = l_hash[7:4];
            default: tx_nib = l_hash[3:0];
        endcase
        if (ci == 5'd8 || ci == 5'd13) tx_char = 8'h20;
        else if (ci == 5'd22) tx_char = 8'h0D;
        else if (ci == 5'd23) tx_char = 8'h0A;
        else tx_char = hex(tx_nib);
    end
    always @(posedge clk) begin
        if (swap_stb_r && !sending && bits == 0) begin
            l_seed <= seed; l_gen <= frame_no_eff; l_hash <= frame_hash_eff;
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
    end"""
assert old in s; s=s.replace(old,new)
# remove osd_cnt wire/port
s=s.replace("    wire [7:0]  osd_cnt;\n","")
s=s.replace("        .seed(seed), .load(load), .osd_cnt(osd_cnt)\n","        .seed(seed), .load(load)\n")
open(p,'w',newline='\n').write(s)

# seed_keys: remove osd_cnt, simplify seeded inc add
p='src/seed_keys.v'; s=open(p).read()
s=s.replace("    output reg         load = 0,        // pulse: build the world of `seed`\n    output reg  [7:0]  osd_cnt = 0      // frames the seed read-out stays on\n",
            "    output reg         load = 0         // pulse: build the world of `seed`\n")
s=s.replace("            booted <= 1'b1; load <= 1'b1; osd_cnt <= 8'd240;","            booted <= 1'b1; load <= 1'b1;")
s=s.replace("            if (osd_cnt != 0) osd_cnt <= osd_cnt - 8'd1;\n","")
s=s.replace("                load <= 1'b1; osd_cnt <= 8'd240;","                load <= 1'b1;")
s=s.replace("                seed <= lfsr;\n                load <= 1'b1; osd_cnt <= 8'd240;","                seed <= lfsr;\n                load <= 1'b1;")
s=s.replace("                seed <= 32'd0;\n                load <= 1'b1; osd_cnt <= 8'd240;","                seed <= 32'd0;\n                load <= 1'b1;")
s=s.replace("                    seed <= 32'd0;\n                    load <= 1'b1; osd_cnt <= 8'd240;","                    seed <= 32'd0;\n                    load <= 1'b1;")
s=s.replace("                    seed <= lfsr;\n                    load <= 1'b1; osd_cnt <= 8'd240;","                    seed <= lfsr;\n                    load <= 1'b1;")
s=s.replace("                seed <= seed_step;\n                load <= 1'b1; osd_cnt <= 8'd240;","                seed <= seed_step;\n                load <= 1'b1;")
# ensure no osd remains
old="    wire [31:0] inc    = (remote || gear == 2'd0) ? 32'h1 : (gear == 2'd1) ? 32'h10 : 32'h100;\n    wire [31:0] seed_step = down ? seed - inc : seed + inc;\n"
new="    wire [31:0] inc    = (remote || gear == 2'd0) ? 32'h1 : (gear == 2'd1) ? 32'h10 : 32'h100;\n    wire [31:0] inc_s  = down ? ~inc : inc;\n    wire [31:0] seed_step = seed + inc_s + {31'b0, down};\n"
assert old in s; s=s.replace(old,new)
open(p,'w',newline='\n').write(s)
print('sys UART serializer + seed_keys trim written')
