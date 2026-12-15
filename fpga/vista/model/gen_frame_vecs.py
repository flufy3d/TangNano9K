"""Generate full-frame (200x120) primary-march expectations for Step 3c tests.
Writes sim/frame_march_seed1.mem: 24k records in raster pixel order:
  {hit, water, t[14:0], px[17:0], py[17:0] (hy on hit), pz[17:0]} = 72 bits.
Also sim/frame_dirs.mem: {dx,dy,dz} directory in raster order (from ray_exp).
"""
import os, sys
HERE=os.path.dirname(os.path.abspath(__file__)); ROOT=os.path.dirname(HERE)
sys.path.insert(0,HERE)
import numpy as np, vista

def main():
    wd=vista.World(1)
    pose=vista.pose_for_shot(wd,0.0)
    dx,dy,dz=vista.ray_dirs(pose)
    cam=pose['pos_q88']
    hit,t,px,py,pz,hy,water=vista.march_primary(wd,cam,dx,dy,dz)
    pyf=np.where(hit,hy,py)
    with open(os.path.join(ROOT,'sim','frame_march_seed1.mem'),'w',newline='\n') as f:
        for j in range(dx.size):
            w=(int(bool(hit[j]))<<70)|(int(bool(water[j]))<<69)|((int(t[j])&0x7FFF)<<54)|((int(px[j])&0x3FFFF)<<36)|((int(pyf[j])&0x3FFFF)<<18)|(int(pz[j])&0x3FFFF)
            f.write(f"{w:018x}\n")
    print('march frame',dx.size,'hits',int(hit.sum()),'water',int(water.sum()))
if __name__=='__main__': main()
