p='src/vista_march.v'; s=open(p).read()
old="""    // context word (MSB..LSB): water, hit, it[6], t[15], pz[18], py[18], px[18],
    // dz[16], dy[16], dx[16], pix[15], state[3]
    reg [N*CW-1:0] ring = 0;

    wire [CW-1:0] c0  = ring[0*CW +: CW];
    wire [CW-1:0] c11 = ring[11*CW +: CW];
    wire [CW-1:0] c12 = ring[12*CW +: CW];
    wire [CW-1:0] c13 = ring[13*CW +: CW];
    wire [CW-1:0] c14 = ring[14*CW +: CW];
    wire [CW-1:0] c15 = ring[15*CW +: CW];
    wire [CW-1:0] c16 = ring[16*CW +: CW];
    wire [CW-1:0] c17 = ring[17*CW +: CW];
    wire [CW-1:0] c18 = ring[18*CW +: CW];
"""
new="""    // context word (MSB..LSB): water, hit, it[6], t[15], pz[18], py[18], px[18],
    // dz[16], dy[16], dx[16], pix[15], state[3]
    // The 12-cycle delay from stage 0 to stage 12 lives in a block RAM circular
    // buffer; stages 13..18 and 0 stay in flip-flops.
    reg [CW-1:0] s0 = 0, s13 = 0, s14 = 0, s15 = 0, s16 = 0, s17 = 0, s18 = 0;
    reg [143:0] dmem [0:511] /* synthesis syn_ramstyle = "block_ram" */;
    reg [143:0] c12_mem = 0;
    reg [8:0] wptr = 0;
    reg [11:0] dvalid = 0;
    wire [8:0] raddr = wptr - 9'd11;
    wire [CW-1:0] c12_raw = c12_mem[CW-1:0];
    wire [CW-1:0] c12 = {c12_raw[CW-1:3], dvalid[11] ? c12_raw[2:0] : 3'b000};
    wire [CW-1:0] c0  = s0;
    wire [CW-1:0] c13 = s13;
    wire [CW-1:0] c14 = s14;
    wire [CW-1:0] c15 = s15;
    wire [CW-1:0] c16 = s16;
    wire [CW-1:0] c17 = s17;
    wire [CW-1:0] c18 = s18;
"""
assert old in s; s=s.replace(old,new)
old="""    always @(posedge clk) begin
        if (rst) begin
            ring <= {N*CW{1'b0}};
            hres12 <= 0; hh13 <= 0; act13 <= 0; zero13 <= 0;
            dh14 <= 0; slow14 <= 0; shigh14 <= 0; step15 <= 0;
            prx17 <= 0; pry17 <= 0; prz17 <= 0;
        end else begin
            // stages 1..11: whole-word shift of the packed ring slice
            ring[1*CW +: 11*CW] <= ring[0 +: 11*CW];
            ring[12*CW +: CW] <= c11;
            ring[13*CW +: CW] <= c12;
            ring[14*CW +: CW] <= w14;
            ring[15*CW +: CW] <= c14;
            ring[16*CW +: CW] <= w16;
            ring[17*CW +: CW] <= c16;
            ring[18*CW +: CW] <= w18;
            ring[0*CW +: CW] <= w0;

            // aligned side registers
            hres12 <= h_rsp_h;
            hh13 <= hh12_c;
            act13 <= (st12 == S_ACTIVE);
            zero13 <= zero12_c;
            dh14 <= dh13_c;
            slow14 <= slow_c;
            shigh14 <= shigh_c;
            step15 <= step_sel14;
            prx17 <= prx16; pry17 <= pry16; prz17 <= prz16;
        end
    end
"""
new="""    always @(posedge clk) begin
        if (rst) begin
            s0 <= 0; s13 <= 0; s14 <= 0; s15 <= 0; s16 <= 0; s17 <= 0; s18 <= 0;
            wptr <= 0; dvalid <= 0;
            hres12 <= 0; hh13 <= 0; act13 <= 0; zero13 <= 0;
            dh14 <= 0; slow14 <= 0; shigh14 <= 0; step15 <= 0;
            prx17 <= 0; pry17 <= 0; prz17 <= 0;
        end else begin
            // 12-cycle delay line in block RAM
            dmem[wptr] <= {1'b0, c0};
            c12_mem <= dmem[raddr];
            wptr <= wptr + 9'd1;
            dvalid <= {dvalid[10:0], 1'b1};
            // stages 13..18 and 0
            s13 <= c12;
            s14 <= w14;
            s15 <= c14;
            s16 <= w16;
            s17 <= c16;
            s18 <= w18;
            s0  <= w0;

            // aligned side registers
            hres12 <= h_rsp_h;
            hh13 <= hh12_c;
            act13 <= (st12 == S_ACTIVE);
            zero13 <= zero12_c;
            dh14 <= dh13_c;
            slow14 <= slow_c;
            shigh14 <= shigh_c;
            step15 <= step_sel14;
            prx17 <= prx16; pry17 <= pry16; prz17 <= prz16;
        end
    end
"""
assert old in s; s=s.replace(old,new)
open(p,'w',newline='\n').write(s)
print('march BSRAM patch written')
