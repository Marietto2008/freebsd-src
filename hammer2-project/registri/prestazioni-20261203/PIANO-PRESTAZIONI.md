# Confronto delle prestazioni HAMMER2 / UFS / ZFS — piano e previsioni (03/12/2026, scritti prima di misurare)

Domanda: quanto e' veloce HAMMER2 rispetto a UFS e ZFS sullo stesso hardware, e dove perde o vince.

## Regole perche' il confronto sia onesto

1. **Stesso kernel, senza debug.** Kernel HAMMER2-NODEBUG (GENERIC-NODEBUG + options HAMMER2, banco/conf), con
   `zfs.ko` costruito insieme (i moduli devono avere le stesse opzioni del kernel). I kernel delle prove precedenti
   avevano INVARIANTS e WITNESS: per le prestazioni non valgono.
2. **Stessa VM, stessi dischi.** VM h2uefi, 4 CPU fissate sui CPU 4-11 dell'host (Vigilantes usa 12-15),
   4 GiB di RAM. Tre dischi di prova uguali (immagini sparse da 40 GiB su ada2p2), uno per filesystem, collegati
   come virtio-blk con `nocache` (O_DIRECT sull'host: la cache dell'host non entra nelle letture).
3. **Impostazioni di default**, tranne `noatime` per tutti e tre (pratica comune, toglie una differenza di
   politica non di filesystem):
   - UFS2: `newfs -U` (soft updates), nessuna compressione, nessun checksum dei dati;
   - ZFS: `zpool create` su tutto il disco, default di OpenZFS (compressione lz4, recordsize 128K, checksum
     fletcher4), ARC di default;
   - HAMMER2: `newfs_hammer2` di default (compressione LZ4, checksum xxhash64).
4. **Dati incomprimibili** per tutte le misure di throughput (fio riempie i buffer di dati casuali): la
   compressione non deve regalare velocita'. Una sola misura con dati reali (l'albero dei port) mostra anche lo
   spazio occupato.
5. **Filesystem nuovo a ogni giro** (newfs / zpool create) e **cache svuotate** tra scrittura e lettura
   (smontaggio e rimontaggio; per ZFS export/import).
6. **Tre giri**, con l'ordine dei filesystem ruotato a ogni giro; si riporta la mediana e lo scarto.
7. I file creati dai test sui dischi di prova (anche le cancellazioni misurate) stanno solo su quelle immagini.

## Prove

| # | Prova | Strumento | Che cosa misura |
|---|---|---|---|
| P1 | Scrittura sequenziale 6 GiB, blocchi 1 MiB, fsync finale | fio | throughput di scrittura |
| P2 | Lettura sequenziale dello stesso file, a cache fredda | fio | throughput di lettura (6 GiB > RAM) |
| P3 | Lettura casuale 4 KiB, 1 processo, 60 s | fio | latenza delle letture piccole |
| P4 | Lettura casuale 4 KiB, 4 processi, 60 s | fio | letture piccole in parallelo |
| P5 | Scrittura casuale 4 KiB con fsync a ogni scrittura, 60 s | fio | carico da database |
| P6 | Riscrittura casuale 64 KiB su un file esistente, 60 s, fsync finale | fio | copy-on-write contro scrittura sul posto |
| P7 | 100.000 file da 4 KiB in 1000 cartelle: creazione + sync, poi a cache fredda stat, readdir, lettura, cancellazione | banco/prestazioni/meta.c | metadati |
| P8 | Albero dei port (tar dalla radice della VM): estrazione + sync, find, lettura completa a cache fredda, spazio occupato, tempo di uno snapshot | tar, find, df, snapshot | carico reale e spazio |

## Previsioni

| # | Previsione |
|---|---|
| Q1 | P1/P2 (sequenziale): i tre entro ±25% l'uno dall'altro; il collo di bottiglia e' il disco virtuale |
| Q2 | P3/P4 (letture casuali piccole): UFS migliore (blocco piu' piccolo e nessun checksum); HAMMER2 e ZFS leggono blocchi logici interi (64 KiB / 128 KiB) per 4 KiB -> piu' lenti, ZFS il piu' penalizzato dal recordsize |
| Q3 | P5 (fsync a ogni scrittura): UFS migliore; HAMMER2 piu' lento perche' ogni fsync riscrive la catena fino all'intestazione del volume (fsync durevole, 44039cf01) |
| Q4 | P6 (riscrittura casuale): UFS migliore (scrive sul posto); HAMMER2 e ZFS pagano il copy-on-write |
| Q5 | P7 (metadati): UFS migliore nella creazione, HAMMER2 competitivo nella lettura delle cartelle (hash dei nomi); ZFS il piu' lento nella creazione |
| Q6 | P8 (albero reale): HAMMER2 e ZFS occupano meno spazio (compressione) di UFS; tempi di estrazione nello stesso ordine di grandezza |
| Q7 | Snapshot: HAMMER2 e ZFS istantanei (meno di 1 s); UFS (mksnap_ffs) secondi |

Le previsioni sono scritte per essere smentite: un esito diverso va riportato e spiegato, non aggiustato.
