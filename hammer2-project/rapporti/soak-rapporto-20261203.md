# Soak (§5.2 della brief): rapporto (03/12/2026)

Piano, previsioni ed estratti: `registri/soak-20261202/` (PIANO-SOAK.md, panic-1-rename-console.txt,
fsck-p6-soak.txt). Diario della VM: `/var/log/soak/diario` nell'immagine `soak-h2.img`.

## Banco

- Disco fatto solo con makefs + mkimg (`banco/p6/disco_makefs.sh`, `DIM=64g`), radice HAMMER2 da 64 GB,
  `/mnt/ada2p2/hammer2-prove/soak-h2.img` (sha di partenza bf4dd2ea...). VM h2uefi (UEFI nativo), 8 CPU, 12 GB.
- Host: FreeBSD main + nested (1600032) aggiornato il 02/12: prima corsa lunga di una VM HAMMER2 col vmm nuovo,
  nessun problema di bhyve. In parallelo sull'host: il build di Vigilantes sui CPU 14-15 (LLVM 22, ~8 ore).
- Carico: 3 giri di `make -j8 buildworld buildkernel`, `periodic daily` (160.clean-hammer2), `make cleanworld`;
  `hammer2 bulkfree /` ogni 15 minuti a carico pieno; due bulkfree finali.

## Il difetto trovato

Al primo tentativo (kernel #35), durante l'installazione delle librerie nella sysroot del build:
`panic: assertion "VOP_ISLOCKED(fvp) == 0" failed in hammer2_rename`. L'asserzione era del vendor e sbagliata:
VOP_ISLOCKED() e' diverso da 0 anche se il blocco e' di un altro thread. Prove da DDB e ragionamento nel commit
**6787803d5** (ASSERT_VOP_UNLOCKED / ASSERT_VOP_ELOCKED). Kernel #36. Dopo il panic la radice si e' rimontata
senza errori. Le prove di G0 (pjdfstest, fsx, stress2 24 h) non l'avevano trovato: serviva un carico lungo e
parallelo con rename di file appena scritti.

## Esito col kernel #36 (02/12 14:40 - 20:20)

| Previsione | Esito |
|---|---|
| P1 build, periodic, cleanworld rc 0 in ogni giro | **confermata** (3/3) |
| P2 giri 2 e 3 entro +-15% del giro 1 | **non applicabile come scritta**: il giro 1 (2335 s) non ha ricompilato clang, perche' ha riusato il compilatore di bootstrap del tentativo interrotto (0 righe di clang/Sema nel suo registro). I due giri completi: 8907 s e 8811 s (-1,1%): nessun degrado |
| P3 ogni bulkfree rc 0, free deferred non crescente | **confermata**: 27 bulkfree, tutti rc 0, ~35-45 s ciascuno a carico pieno; «free deferred 0» in tutti quelli rimasti nel dmesg (26) |
| P4 spazio dopo cleanworld e due bulkfree entro 2 GB dall'inizio | **confermata**: 8,07 GB all'inizio del giro 1 (avanzi del tentativo interrotto compresi), 3,66 GB alla fine (piu' basso: anche gli avanzi sono stati liberati) |
| P5 nessun panic, nessun errore hammer2, 0 LOR | **confermata** col #36 (sorveglianza della console per tutta la corsa; WITNESS attivo nella VM, debug.witness.watch 1, 0 LOR) |
| P6 fsck_hammer2 completo a VM spenta | **confermata**: rc 0 in 55 s, immagine come secondo disco della VM P6, non montata |

## Non fatto

- La seconda meta' della voce di §5.2: build di pacchetti sulla radice HAMMER2.
- Restano di §5.2: interop con DragonFly e metallo nudo sul disco dedicato (operazione distruttiva: da chiedere).
- Il difetto 6787803d5 va segnalato a monte (port di kusumi) insieme agli altri difetti del vendor gia' trovati.
