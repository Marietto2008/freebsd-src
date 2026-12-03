# P0 — Verifica di F2: il modulo vendor su 16-CURRENT

**Data:** 21/11/2026. **Esecutore:** Claude (sessione dell'host).

## Cosa si verificava

F2 della brief: compilando kusumi/freebsd_hammer2 v1.2.13 (3df307f) contro FreeBSD main (`__FreeBSD_version`
1600031) l'unico errore e' `VREF(dvp)` in `hammer2_vnops.c:1344`. La brief l'aveva controllato solo con
`clang -fsyntax-only`.

## Sorgenti

| | commit | |
|---|---|---|
| FreeBSD main | `5ddfe1e2e9ee23fc131080147039cf101d9203a6` | 18/11/2026, `__FreeBSD_version` 1600031 |
| kusumi/freebsd_hammer2 | `3df307f7db9d5106b857afeb877613fd12a19101` | v1.2.13, 22/08/2025 |

Il codice vendor dichiara come requisito FreeBSD 14.x (README); le sue soglie di versione arrivano a 1400077.

## Prove e risultati

1. **Costruzione del modulo fuori albero** su una copia del codice vendor, con `make SYSDIR=<albero main>/sys`
   (compilatore e strumenti dell'host, FreeBSD 16.0-CURRENT del 14/10/2026). Registro: `registri/f2-build-kmod.log`.
   - Con `make -k`, che non si ferma al primo errore: **un solo errore**, `hammer2_vnops.c:1344:3: error: call to
     undeclared function 'VREF'`. Gli altri 17 file oggetto (incluso `xxhash/xxhash.c` e `icrc32.c`) compilano.
     Registro: `registri/f2-build-kmod-k.log`.
2. **Con `vref(dvp)` al posto di `VREF(dvp)`** (in main `VREF` non esiste piu'; `vref(struct vnode *)` e'
   dichiarata in `sys/sys/vnode.h:1124`): compilazione e link di `hammer2.ko` senza errori ne' avvisi, 298944 byte.
   Registro: `registri/f2-build-kmod-vref.log`.

## Esito

**F2 confermato**, e un passo oltre la brief: con la sola correzione `vref()` il modulo compila e si collega.

## Non ancora verificato

- Caricamento (`kldload`) e risoluzione dei simboli contro un kernel 16-CURRENT: serve un kernel costruito da
  questo albero, avviato in bhyve. Non si carica sull'host (kernel diverso, e il banco di prova e' bhyve).
- Comportamento a tempo d'esecuzione (V1): e' il compito di G0.
