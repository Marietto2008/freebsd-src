# P4 — Loader (D6, D7, D8, D9), piano e previsioni (30/11/2026, scritto PRIMA)

Brief: D6 classe di dispositivo `hammer2:<disk>@<pfs>:`, D7 lettore in `stand/libsa/hammer2/`, D8
`vfs.root.mountfrom="hammer2:/dev/hammer2id/<fsid>@<pfs>"` dal loader, D9 scelta del PFS (`hammer2_be`, poi
`ROOT`, altrimenti prompt con l'elenco). Knob `LOADER_HAMMER2_SUPPORT` legato a `MK_HAMMER2`. G4: avvio UEFI
nativo da ESP + una partizione HAMMER2 con radice LZ4; `lsdev` mostra volume e PFS; un bit cambiato in un blocco
di dati del kernel fa rifiutare il file; suite del lettore e fuzzing puliti.

## Decisioni di progetto (mie, con il motivo)

1. **Lettore riscritto, non adattato.** DragonFly (`stand/lib/hammer2.c` @7ee46dd, sha256 ed09e5f2...) non
   decomprime, non verifica, cerca solo il PFS BOOT e usa un buffer globale condiviso dalla ricorsione. Tengo
   da DragonFly: `hammer2_dirhash()`, lo schema di ricerca per intervallo di chiavi su un blockset, la
   risoluzione dirent -> inum, readdir per chiave >= DIRHASH_VISIBLE. Il resto (I/O, cache, verifiche) e' nuovo.
2. **Ogni blocco letto passa da un'unica funzione `h2_block()`**: limiti del bref (radix 10..16, offset dentro
   il volume), lettura fisica, verifica del codice (NONE/DISABLED accettati; ISCSI32, XXHASH64, SHA192 come
   `hammer2_chain_testcheck()`; FREEMAP rifiutato fuori dalla freemap), poi decompressione solo per i DATA
   (LZ4 col decoder di `hammer2_lz4.c`, ZLIB con lo zlib di libsa). Codice sbagliato o decompressione fallita ->
   EIO, mai byte non verificati (il kernel invece azzera il blocco: il loader no).
3. **Cache piccola di blocchi gia' verificati e decompressi** (chiave: data_off + tipo), cosi' le ricerche
   ripetute negli indiretti non rileggono il disco. Nessun puntatore dentro un buffer condiviso sopravvive a
   un'altra lettura (difetto del lettore di DragonFly).
4. **Robustezza per il fuzzing:** profondita' di ricorsione limitata, numero di passi di ogni ricerca limitato,
   nomi e lunghezze controllati, `nvolumes > 1` rifiutato con messaggio chiaro, intestazione scelta come nel
   kernel (tutte e tre le CRC giuste, mirror_tid piu' alto).
5. **Un sorgente, tre costruzioni:** libsa (loader), host `TESTING` (strumento `h2read` per le suite: elenca e
   legge con sha256), host fuzzer (libFuzzer + ASan + UBSan, I/O da un'immagine in memoria con modifiche).
6. **Dispositivo come ZFS:** `archsw.arch_hammer2_probe` (loader.efi: partizioni dei dischi; userboot: dischi
   e partizioni), elenco dei volumi trovati, `dv_parsedev`/`dv_fmtdev`/`dv_print`, `dv_strategy` = ENOSYS.
   Il driver del filesystem rifiuta i dispositivi che non sono `DEVT_HAMMER2`.

## Passi e previsioni

- **S1 lettore + h2read sull'host.** Previsione: compila con -Wall senza avvisi; su `radice-h2-g3b.img`
  (partizione 1, offset dalla GPT) elenca i PFS LOCAL e ROOT e legge /boot/kernel/kernel con lo stesso sha256 che
  ha il file dentro la VM.
- **S2 immagine di riferimento** (in h2prova, file su ada2p2): 20 cartelle = {NONE, AUTOZERO, LZ4, ZLIB} x
  {NONE, DISABLED, ISCSI32, XXHASH64, SHA192} con `hammer2 setcomp/setcheck`, in ognuna lo stesso insieme
  (kernel, file casuali di varie misure, file sparsi, file da 0/1/512/513 byte, nomi lunghi, cartella con
  migliaia di voci, collegamenti simbolici relativi e assoluti, cartelle profonde). Il kernel scrive lo sha256
  di ogni file. Previsione: h2read legge tutti i file di tutte le 20 cartelle con sha uguale al kernel, 0
  differenze; i `methods` dei bref letti coprono tutte le 20 combinazioni (contati, non presunti).
- **S3 fuzzing** su un'immagine piccola con check NONE (per arrivare in profondita') e una con XXHASH64.
  Previsione: dopo N ore 0 crash, 0 hang, 0 errori ASan/UBSan; ogni input corrotto da' un errore o dati
  verificati.
- **S4 libsa + userboot** (`bhyveload -l <userboot.so nostro>`): `lsdev` mostra `hammer2:` con volume e PFS;
  currdev `hammer2:disk0p1@ROOT:`; il kernel parte con `vfs.root.mountfrom` dal ramo D8 (fstab senza riga /).
- **S5 loader.efi + UEFI** (bhyve con BHYVE_UEFI.fd): ESP FAT con loader.efi + partizione HAMMER2 con radice
  LZ4: avvio fino a ssh; `lsdev`; un bit cambiato in un blocco DATA di /boot/kernel/kernel -> il loader rifiuta
  il file (EIO, niente avvio di quel kernel); D9: `hammer2_be` in loader.env sceglie quel PFS, senza ne' quello
  ne' ROOT si ferma al prompt con l'elenco.
- **S6 costruzione senza ZFS** (WITHOUT_LOADER_ZFS): loader.efi e userboot si costruiscono e S4/S5 passano.

## Esiti

- **S1 (30/11 14:40) CONFERMATA.** h2read (stand/libsa/hammer2/hammer2.c con H2_HOST) su radice-h2-g3.img (partizione a 1 MiB):
  versione 2, fsid 8e21d940-..., PFS ROOT e LOCAL; /boot/kernel/kernel letto con sha256 61d163ae... = il file del tar.
  Walk di ROOT: 40845 file, 2451 cartelle, 1373 collegamenti, 0 errori (s1-walk-g3.txt; 7 min per decine di GB di
  zeri dei file sparsi da 3 GiB delle prove di G3, il kernel da 30 MB si legge in 0,1 s).
- **S2, primo confronto (15:00) FALSIFICATA, ma non per il lettore.** Elenco del kernel fatto subito dopo la scrittura
  contro h2read: 23 file diversi (s2-diff.txt), solo nelle cartelle con check none/disabled e comp none/lz4/zlib, mai
  autozero, mai con un check vero, 0 errori di lettura. Rimontato il volume: il KERNEL legge gli stessi sha di h2read.
  Blocco di /c-none-k-none/casuale-65536 (data_off 0x18640010, 64 KiB, nessun altro bref lo condivide): i primi 62464
  byte giusti, gli ultimi 3072 (da 0xf400) a ZERO sul disco. => DIFETTO DEL KERNEL (scrittura): con check none/disabled
  (riscrittura sul posto ammessa) la coda di un blocco scritto con piu' write() non arriva al disco; la cache aveva i
  dati giusti. G0 non l'ha visto: tutte le prove usavano il check di default (xxhash64). Da indagare a parte (D-K1).
- **S2 (15:20) CONFERMATA** con l'oracolo giusto (il kernel che rilegge dal disco, mount -o ro dopo umount): 61420 voci,
  0 differenze (s2-diff-rimontato.txt). Blocchi verificati e decodificati (methods, s2-rif-h2read.txt): DATA con
  comp none/lz4/zlib x check none/disabled/crc32/xxhash64/sha192 (15 combinazioni sul disco: autozero il kernel lo
  scrive come none); inode e indiretti con tutti i check; 40 dirent con nome lungo verificati.
- **D-K1 (difetto del kernel, 30/11 15:00-16:00), corretto in due commit:** 6a7a41691 (un file con check NONE non adotta
  blocchi deduplicati: dopo il ricaricamento del chain la riscrittura sul posto scriveva nel blocco dell'altro file) e
  e5c019647 (una richiesta di dedup su un chain gia' MODIFIED veniva ignorata e il chiamante non scriveva: dati vecchi,
  silenziosi con check DISABLED). Riproduttori: banco/p4/prova_dk1_conta.sh (#26: lz4/zlib+none 10/10 sbagliati;
  #32: 0/10 ovunque) e prova_dk1b.sh (#31: lz4/zlib+disabled sbagliati; #32: nessuno). Prova grande col #32 (rif-h2-p4c):
  elenco subito, dopo il rimontaggio e di h2read uguali, 61420 voci, 0 differenze. Tracce DTrace: dk1-traccia-1.txt,
  dk1b-traccia.txt. fsx di non regressione (none / lz4+disabled / lz4+xxhash64, 20 min ciascuno): in corso.
- **S4 (16:00-16:25) CONFERMATA con stand/userboot/test** (userboot.so del progetto su immagine in sola lettura, pilota
  banco/p4/pilota_loader.py): su radice-h2-g3b.img lsdev mostra «hammer2 devices: disk0p1: HAMMER2 version 2, fsid
  cfb5b10f-..., header 3» e hammer2:disk0p1@ROOT: / @LOCAL:; currdev hammer2:disk0p1@ROOT:; letti loader.conf,
  device.hints, kernel da 30 MB caricato (segmenti ELF, 230 moduli elencati). D9: hammer2_be=LOCAL -> currdev @LOCAL;
  hammer2_be=NONESISTE -> «no such PFS» e ROOT; volume senza ROOT (fz-none.img) -> «no PFS to boot ... PFSes: ALTRO DATA
  LOCAL», prompt, autoboot_delay=NO. Tipo GPT HAMMER2 aggiunto a stand/common/part.c (lsdev: «disk0p1: HAMMER2»).
  D8 (vfs.root.mountfrom dal currdev) si vede solo avviando un kernel: in S5.
- **S3 in corso (16:00):** fuzz_h2 (libFuzzer + ASan + UBSan), 3+3 processi per 4 ore su fz-none.img (check none) e
  fz-xx.img (xxhash64), semi = una modifica dentro ognuno dei ~1000 blocchi letti; a 140000 esecuzioni per processo:
  0 artefatti.
- **PREVISIONE S5 (scritta prima, 17:05):** p4-uefi.img (GPT: p1 ESP con il loader.efi del progetto, p2 HAMMER2 ROOT
  lz4+xxhash64, kernel #32, fstab senza "/", loader.conf senza vfs.root.mountfrom; fsid 29f70afc-ecdf-11f1-9490-589cfc001801)
  con g4.sh (EDK2 di bhyve, niente bhyveload): il loader stampa «Setting currdev to hammer2:disk0p2@ROOT:», carica il kernel
  dalla radice HAMMER2; il kernel stampa «Trying to mount root from hammer2:/dev/hammer2id/29f70afc-...@ROOT» e arriva a
  ssh; mount -p mostra quel nome. lsdev al prompt del loader mostra volume e PFS.
- **S5 (17:00-17:40) CONFERMATA, avvio UEFI nativo** (g4.sh: EDK2 BHYVE_UEFI_CODE.fd, niente bhyveload), disco p4-uefi.img
  (p1 ESP col loader.efi del progetto, p2 HAMMER2 ROOT lz4:default + xxhash64, kernel #32, fstab senza "/"):
  «Setting currdev to hammer2:disk0p2@ROOT:», menu Lua e kernel dalla radice HAMMER2, «Trying to mount root from
  hammer2:/dev/hammer2id/29f70afc-ecdf-11f1-9490-589cfc001801@ROOT», ssh: machdep.bootmethod=UEFI, mount -p
  «/dev/hammer2id/29f70afc-...@ROOT / hammer2 rw», kenv vfs.root.mountfrom dal loader (D8), currdev hammer2:disk0p2@ROOT:.
  D9 con F15: loader.env sull'ESP letto («Reading loader env vars from /efi/freebsd/loader.env»). ⚠ il formato e'
  «hammer2_be=LOCAL»: loader.env passa da boot_parse_cmdline(), che NON toglie le virgolette (con hammer2_be="LOCAL" il
  loader cerca il PFS «"LOCAL"», avvisa e ripiega su ROOT): da tenere presente in P5 (la brief fa scrivere a hammer2be la
  forma con le virgolette). hammer2_be=LOCAL (PFS senza /boot): prima della correzione il loader tornava al firmware
  (PXE); corretto: «has no loader files (/boot)», «no bootable PFS», prompt; lsdev al prompt UEFI: «disk0p2: HAMMER2» e
  «hammer2 devices: disk0p2: HAMMER2 version 2, fsid 29f70afc-..., header 1 / hammer2:disk0p2@ROOT: / @LOCAL:»; avvio
  a mano (set currdev=hammer2:disk0p2@ROOT:, boot) -> stesso «Trying to mount root from hammer2:/dev/hammer2id/...».
  Bit cambiato (G4): blocco LZ4 del kernel (data_off 0x1dc4000a, chiave 0x19a0000, 1 KiB fisico), bit 0x10 a meta':
  h2read EIO alla chiave; avvio UEFI: «hammer2: read error (check code or media) at offset 25165824», «elf64_loadimage:
  read failed», «can't load 'kernel'», nessun kernel avviato. Byte ripristinato, sha del kernel di nuovo 18958402...
  (= build #32). Stessa prova su un blocco non compresso (chiave 0x630000): EIO alla chiave, ripristinato.
- **S6 (17:10) CONFERMATA, senza ZFS:** stand costruito con WITHOUT_LOADER_ZFS (banco/src-nozfs.conf): loader.efi 571 KB
  (722 con ZFS), nessun codice zfs (restano le stringhe «zfs:» di getrootmount e «FreeBSD ZFS» della tabella dei tipi);
  userboot senza ZFS su p4-uefi.img: lsdev con i PFS, currdev hammer2:disk0p2@ROOT:, kernel caricato; avvio UEFI col
  loader.efi senza ZFS (RETE=no): currdev hammer2:disk0p2@ROOT:, «Trying to mount root from hammer2:/dev/hammer2id/...»,
  «Starting cron». Poi stand ricostruito con ZFS e quel loader rimesso nell'ESP (sha 1b9f3612...).
- **S3, primo giro (16:15-18:50): FALSIFICATA, difetto del lettore.** Campagne none/xx (binario v1): ~950000
  esecuzioni per processo, 0 artefatti. Campagna sull'immagine senza codici (fz-nock.img, banco/p4/togli_controlli.py:
  inode e indiretti con check NONE, altrimenti ogni modifica ai meta-dati viene respinta prima del parser): 3 TIMEOUT in
  5 minuti (16:18-16:20; la campagna si e' fermata li'). Stack (lldb): h2_dir_lookup -> h2_lookup sempre con la stessa
  chiave: le scansioni ripartivano da bref.key + 1 e una foglia corrotta con keybits > 0 che comincia prima della chiave
  cercata non faceva avanzare. Corretto in 356d1638d (si riparte dopo la fine dell'intervallo della foglia, h2_next()):
  i 3 artefatti finiscono in < 1 s; S2 rifatta col lettore nuovo: 0 differenze su 61420. Copertura del corpus prima
  della correzione: 72% delle righe di hammer2.c; h2_lz4 mai eseguita (i blocchi LZ4 erano oltre gli 80 KB letti per
  file: ora 1 MiB). Riavviate le tre campagne col binario v3 per 4 ore (log3-*, artefatti3-*), 18:55.
  loader.efi finale nell'ESP (sha b072010e...): avvio UEFI fino a «Starting cron».
- **D-K1 ciclo dei crash col #32 (17:23-19:27, radice di G1, registri/crash-g1-k32-20261130): PULITO.** 100/100 giri
  (8601-8700), 207465 marcatori verificati, 0 persi/rotti, nessuno STOP; console dal primo avvio del #32: 244 passate
  bulkfree, tutte «free deferred 0», 0 errori di freemap, 0 panic.
- **S3, campagne v3 (18:55-23:00):** xx e nock (fz-nock = meta-dati senza codice): 4 ore, ~3,7-3,8 M esecuzioni per
  campagna (3 processi), 0 artefatti, copertura libFuzzer 238 / 354. none: 3 segnalazioni UBSan alle 20:31-20:35 (poi
  ferma), tutte in sys/fs/hammer2/hammer2_lz4.c:508 «ref -= dec64» con dec64table (size_t)-1 per l'offset 3:
  sottrazione che fa girare il puntatore, comportamento indefinito anche con dati validi (il vecchio trucco di LZ4,
  corretto a monte con tabelle con segno). Corretto in e53c77e33 (intptr_t); artefatti puliti in 12 ms; S2 rifatta: 0
  differenze su 61420; kernel e stand compilano. Campagna none ripartita col binario v4 per 4 ore (log4-none, 23:15).
- **S3 finale (01/12 03:15): CONFERMATA.** none col binario v4: ~4,7 M esecuzioni in 4 ore, 0 artefatti. Copertura dei
  corpus finali (none+xx+nock) sul codice finale: hammer2.c 86% righe / 84% rami. Rifiuto di nvolumes 2 provato a parte
  (fz-multivol.img): «2 volumes; the loader reads single-volume HAMMER2 only».
- **01/12 ★★ G4 SUPERATO (decisione utente).** Prossimo: P5 (D12, boot environment) -> G5.
