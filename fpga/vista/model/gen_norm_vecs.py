"""Generate norm_q15 / isqrt vectors for Step 3c (bit-exact with model/vista.py)."""
import os, random, sys
HERE = os.path.dirname(os.path.abspath(__file__)); ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
import numpy as np, vista

def main():
    rng = random.Random(0x303CCC)
    vecs = [
        (0,0,0), (1,0,0), (-1,0,0), (0,1,0), (0,-1,0), (1,1,1), (-1,-1,-1),
        (32767,0,0), (-32767,0,0), (32768,0,0), (65534,0,0), (-65534,0,0),
        (131071,0,0), (-131072,0,0), (58357, 0, 0), (-58357, 1, 2),
        (256,0,0), (0,256,0), (0,0,256), (-256,255,-254), (1000,2000,-3000),
        (12345,-23456,34567), (-40000,30000,-20000), (65534,65534,65534),
        (131071,131071,131071), (-131072,-131072,-131072), (1,65534,0),
    ]
    while len(vecs) < 2500:
        if rng.random() < 0.5:
            a=[rng.randint(-70000,70000) for _ in range(3)]
        else:
            a=[rng.randint(-131072,131071) for _ in range(3)]
        vecs.append(tuple(a))
    l2s = []
    with open(os.path.join(ROOT,'sim','norm_vecs.mem'),'w',newline='\n') as f:
        for a,b,c in vecs:
            l2=a*a+b*b+c*c
            l2s.append(l2)
            ln = max(int(vista.isqrt_arr(np.array([l2],dtype=np.int64))[0]), 1)
            q=[]
            for x in (a,b,c):
                v=(x*32768)//ln
                q.append(max(-32767,min(32767,v)))
            w = ((a&0x3FFFF)<<84)|((b&0x3FFFF)<<66)|((c&0x3FFFF)<<48)|((q[0]&0xFFFF)<<32)|((q[1]&0xFFFF)<<16)|(q[2]&0xFFFF)
            f.write(f"{w:026x}\n")
    with open(os.path.join(ROOT,'sim','norm_l2.mem'),'w',newline='\n') as f:
        for v in l2s:
            f.write(f"{v & 0xFFFFFFFFF:09x}\n")
    with open(os.path.join(ROOT,'sim','sqrt_vecs.mem'),'w',newline='\n') as f:
        vals=list(range(0,300))+[511,512,513,1023,1024,1025,4095,4096,4097,65535,65536]
        while len(vals)<1200: vals.append(rng.randint(0,65536))
        for n in vals:
            r=int(vista.isqrt_arr(np.array([n],dtype=np.int64))[0])
            w=((n&0x3FFFF)<<18)|(r&0x3FFFF)
            f.write(f"{w:09x}\n")
    print('norm',len(vecs),'sqrt',len(vals))
if __name__=='__main__': main()
