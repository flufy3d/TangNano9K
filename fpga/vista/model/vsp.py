"""VSP - the VISTA shading processor: instruction set, assembler and instruction-level emulator.

The RTL (src/vsp_core.v) is a barrel processor: 8 pixel threads rotate through an 8-stage
pipeline, one instruction per clock in total.  Every thread has 32 private 36-bit registers and
one 36-bit accumulator ACC (the result of its previous instruction); all threads share a
256-word region of constants (ROM-like) and per-frame globals.  This module is the reference
for that RTL: the microcode in vsp_prog.py is checked here against model/vista.py bit by bit,
and the RTL is then checked against the same microcode image.

Word (36 bits)      [35] K  [34:30] OP  [29:26] M  [25:18] D  [17:9] A  [8:0] B
branch              [35] 0  [34:30] BR  [29:27] cc [26:18] off (signed, PC relative) A B
jump                [35] 0  [34:30] JMP [10:0] absolute target

  A, B   operand fields: 0..31 = private register, 0x100|s = shared word s (0..255)
         B only: 32..255 = that number as an immediate, for the opcodes in IMM_OPS (the
         immediate replaces b on the multiplier's second input and on the adder, not on the
         vector lanes or the first multiplier input)
  D      result field:   0..31 = private register, 0x80|g = global g (shared word 128+g),
                         0x40 = no register write
  K      keep ACC (the result is not copied into ACC)
  M      sh = M[1:0] : result shift 0 / 8 / 15 / 16      sat = M[3:2] : none / 0..255 / 0..256 /
         0..32767 (vector results: sat != 0 clamps every lane to 0..255); other uses per opcode.

Values are 36-bit two's complement.  A vector is three signed 12-bit lanes {R[35:24], G[23:12],
B[11:0]}.  a = reg[A], b = reg[B], acc = ACC, s18(x) = low 18 bits of x as a signed number.

  ADD    R = sat((a + b) >> sh)                 SUB    R = sat((a - b) >> sh)
  ABS    R = sat(|b| >> sh)                     AND    R = a & b
  MIN    R = sat(min(a, b))                     MAX    R = sat(max(a, b))
  MUL    R = sat((s18(a) * s18(b)) >> sh)
  MAC    R = sat((acc + s18(a) * s18(b)) >> sh)
  MADD   R = sat(((a << sh) + s18(b) * s18(acc)) >> sh)        = a + ((b*acc) >> sh)
  VADD   lanes a + b            VSUB  lanes a - b
  VMUL   lanes (a_l * s18(b)) >> 8              VMULV  lanes (a_l * b_l) >> 8
  LERP   lanes a_l + (((b_l - a_l) * s18(acc)) >> 8)
  ADDC   lanes a_l + ((b_l * s18(acc)) >> 8)
  VEXT   R = sat(sign-extended lane M[1:0] of b)       (no shift)
  VINS   R = a with lane M[1:0] replaced by b[11:0]
  LUT    R = sat(table M [b])    0 SIN8 (signed, b[7:0])  1 HOR (b[7:0])  2 FOG (b[7:0])
                                 3 SST (b[8:0] <= 256)  4 SH8 (b[8:0] <= 256)  5 QSIN (b[8:0] <= 256)
  SSDIV  smoothstep index: d = a - s18(b[17:0]), r = b[35:18];  t = 0 if d <= 0, 256 if d >= r,
         else (d*256)//r.  Must be followed by SST in the same thread.
  SST    R = sat(SST[t])  (t of the SSDIV just before)
  NOISE  start value noise M (config table NOISE_CFG, x = a, z = b; M = 15: VAL[b & 63]);
         R = the previous noise result of this thread
  NGET   R = sat(noise result)
  HEIGHT start terrain height (x = a, z = b)           HGET  R = sat(height)  (sat none or 0..32767);
         HGET is always the instruction right after its HEIGHT
  CREQ   M = 0 NORM (x = a, y = acc, z = b -> q0,q1,q2 = Q15 unit vector, model norm_q15)
             1 SQRT (q0 = isqrt(a), a < 2^34)   2 DIV3 (q_i = (s18(a) * (614,1306,2688)[i]) // b)
             3 DIVG (q0 = a // b, b > 0)   4 DIVG8 (q0 = (a * 256) // b, b > 0)
             5 SHADOW: soft shadow march of the model (shadow_land) from the land point
               x = a, y = acc, z = b toward the sun (OUT ports 13..15); it runs in its own
               unit beside the divide requests and answers q3 = the smallest gap of the march
               clipped to 0..184 (soft = min(256, (q3 * 358) >> 8))
  CQ     R = sat(q[M[1:0]])        (q3 = the SHADOW answer)
  GETPIX wait for a pixel: private r0..r7 = pix, dx, dy, dz, px, pz, py, t;  R = class
         (0 sky, 1 land, 2 water).  Thread 0 jumps to SETUP_ENTRY when a frame setup is pending.
  PUT    pixel b[14:0] = lanes of a (each 0..255)
  OUT    external register D = b
  IN     R = input port M:  0 frame, 1 seed[17:0], 2 seed[31:18],
         3 = the 18-bit signed immediate in the A and B fields of the word (LDI)
  BR     if cc(a - b): PC += off   cc: 0 EQ 1 NE 2 LT 3 GE 4 LE 5 GT 7 always
  JMP    PC = target

Instructions without a result (SSDIV, HEIGHT, CREQ, PUT, OUT, BR, JMP) leave ACC unchanged.
"""
import math

MASK36 = (1 << 36) - 1
SETUP_ENTRY = 2

OPS = ['ADD', 'SUB', 'ABS', 'MIN', 'MAX', 'AND', 'MUL', 'MAC', 'MADD',
       'VADD', 'VSUB', 'VMUL', 'VMULV', 'LERP', 'ADDC', 'VEXT', 'VINS',
       'LUT', 'SST', 'SSDIV', 'NOISE', 'NGET', 'HEIGHT', 'HGET', 'CREQ', 'CQ',
       'GETPIX', 'PUT', 'OUT', 'IN', 'BR', 'JMP']
OPC = {n: i for i, n in enumerate(OPS)}
NO_RESULT = {'SSDIV', 'HEIGHT', 'CREQ', 'PUT', 'OUT', 'BR', 'JMP'}
IMM_OPS = {'ADD', 'SUB', 'MIN', 'MAX', 'AND', 'MUL', 'MAC', 'VMUL', 'BR'}
SH = [0, 8, 15, 16]
SHC = {0: 0, 8: 1, 15: 2, 16: 3}
SATC = {None: 0, 0: 0, 255: 1, 256: 2, 32767: 3}
CC = {'EQ': 0, 'NE': 1, 'LT': 2, 'GE': 3, 'LE': 4, 'GT': 5, 'AL': 7}
T_SIN8, T_HOR, T_FOG, T_SST, T_SH8, T_QSIN = range(6)
C_NORM, C_SQRT, C_DIV3, C_DIVG, C_DIVG8, C_SHADOW = range(6)
DIV3_K = (614, 1306, 2688)
# value-noise configurations (k, ox, oz) used by the model
NOISE_CFG = [
    (3, 13, 27),   # 0 land colour noise
    (1, 2, 3),     # 1 land strata noise
    (1, 4, 6),     # 2 water ripple a
    (1, 14, 8),    # 3 water ripple b
    (0, 3, 11),    # 4 cloud 1
    (0, 9, 2),     # 5 cloud 2
    (0, 15, 23),   # 6 cloud 3
    (0, 5, 5),     # 7 ring stripes
    (0, 4, 9),     # 8 aurora 1
    (0, 19, 3),    # 9 aurora 1b
    (0, 22, 17),   # 10 aurora 2
    (0, 7, 15),    # 11 planet surface (unused by the visible result)
]
NZ_VAL = 15
# OUT ports
P_CAMX, P_CAMY, P_CAMZ = 0, 1, 2
P_FX, P_FY, P_FZ, P_RX, P_RY, P_RZ, P_UX, P_UY, P_UZ = range(3, 12)
P_START = 12
P_SUNX, P_SUNY, P_SUNZ = 13, 14, 15
# shadow march (model/vista.py shadow_land): first step, last start, step clamp, step count
SHADOW_ST0, SHADOW_ST_MAX, SHADOW_STEPS, SHADOW_GCAP = 46, 4352, 14, 184
# IN ports
I_FRAME, I_SEED_LO, I_SEED_HI, I_IMM = 0, 1, 2, 3
# registers loaded by GETPIX
R_PIX, R_DX, R_DY, R_DZ, R_PX, R_PZ, R_PY, R_T = range(8)
CLS_SKY, CLS_LAND, CLS_WATER = 0, 1, 2
D_NONE = 0x40


def s36(x):
    x &= MASK36
    return x - (1 << 36) if x >> 35 else x


def s18(x):
    x &= 0x3FFFF
    return x - (1 << 18) if x >> 17 else x


def s12(x):
    x &= 0xFFF
    return x - 4096 if x >> 11 else x


def lanes(x):
    return s12(x >> 24), s12(x >> 12), s12(x)


def pack(r, g, b):
    return ((r & 0xFFF) << 24) | ((g & 0xFFF) << 12) | (b & 0xFFF)


def vec(r, g, b):
    return s36(pack(r, g, b))


# ----------------------------------------------------------------------------- assembler
class Sh:
    """Operand in the shared region."""
    def __init__(self, idx):
        self.idx = idx


class Const:
    """A constant operand: an immediate where the opcode allows it, else a pool entry."""
    def __init__(self, prog, value):
        self.prog = prog
        self.value = value

    @property
    def idx(self):
        return self.prog._pool(self.value)


class Prog:
    def __init__(self):
        self.code = []            # list of dicts
        self.labels = {}
        self.shared = [0] * 256   # constants 0..127 + globals 128..255 (init values)
        self.const_idx = {}
        self.nconst = 0
        self.glob_idx = {}
        self.nglob = 0
        self.regs = {'pix': 0, 'dx': 1, 'dy': 2, 'dz': 3, 'px': 4, 'pz': 5, 'py': 6, 't': 7}
        self.free = list(range(31, 7, -1))
        self.comment = ''
        self.zero = Sh(self._pool(0))

    # ---- operands
    def c(self, value):
        """Constant operand (immediate or deduplicated pool entry, decided at the use)."""
        return Const(self, s36(int(value)))

    def _pool(self, value):
        if value not in self.const_idx:
            if self.nconst >= 128:
                # spill constants into the top of the global region
                idx = 255 - (self.nconst - 128)
                if idx < 128 + self.nglob:
                    raise RuntimeError('constant pool overflow')
            else:
                idx = self.nconst
            self.nconst += 1
            self.const_idx[value] = idx
            self.shared[idx] = value
        return self.const_idx[value]

    def cv(self, r, g, b):
        return self.c(vec(r, g, b))

    def css(self, lo, hi):
        """Packed smoothstep constant {range, lo} for SSDIV."""
        rng = hi - lo
        assert 0 < rng < (1 << 18) and -(1 << 17) <= lo < (1 << 17)
        return Sh(self._pool(s36((rng << 18) | (lo & 0x3FFFF))))

    def g(self, name, init=0):
        if name not in self.glob_idx:
            idx = 128 + self.nglob
            if idx > 255 - max(0, self.nconst - 128):
                raise RuntimeError('global region overflow')
            self.nglob += 1
            self.glob_idx[name] = idx
            self.shared[idx] = s36(init)
        return Sh(self.glob_idx[name])

    def r(self, name):
        """Named private register (allocated on first use)."""
        if name not in self.regs:
            if not self.free:
                raise RuntimeError('out of private registers: ' + name)
            self.regs[name] = self.free.pop()
        return self.regs[name]

    def release(self, *names):
        for n in names:
            idx = self.regs.pop(n)
            assert idx >= 8
            self.free.append(idx)

    def _src(self, x, imm_ok=False):
        if isinstance(x, Const):
            if imm_ok and 32 <= x.value <= 255:
                return x.value
            return 0x100 | x.idx
        if isinstance(x, Sh):
            return 0x100 | x.idx
        if isinstance(x, str):
            x = self.r(x)
        assert 0 <= x < 32, x
        return x

    def _dst(self, x):
        if x is None:
            return D_NONE
        if isinstance(x, Sh):
            assert x.idx >= 128, 'only globals can be written'
            return 0x80 | (x.idx - 128)
        if isinstance(x, str):
            x = self.r(x)
        assert 0 <= x < 32, x
        return x

    # ---- emit
    def label(self, name):
        assert name not in self.labels, name
        self.labels[name] = len(self.code)

    def here(self):
        return len(self.code)

    def emit(self, op, d=None, a=None, b=None, m=0, keep=False, target=None, cc=None):
        a = self.zero if a is None else a
        b = self.zero if b is None else b
        self.code.append(dict(op=op, d=self._dst(d), a=self._src(a), b=self._src(b, op in IMM_OPS), m=m,
                              k=1 if keep else 0, target=target, cc=cc, note=self.comment))
        self.comment = ''

    def note(self, text):
        self.comment = text

    @staticmethod
    def _m(sh, sat):
        return SHC[sh] | (SATC[sat] << 2)

    # scalar
    def ADD(self, d, a, b, sh=0, sat=None, keep=False): self.emit('ADD', d, a, b, self._m(sh, sat), keep)
    def SUB(self, d, a, b, sh=0, sat=None, keep=False): self.emit('SUB', d, a, b, self._m(sh, sat), keep)
    def ABS(self, d, b, sh=0, sat=None, keep=False): self.emit('ABS', d, None, b, self._m(sh, sat), keep)
    def MIN(self, d, a, b, sat=None, keep=False): self.emit('MIN', d, a, b, self._m(0, sat), keep)
    def MAX(self, d, a, b, sat=None, keep=False): self.emit('MAX', d, a, b, self._m(0, sat), keep)
    def AND(self, d, a, b, keep=False): self.emit('AND', d, a, b, 0, keep)
    def MUL(self, d, a, b, sh=0, sat=None, keep=False): self.emit('MUL', d, a, b, self._m(sh, sat), keep)
    def MAC(self, d, a, b, sh=0, sat=None, keep=False): self.emit('MAC', d, a, b, self._m(sh, sat), keep)
    def MADD(self, d, a, b, sh=0, sat=None, keep=False): self.emit('MADD', d, a, b, self._m(sh, sat), keep)
    def MOV(self, d, b, sat=None, keep=False): self.emit('ADD', d, None, b, self._m(0, sat), keep)
    def NEG(self, d, b, sat=None, keep=False): self.emit('SUB', d, None, b, self._m(0, sat), keep)
    # vector
    def VADD(self, d, a, b, sat=None, keep=False): self.emit('VADD', d, a, b, self._m(0, sat), keep)
    def VSUB(self, d, a, b, sat=None, keep=False): self.emit('VSUB', d, a, b, self._m(0, sat), keep)
    def VMUL(self, d, a, b, sat=None, keep=False): self.emit('VMUL', d, a, b, self._m(0, sat), keep)
    def VMULV(self, d, a, b, sat=None, keep=False): self.emit('VMULV', d, a, b, self._m(0, sat), keep)
    def LERP(self, d, a, b, sat=None, keep=False): self.emit('LERP', d, a, b, self._m(0, sat), keep)
    def ADDC(self, d, a, b, sat=255, keep=False): self.emit('ADDC', d, a, b, self._m(0, sat), keep)
    def VEXT(self, d, b, lane, sat=None, keep=False): self.emit('VEXT', d, None, b, lane | (SATC[sat] << 2), keep)
    def VINS(self, d, a, b, lane, keep=False): self.emit('VINS', d, a, b, lane, keep)
    # units
    def LUT(self, d, b, table, keep=False): self.emit('LUT', d, None, b, table, keep)
    def SSDIV(self, a, packed): self.emit('SSDIV', None, a, packed)
    def SST(self, d, keep=False): self.emit('SST', d, None, None, 0, keep)
    def NOISE(self, d, a, b, cfg, keep=False): self.emit('NOISE', d, a, b, cfg, keep)
    def NGET(self, d, keep=False): self.emit('NGET', d, None, None, 0, keep)
    def HEIGHT(self, a, b): self.emit('HEIGHT', None, a, b)
    def HGET(self, d, sat=None, keep=False):
        assert self.code and self.code[-1]['op'] == 'HEIGHT', 'HGET must directly follow its HEIGHT'
        self.emit('HGET', d, None, None, self._m(0, sat), keep)
    def CREQ(self, kind, a=None, b=None): self.emit('CREQ', None, a, b, kind)
    def CQ(self, d, k, sat=None, keep=False): self.emit('CQ', d, None, None, k | (SATC[sat] << 2), keep)
    def GETPIX(self, d): self.emit('GETPIX', d)
    def PUT(self, a, b): self.emit('PUT', None, a, b)
    def OUT(self, port, b): self.code.append(dict(op='OUT', d=port, a=self._src(self.zero), b=self._src(b),
                                                  m=0, k=0, target=None, cc=None, note=self.comment)); self.comment = ''
    def IN(self, d, port, keep=False): self.emit('IN', d, None, None, port, keep)

    def LDI(self, d, value, keep=False):
        """d = an 18-bit signed constant carried in the instruction word (no pool entry)."""
        assert -(1 << 17) <= value < (1 << 17), value
        self.code.append(dict(op='IN', d=self._dst(d), a=(value >> 9) & 0x1FF, b=value & 0x1FF, m=I_IMM,
                              k=1 if keep else 0, target=None, cc=None, note=self.comment))
        self.comment = ''
    def BR(self, cc, a, b, target): self.emit('BR', None, a, b, 0, target=target, cc=cc)
    def JMP(self, target): self.emit('JMP', None, None, None, 0, target=target)

    # ---- macros
    def sstep(self, d, x, lo, hi, keep=False):
        """d = sstep(x, lo, hi) of the model (0..256); two instructions."""
        if lo > hi:
            raise ValueError('use 256 - sstep(x, hi, lo)')
        self.SSDIV(x, self.css(lo, hi))
        self.SST(d, keep=keep)

    def shr(self, d, a, n, sat=None, keep=False):
        """d = a >> n (arithmetic) for an 18-bit a, 1 <= n <= 15, through the multiplier."""
        assert 1 <= n <= 15
        self.MUL(d, a, self.c(1 << (15 - n)), sh=15, sat=sat, keep=keep)

    def shl(self, d, a, n, keep=False):
        assert 1 <= n <= 16
        self.MUL(d, a, self.c(1 << n), sh=0, keep=keep)

    # ---- output
    def resolve(self):
        words = []
        for pc, ins in enumerate(self.code):
            op = ins['op']
            w = (ins['k'] << 35) | (OPC[op] << 30)
            if op == 'BR':
                t = ins['target']
                t = self.labels[t] if isinstance(t, str) else t
                off = t - pc
                assert -256 <= off < 256, ('branch too far', pc, ins['target'], off)
                w |= (CC[ins['cc']] << 27) | ((off & 0x1FF) << 18) | (ins['a'] << 9) | ins['b']
                ins['t'] = t
            elif op == 'JMP':
                t = ins['target']
                t = self.labels[t] if isinstance(t, str) else t
                assert 0 <= t < 2048
                w |= t
                ins['t'] = t
            else:
                w |= (ins['m'] << 26) | (ins['d'] << 18) | (ins['a'] << 9) | ins['b']
            words.append(w)
        return words

    def listing(self):
        words = self.resolve()
        inv = {}
        for k, v in self.labels.items():
            inv.setdefault(v, []).append(k)
        out = []
        for pc, (ins, w) in enumerate(zip(self.code, words)):
            for l in inv.get(pc, []):
                out.append(f'{l}:')
            out.append(f'  {pc:4d} {w:09X}  {ins["op"]:6s} d={ins["d"]:02X} a={ins["a"]:03X} '
                       f'b={ins["b"]:03X} m={ins["m"]:X} k={ins["k"]} {ins.get("t", "")} {ins["note"]}')
        return '\n'.join(out)


# ----------------------------------------------------------------------------- emulator
class Tables:
    """Lookup tables and world functions, scalar versions of model/vista.py."""

    def __init__(self, vista, seed):
        self.vista = vista
        self.sst = [int(v) for v in vista.SST]
        self.sin8 = [int(v) for v in vista.SIN8]
        self.hor = [int(v) for v in vista.HOR_TAB]
        self.fog = [int(v) for v in vista.FOG_TAB]
        self.qsin = [int(vista.SIN1024[i]) for i in range(257)]
        self.sh8 = [(s * math.isqrt(s << 8)) >> 8 for s in range(257)]
        self.set_seed(seed)

    def set_seed(self, seed):
        self.seed = seed
        self.val = [int(v) for v in self.vista.make_val(seed)]

    def noise2(self, x, z, k, ox, oz):
        val, sst = self.val, self.sst
        u = (x >> k) + (ox << 8)
        v = (z >> k) + (oz << 8)
        ix, iz, fx, fz = u >> 8, v >> 8, u & 255, v & 255
        wx = min(sst[fx], 255)
        wz = min(sst[fz], 255)
        tz0 = val[iz & 63]
        tz1 = val[(iz + 1) & 63]
        ix0, ix1 = ix & 63, (ix + 1) & 63
        h00 = val[(ix0 + tz0) & 63]
        h10 = val[(ix1 + tz0) & 63]
        h01 = val[(ix0 + tz1) & 63]
        h11 = val[(ix1 + tz1) & 63]
        a = h00 + (((h10 - h00) * wx) >> 8)
        b = h01 + (((h11 - h01) * wx) >> 8)
        return a + (((b - a) * wz) >> 8)

    @staticmethod
    def _ridge(n):
        m = 255 - abs(2 * n - 255)
        return (m * m) >> 8

    def sstep(self, x, lo, hi):
        d = min(max(x - lo, 0), hi - lo)
        return self.sst[(d * 256) // (hi - lo)]

    def height(self, x, z):
        n1 = self.noise2(x, z, 5, 3, 7)
        n2 = self.noise2(x, z, 4, 11, 2)
        base = (n1 * 169 + n2 * 87) >> 8
        mask = self.sstep(base, 107, 163)
        r1 = self._ridge(self.noise2(x, z, 4, 17, 4))
        r2 = self._ridge(self.noise2(x, z, 3, 9, 23))
        r3 = self._ridge(self.noise2(x, z, 2, 29, 1))
        rr = (r1 * 128 + r2 * 79 + r3 * 49) >> 8
        h = ((base - 120) * 17) >> 1
        h = h + (((mask * rr) >> 8) * 35)
        return h - 205


class Halt(Exception):
    pass


class Emu:
    """Instruction-level emulator of one VSP thread (threads only share `shared`)."""

    def __init__(self, prog, tables, check=True):
        self.prog = prog
        self.words = prog.resolve()
        self.code = [self._decode(w) for w in self.words]
        self.tab = tables
        self.shared = list(prog.shared)
        self.priv = [0] * 32
        self.acc = 0
        self.nres = 0
        self.hres = 0
        self.cres = [0, 0, 0]
        self.sres = 0
        self.shadow_steps = 0
        self.tres = None
        self.outp = {}
        self.inp = {I_FRAME: 0, I_SEED_LO: 0, I_SEED_HI: 0}
        self.count = 0
        self.opcount = {}
        self.check = check
        self.warn = {}
        self.trace = None
        self.pixel_out = None
        self.next_pixel = None
        self.setup_req = False

    @staticmethod
    def _decode(w):
        k = (w >> 35) & 1
        op = OPS[(w >> 30) & 31]
        if op == 'BR':
            off = (w >> 18) & 0x1FF
            if off & 0x100:
                off -= 0x200
            return (op, k, (w >> 27) & 7, off, (w >> 9) & 0x1FF, w & 0x1FF)
        if op == 'JMP':
            return (op, k, 0, w & 0x7FF, 0, 0)
        return (op, k, (w >> 26) & 15, (w >> 18) & 0xFF, (w >> 9) & 0x1FF, w & 0x1FF)

    def _w(self, key):
        self.warn[key] = self.warn.get(key, 0) + 1

    def rd(self, f):
        if f & 0x100:
            return self.shared[f & 0xFF]
        return self.priv[f] if f < 32 else f

    def _sat(self, v, mode):
        if mode == 0:
            return v
        hi = (255, 256, 32767)[mode - 1]
        return 0 if v < 0 else (hi if v > hi else v)

    def _satv(self, v, mode):
        if mode == 0:
            return v
        r, g, b = lanes(v)
        return vec(min(max(r, 0), 255), min(max(g, 0), 255), min(max(b, 0), 255))

    def _mul_chk(self, x, name):
        if self.check and not (-(1 << 17) <= x < (1 << 17)):
            self._w('mul operand ' + name + ' exceeds 18 bits')

    def step(self, pc):
        """Execute the instruction at pc; return the next pc."""
        op, k, m, d, fa, fb = self.code[pc]
        self.count += 1
        self.opcount[op] = self.opcount.get(op, 0) + 1
        if op == 'BR':
            x = self.rd(fa) - self.rd(fb)
            cc = m
            take = (x == 0, x != 0, x < 0, x >= 0, x <= 0, x > 0, False, True)[cc]
            return pc + d if take else pc + 1
        if op == 'JMP':
            return d
        a = self.rd(fa)
        b = self.rd(fb)
        acc = self.acc
        sh = SH[m & 3]
        sat = m >> 2
        R = None
        if op == 'ADD':
            R = self._sat(s36(a + b) >> sh, sat)
        elif op == 'SUB':
            R = self._sat(s36(a - b) >> sh, sat)
        elif op == 'ABS':
            R = self._sat(s36(abs(b)) >> sh, sat)
        elif op == 'MIN':
            R = self._sat(min(a, b), sat)
        elif op == 'MAX':
            R = self._sat(max(a, b), sat)
        elif op == 'AND':
            R = s36(a & b)
        elif op == 'MUL':
            self._mul_chk(a, 'a'); self._mul_chk(b, 'b')
            R = self._sat(s36(s18(a) * s18(b)) >> sh, sat)
        elif op == 'MAC':
            self._mul_chk(a, 'a'); self._mul_chk(b, 'b')
            R = self._sat(s36(acc + s18(a) * s18(b)) >> sh, sat)
        elif op == 'MADD':
            self._mul_chk(b, 'b'); self._mul_chk(acc, 'acc')
            if self.check and s36(a << sh) != (a << sh):
                self._w('MADD a << sh overflow')
            R = self._sat(s36((a << sh) + s18(b) * s18(acc)) >> sh, sat)
        elif op in ('VADD', 'VSUB', 'VMUL', 'VMULV', 'LERP', 'ADDC'):
            al, bl = lanes(a), lanes(b)
            out = []
            for i in range(3):
                if op == 'VADD':
                    v = al[i] + bl[i]
                elif op == 'VSUB':
                    v = al[i] - bl[i]
                elif op == 'VMUL':
                    v = (al[i] * s18(b)) >> 8
                elif op == 'VMULV':
                    v = (al[i] * bl[i]) >> 8
                elif op == 'LERP':
                    x = s12(bl[i] - al[i])
                    if self.check and x != bl[i] - al[i]:
                        self._w('LERP lane difference overflow')
                    v = al[i] + ((x * s18(acc)) >> 8)
                else:
                    v = al[i] + ((bl[i] * s18(acc)) >> 8)
                if self.check and not (-2048 <= v < 2048):
                    self._w(op + ' lane overflow')
                out.append(s12(v))
            if op in ('VMUL',):
                self._mul_chk(b, 'b')
            if op in ('LERP', 'ADDC'):
                self._mul_chk(acc, 'acc')
            R = self._satv(vec(*out), sat)
        elif op == 'VEXT':
            R = self._sat(s12(b >> (12 * (m & 3))), sat)
        elif op == 'VINS':
            lane = m & 3
            R = s36((a & ~(0xFFF << (12 * lane))) | ((b & 0xFFF) << (12 * lane)))
        elif op == 'LUT':
            t = m
            if t == T_SIN8:
                R = self.tab.sin8[b & 255]
            elif t == T_HOR:
                R = self.tab.hor[b & 255]
            elif t == T_FOG:
                R = self.tab.fog[b & 255]
            else:
                idx = b & 511
                if idx > 256:
                    self._w('LUT index above 256')
                    idx = 256
                R = (self.tab.sst, self.tab.sh8, self.tab.qsin)[t - T_SST][idx]
        elif op == 'SSDIV':
            dd = a - s18(b)
            r = (b >> 18) & 0x3FFFF
            if self.check and not (-(1 << 17) <= a < (1 << 17)):
                self._w('SSDIV a exceeds 18 bits')
            self.tres = 0 if dd <= 0 else (256 if dd >= r else (dd * 256) // r)
        elif op == 'SST':
            if self.tres is None:
                raise RuntimeError('SST without SSDIV at pc %d' % pc)
            R = self._sat(self.tab.sst[self.tres], sat)
            self.tres = None
        elif op == 'NOISE':
            R = self.nres
            if m == NZ_VAL:
                self.nres = self.tab.val[b & 63]
            else:
                kk, ox, oz = NOISE_CFG[m]
                if self.check and not (-(1 << 19) <= a < (1 << 19) and -(1 << 19) <= b < (1 << 19)):
                    self._w('NOISE coordinate exceeds 20 bits')
                self.nres = self.tab.noise2(a, b, kk, ox, oz)
        elif op == 'NGET':
            R = self._sat(self.nres, sat)
        elif op == 'HEIGHT':
            if self.check and not (-(1 << 19) <= a < (1 << 19) and -(1 << 19) <= b < (1 << 19)):
                self._w('HEIGHT coordinate exceeds 20 bits')
            self.hres = self.tab.height(a, b)
        elif op == 'HGET':
            assert sat in (0, 3), 'HGET saturates to 0..32767 or not at all'
            R = self._sat(self.hres, sat)
        elif op == 'CREQ':
            if m == C_NORM:
                x, y, z = s18(a), s18(acc), s18(b)
                if self.check and (x != a or y != acc or z != b):
                    self._w('NORM operand exceeds 18 bits')
                ln = max(math.isqrt(x * x + y * y + z * z), 1)
                self.cres = [max(-32767, min(32767, (c * 32768) // ln)) for c in (x, y, z)]
            elif m == C_SQRT:
                if self.check and not (0 <= a < (1 << 34)):
                    self._w('SQRT operand outside 0 .. 2^34-1')
                self.cres = [math.isqrt(max(a, 0)), 0, 0]
            elif m == C_DIV3:
                if self.check and (b <= 0 or b >= (1 << 18) or s18(a) != a):
                    self._w('DIV3 operand range')
                self.cres = [(s18(a) * c) // b for c in DIV3_K]
            elif m in (C_DIVG, C_DIVG8):
                n = a * 256 if m == C_DIVG8 else a
                if self.check and (b <= 0 or b >= (1 << 27) or not (-(1 << 35) <= n < (1 << 35))):
                    self._w('DIVG operand range')
                q = n // b
                if self.check and not (-(1 << 17) <= q < (1 << 17)):
                    self._w('DIVG quotient exceeds 18 bits')
                self.cres = [q, 0, 0]
            elif m == C_SHADOW:
                self.sres = self.shadow(a, acc, b)
            else:
                raise RuntimeError('bad CREQ')
        elif op == 'CQ':
            R = self._sat(self.sres if (m & 3) == 3 else self.cres[m & 3], sat)
        elif op == 'GETPIX':
            if self.setup_req:
                self.setup_req = False
                return SETUP_ENTRY
            if self.next_pixel is None:
                raise Halt()
            cls, pix, dv, pv, tt = self.next_pixel
            self.next_pixel = None
            self.priv[R_PIX] = pix
            self.priv[R_DX], self.priv[R_DY], self.priv[R_DZ] = dv
            self.priv[R_PX], self.priv[R_PY], self.priv[R_PZ] = pv
            self.priv[R_T] = tt
            R = cls
        elif op == 'PUT':
            r, g, bb = lanes(a)
            if self.check and not all(0 <= c <= 255 for c in (r, g, bb)):
                self._w('PUT lane outside 0..255')
            self.pixel_out = (b & 0x7FFF, r & 255, g & 255, bb & 255)
        elif op == 'OUT':
            self.outp[d] = b
        elif op == 'IN':
            R = s18((fa << 9) | fb) if m == I_IMM else self.inp[m]
        else:
            raise RuntimeError(op)
        if R is not None:
            if d & 0x80:
                self.shared[128 + (d & 0x7F)] = R
            elif not d & 0x40:
                self.priv[d & 31] = R
            if not k:
                self.acc = R
        if self.trace is not None:
            self.trace.append((pc, op, R))
        return pc + 1

    def shadow(self, hx, hy, hz):
        """The shadow unit: smallest gap (clipped to 0..184) of the model's soft shadow march."""
        sx, sy, sz = (self.outp.get(port, 0) for port in (P_SUNX, P_SUNY, P_SUNZ))
        if self.check:
            if not (-(1 << 17) <= hx < (1 << 17) and -(1 << 17) <= hz < (1 << 17) and 0 <= hy < (1 << 15)):
                self._w('SHADOW origin range')
            if sy <= 0:
                self._w('SHADOW with the sun below the horizon')
        st, gmin = SHADOW_ST0, SHADOW_GCAP
        for _ in range(SHADOW_STEPS):
            self.shadow_steps += 1
            qx = hx + ((sx * st) >> 15)
            qy = hy + ((sy * st) >> 15)
            qz = hz + ((sz * st) >> 15)
            gap = qy - max(self.tab.height(qx, qz), 0)
            gmin = min(gmin, max(gap, 0))
            if gap < 5:
                break
            st += (min(max(gap, 58), 767) * 205) >> 8
            if st > SHADOW_ST_MAX:
                break
        return gmin

    def run(self, pc, limit=100000):
        """Run from pc until the next GETPIX; returns the pc of that GETPIX."""
        n = 0
        while True:
            try:
                pc = self.step(pc)
            except Halt:
                return pc
            n += 1
            if n > limit:
                raise RuntimeError('instruction limit exceeded')

    def run_pixel(self, cls, pix, d=(0, 0, 0), p=(0, 0, 0), t=0):
        """Shade one pixel from the GETPIX at address 0; p = (px, py, pz)."""
        self.next_pixel = (cls, pix, d, p, t)
        self.pixel_out = None
        self.run(0)
        return self.pixel_out

    def run_setup(self, frame, seed):
        """Run the frame setup program (thread 0) until it returns to GETPIX."""
        self.inp[I_FRAME] = frame & 0xFFFF
        self.inp[I_SEED_LO] = seed & 0x3FFFF
        self.inp[I_SEED_HI] = (seed >> 18) & 0x3FFF
        self.setup_req = True
        self.next_pixel = None
        self.run(0)
