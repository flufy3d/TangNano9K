"""Instruction profile of a simulated frame.

sim/tb_top.v run with +PROF writes sim_build/pchist_<frame>.txt (address, commits, retries of
every microcode word executed in that frame); this prints the totals per program segment and
per opcode and the addresses that are retried most.

    python prof.py ../sim_build/pchist_0000.txt [top N]
"""
import sys
import vsp_prog

p = vsp_prog.build()
L = p.labels
labs = sorted((a, n) for n, a in L.items())
SEG = [('dispatch', 0), ('cloud_req', L['sky']), ('sky_base', L['cl_req_done']), ('cloud_pre', L['sb_done']),
       ('stars', L['cl_pre_done']), ('planet', L['st_done']), ('cloud_blend', L['pl_done']), ('aurora', L['cl_done']),
       ('land', L['land']), ('water', L['water']), ('setup', L['setup']), ('end', len(p.code))]


def lab_of(pc):
    best = None
    for a, n in labs:
        if a <= pc:
            best = (n, pc - a)
    return f'{best[0]}+{best[1]}' if best else str(pc)


if __name__ == '__main__':
    C, R = {}, {}
    for line in open(sys.argv[1]):
        pc, c, r = map(int, line.split())
        C[pc], R[pc] = c, r
    tc, tr = sum(C.values()), sum(R.values())
    print(f'commits {tc}  retries {tr}  total slots {tc + tr}')
    print('segment      commits   %     retries')
    for (n, a), (_, b) in zip(SEG, SEG[1:]):
        c = sum(C.get(i, 0) for i in range(a, b))
        r = sum(R.get(i, 0) for i in range(a, b))
        print(f'{n:12s} {c:8d} {100 * c / tc:5.1f} {r:8d}')
    print('by opcode (commits, retries)')
    ops = {}
    for pc in C:
        o = p.code[pc]['op']
        ops.setdefault(o, [0, 0])
        ops[o][0] += C[pc]
        ops[o][1] += R[pc]
    for o, (c, r) in sorted(ops.items(), key=lambda x: -(x[1][0] + x[1][1])):
        print(f'  {o:7s} {c:8d} {r:8d}')
    n_top = int(sys.argv[2]) if len(sys.argv) > 2 else 25
    print('most retried')
    for pc in sorted(R, key=lambda x: -R[x])[:n_top]:
        i = p.code[pc]
        print(f'  {pc:5d} {lab_of(pc):16s} {i["op"]:7s} m={i["m"]} commits {C[pc]:7d} retries {R[pc]:7d}')
