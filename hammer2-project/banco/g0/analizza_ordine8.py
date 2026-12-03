#!/usr/bin/env python3
# analizza_ordine8.py -- sull'host: dalla traccia di misura_ordine8.sh ricostruisce la storia dei buffer TARDI.
# Per ogni TARDI (t, p): eventi del buffer p (S, G, R, Rd/Rq/Rb, Pw, W) e globali (H, P+/P-, F+/F-) dal primo
# setcheck dopo l'ultima scrittura di p (W o Pw) fino alla scrittura tardiva. Uso: analizza_ordine8.py file [max]
# [claude 25/11/2026]
import sys

path = sys.argv[1]
massimo = int(sys.argv[2]) if len(sys.argv) > 2 else 5
ev = []
for riga in open(path, errors='replace'):
    c = riga.split()
    if len(c) < 2 or not c[1].isdigit():
        continue
    ev.append((int(c[1]), c[0], c[2:] if len(c) > 2 else [], riga.rstrip()))
ev.sort(key=lambda e: e[0])
GLOBALI = {'H', 'P+', 'P-', 'F+', 'F-'}
DEL_BUFFER = {'S', 'G', 'R', 'Rd', 'Rq', 'Rb', 'Pw', 'W', 'TARDI'}

tardi = [i for i, e in enumerate(ev) if e[1] == 'TARDI']
print(f'eventi {len(ev)}, TARDI {len(tardi)}')
for n, i in enumerate(tardi[:massimo]):
    t, _, a, _ = ev[i]
    p = a[0]
    # inizio: primo S di p dopo l'ultima W/Pw di p precedente
    inizio = 0
    for j in range(i - 1, -1, -1):
        if ev[j][1] in ('W', 'Pw') and ev[j][2] and ev[j][2][0] == p:
            inizio = j + 1
            break
    primo_s = next((j for j in range(inizio, i) if ev[j][1] == 'S' and ev[j][2][0] == p), inizio)
    print(f'\n=== TARDI {n + 1}: buffer {p} (scritto a t={t}) ===')
    righe = 0
    for j in range(primo_s, i + 1):
        tipo, arg = ev[j][1], ev[j][2]
        if tipo in GLOBALI or (tipo in DEL_BUFFER and arg and arg[0] == p):
            print(f'  {(ev[j][0] - ev[primo_s][0]) / 1000:10.3f} ms  {ev[j][3]}')
            righe += 1
            if righe > 120:
                print('  ...')
                break
