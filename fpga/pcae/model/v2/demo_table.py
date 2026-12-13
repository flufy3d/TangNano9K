"""Written by demo_rules.py: the rules of seeds 1, 5, 9, ... in the lcd2 build.
DEMO[seed[6:2]] = (generator in world.py, genome seed, wet, rule word)."""
DEMO = [
    ("g_tug", 0x301, False, 0x4000000d82ac5ffc),    #  0 tug12 F156 K160 p1 mff
    ("g_gaze", 0x403, False, 0x43940014c32c5ce4),    #  1 listen-tug12 m4e a5>>0 quilt
    ("g_flow", 0x503, False, 0x404410000001f80a),    #  2 flow64 a1>>2 +1 none
    ("g_topo", 0x600, False, 0x40000007f8489ffd),    #  3 topo B024 S1fe n20
    ("g_gaze", 0x700, False, 0x6034001810bc201c),    #  4 speak-tug5 m03 a5>>1 none
    ("g_gen_wild", 0x801, True, 0x48000000c4107ad0),    #  5 genW wet
    ("g_tug", 0x902, False, 0x4000000aa33c7bf4),    #  6 tug16 F19e K0a8 p1 m7e
    ("g_gaze", 0xa04, False, 0x5000001020441049),    #  7 listen-cyc3 m03 a0>>0 polar
    ("g_flow", 0xb00, False, 0x500410000000f882),    #  8 flow32 a1>>0 +1 polar
    ("g_topo", 0xc05, False, 0x40000001dc583ffd),    #  9 topo B02c S077 n8
    ("g_gaze", 0xd01, False, 0x62940018a32c3b4c),    # 10 speak-tug8 m0f a5>>0 bandx
    ("g_bz", 0xe00, True, 0x4801a2000001fffb),    # 11 bz wet
    ("g_tug", 0xf00, False, 0x40000007f0fcbffc),    # 12 tug24 F07e K1fc p0 mff
    ("g_gaze", 0x100a, False, 0x40040025590418a9),    # 13 listen-cyc4 m43 a1>>0 none
    ("g_flow", 0x1100, False, 0x4024000000007822),    # 14 flow16 a1>>1 +0 none
    ("g_topo", 0x1200, False, 0x400000059e589ffd),    # 15 topo B12c S167 n20
    ("g_tug", 0x1301, False, 0x4000000cbb488ad4),    # 16 tug18 F1a4 K12e p1 m5a
    ("g_gaze", 0x1402, False, 0x401c0012f384181c),    # 17 listen-tug4 m03 a7>>0 none
    ("g_flow", 0x1500, False, 0x402410000001f822),    # 18 flow64 a1>>1 +1 none
    ("g_topo", 0x1600, False, 0x400000029608bffd),    # 19 topo B104 S0a5 n24
    ("g_gaze", 0x1700, False, 0x603c0014b1b81041),    # 20 speak-cyc3 m01 a7>>1 none
    ("g_gen_wild", 0x1800, True, 0x48000000844d7f50),    # 21 genW wet
    ("g_tug", 0x1901, False, 0x400000096ad853f4),    # 22 tug11 F16c K05a p1 m7e
    ("g_gaze", 0x1a01, False, 0x7024001882201481),    # 23 speak-cyc3 m03 a1>>1 polar
    ("g_flow", 0x1b00, False, 0x502400000001fa02),    # 24 flow64 a1>>1 +0 polar
    ("g_topo", 0x1c02, False, 0x400000076d297ffd),    # 25 topo B094 S1db n48
    ("g_gaze", 0x1d01, False, 0x6134001021383059),    # 26 speak-cyc7 me0 a5>>1 bandy
    ("g_bz", 0x1e00, True, 0x4801c6000001fbf3),    # 27 bz wet
    ("g_tug", 0x1f00, False, 0x4000000872a04ffc),    # 28 tug10 F150 K01c p1 mff
    ("g_gaze", 0x2004, False, 0x402c001a017c6729),    # 29 listen-cyc13 m5d a3>>1 none
    ("g_flow", 0x2100, False, 0x400c00000000f902),    # 30 flow32 a3>>0 +0 none
    ("g_topo", 0x2201, False, 0x40000001b8ccbffd),    # 31 topo B066 S06e n24
]
