"""Generate sky_base test vectors (seed1 env t=0) for Step 3c."""
import os, random, sys
HERE=os.path.dirname(os.path.abspath(__file__)); ROOT=os.path.dirname(HERE)
sys.path.insert(0,HERE)
import numpy as np, vista

def main():
    env=vista.scene_env(0.0,1)
    dirs=[]
    with open(os.path.join(ROOT,'sim','ray_exp.mem')) as f:
        lines=f.readlines()
    with open(os.path.join(ROOT,'sim','frame_march_seed1.mem')) as f:
        hits=[int(l,16)>>70 & 1 for l in f]
    for k in range(24000):
        if hits[k]==0 and k%7==0:
            w=int(lines[k],16)
            dirs.append(((w>>32)&0xFFFF,(w>>16)&0xFFFF,w&0xFFFF))
    rng=random.Random(0x5C1)
    # near-sun/dir edges and random normalized vectors
    s=np.array(env['sun'],dtype=np.int64)
    for i in range(400):
        if i<120:
            # perturb the sun vector slightly
            p=np.array([s[0]+rng.randint(-1200,1200), s[1]+rng.randint(-1200,1200), s[2]+rng.randint(-1200,1200)],dtype=np.int64)
            a,b,c=vista.norm_q15(p[0],p[1],p[2])
        elif i<160:
            a,b,c=[(int(x)&0xFFFF) for x in [(i*37)%65535-32767,(i*91)%65535-32767,(i*53)%65535-32767]]
        else:
            a,b,c=vista.norm_q15(rng.randint(-50000,50000),rng.randint(-50000,50000),rng.randint(-50000,50000))
        dirs.append((int(a)&0xFFFF,int(b)&0xFFFF,int(c)&0xFFFF))
    while len(dirs)<2200:
        a,b,c=vista.norm_q15(rng.randint(-50000,50000),rng.randint(-50000,50000),rng.randint(-50000,50000))
        dirs.append((int(a)&0xFFFF,int(b)&0xFFFF,int(c)&0xFFFF))
    def s16(v): return v if v<32768 else v-65536
    with open(os.path.join(ROOT,'sim','sky_vecs.mem'),'w',newline='\n') as f:
        for dx,dy,dz in dirs:
            x=vista.np.array([s16(dx)],dtype=np.int64)
            y=vista.np.array([s16(dy)],dtype=np.int64)
            z=vista.np.array([s16(dz)],dtype=np.int64)
            rgb=vista.sky_base(x,y,z,env)[0]
            rgb=[max(0,min(255,int(v))) for v in rgb]
            w=(((dx&0xFFFF)<<48)|((dy&0xFFFF)<<32)|((dz&0xFFFF)<<16)|((rgb[0]<<8)|rgb[1]) )
            # need 24 bits rgb: total 72 bits
            w=(((dx&0xFFFF)<<56)|((dy&0xFFFF)<<40)|((dz&0xFFFF)<<24)|((rgb[0]&0xFF)<<16)|((rgb[1]&0xFF)<<8)|(rgb[2]&0xFF))
            f.write(f"{w:018x}\n")
    print('sky vectors',len(dirs))
if __name__=='__main__': main()
