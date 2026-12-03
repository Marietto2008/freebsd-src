# Prestazioni: HAMMER2 contro UFS e ZFS — rapporto (03/12/2026)

Piano e previsioni (scritti prima): `registri/prestazioni-20261203/PIANO-PRESTAZIONI.md`. Dati grezzi:
`registri/prestazioni-20261203/risultati/<giro>-<fs>/` (json di fio, tempi.txt), tabella completa `tabella.md`.
Strumenti: `banco/prestazioni/{prest.sh,meta.c,analizza.py}`.

**In sintesi:** HAMMER2 e' il piu' veloce nelle letture e scritture sequenziali e, di molto, nel lavorare con
alberi di file piccoli (estrarre, cercare, rileggere: 4-5 volte UFS). E' il piu' lento quando un programma fa fsync
a ogni scrittura (14 volte UFS, 2,5 volte ZFS) e nelle letture casuali piccole, dove legge blocchi da 64 KiB per
4 KiB. Lo spazio vero e' a meta' strada tra ZFS e UFS, ma `df` lo sovrastima finche' bulkfree non passa due volte.

## Banco

VM h2uefi: 4 CPU vincolate ai CPU 4-11 dell'host, 4 GiB, kernel HAMMER2-NODEBUG (GENERIC-NODEBUG + HAMMER2,
5e24683a0; `zfs.ko` costruito con lo stesso kernel). Tre dischi da 40 GiB uguali, uno per filesystem: immagini su
ada2p2 (SSD SATA Crucial BX500, senza DRAM) aperte da bhyve con `nocache` (O_DIRECT sull'host). UFS2 `newfs -U`,
ZFS `zpool create` di default (lz4, recordsize 128K; ashift 9 perche' il disco virtuale ha settori da 512 byte),
HAMMER2 `newfs_hammer2` di default (LZ4, xxhash64); tutti montati `noatime`. Filesystem nuovo a ogni giro, cache
svuotate tra scrittura e lettura, dati incomprimibili per fio, tre giri con l'ordine ruotato.

Durante le misure il `find` del controllo di sicurezza notturno dell'host (periodic) leggeva lo stesso SSD al 75%:
e' stato sospeso (kill -STOP, scelta dell'utente) e ripreso a fine prove; il giro gia' fatto e' stato scartato
(`scartato-1-h2-find-host` nella VM).

## Risultati (mediana di 3 giri; tra parentesi minimo e massimo)

| Prova | HAMMER2 | UFS | ZFS | Migliore |
|---|---|---|---|---|
| P1 scrittura sequenziale 6 GiB (MiB/s) | **148** (127-199) | 77 (66-94) | 89 (74-99) | HAMMER2 |
| P2 lettura sequenziale, cache fredda (MiB/s) | **439** (172-452) | 284 (265-326) | 253 (250-287) | HAMMER2 |
| P3 lettura casuale 4 KiB, 1 processo (IOPS) | 2.605 | **4.644** | 1.759 | UFS |
| P4 lettura casuale 4 KiB, 4 processi (IOPS) | 2.586 | **15.647** | 2.357 | UFS |
| P5 scrittura 4 KiB + fsync a ogni scrittura (IOPS) | 222 (183-286) | **3.130** | 545 (111-627) | UFS |
| P5 latenza media per scrittura + fsync (ms) | 4,5 | **0,3** | 1,8 | UFS |
| P6 riscrittura casuale 64 KiB (MiB/s) | **105** (77-134) | 93 | 34 | HAMMER2 ≈ UFS |
| P7 creazione di 100.000 file da 4 KiB (file/s) | 10.353 | 1.317 | **41.983** (7.427-54.011) | ZFS |
| P7 stat a cache fredda (file/s) | 76.065 | **157.009** | 54.005 | UFS |
| P7 readdir a cache fredda (voci/s) | 106.157 | **203.385** | 106.478 | UFS |
| P7 lettura dei file a cache fredda (file/s) | **32.739** | 3.258 | 2.877 | HAMMER2 (10x) |
| P7 cancellazione + sync (file/s) | 20.353 | **177.840** | 72.959 | UFS |
| P8 estrazione dell'albero dei port, 248.599 voci (s) | 36,7 | 187,6 | **28,1** | ZFS |
| P8 find a cache fredda (s) | **4,2** | 18,9 | 9,2 | HAMMER2 |
| P8 rilettura di tutto l'albero a cache fredda (s) | **22,1** | 94,7 | 85,0 | HAMMER2 |
| P8 spazio occupato dall'albero (MiB) | 708 (du) / 1.489 (df) | 1.986 | **340** | ZFS |
| P8 snapshot del filesystem con l'albero (s) | 0,01 | 0,1 | 0,01 | HAMMER2 ≈ ZFS |

## Perche'

- **Sequenziale (P1, P2).** HAMMER2 scrive e legge in blocchi logici da 64 KiB con lettura anticipata a grappolo
  (cluster_read): richieste grandi, poche, che un SSD SATA serve al massimo. Il primo giro di P2 (172 MiB/s) e'
  l'unico basso e resta senza spiegazione.
- **Letture casuali piccole (P3, P4).** Per 4 KiB HAMMER2 legge un blocco da 64 KiB e ZFS da 128 KiB: con 4
  processi entrambi si fermano a ~165 e ~300 MiB/s di letture vere, cioe' al limite di banda del disco, mentre UFS
  legge 4 KiB e scala con i processi. E' l'amplificazione in lettura dei filesystem a blocchi grandi, non una
  serializzazione.
- **fsync (P5).** Un fsync di HAMMER2 sincronizza il file fino all'intestazione del volume (la correzione di
  durabilita' 44039cf01 del G0): ogni scrittura costa una catena di blocchi riscritti. UFS con soft updates scrive
  il blocco e poco altro; ZFS scrive nel suo log (ZIL). Per database e programmi che fanno fsync spesso HAMMER2 e'
  oggi la scelta peggiore dei tre.
- **Riscrittura 64 KiB (P6).** Coincide con il blocco di HAMMER2: copy-on-write senza lettura; ZFS deve leggere e
  ricomporre record da 128 KiB.
- **File piccoli (P7, P8).** HAMMER2 impacchetta i blocchi dei file piccoli uno accanto all'altro: una lettura da
  64 KiB del disco porta dentro molti file insieme. Per questo leggere 100.000 file, rileggere o percorrere l'albero
  dei port va 4-10 volte piu' veloce che su UFS e ZFS. UFS e' molto lento nel creare file (soft updates su questo
  SSD senza DRAM: tante scritture piccole) ma il piu' veloce a cancellarli; HAMMER2 cancella lentamente.
- **Spazio (P8).** Le cifre di `df` di HAMMER2 contano anche i blocchi morti: copie intermedie che il copy-on-write
  ha lasciato durante l'estrazione e che tornano liberi solo con bulkfree (in due passate). Sul volume del giro 3,
  dopo due bulkfree, l'occupato e' sceso da 17,7 a 7,5 GiB; `du` dell'albero dei port da' 708 MiB (725.347 KiB),
  contro 1.489 MiB di `df`. ZFS (lz4 + settori da 512 byte) e' il piu' compatto, UFS (frammenti da 4 KiB, nessuna
  compressione) il meno.

## Previsioni

| # | Previsione | Esito |
|---|---|---|
| Q1 | Sequenziale: i tre entro ±25% | **Smentita**: HAMMER2 1,6-1,9 volte piu' veloce |
| Q2 | Letture casuali piccole: UFS meglio, ZFS il piu' penalizzato | **Confermata** (con 4 processi HAMMER2 e ZFS si equivalgono: limite di banda) |
| Q3 | fsync: UFS meglio, HAMMER2 piu' lento | **Confermata** |
| Q4 | Riscrittura: UFS meglio | **Smentita**: HAMMER2 ≈ UFS, ZFS molto dietro |
| Q5 | Metadati: UFS meglio in creazione, HAMMER2 competitivo in readdir, ZFS il piu' lento a creare | **Smentita** su creazione (ZFS il piu' veloce, UFS il piu' lento); readdir: HAMMER2 = ZFS, meta' di UFS |
| Q6 | Spazio: HAMMER2 e ZFS meno di UFS | **Confermata** per lo spazio vero (du); con `df` prima di bulkfree HAMMER2 sembra vicino a UFS |
| Q7 | Snapshot: HAMMER2 e ZFS istantanei, UFS secondi | **In parte**: UFS 0,1 s su questo volume |

## Limiti

- Un solo hardware (SSD SATA senza DRAM, attraverso file di immagine e O_DIRECT, in VM): su NVMe o su disco
  meccanico i rapporti possono cambiare, soprattutto per UFS in creazione e per le letture casuali.
- Impostazioni di default: ZFS con recordsize piu' piccolo, UFS senza soft updates o HAMMER2 con un'altra
  compressione darebbero altri numeri; misurare le varianti e' un lavoro a parte.
- Non misurati: memoria del kernel usata da ciascuno, carichi misti di lunga durata, piu' dischi.

## Osservazione a margine (da indagare)

Dopo la pulizia di una radice HAMMER2 piena con la modalita' di emergenza, la creazione di file nella sola
cartella `/var` (dove erano avvenute cancellazioni sul posto) dava ENOSPC con 50 GiB liberi, anche dopo bulkfree;
il resto del volume scriveva. Il riavvio ha fatto sparire il problema (stato in memoria). Da riprodurre su
un'immagine piccola: volume pieno -> emergency-mode-enable -> rm -> emergency-mode-disable -> bulkfree -> creare
file nelle cartelle toccate.
