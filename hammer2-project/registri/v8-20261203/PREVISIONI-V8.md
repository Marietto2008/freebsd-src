# V8 (brief §6): tempo e memoria di bulkfree su volumi grandi, effetto sull'uso interattivo — previsioni (03/12/2026)

Domanda della brief: «Bulkfree runtime and memory use on large volumes, and its impact on interactive use».

Dal codice (hammer2_bulkfree.c, cmd_bulkfree.c), prima di misurare:
- `hammer2 bulkfree` chiede un buffer di usermem/16 (minimo 8 MiB); il kernel lo riduce a quanto serve per il volume
  (32 KiB per GiB: 64 GiB -> 2 MiB, 1 TiB -> 32 MiB; minimo 1 MiB) e lo alloca tutto (M_ZERO), piu' la tabella di
  dedup. Il limite a 1/4 di kmem e' commentato (XXX). Se il buffer non copre il volume, piu' passate complete
  della topologia (con 4 GiB di RAM: oltre ~8 TiB).
- La scansione non usa una transazione e gira insieme al frontend; `vfs.hammer2.bulkfree_tps` la rallenta.

Banco: VM h2uefi (4 CPU, 4 GiB, kernel #38 = e3dd7676c), radice = il volume della build dei pacchetti
(soak-h2.img, 64 GiB, 1.229.626 blockref, 441.911 inode, fsck pulito) su ada2p2; secondo disco: volume nuovo da
1 TiB sparso su ada2p2. Strumenti: banco/v8/v8-vm.sh, banco/v8/v8sonda.c (stat, lettura 16 KiB, creazione+fsync
4 KiB, readdir; una ogni 100 ms). In parallelo sull'host gira la VM h2v4 (V4, su un altro disco) e Vigilantes sui
CPU 12-15: i tempi assoluti ne risentono; il confronto sonda con e senza bulkfree e' fatto nelle stesse condizioni.

| # | Previsione |
|---|---|
| B1 | Memoria: il picco del tipo malloc di HAMMER2 durante bulkfree cresce di circa il buffer annunciato dal kernel (~2 MiB sul volume da 64 GiB, ~32 MiB su 1 TiB) + la tabella di dedup; una sola passata («all media») |
| B2 | Tempo: proporzionale ai blockref scansionati; sul volume da 64 GiB a riposo meno dei ~35-45 s misurati a carico pieno nel soak? No: qui i blockref sono 1,23 M contro 0,52 M: previsione 60-150 s |
| B3 | Volume da 1 TiB vuoto: pochi secondi (la parte fissa: freemap di 1 TiB) |
| B4 | Volume da 1 TiB con ~1 M di file piccoli: tempo nell'ordine di B2 riscalato sui blockref; memoria come B3 |
| B5 | Uso interattivo: stat/readdir quasi invariati; lettura e creazione+fsync con p99 piu' alto durante bulkfree (competono per il disco), ma nessuna operazione bloccata per piu' di qualche secondo |

**Revisione di B2 (15:08, prima della misura, dopo aver letto h2_bulkfree_callback()):** il kernel dorme fino al
secondo successivo ogni `vfs.hammer2.bulkfree_tps` (5000) blockref non foglia (inode, indiretti; DATA e DIRENT non
contano). Volume della build: 441.911 inode + 29.789 indiretti = ~471.700 -> almeno ~94 s per passata, piu' l'I/O.
Previsione rivista B2: 95-130 s, quasi tutti di attesa (sys basso). B4: ~1 M di file -> almeno ~200 s.
Il tempo di bulkfree e' quindi lineare nel numero di inode e fissato dal limitatore, non dal disco.
