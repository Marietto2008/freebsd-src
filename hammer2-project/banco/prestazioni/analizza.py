#!/usr/bin/env python3
"""analizza.py -- confronto HAMMER2/UFS/ZFS: legge <dir>/<giro>-<fs>/{p1..p6.json,tempi.txt} (copiati dalla VM) e
stampa una tabella markdown con la mediana dei giri e lo scarto (min-max).   [claude 03/12/2026]

    python3 analizza.py <dir>
"""
import json, os, re, statistics, sys

D = sys.argv[1]
FS = ["h2", "ufs", "zfs"]
NOMI = {"h2": "HAMMER2", "ufs": "UFS", "zfs": "ZFS"}
giri = sorted({int(n.split("-")[0]) for n in os.listdir(D) if re.match(r"\d+-(h2|ufs|zfs)$", n)})
dati = {}  # (misura, fs) -> [valori]


def metti(misura, fs, v):
    dati.setdefault((misura, fs), []).append(v)


for g in giri:
    for fs in FS:
        r = os.path.join(D, f"{g}-{fs}")
        if not os.path.isdir(r):
            continue
        for p, campo, verso in [("p1", "write", "MiB/s"), ("p2", "read", "MiB/s"), ("p3", "read", "IOPS"),
                                ("p4", "read", "IOPS"), ("p5", "write", "IOPS"), ("p6", "write", "MiB/s")]:
            f = os.path.join(r, p + ".json")
            if not os.path.exists(f):
                continue
            j = json.load(open(f))["jobs"][0][campo]
            if verso == "MiB/s":
                metti(f"{p} {campo} MiB/s", fs, j["bw_bytes"] / 2**20)
            else:
                metti(f"{p} {campo} IOPS", fs, j["iops"])
                lat = j["clat_ns"]["mean"]
                if p == "p5":  # fsync a ogni scrittura: fio misura l'fsync a parte
                    lat += json.load(open(f))["jobs"][0]["sync"]["lat_ns"]["mean"]
                metti(f"{p} latenza media ms", fs, lat / 1e6)
        t = os.path.join(r, "tempi.txt")
        for riga in open(t) if os.path.exists(t) else []:
            c = riga.split()
            if c and c[0].startswith("p7-"):
                metti(f"{c[0]} file/s", fs, float(c[2]))
            elif c and c[0] in ("p8-estrai", "p8-find", "p8-rilettura", "p8-snapshot"):
                metti(f"{c[0]} s", fs, float(c[1]))
                if c[0] == "p8-estrai":
                    metti("p8 spazio occupato MiB", fs, int(c[3]) / 1024)

print(f"Giri: {giri}\n")
print("| Misura | " + " | ".join(NOMI[f] for f in FS) + " |")
print("|---|" + "---|" * len(FS))
for misura in sorted({m for m, _ in dati}):
    celle = []
    for fs in FS:
        v = dati.get((misura, fs), [])
        if not v:
            celle.append("—")
        elif len(v) == 1:
            celle.append(f"{v[0]:.1f}")
        else:
            celle.append(f"{statistics.median(v):.1f} ({min(v):.1f}-{max(v):.1f})")
    print(f"| {misura} | " + " | ".join(celle) + " |")
