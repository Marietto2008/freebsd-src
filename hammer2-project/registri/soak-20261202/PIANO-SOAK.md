# Soak (§5.2 della brief), piano e previsioni (02/12/2026)

Richiesta dell'utente (02/12): «continuare quello che rimane da fare con HAMMER2». Dopo P6 restano le voci di
validazione di §5.2: soak, interop con DragonFly, metallo nudo. Si parte dal soak: non distrugge nulla fuori da
un'immagine e gira tutto nella VM.

## Banco

- Host aggiornato il 02/12 a main + nested (1600032): questa e' anche la prima corsa lunga di una VM HAMMER2 col
  vmm nuovo.
- Disco: fatto SOLO con makefs + mkimg (`banco/p6/disco_makefs.sh`, ora con `DIM=` = `makefs -s`), world e kernel
  HAMMER2 dell'albero `src` (bf1252669, kernel #35), radice 64 GB; copiato in
  `/mnt/ada2p2/hammer2-prove/soak-h2.img` (disco veloce, scelta dell'utente; spazio liberato dall'utente togliendo
  le immagini di G0).
- VM h2uefi (`banco/g4.sh`, UEFI nativo, nmdm26, VNC localhost:26), CPU=8, MEM=12G.
- /usr/src della VM: l'albero `src` senza .git (tar via ssh).

## Carico (`banco/soak/soak.sh`, nella VM, con daemon)

3 giri di: `make -j8 buildworld buildkernel KERNCONF=GENERIC`, `periodic daily` (con `160.clean-hammer2`, che
fa `hammer2 cleanup`), `make cleanworld` (cancella l'obj: e' il carico che rende vero il bulkfree). Intanto
`hammer2 bulkfree /` ogni 15 minuti, a carico pieno. Alla fine due bulkfree. Diario in /var/log/soak.
I pacchetti (la seconda meta' della voce di §5.2) vengono dopo, se questo passa.

## Previsioni (scritte prima di avviare)

- P1 ogni giro: build rc 0, periodic rc 0, cleanworld rc 0.
- P2 tempi dei giri 2 e 3 entro +-15% del giro 1 (niente degrado con l'invecchiamento del volume).
- P3 ogni bulkfree rc 0, anche sotto carico; nessun «free deferred» che cresca da un giro all'altro.
- P4 dopo cleanworld e due bulkfree lo spazio usato torna entro 2 GB dal valore prima del giro 1.
- P5 nessun panic, nessun errore hammer2 nel dmesg, 0 LOR nuovi.
- P6 a VM spenta, `fsck_hammer2` completo dell'immagine (come secondo disco di un'altra VM) pulito.

## Esito parziale: primo panic (02/12 ~14:20, segnalato dall'utente dalla VNC)

- Kernel #35, giro 1 (installazione delle librerie nella sysroot): `panic: assertion "VOP_ISLOCKED(fvp) == 0" failed
  in hammer2_rename (hammer2_vnops.c:1976)`, syscall rename di llvm-objcopy (strip lanciato da install -s).
  Estratto DDB (bt, show lockedvnods, trace dell'altro thread): `panic-1-rename-console.txt`.
- Causa: asserzione del VENDOR sbagliata. VOP_ISLOCKED() e' diverso da 0 anche se il blocco e' di un ALTRO thread;
  il thread in panic teneva solo tdvp (tmp/usr/lib) e tvp; kern_renameat cerca fvp senza LOCKLEAF. Quale thread
  tenesse fvp non e' registrato (alla fermata delle CPU l'unico vnode bloccato da altri era install(1) di bootstrap,
  in execve da un sh; fvp, file appena scritto, poteva essere del syncer).
- Correzione 6787803d5: ASSERT_VOP_UNLOCKED / ASSERT_VOP_ELOCKED (solo i blocchi del chiamante). Kernel #36.
- Il volume dopo il panic: riavvio col #35, radice montata senza errori.
- Soak RIPARTITO DA CAPO alle 14:40 col #36 (diario con la riga RIAVVIO). Il build-1.log del primo tentativo e'
  stato sovrascritto; i 4 bulkfree del primo tentativo erano tutti rc 0.
- Da fare alla fine: fsck_hammer2 completo dell'immagine (P6) e rapporto, con questo incidente.

## Seconda meta': pacchetti dai port sulla radice HAMMER2 (03/12, richiesta dell'utente)

- Stessa radice del soak (soak-h2.img, kernel #36, VM h2uefi 8 CPU 12 GB). Albero dei port: il clone fissato di
  Vigilantes (freebsd-ports f8c5246e242d) senza .git, in /usr/ports della VM; sorgenti scaricati dalla VM.
- Carico (`banco/soak/pacchetti.sh`): per ciascuno di ports-mgmt/pkg, shells/bash, sysutils/tmux, editors/vim,
  devel/git, www/nginx, devel/cmake-core: `make package-recursive` (BATCH, 8 job), poi `make clean-depends clean`
  (cancella le cartelle di lavoro: e' il carico che da' senso al bulkfree); bulkfree / ogni 15 minuti; alla fine due
  bulkfree.
- Previsioni: Q1 ogni port rc 0; Q2 ogni bulkfree rc 0, free deferred 0; Q3 dopo l'ultimo clean e due bulkfree lo spazio
  usato torna entro 2 GB da quello di partenza piu' i pacchetti prodotti e installati; Q4 nessun panic, nessun errore
  hammer2, 0 LOR (WITNESS attivo); Q5 fsck_hammer2 completo pulito a VM spenta.
