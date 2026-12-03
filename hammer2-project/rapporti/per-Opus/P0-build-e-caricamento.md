# P0 — Build con `options HAMMER2` e caricamento del modulo

**Data:** 22/11/2026. **Esecutore:** Claude (sessione dell'host). **Architettura:** solo amd64 (decisione
dell'utente: la parte arm64 della brief e' fuori dal perimetro).

## Ramo `hammer2-root` (sopra main 5ddfe1e, `__FreeBSD_version` 1600031)

| commit | tipo | contenuto |
|---|---|---|
| `6bc6e1378` | vendor | import pristine di kusumi/freebsd_hammer2 v1.2.13 (3df307f); albero identico all'upstream (`30038ab9`) |
| `c306e0dae` | merge | nella disposizione dell'albero: `sys/fs/hammer2`, `sys/libkern/icrc32.c`, `sbin/*` |
| `39a0cd723` | integrazione | `VREF()` -> `vref()` (F2) |
| `de7ce393c` | integrazione | collegamento alla build: opzione `HAMMER2`, `sys/conf/files`, zlib, modulo, `MK_HAMMER2` (si' solo su amd64), `sbin` |
| `c4d4c3082` | **correzione vendor** | `MAXPHYS` -> `maxphys`: nel kernel `MAXPHYS` non esiste; l'errore compare solo con INVARIANTS |
| `ddbac90a6` | integrazione | `MK_HAMMER2` anche in `sys/conf/kern.opts.mk` (i moduli leggono quello) |
| `f91bc89c1` | integrazione | simboli duplicati nel kernel: `xxhash.o` (nome uguale a quello di zstd) -> `hammer2_xxhash.c`; `crc32_tab` di `icrc32.c` solo fuori dal kernel |

## Prove e risultati

1. **buildworld** (src.conf e make.conf del progetto, oggetti in `obj/` del progetto): **riuscito**. I quattro
   strumenti (`hammer2`, `newfs_hammer2`, `fsck_hammer2`, `mount_hammer2`) compilano con le regole del world.
2. **buildkernel HAMMER2** (GENERIC del main con `std.debug`: INVARIANTS, WITNESS; piu' `options HAMMER2`):
   **riuscito** dopo le tre correzioni sopra, 0 avvisi; 323 simboli `hammer2_` nel kernel; `hammer2.ko` costruito.
3. **buildkernel GENERIC** dello stesso albero: **riuscito**.
4. **VM bhyve** (bhyveload + bhyve diretti), immagine UFS dal world del progetto, secondo disco grezzo da 16 GB.
   Con il kernel HAMMER2:
   - `lsvfs` elenca `hammer2`; nessun modulo caricato (e' nel kernel);
   - `newfs_hammer2 /dev/vtbd1`: PFS `LOCAL` e `DATA`;
   - `mount_hammer2 /dev/vtbd1@DATA`, scrittura di 64 MiB casuali e di `/usr/share/man`, `umount`;
   - `fsck_hammer2`: codice d'uscita 0, nessun errore;
   - rimontaggio: sha256 dei 64 MiB e albero `man` **identici**.
5. **Modulo** (riavvio una tantum su `kernel.generic` con `nextboot -k`):
   - prima del `kldload`, `hammer2` non c'e' in `lsvfs`;
   - `kldload hammer2`: OK; `lsvfs` lo elenca;
   - il volume creato col kernel HAMMER2 si monta: sha256 e albero `man` **identici**;
   - `umount` e `kldunload`: OK.

## Esito

Accettazione di P0 su amd64: **build con `options HAMMER2` riuscita, il modulo si carica e funziona**. Manca la
terza condizione, **G0** (matrice di prove sul codice vendor), che e' il passo successivo.

## Note

- Durante il primo buildworld la cartella del progetto stava per errore sul disco radice dell'host e l'ha
  riempito: progetto spostato in `/mnt/linuxulator2/vm/hammer2` (ZFS); gli script hanno una guardia.
- `bhyveload -e kernel=...` non sceglie il kernel (`/boot/defaults/loader.conf` lo rimette): si usa `nextboot`.
- sshd di FreeBSD ha `PermitRootLogin no`: l'immagine di prova lo apre solo alle chiavi.
