# P6 (b) — `makefs -t hammer2`: progetto (01/12/2026, prima di scrivere codice)

## Cosa chiede la brief

`makefs -t hammer2` costruito dai sorgenti di `sys/fs/hammer2` nell'albero attraverso uno strato di compatibilita' in
userland, senza tenere una seconda copia del codice del kernel come fa DragonFly (F19).

## Cosa fa DragonFly (7ee46dd, letto)

`usr.sbin/makefs/hammer2/`: copia quasi intera del modulo (chain, flush, freemap, inode, io, ondisk, strategy, xops,
vfsops, vnops, ioctl, bulkfree, admin, cluster: ~950 KB) modificata, piu' `hammer2_compat.h` (17 KB) e
`hammer2_buf.c` (5 KB); `makefs/hammer2.c` (61 KB) crea l'immagine e la riempie chiamando le operazioni vnode
(mkdir, create, write, symlink, setattr) su vnode finti. Lo schema e' giusto; la copia e' cio' che la brief vieta.

## Fatti misurati sul nostro port

- Il modulo usa **178 simboli** del kernel (nm -u hammer2.ko): VFS/vnode ~60, buffer cache ~20 (getblk, breadn_flags,
  bdwrite, bawrite, bqrelse, brelse, cluster_read/write, vfs_bio_*), GEOM ~10 (g_vfs_open, g_io_request, ...), lock
  (lockmgr, mtx, sx, rw), sleep/wakeup, uma, malloc, taskqueue, sysctl/moduli, zlib, SHA256 (libmd), uuid.
- **Le XOP sono sincrone** (`hammer2_xop_start()` chiama il backend nel thread del chiamante); l'unico thread e' la
  taskqueue `h2bdq` delle scritture differite. => lo strato userland puo' essere a THREAD SINGOLO.
- `hammer2_os.h` (552 righe) gia' isola lock, mutex, attese e stampa.
- `mkimg` non conosce il tipo GPT HAMMER2.

## Proposta

1. **Una libreria userland dai sorgenti del kernel, NON modificati** (modello libzpool di ZFS): i `.c` di
   `sys/fs/hammer2` compilati cosi' come sono, con `-D_KERNEL` NO e una cartella di intestazioni «ombra»
   (`usr.sbin/makefs/hammer2/include/`: `sys/buf.h`, `sys/bio.h`, `sys/vnode.h`, `sys/mount.h`, `sys/lock.h`,
   `sys/lockmgr.h`, `sys/mutex.h`, `sys/sx.h`, `sys/rwlock.h`, `sys/taskqueue.h`, `sys/sysctl.h`, `sys/priv.h`,
   `sys/proc.h`, `sys/namei.h`, `geom/geom.h`, `vm/uma.h`, `vm/vm.h`, ...) messa davanti a quelle di sistema, con
   SOLO le strutture e i campi che hammer2 usa davvero.
2. **Implementazioni a thread singolo** (`makefs/hammer2/kern_compat.c`, `vfs_compat.c`, `buf_compat.c`):
   - lock: contatori con controllo di coerenza (un'attesa che non puo' finire in un solo thread = panic chiaro, non
     un blocco); sleep/wakeup idem; taskqueue `h2bdq` eseguita subito;
   - GEOM: `g_vfs_open`/`g_io_request` su un descrittore dell'immagine (pread/pwrite);
   - buffer cache: buffer in memoria indicizzati per (vnode, blocco), con le semantiche che hammer2 usa
     (B_DELWRI, bdwrite/bawrite/bwrite, bqrelse, gbincore per la ricerca dei dati non ancora scritti);
   - vnode e mount finti: `getnewvnode`, `vfs_hash_*`, `vget`/`vput`/`vref`/`vrele`, `insmntque`, il vettore
     `hammer2_vnodeops` chiamato direttamente;
   - sysctl/moduli/privilegi: vuoti; zlib e SHA256 dalle librerie di sistema.
3. **Il backend `makefs/hammer2.c`**: crea il volume (il codice di `newfs_hammer2`, condiviso come file sorgente, non
   copiato), lo monta con `hammer2_vfs_mount` su un mount finto, percorre l'albero (o il manifesto mtree) creando
   cartelle, file, collegamenti, nodi con le operazioni vnode, imposta proprietari/permessi/tempi, smonta (flush).
   Opzioni: `-o label=ROOT` (default ROOT, come vuole la brief per le radici), `-o comp=lz4|zlib|none|autozero`,
   `-o check=xxhash64|...`, dimensione da `-s`.
4. **`mkimg`: alias `hammer2`** (tipo GPT dragonfly-hammer2), per un'immagine disco avviabile in un solo passo:
   `makefs -t hammer2 root.img DESTDIR` + `makefs -t msdos esp.img` + `mkimg -s gpt -p efi:=esp.img
   -p hammer2:=root.img -o disco.img`.

## Come lo provo (previsioni da scrivere prima di ogni passo)

- L'immagine di `makefs` letta dal kernel (montata in h2prova) e da `h2read`: ogni file con lo sha256 dell'originale,
  proprietari/permessi/tempi/collegamenti uguali (stesso confronto di S2 di P4), `fsck_hammer2 -f` pulito.
- Le 20 combinazioni comp x check come opzioni di `makefs`.
- Il disco di `mkimg` (DESTDIR del world + ESP) si avvia in UEFI nella VM fino al login, e `hammer2be` funziona.
- Sotto ASan/UBSan per tutto il percorso (e' codice del kernel che gira in un ambiente nuovo).

## Stima e rischi

- Intestazioni ombra 1500-2500 righe, implementazioni 1500-2500, backend ~1000. Ordine di grandezza: **piu' giorni**
  di lavoro, il blocco piu' grosso del progetto dopo G0.
- Rischio principale: la buffer cache. hammer2 dipende da sue semantiche sottili (scritture differite, `gbincore`,
  cluster_read/write; la lezione di SEEK_DATA in G3). Lo strato deve riprodurle, non approssimarle: per questo le
  prove confrontano byte per byte col kernel.
- Rischio secondo: intestazioni ombra che divergono da quelle vere del kernel (campi letti da hammer2 che non esistono
  nell'ombra -> errore di compilazione, va bene; campi con significato diverso -> da evitare usando gli stessi nomi e
  tipi). Il modulo vero continua a compilarsi solo con le intestazioni vere.
- I sorgenti di `sys/fs/hammer2` restano intatti; se servisse toccarli (per esempio un `static` da esportare) lo
  chiedo prima.

## Aggiornamento (01/12, prima prova)

Le strutture vere del kernel sono gia' visibili in userland: `struct buf` (sys/buf.h, fuori da _KERNEL), `struct vnode`
con `_KVM_VNODE` (come libkvm), `struct mount` con `_WANT_MOUNT`, `struct ucred` con `_WANT_UCRED`. Quindi niente
intestazioni ombra con strutture ridefinite: si compila con quelle macro e un'intestazione forzata (-include) che
aggiunge SOLO le dichiarazioni di funzioni e le macro che il kernel tiene dietro _KERNEL (getblk, VOP_*, curthread,
...). Il rischio «strutture divergenti» sparisce: sono le stesse.
- Misura (01/12): tutti i .c del modulo compilati in userland con _KVM_VNODE/_WANT_MOUNT/_WANT_UCRED: 507 errori, ~40
  identificatori distinti (M_HAMMER2, SX_RECURSE/SX_DUPOK, LK_*, curthread, ticks/hz, flag di namei e di inode,
  maxphys/nbuf/desiredvnodes, default_vnodeops/fifo_specops) e 3 strutture solo-kernel (struct vop_vector e struct
  vfsops da vnode_if.h generato e sys/mount.h, struct uio). Le funzioni (178 simboli) emergeranno al collegamento.
  vnode_if.h / vnode_if_typedef.h si generano da sys/kern/vnode_if.src con sys/tools/vnode_if.awk come nel kernel.

## Tappa 1 (01/12 ~14:00): i 17 .c di sys/fs/hammer2 compilano in userland, NON modificati, 0 errori

Strato: usr.sbin/makefs/hammer2/h2u_kern.h (a mano: malloc/free/strdup kernel o libc scelti dal numero di argomenti,
malloc_type vera di sys/malloc.h, curthread/ticks/hz, sysctl/moduli/VFS_SET vuoti, bwrite dichiarata) +
h2u_genconsts.sh, che GENERA dalle intestazioni del kernel: h2u_consts.h (73 #define, struct uio/bio/vfsops con i
typedef vfs_*_t, il ramo «#ifndef KDTRACE_HOOKS» di sys/sdt.h) e h2u_decls.h (prototipi ed extern copiati dalle
dichiarazioni vere: getblk, breadn_flags, cluster_*, vfs_bio_*, hashinit, vop_panic, ...); vnode_if.h /
vnode_if_typedef.h / vnode_if_newproto.h generati con sys/tools/vnode_if.awk come nel kernel; sys/taskqueue.h = quella
vera senza il #error per l'userland. Opzioni: -DINVARIANTS -D_KVM_VNODE -D_WANT_MOUNT -D_WANT_UCRED.
Prova: banco/p6/makefs_compila.sh. Errori lungo la strada: 507 -> 243 -> 59 -> 16 -> 0.
Prossima tappa: collegare (le funzioni del kernel che hammer2 chiama, implementate a thread singolo).

## Tappa 2 (01/12): collegato ed eseguito; vfs_init/vfs_uninit di hammer2 girano in userland

- Previsione: 0 dichiarazioni implicite dopo aver dichiarato le ~80 funzioni/macro usate senza prototipo; il
  collegamento chiede ~170 simboli; `vfs_init` crea le 4 zone e `vfs_uninit` le distrugge senza oggetti rimasti.
- Fatto: con `-Werror=implicit-function-declaration` 0 errori e 0 avvisi su 17 sorgenti + `vnode_if.c` generato
  (prima c'erano 98+ avvisi `-Wvisibility`/tipi incompatibili, tutti corretti: struct dichiarate nel prototipo,
  `-Wno-pointer-sign` come kern.mk). Prototipi, macro (bread, vn_lock, cache_enter, VN_IS_DOOMED, MNT_ILOCK, KNOTE...),
  inline (VFS_VGET, vn_set_state, dirent_terminate, VFS_KNOTE_LOCKED) e intervalli interi (VNASSERT di kassert.h,
  ASSERT_VOP_* e ganci pre/post di vnode.h, INOTIFY) COPIATI dalle intestazioni del kernel da h2u_genconsts.sh.
  A mano solo l'interfaccia dei lock (sx/mtx/rw/lockmgr come funzioni), sleep/pause, NDINIT, SIGPENDING=0.
- Trovato e corretto: col VFS_SET vuoto il compilatore ELIMINAVA hammer2_vfsops (statica) e con lei mount/init/
  tutte le vfsops (15 simboli locali al posto dei veri). Ora VFS_SET pubblica `h2u_vfsops_<nome>`; i vop_vector
  vanno in un linker set e h2u li registra con vfs_vector_op_register() di vnode_if.c, come le SYSINIT.
- Strato: h2u_kern.c (malloc, uma, lock a thread singolo con controlli da WITNESS: un'attesa che solo un altro
  thread potrebbe finire = panic col nome del lock; tsleep con timeout fa avanzare `ticks`; uiomove, uuidgen(2),
  hashinit come subr_hash.c, taskqueue: h2bdq riceve lavoro solo con TDP_BUFNEED, cioe' mai in makefs),
  h2u_vfs.c (vop_panic, default_vnodeops/fifo_specops provvisori, cache_vop_vector_register come vfs_cache.c),
  h2u_buf.c (g_vfs_bufops). newfs_hammer2 compilato dai suoi sorgenti con 3 nomi rinominati (-D).
- h2u_genstubs.sh: stub che abortiscono col nome per i 130 simboli non ancora scritti (esclude cio' che libc/libz/
  libmd definiscono, letto con nm -D). Primo stub incontrato: cache_vop_vector_register -> scritto.
- Esito: banco/p6/h2u_prova (602 KB): `vfs_init: 0, zone: 4 puntatori` / `vfs_uninit: 0, zone: 0x0 x4`.
  git status: solo usr.sbin/makefs/hammer2/ nuova, sys/fs/hammer2 NON toccato.
- Prossima tappa (3): volume vuoto con mkfs_hammer2 su un file, poi hammer2_vfs_mount sul mount finto: buffer
  cache, GEOM sul descrittore, vnode/getnewvnode/vfs_hash, namei del percorso dell'immagine, default_vnodeops vere.

## Tappa 3 (01/12): previsioni, scritte prima del codice

Obiettivo: file immagine -> mkfs_hammer2 (codice di newfs_hammer2) -> hammer2_vfs_mount su un mount di h2u ->
VFS_STATFS, VFS_ROOT, VOP_GETATTR della radice -> VFS_SYNC -> VFS_UNMOUNT; poi l'immagine letta dal kernel vero.
Da scrivere: cache dei buffer (getblk/bread/bwrite/bdwrite/bawrite/brelse/bqrelse/bufdone, liste clean/dirty
del bufobj come nel kernel perche' hammer2 legge bo_dirty.bv_hd), GEOM sul descrittore (g_vfs_open, strategy con
pread/pwrite, g_io_request/biowait per BIO_WRITE e BIO_FLUSH), vnode (getnewvnode, insmntque, vref/vrele/vput/vget,
VOP_INACTIVE all'ultimo rilascio, vflush/vgone con VOP_RECLAIM), vfs_hash, namei del solo percorso dell'immagine
(un vnode VCHR con v_rdev), default_vnodeops vere (vop_stdlock/unlock/islocked, access, pathconf, fsync), mount
come vfs_mount_alloc (opzioni "from"/"fspath" in una vfsoptlist).
Previsioni:
- P3a: i primi stub raggiunti saranno, in ordine, vfs_filteropt/vfs_getopt, namei, vn_isdisk_error, g_vfs_open,
  breadn_flags (lettura delle 4 testate del volume, hammer2_ondisk.c:532).
- P3b: mount, root e unmount di un volume vuoto senza panic; statfs riporta la dimensione del file meno le zone
  riservate; nessun buffer sporco ne' vnode rimasti dopo l'unmount (vflush), zone uma vuote a vfs_uninit.
- P3c: l'immagine dopo l'unmount, attaccata con mdconfig nella VM h2prova e montata dal kernel vero: mount OK,
  `fsck_hammer2 -f` (mio) esce 0, la radice ha la stessa testata/fsid che riporta h2u.
- P3d: diff byte per byte NON atteso uguale a newfs_hammer2+mount kernel (uuid, tempi): si confronta per struttura
  (hammer2 show/info), non per byte.

## Tappa 3 (01/12): esito

- **Correzione alla tappa 2:** in userland `KASSERT` di sys/kassert.h e' VUOTA (vale solo con _KERNEL): nelle tappe
  1-2 TUTTE le asserzioni di hammer2 (KASSERT/KKASSERT) erano spente, anche nella prova di vfs_init. Ora il ramo
  «_KERNEL && INVARIANTS» e' copiato da h2u_genconsts.sh e sys/kassert.h e' incluso prima (la sua seconda
  inclusione non puo' rimettere quella vuota); controllo: kassert_panic ora referenziato da hammer2_chain.o.
  Rifatta la prova della tappa 2 con le asserzioni: passa.
- Scritti: h2u_buf.c (cache dei buffer da vfs_bio.c: getblk/breadn_flags/bufwrite/bdwrite/bawrite/brelse/bqrelse/
  bufdone/vfs_bio_*/vn_fsync_buf/vtruncbuf/vinvalbuf; liste clean/dirty ordinate del bufobj; hash e lru in una
  testata davanti a ogni buf; GEOM: provider sul descrittore, g_vfs_open/close, g_io_request con pread/pwrite/
  fsync, biowait, g_vfs_strategy), h2u_vfs.c (default_vnodeops, dead_vnodeops come deadfs, devops, getnewvnode/
  insmntque/vref/vrele/vput/vunref/vget/vgonel/vrecycle/vflush come vfs_subr.c, vfs_hash, namei dell'immagine,
  h2u_mount/h2u_unmount come vfs_mount_alloc/vfs_domount_first/dounmount), lockinit/lockstatus/LK_NOSHARE.
  Nuovo generatore h2u_genfuncs.sh: copia dal kernel vaccess, vn_set_state_validate, __vfs_statfs, global_opts,
  vfs_getopt/flagopt/filteropt, vop_panic/null/ebadf/einval/eopnotsupp, vop_stdpathconf, _vn_lock(+fallback),
  vn_vget_ino(+gen). Copiati anche gli inline VFS_MOUNT/UNMOUNT/ROOT/STATFS/SYNC (con TSLOG).
- Errori miei trovati dalle asserzioni del kernel copiate: vdrop liberava un vnode vivo (nel kernel holdcnt 0 =
  vnode «libero», non liberato); dead_vnodeops con vop_bypass che, registrato, sostituiva anche lock/islocked
  (assert_vop_elocked in vn_set_state DEAD). Entrambi corretti come nel kernel.
- P3a: SBAGLIATA nell'ordine (non ho visto gli stub uno per uno: li ho scritti prima di eseguire).
- P3b: CONFERMATA. newfs -L ROOT su 1 GiB, mount 0, statfs bsize 65536 blocks 15296 = 1002438656 byte = il
  free-size di newfs, radice: directory 0755 inode 1; unmount 0; 0 buffer (lru e dirty), vnode del dispositivo
  usecount 1 (il nostro), zone uma vuote a vfs_uninit.
- P3c: CONFERMATA. VM h2uefi (p6-inst.img, kernel #33) con l'immagine come vtbd1 (g4.sh DISCO2=): fsck_hammer2 -f
  rc 0, mount -t hammer2 /dev/vtbd1@ROOT OK, scrittura di un file e una cartella dal kernel, umount, fsck rc 0.
  h2read sull'host: stesso fsid scritto da h2u (2e083a9c-...), mirror_tid 0x10 -> 0x11, file e cartella del kernel
  letti. Nel dmesg 4 «acquiring duplicate lock»: gli avvisi WITNESS noti, corretti nel #34 (questo BE ha il #33).
- P3d: non fatta (prevista non uguale byte per byte).
- In piu': stessa prova sotto ASan+UBSan (SAN=1 makefs_compila.sh/makefs_collega.sh): 0 errori, 0 avvisi.
  Stub rimasti: vfs_bio_getpages, vnode_pager_generic_getpages (mmap), vn_bmap_seekhole (SEEK_HOLE).
- Prossima tappa (4): l'albero di file dentro il volume con le operazioni vnode (VOP_LOOKUP/CREATE/MKDIR/SYMLINK/
  MKNOD/LINK, VOP_WRITE, VOP_SETATTR per proprietari/permessi/tempi/flag), con sync periodici per i buffer sporchi.

## Tappa 4 (01/12): previsioni, scritte prima della prova sull'albero di collaudo

Fatto prima: makefs/hammer2.c (lato makefs: opzioni label/comp/check, dimensione stimata se manca -s, newfs, visita,
link fisici, flag non supportati da hammer2 tolti con un avviso: ZFS mette uarch su ogni file) + hammer2/h2u_fs.c
(lato kernel: VOP_LOOKUP CREATE poi VOP_MKDIR/CREATE+OPEN/WRITE/CLOSE/SYMLINK/MKNOD/LINK, attributi come chown,
chmod, utimes, chflags; VOP_FSYNC oltre 64 MB sporchi; VFS_SYNC e riciclo dei vnode liberi tra una voce e
l'altra). Simboli del kernel resi locali in h2u_all.o (ffs/buf.c di makefs ha getblk/bwrite/brelse/panic).
Prova minima (mini/): h2read legge tutto, sha256 uguali.
Previsioni per albero1 (banco/p6/albero_prova.sh) confrontato col manifesto (banco/p6/manifesto.sh) nella VM:
- P4a: makefs rc 0, poi nel kernel vero mount OK e `fsck_hammer2 -f` rc 0 prima e dopo l'uso.
- P4b: manifesto uguale per percorso, tipo, modo (anche suid/sgid/sticky), uid/gid, nlink dei non-directory,
  dimensione dei file, sha256, destinazione dei link, mtime/atime/birthtime; differenze ATTESE solo in: ctime (non
  impostabile), nlink e dimensione delle directory (semantica hammer2), il flag uarch (tolto con avviso).
- P4c: i file sparsi restano sparsi (du nella VM molto sotto la dimensione); i 12000 file fanno scattare il riciclo
  dei vnode (soglia 10000) senza errori.
- P4d: tutto pulito anche sotto ASan+UBSan.

## Tappa 4 (01/12): esito

- P4a CONFERMATA. makefs -t hammer2 alberoA (12079 voci) rc 0 in 1,8 s, 344 MB RSS max, immagine 640 MB (stima).
  Nella VM (kernel #33, vtbd1): fsck_hammer2 -f rc 0, mount ro e rw, scrittura/rinomina/troncamento/spostamento dal
  kernel, profondita' 40 letta, umount, fsck rc 0, 0 righe di errore nel dmesg.
- P4b CONFERMATA, piu' del previsto: manifesto dell'immagine (letto dal kernel) IDENTICO a quello dell'albero preso
  prima di makefs su tutte le 12079 righe: tipo, modo (suid/sgid/sticky/0555), uid/gid, nlink dei file (3 per i link
  fisici), dimensione, sha256, destinazioni dei link (anche pendente da 200 caratteri), mtime/atime/birthtime al ns,
  flag nodump. Unica normalizzazione: uarch tolto (scelta dichiarata, avviso di makefs). ctime e nlink/dimensione
  delle directory non confrontati (come previsto).
- P4c CONFERMATA. sparso 100M: 2 KB occupati; sparso-grande 10G: 1 KB; testo-20M: 354 KB (lz4). Riciclo dei vnode:
  h2u_vnlru chiamato 2 volte, vgonel 12077 volte (gdb).
- P4d in parte: ASan 0 errori; UBSan 2 comportamenti indefiniti nel codice hammer2 del kernel (non di h2u), innocui
  su amd64: hammer2_subr.c:307 scrittura di un uint64_t disallineato (&nip->meta.ctime, struttura __packed: e' il
  -Waddress-of-packed-member che kern.mk spegne) e hammer2_freemap.c:371 &bmdata[-1] calcolato e mai dereferenziato
  (il commento DragonFly lo dice). Da decidere con l'utente se correggerli nel kernel. Immagine sotto sanitizer:
  contenuto identico (h2read walk; le sole differenze sono le 4 modifiche fatte dal kernel nella VM).
- Opzioni: comp none/autozero/lz4/zlib:9 e check none/crc32/xxhash64/sha192 applicate (h2read methods); check=none
  lascia xxhash64 sugli inode (semantica hammer2 di CHECK_NONE, come hammer2 setcheck).
- Specifica mtree: uid/gid/uname/gname/modo/flag schg applicati (verificati nel kernel). Trovato e corretto: un file
  con piu' nomi riceveva schg prima del secondo link (EPERM): i flag dei file con piu' nomi ora dopo l'ultimo link.
  LIMITE DI MAKEFS (non del backend): device= nella specifica e' ignorato da FreeBSD makefs (walk.c lo ha commentato,
  mtree.c non conosce la parola): anche ffs avrebbe 0,0. Con dispositivi veri (mknod nella VM, makefs copiato li'):
  2,2 / 0,99 / 255,983295 identici, uchg,nodump identici, fsck rc 0.
- Da sistemare nella tappa 5: costruzione col Makefile vero (oggi script); h2u_all.o usa l'objcopy di binutils
  (--keep-global-symbol con --wildcard): serve l'equivalente di base; newfs stampa «HAMMER2 VFS not loaded» e prende
  la versione dal kernel che gira (non deterministico); pagina man; mkimg alias hammer2; disco UEFI avviabile.

## Tappa 5 (01/12): avanzamento

- Decisione delegata dall'utente («Delego la decisione a te»): correggere i 2 UB nel kernel. Fatto (commit bdd3cf9db):
  ctime tramite una variabile locale allineata nei 2 punti con &meta.ctime; il puntatore della freemap calcolato
  solo per indici validi (entrambe le direzioni). Verifica: UBSan su makefs alberoA 0 avvisi, contenuto identico
  (h2read walk); kernel #35 (sha b0fb907e...) nella VM via nextboot: avvio 0 duplicate / 0 LOR, pjdfstest 230/230.
- newfs_hammer2 (a73569721): hammer2_mkfs_init() mette la versione di default; solo newfs_hammer2 chiede quella del
  kernel. makefs: niente piu' «VFS not loaded», versione 2 fissa.
- mkimg (f8886fb09): tipo GPT dragonfly-hammer2 (nome di gpart).
- makefs (c6cb8e585): hammer2/Makefile.inc nel Makefile vero (solo MK_HAMMER2 e .MAKE.OS FreeBSD), h2u.o con
  ${LD} -r e ${OBJCOPY} di base (llvm-objcopy accetta --wildcard --keep-global-symbol, verificato); 0 stub (le ultime
  3 funzioni scritte come panic irraggiungibili); makefs.8 con la sezione hammer2. Costruito nel buildenv
  (banco/p6/makefs_make.sh): 0 avvisi; immagine di alberoA con contenuto identico.
- In corso: disco UEFI fatto solo con makefs+mkimg da installworld/distribution/installkernel -DNO_ROOT
  (banco/p6/disco_makefs.sh), da avviare nella VM.
Previsioni per il disco makefs+mkimg (scritte prima dell'avvio):
- P5a: makefs -t hammer2 -D dal METALOG rc 0; mkimg rc 0; nessun avviso di makefs oltre ai flag (nessun uarch qui:
  i file vengono da install -U, i flag dal METALOG).
- P5b: la VM UEFI avvia DA QUEL SOLO DISCO: BOOTX64.EFI dell'ESP, il loader trova la partizione dragonfly-hammer2,
  vfs.root.mountfrom = hammer2:/dev/hammer2id/<fsid di makefs>@ROOT, multiutente, ssh con la chiave messa nel METALOG.
- P5c: nel sistema avviato i permessi vengono dal METALOG e non dall'utente che ha fatto l'installazione: /usr/bin/su
  4555 root:wheel, /etc/master.passwd 0600, /root/.ssh 0700; hammer2be list mostra ROOT; una scrittura sopravvive
  a un riavvio; dmesg senza errori hammer2.

## Tappa 5 (01/12): esito

- P5a CONFERMATA con una correzione: la prima corsa abortiva su -o label= (opzione dichiarata OPT_STRBUF: makefs
  vuole un buffer dal chiamante; ora OPT_STRARRAY come ffs, commit successivo a c6cb8e585). Poi: makefs -t hammer2
  -D -N etc -o label=ROOT METALOG (46565 voci, world+distribution+kernel -DNO_ROOT) rc 0, 3,88 GB, 268 s, 396 MB
  RSS; 2011 avvisi «duplicate definition» = voci doppie del METALOG (come vmimage.subr, -D); ESP makefs -t msdos;
  mkimg -s gpt efi + dragonfly-hammer2 rc 0.
- P5b CONFERMATA: la VM UEFI avvia da quel solo disco: kernel #35, vfs.root.mountfrom =
  hammer2:/dev/hammer2id/82fdb8d5-ed9e-11f1-8e2b-e0d55ee21f22@ROOT (fsid scritto da makefs), multiutente, ssh con la
  chiave del METALOG.
- P5c CONFERMATA: /usr/bin/su e /sbin/ping 4555 root:wheel, master.passwd 0600, /root/.ssh 0700, /tmp 1777, ESP da
  fstab, hammer2be list = ROOT attivo; 0 errori hammer2, 0 duplicate, 0 LOR; un file scritto prima del riavvio c'e'
  dopo il riavvio.
- Tempo: ipotesi «i fsync del BIO_FLUSH» SMENTITA (truss: nessun fsync; 241 s in 29246 pread). La sola lettura
  dell'albero sorgente (tar) impiega 218 s sul pool dell'host (78% pieno): il costo proprio di makefs e' ~50 s.
- 20 combinazioni comp (none, autozero, lz4, zlib:9) x check (none, disabled, crc32, xxhash64, sha192) su alberoA col
  makefs del Makefile vero: tutte rc 0, contenuto (h2read walk, che verifica i check e decomprime) identico.
- P6 (b) makefs -t hammer2: completo. sys/fs/hammer2 compilato SENZA modifiche per makefs (le uniche modifiche al
  kernel in P6 sono le due correzioni di UB, utili anche al kernel).

**01/12: P6 dichiarato COMPLETO dall utente.** Rapporto: rapporti/P6-rapporto-20261201.md.
