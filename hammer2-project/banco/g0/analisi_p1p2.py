#!/usr/bin/env python3
"""analisi_p1p2.py -- analisi delle misure P1/P2 (parere di Opus, 24/11/2026) da misura_freemap.sh.

Rigioca gli eventi in ordine di tempo, per dispositivo:
  P1  scritture (W) dello stesso blocco fra due inizi consecutivi di flush di fchain (F)
  P2  per ogni blocco: r = numero di prenotazioni viste; a ogni W, w = r (copia scritta);
      a ogni H del dispositivo si accoda l'ultimo w di ogni blocco noto in una coda di 4 (le 4 intestazioni sul
      disco); a ogni R, d = r - coda[0] (solo a coda piena). d >= 8 = la copia della riserva piu' vecchia viene
      riscritta (violazione certa: il buffer e' sporcato alla modifica).
  P3  (solo descrittivo) prenotazioni per intervallo fra due H.
Uso: analisi_p1p2.py <registro>      [claude 24/11/2026]
"""
import collections, sys

ev = []
for riga in open(sys.argv[1]):
    p = riga.split()
    if len(p) < 3 or not p[0].isdigit():
        continue
    ev.append(p)
ev.sort(key=lambda p: int(p[0]))

devs = {p[2] for p in ev if p[1] in ('R', 'W', 'F')}
for dev in sorted(devs):
    r = collections.Counter()          # blocco -> prenotazioni viste
    w = {}                             # blocco -> r al momento dell'ultima scrittura
    code = collections.defaultdict(lambda: collections.deque(maxlen=4))
    scritte_in_f = collections.Counter()
    p1 = collections.Counter()         # max scritture di uno stesso blocco in un intervallo F..F
    p2 = collections.Counter()         # distribuzione di d
    p2max = (0, None)
    p3 = collections.Counter(); r_int = 0
    nH = nF = 0
    for p in ev:
        if p[2] != dev:
            continue
        k = p[1]
        if k == 'F':
            if nF:
                p1[max(scritte_in_f.values(), default=0)] += 1
            scritte_in_f.clear(); nF += 1
        elif k in ('R', 'W'):
            blk = (p[3], p[4], p[5])
            if k == 'R':
                r[blk] += 1; r_int += 1
                q = code[blk]
                if len(q) == 4:
                    d = r[blk] - q[0]
                    p2[d] += 1
                    if d > p2max[0]:
                        p2max = (d, blk)
            else:
                w[blk] = r[blk]
                scritte_in_f[blk] += 1
        elif k == 'H':
            nH += 1
            p3[r_int] += 1; r_int = 0
            for blk, wv in w.items():
                code[blk].append(wv)
    tipo = {'5': 'nodo', '6': 'foglia'}
    print(f'dispositivo {dev}: flush di fchain {nF}, intestazioni {nH}, blocchi della freemap visti {len(set(r) | set(w))}')
    tot = sum(p1.values())
    print(f'  P1 max scritture di uno stesso blocco per flush di fchain: {dict(sorted(p1.items()))}'
          f'  -> intervalli con >1: {sum(v for k, v in p1.items() if k > 1)} su {tot}')
    print(f'  P2 distanza d dalla copia della riserva piu\' vecchia: {dict(sorted(p2.items()))}')
    if p2max[1]:
        b = p2max[1]
        print(f'     massimo d = {p2max[0]} sul blocco {tipo.get(b[0], b[0])} key {b[1]} keybits {b[2]}'
              f'{"   *** VIOLAZIONE (d >= 8) ***" if p2max[0] >= 8 else ""}')
    print(f'  P3 prenotazioni (tutti i blocchi) per intervallo fra due intestazioni: {dict(sorted(p3.items()))}')
