"""Generate noise2 vectors for Step 3c shared noise engine (seed 1/5)."""
import os, random, sys
HERE=os.path.dirname(os.path.abspath(__file__)); ROOT=os.path.dirname(HERE)
sys.path.insert(0,HERE)
import numpy as np, vista

def main():
    rng=random.Random(0x0A15E)
    calls=[(0,3,11),(0,5,5),(0,7,15),(0,9,2),(0,15,23),(0,4,9),(0,19,3),(0,22,17),
           (1,2,3),(1,4,6),(1,14,8),(1,13,27),(1,29,17),(2,5,5),(3,13,27),(4,4,6),(4,14,8),(5,3,7)]
    pts=[(0,0),(1,0),(0,1),(-1,0),(0,-1),(-100000,-100000),(100000,100000),
         (65535,65535),(-65536,-65536),(131071,-131072),(-131072,131071),(32767,-32768)]
    while len(pts)<3000:
        pts.append((rng.randint(-150000,150000),rng.randint(-150000,150000)))
    with open(os.path.join(ROOT,'sim','noise_vecs.mem'),'w',newline='\n') as f:
        for i,(x,z) in enumerate(pts):
            k,ox,oz=calls[i%len(calls)]
            wd=vista.World(1)
            v=int(vista.noise2(np.array([x]),np.array([z]),k,wd.val,ox,oz)[0])
            assert 0<=v<=255,(x,z,k,ox,oz,v)
            w=((x&0xFFFFF)<<43)|((z&0xFFFFF)<<23)|((k&7)<<20)|((ox&63)<<14)|((oz&63)<<8)|(v&0xFF)
            f.write(f"{w:016x}\n")
    print('noise vectors',len(pts))
if __name__=='__main__': main()
