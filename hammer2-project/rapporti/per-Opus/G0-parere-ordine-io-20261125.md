# Parere richiesto a Opus/Fable — HAMMER2 su FreeBSD 16: blocchi di metadati riferiti da un'intestazione del volume che arrivano sul disco DOPO di essa

**Data:** 25/11/2026. **Autore:** Claude (sessione dell'host), su richiesta dell'utente.
**Destinatario:** Opus o Fable (revisore). **Progetto:** HAMMER2 come radice nativa di FreeBSD 16 (amd64), ramo
`hammer2-root` sopra main 5ddfe1e, vendor kusumi/freebsd_hammer2 v1.2.13 (3df307f), confronto con DragonFly master
(file scaricati il 25/11). Albero: `/mnt/linuxulator2/vm/hammer2/src`, HEAD `284ad9467`. Formato su disco congelato.

**Cosa chiedo:** un giudizio sul meccanismo (§5) e sulla correzione (§6), con le risposte alle domande del §7, **prima**
che scriva il codice. Ogni frase e' marcata OSS (osservato/misurato) o INF (mia deduzione da verificare). La Parte II
contiene sorgenti (con file:riga), script DTrace e uscite grezze.

---

# PARTE I — Rapporto

## 1. Contesto

Gate G0: ciclo dei crash di 500 giri. Carico: marcatori `write -> fsync -> rename -> fsync della cartella` su h2a
(vtbd1), fsx su h2b (vtbd2), `cp -R /usr/share/man` + `rm -rf` a ciclo su h2a, `hammer2 bulkfree` dei due volumi ogni
5 s; `bhyvectl --destroy` dopo 5-60 s; poi `fsck_hammer2 -f` (TUTTE e 4 le zone) dei volumi NON montati e verifica
sha256 dei marcatori. Kernel GENERIC + INVARIANTS + WITNESS + `options HAMMER2`. Con il commit 44039cf01 (fsync
durevole) ogni fsync scrive un'intestazione: sul carico ~3-6 intestazioni/s per volume.

Correzioni del 24-25/11 (ciascuna misurata con DTrace e previsioni scritte prima; messaggi completi nella Parte II):
- 91e427df0 freemap scritta al piu' una volta per flush di fchain (il tuo A2′);
- 54e1f756e scansione del flush registrata (il tuo §5; innocua, mai esercitata dal carico);
- 1f450a073 lock della reptrack (panic «h2_rep already initialized»; e repchange non rilasciava reptrack->spin,
  anche in DragonFly master);
- b0e0cb29e bulkfree libera 10->00 solo dopo 4 intestazioni dalla fotografia precedente (giro 2047: un blocco
  riferito dalla zona piu' vecchia riusato dopo 2-3 intestazioni; DragonFly identico);
- 284ad9467 `dio->refs` aggiornato solo sotto `dio->lock` (vedi §3).

## 2. I due guasti (OSS)

Giro 3012 (kernel #13) e giro 4047 (kernel #14, dopo 46 giri puliti), stesso schema:
- solo vtbd1; la zona guasta e' la PENULTIMA (migliore = 1, guasta = 0); i due volumi NON montati dopo il fsck;
  copie di prova (sha256 identico, sola lettura) su /mnt/da0p2/Backup/vm/hammer2-immagini/.
- un blocco INDIRECT da 16 KiB di una directory del rumore (man3) con `Bad HAMMER2_CHECK_XXHASH64`; il secondo
  errore riportato da fsck sta SOTTO il primo (si legge dal contenuto sbagliato).
- ogni zona ha la sua copia COW di quell'indiretto, a indirizzi diversi:

| giro | zona 2 | zona 3 | zona 0 (guasta) | zona 1 (migliore) |
|---|---|---|---|---|
| 3012 | fb92 0x2c3f8000 | fb93 0x2c4f4000 | fb94 **0x2c534000** | fb95 0x2c6c0000 |
| 4047 | 12c38 (12c37) 0x2c0b4000 | 12c39 0x2c230000 | 12c3a **0x2c358000** | 12c3b 0x2c484000 |

- freemap: il blocco guasto e' `00` (libero) nelle due zone piu' vecchie, `11` nella guasta e nella migliore.
- contenuto ATTUALE del blocco guasto (estratto dalla copia, blockref letti uno per uno): un indiretto VECCHIO,
  mirror_tid massimo fa0e (3012, ~390 sync prima) e 12b28 (4047, ~270 sync prima). Le copie buone hanno mirror_tid
  massimo = la loro zona. **Quindi: allocato per l'intestazione N-1, mai scritto; sul disco c'e' l'uso precedente.**
- l'immagine e' un file sull'host: il destroy della VM non perde scritture gia' emesse dal guest (INF solido).

## 3. Prima ipotesi: DIRTY perso — corretta, ma NON era (tutta) la causa

OSS: `getblk/putblk/hash_lookup` fanno RMW non atomici di `dio->refs` sotto `dio->lock`; `setdirty/bdwrite/bawrite/
bwrite` facevano `atomic_set_32` e `hammer2_xop_gdata` `atomic_add_32` SENZA lock (vendor uguale; DragonFly usa
cmpset ovunque). Misura esatta (300 s, rilascio finale con bqrelse/brelse di un dio con setdirty mai seguito da
bdwrite/bawrite): **3832** sul #13 (8,8 M setdirty), **0** sul #14 (9,1 M). Ma il giro 4047 e' arrivato sul #14 con
lo stesso schema del 3012: l'attribuzione del 3012 al DIRTY perso era incompleta o sbagliata.

## 4. Misura dell'ordine blocco -> intestazione (OSS)

Invariante: un blocco passato da `hammer2_chain_setcheck` per l'intestazione N deve essere sul disco prima di N.
DTrace (script in Parte II), 300 s di carico, senza crash, kernel #14:
- `hs[dev]` = intestazioni scritte (bufwrite 64 KiB a 0/2/4/6 GiB sul devvp);
- `pend[dev,b]` = hs+1 al setcheck del blocco b (solo INDIRECT da 16 KiB, per blocco);
- tolto dai pendenti se la catena entra in `hammer2_chain_modify` (superato) o in `_hammer2_chain_delete_helper`
  (cancellato) PRIMA che la sua intestazione sia scritta;
- TARDI = bufwrite del buffer da 64 KiB che contiene b con hs >= pend.

| corsa | definizione | risultato |
|---|---|---|
| 1 | per buffer da 64K, nessuna esclusione | 10 808 (non valida: blocchi superati) |
| 2 | + superati | 291 |
| 3 | + cancellati, + controllo allineamento | **189**; 0 scritture disallineate |

Corsa 3: 45 791 setcheck di indiretti, 6436 superati, 15 035 cancellati, 1132 intestazioni. Ritardo (intestazioni
scritte - attesa) dei 189: **183 casi 0, 6 casi 28, 28, 45, 56, 56, 58**.

Limiti noti (INF): (a) un flush di PFS concorrente col flush del volume (le transazioni ISFLUSH si escludono solo per
pmp) puo' far entrare un blocco nell'intestazione successiva a quella che gli attribuisco: i 183 «ritardo 0» possono
essere in parte artefatti; (b) seguo solo gli INDIRECT da 16 KiB; (c) non ho misurato chi tiene il dio.

## 5. Meccanismo proposto (INF, dal codice)

- `hammer2_io_putblk` fa `bdwrite(bp)` solo all'ULTIMO rilascio del dio; finche' il dio e' riferito, il buffer e'
  bloccato (`BUF_KERNPROC`) e DIRTY sta solo in `dio->refs`: per il kernel il buffer NON e' `B_DELWRI`.
- il flush, per INDIRECT/FREEMAP/INODE, fa solo `hammer2_chain_setcheck` («Buffer I/O will be cleaned up when the
  volume is flushed»), poi `VOP_FSYNC(devvp, MNT_WAIT)` e l'intestazione.
- `vn_fsync_buf(MNT_WAIT)` scorre `bo_dirty` e ATTENDE anche i buffer bloccati (LK_SLEEPFAIL): un buffer gia'
  `B_DELWRI` viene scritto. Ma un buffer reso sporco mentre il dio e' riferito non e' in `bo_dirty`: l'intestazione
  parte senza di lui. Se un crash cade prima dell'ultimo rilascio, l'intestazione riferisce il contenuto precedente.
- I 6 casi con ritardo 28-58 = dio tenuto per secondi (qualcuno tiene un riferimento: un'altra catena dello stesso
  buffer da 64 KiB? un xop? non misurato).
- DragonFly: stesso disegno (getblk/breadnx + BUF_KERNPROC; bdwrite all'ultimo rilascio; VOP_FSYNC prima
  dell'intestazione). Non so se in DragonFly qualcosa garantisca che i dio dei blocchi flushati siano rilasciati
  prima dell'fsync del dispositivo.

## 6. Correzioni candidate

- **A** (quella che preferisco): nel flush del dispositivo, prima di `VOP_FSYNC(devvp)` e dell'intestazione, scorrere
  l'hash dei dio e, per ogni dio con DIRTY ancora riferito, scrivere il buffer sul disco in modo sincrono (bio
  diretto da `bp->b_data`, sotto `dio->lock`), lasciando DIRTY acceso (il rilascio finale lo riscrivera'). INF:
  scrivere anche blocchi in corso di modifica dello stesso buffer e' innocuo, perche' un blocco modificato sul posto
  e' stato allocato nell'epoca corrente e nessuna intestazione lo riferisce ancora.
- **C**: al setdirty marcare subito il buffer `B_DELWRI` (bdirty), cosi' l'fsync lo trova e lo attende; ma l'fsync
  attenderebbe buffer tenuti da altri thread, forse per secondi o in stallo (il detentore puo' aspettare il flush).

## 7. Domande

1. Il meccanismo del §5 e' corretto? C'e' qualcosa (nel port o in DragonFly) che dovrebbe garantire che i dio dei
   blocchi flushati non siano piu' riferiti quando il flush fa `VOP_FSYNC(devvp)`, e che io non vedo?
2. I 183 «ritardo 0»: violazioni vere o artefatto del flush di PFS concorrente (§4 a)? Come li separeresti?
3. Chi puo' tenere un dio di indiretti per 28-58 intestazioni (secondi)? Che misura proponi per vederlo?
4. La correzione A e' corretta? In particolare: (a) scrivere un buffer da 64 KiB mentre altre catene possono
   modificarne altri blocchi; (b) ordine dei lock (`dio->lock` dentro il flush del dispositivo, con `iohash_lock`
   per scorrere l'hash); (c) costo (l'hash puo' contenere migliaia di dio); (d) va fatta per tutti i dio DIRTY o
   solo per quelli toccati da setcheck in questo flush?
5. La C e' praticabile o va scartata per i rischi di attesa?
6. C'e' una terza via migliore (per esempio: il flush rilascia/riacquisisce i dio dei blocchi che scrive, o usa
   `bawrite` su una copia)?
7. Il #14 (refs solo sotto lock) ti sembra corretto e utile in se', anche se non era la causa del 3012?

Dopo la risposta: codice (commit separato), misura TARDI pre-registrata (deve dare 0 sui 6 casi lunghi e
separare i «ritardo 0»), poi ciclo dei crash da capo.

---

# PARTE II — Sorgenti, script, uscite (generata da banco/genera_dossier_ordine.sh)

## II.1 Commit del 24-25/11 (messaggi completi)
```
commit 284ad9467

hammer2: update dio->refs only under dio->lock

The port protects dio->refs with dio->lock and updates it with plain
read-modify-writes (hammer2_io_getblk(), hammer2_io_putblk(),
hammer2_io_hash_lookup()), but hammer2_io_setdirty(), _bdwrite(),
_bawrite() and _bwrite() set DIRTY/FLUSH with atomic_set_32() without
the lock, hammer2_xop_gdata() adds a reference with atomic_add_32()
without it, and hammer2_io_hash_enter() bumps the refs of a dio it does
not lock.  DragonFly updates refs with atomic_cmpset loops everywhere;
the port mixed the two.  A plain read-modify-write under the lock can
undo a concurrent atomic op: a lost reference drops the dio early, and
a lost DIRTY releases the modified buffer as clean.

The second one loses metadata writes.  hammer2_chain_modify()
copies-on-write an existing chain by reading its new block with
hammer2_io_bread(), copying the data in and calling
hammer2_io_setdirty().  If DIRTY is lost the buffer is never written
unless another chain in the same 64KB buffer dirties it again, while
the flush has already recorded the checksum of the new content in the
parent.  Found by the G0 crash loop: fsck_hammer2 -f reported "Bad
HAMMER2_CHECK_XXHASH64" on an indirect block of the second newest
volume root; the block was free in the two older roots, allocated by
that root, and still held the content it had ~390 syncs earlier, from
its previous use.

Measured with DTrace under the G0 crash-loop load, 300 s: a last
release of a dio through bqrelse()/brelse() (buffer released clean)
after hammer2_io_setdirty() with no bdwrite()/bawrite() since happened
3832 times in 8.8 million setdirty calls before this change, and 0
times in 9.1 million after it.  WITNESS: no new LOR; fsck_hammer2 -f
clean; 643/643 markers.

Take dio->lock for those updates.  hammer2_io_hash_enter() now leaves
the refs of an existing dio alone and hammer2_io_alloc() references it
with hammer2_io_hash_lookup(); hmp->iohash_lock is held from the first
lookup, so that path does not run today.  The vendor tree
(kusumi/freebsd_hammer2 v1.2.13) has the same code.



commit b0e0cb29e

hammer2: do not let bulkfree free blocks a volume header still references

The media keeps the last HAMMER2_NUM_VOLHDRS (4) volume headers and the
mount code may choose any of them (hammer2_disk.h: "There are FOUR
volume roots representing the last four synchronization points").  A
block that only an older header references must therefore not be
reallocated until that header has been overwritten.

Bulkfree stages a block (11 -> 10) when its snapshot no longer
references it and frees it (10 -> 00) on the next pass.  Each pass is
preceded by a single sync, and a sync writes a header only if something
changed, so as few as 2 or 3 headers can separate the last header that
references a block from its reuse.  Found by the G0 crash loop: after
46 clean kills, fsck_hammer2 -f reported "Bad HAMMER2_CHECK_XXHASH64"
on a data block reachable only from the oldest of the four volume
roots.  On the media the block was referenced (and allocated, 11) by
header 10a5 only; headers 10a6, 10a7 and 10a8 had it staged (10); the
file's later versions lived in other blocks; the block had been freed
and rewritten before header 10a9.  DragonFly master has the same code.

Count the headers written (hmp->volhdr_count) and remember the count
read right after each bulkfree snapshot.  Before the next pass, sync
until 4 more headers have been written, at most 4 times; if that does
not happen (an idle filesystem writes no headers) the pass leaves its
staged blocks staged ("free deferred") for a later pass.  The count
starts at 0 on mount, so the first frees after a mount also wait for 4
headers.  On ENOSPC staged blocks are still freed, as before: the syncs
cannot write headers then, and without frees the media stays full.

Measured under the G0 crash-loop load, 600 s, DTrace counting the
header writes on each device independently of the new counter: 126
passes, all allowed to free and all with at least 4 headers since the
previous snapshot (4 to 67; 12 passes at exactly 4); one pass deferred
(the first one after mount); frees still happen in 127 of 128 passes;
no panic; fsck_hammer2 -f clean; 3521/3521 markers.



commit 1f450a073

hammer2: fix the lifetime of the reptrack lock

hammer2_chain_repparent() keeps a reptrack on the stack and initializes
its lock with hammer2_spin_init(), that is sx_init().  The stack is not
zeroed, and under INVARIANTS lock_init() panics when the bytes left
there happen to have LO_INITIALIZED set:

  panic: lock "h2_rep" 0xfffffe008c923810 already initialized
  lock_init <- sx_init_flags <- hammer2_chain_repparent
  <- hammer2_chain_lookup <- hammer2_xop_readdir <- getdirentries

In ddb the lock object held the remains of an older stack frame (a
saved frame pointer and a return address next to it, lo_flags = the
low half of a kernel pointer), not a previous h2_rep.  The lock was
also never destroyed.  Initialize it with SX_NEW and destroy it once
the reptrack is unlinked from the parent.

hammer2_chain_repchange() takes reptrack->spin while it moves the
reptrack to the new parent and never releases it; a later
hammer2_chain_repparent() following that reptrack would block on it
forever (and sx_destroy() would now assert).  Release it.  DragonFly
master has the same code (with a "debug repchange" kprintf); there
spinlocks need no destroy, but the unlock is missing as well.

Measured under the G0 crash-loop load, 600 s, DTrace: 9 initializations
of h2_rep, 6 of them over stack bytes with LO_INITIALIZED set, each a
panic before this change; no panic, fsck_hammer2 -f clean, 3785/3785
markers.  repchange ran 30919 times, never with a reptrack attached, so
its unlock is correct by construction but not exercised.



commit 54e1f756e

hammer2: advance flush scans past chains removed from under them

hammer2_flush_core() scans a parent's children with RB_SCAN, and
hammer2_flush_recurse() releases parent->core.spin while it flushes
each child.  The port's RB_SCAN computes the next child before the
callback, and nothing updates it when that child is removed from the
tree (hammer2_chain_lastdrop(), _hammer2_chain_delete_helper()), so the
scan could resume from a chain that has been freed.  DragonFly's
RB_SCAN registers itself on the tree head and its RB_REMOVE advances
it; FreeBSD's RB_HEAD has no room for that.

Register the scan on the parent's core instead (scan_inprog), remove
children through hammer2_chain_rbremove(), which advances any scan
whose next child is the one removed, and count those advances in
vfs.hammer2.scan_advanced.

Measured under the G0 crash-loop load, no crash (600 s + 300 s,
DTrace): no flush visit of a child that is off the tree or under
another parent (0 of 7.6 million); 3.8 million removals from a parent
with a scan in progress, none of them the scan's next child, and in
the run that split them by thread all were made by a thread inside
hammer2_flush(); scan_advanced stayed 0.  So this load does not reach
the race and the advance path is untested; the change is harmless
under it (WITNESS: no new LOR, fsck_hammer2 -f clean, 1388/1388
markers).  Pointed out by Opus.



commit 91e427df0

hammer2: write each freemap block at most once per fchain flush

The freemap rotates every block through HAMMER2_NFREEMAPS (8) reserved
copies, one per copy-on-write, so that the freemap of each of the four
volume headers stays intact (hammer2_disk.h: "the freemap must be
consistent no matter which volume root is chosen by the mount code").
That holds only if a block is written at most once per fchain flush:
with w writes per flush the newest reservation can reach 4w + 1 copies
past the oldest header, and 8 overwrites it.

hammer2_flush_core() rescans a parent's children when ONFLUSH was set
again during the first scan.  hammer2_flush_recurse() unlocks the parent
to lock each child, so the frontend can modify a freemap leaf the flush
has just written, and the rescan writes it again into a new copy.  The
flusher itself sets ONFLUSH on the grandparent whenever it updates a
parent's blockref, so the rescan runs on every flush that writes a leaf.

Found by the G0 crash loop: after 221 clean kills, fsck_hammer2 -f
reported "Bad HAMMER2_CHECK_FREEMAP" on freemap leaf 0 of the oldest of
the four volume headers; on disk, three newer copies of that leaf had
been written after the last header, the third over the oldest header's
copy.  Measured with DTrace under the same load, no crash, 180 s:

                                         before        after
  fchain flushes with a block written
  more than once                         89/704, 6/43  0/672, 0/38
  max distance of a new reservation
  from the oldest header's copy          8 (7 times)   5

For FREEMAP and FREEMAP_NODE parents, scan the children once; a child
modified again after its write stays MODIFIED for the next flush.  Then
recompute ONFLUSH from the children without writing and without
dropping the spinlock, so that a pending child keeps the parent on the
flush path and the unmount check still finds nothing left over.

The rotation came in with DragonFly a71db85d9a (2014), after the
delete-duplicate / sync_tid deferral was removed; DragonFly master has
the same code.  Approach reviewed by Opus.  WITNESS: no new LOR;
pjdfstest 230/230; unmount after load clean.



commit 44039cf01

hammer2: make fsync durable by syncing the PFS down to the volume header

hammer2_fsync() flushed the inode's own chains but not the topology above
them.  A new inode is not inserted into the tree before the next filesystem
sync, and blocks written for an existing one stay unreachable until a flush
rewrites the parents and the volume header.  Mount-time recovery only
repairs the freemap, so after a crash the volume came back at the last
periodic sync and every fsync since then was lost.  DragonFly has the same
code.

Found by the G0 crash loop (bhyvectl --destroy at a random point while
markers are written with write, fsync, rename, fsync of the directory):
57 of 170 acknowledged markers were missing after the first kill, while
fsck_hammer2 was clean.  With this change, 3 kills, 277 markers, none lost.

For a waiting fsync, drop the vnode lock and run hammer2_vfs_sync_pmp(),
under vfs_busy() so the PFS cannot be unmounted meanwhile.  Skip it for
the syncer's lazy passes and for doomed vnodes (vgonel() fsyncs with the
lock held through the reclaim).



```

## II.2 Il nostro albero (HEAD 284ad9467): strato I/O

### hammer2_io.c: hammer2_io_getblk()
```c
  191  hammer2_io_t *
  192  hammer2_io_getblk(hammer2_dev_t *hmp, int btype, hammer2_off_t lbase, int lsize,
  193      int op)
  194  {
  195  	hammer2_io_t *dio;
  196  	daddr_t lblkno;
  197  	int error, hce;
  198  
  199  	KKASSERT((1 << (int)(lbase & HAMMER2_OFF_MASK_RADIX)) == lsize);
  200  
  201  	hammer2_mtx_ex(&hmp->iohash_lock);
  202  	if (op == HAMMER2_DOP_READQ) {
  203  		dio = hammer2_io_alloc(hmp, lbase, btype, 0);
  204  		if (dio == NULL) {
  205  			hammer2_mtx_unlock(&hmp->iohash_lock);
  206  			return (NULL);
  207  		}
  208  		op = HAMMER2_DOP_READ;
  209  	} else {
  210  		dio = hammer2_io_alloc(hmp, lbase, btype, 1);
  211  	}
  212  	KKASSERT(dio);
  213  	hammer2_assert_io_refs(dio); /* dio locked + refs > 0 */
  214  	hammer2_mtx_unlock(&hmp->iohash_lock);
  215  
  216  	/* Buffer is already GOOD, handle the op and return. */
  217  	if (dio->refs & HAMMER2_DIO_GOOD) {
  218  		switch (op) {
  219  		case HAMMER2_DOP_NEW:
  220  			bzero(hammer2_io_data(dio, lbase), lsize);
  221  			/* fall through */
  222  		case HAMMER2_DOP_NEWNZ:
  223  			dio->refs |= HAMMER2_DIO_DIRTY;
  224  			break;
  225  		default:
  226  			break;
  227  		}
  228  		hammer2_mtx_unlock(&dio->lock);
  229  		return (dio);
  230  	}
  231  
  232  	/* GOOD is not set. */
  233  	KKASSERT(dio->bp == NULL);
  234  	if (btype == HAMMER2_BREF_TYPE_DATA)
  235  		hce = hammer2_cluster_data_read;
  236  	else
  237  		hce = hammer2_cluster_meta_read;
  238  
  239  	error = 0;
  240  	lblkno = (dio->pbase - dio->dbase) / DEV_BSIZE;
  241  
  242  	if (dio->pbase == (lbase & ~HAMMER2_OFF_MASK_RADIX) &&
  243  	    dio->psize == lsize) {
  244  		switch (op) {
  245  		case HAMMER2_DOP_NEW:
  246  		case HAMMER2_DOP_NEWNZ:
  247  			dio->bp = getblk(dio->devvp, lblkno, dio->psize, 0, 0,
  248  			    GB_NOWITNESS);
  249  			if (op == HAMMER2_DOP_NEW)
  250  				bzero(dio->bp->b_data, dio->psize);
  251  			dio->refs |= HAMMER2_DIO_DIRTY;
  252  			break;
  253  		default:
  254  			error = hammer2_bread(hmp, dio, lblkno, hce);
  255  			break;
  256  		}
  257  	} else {
  258  		error = hammer2_bread(hmp, dio, lblkno, hce);
  259  		if (dio->bp) {
  260  			KKASSERT(error == 0);
  261  			switch (op) {
  262  			case HAMMER2_DOP_NEW:
  263  				bzero(hammer2_io_data(dio, lbase), lsize);
  264  				/* fall through */
  265  			case HAMMER2_DOP_NEWNZ:
  266  				dio->refs |= HAMMER2_DIO_DIRTY;
  267  				break;
  268  			default:
  269  				break;
  270  			}
  271  		}
  272  	}
  273  	KKASSERT(error == 0 || dio->bp == NULL);
  274  
  275  	if (dio->bp)
  276  		BUF_KERNPROC(dio->bp);
  277  	dio->error = error;
  278  	if (error == 0)
  279  		dio->refs |= HAMMER2_DIO_GOOD;
  280  
  281  	hammer2_mtx_unlock(&dio->lock);
  282  
  283  	/* XXX error handling */
  284  
  285  	return (dio);
  286  }
```

### hammer2_io.c: hammer2_io_putblk()
```c
  292  void
  293  hammer2_io_putblk(hammer2_io_t **diop)
  294  {
  295  	hammer2_dev_t *hmp;
  296  	hammer2_io_t *dio;
  297  	hammer2_off_t peof;
  298  	struct buf *bp;
  299  	uint64_t orefs;
  300  	int dio_limit, hce;
  301  
  302  	dio = *diop;
  303  	*diop = NULL;
  304  
  305  	hammer2_mtx_ex(&dio->lock);
  306  	if ((dio->refs & HAMMER2_DIO_MASK) == 0) {
  307  		hammer2_mtx_unlock(&dio->lock);
  308  		return; /* lost race */
  309  	}
  310  	hammer2_assert_io_refs(dio);
  311  
  312  	/*
  313  	 * Drop refs.
  314  	 * On the 1->0 transition clear DIO_GOOD.
  315  	 * On any other transition we can return early.
  316  	 */
  317  	orefs = dio->refs;
  318  	if ((dio->refs & HAMMER2_DIO_MASK) == 1) {
  319  		dio->refs--;
  320  		dio->refs &= ~(HAMMER2_DIO_GOOD | HAMMER2_DIO_DIRTY);
  321  	} else {
  322  		dio->refs--;
  323  		hammer2_mtx_unlock(&dio->lock);
  324  		return;
  325  	}
  326  
  327  	/* Lastdrop (1->0 transition) case. */
  328  	hmp = dio->hmp;
  329  	bp = dio->bp;
  330  	dio->bp = NULL;
  331  
  332  	/* Write out and dispose of buffer. */
  333  	if ((orefs & HAMMER2_DIO_GOOD) && bp) {
  334  		/* Non-errored disposal of buffer. */
  335  		if (orefs & HAMMER2_DIO_DIRTY) {
  336  			/*
  337  			 * Allows dirty buffers to accumulate and
  338  			 * possibly be canceled (e.g. by a 'rm'),
  339  			 * by default we will burst-write later.
  340  			 *
  341  			 * We generally do NOT want to issue an actual
  342  			 * b[a]write() or cluster_write() here.  Due to
  343  			 * the way chains are locked, buffers may be cycled
  344  			 * in and out quite often and disposal here can cause
  345  			 * multiple writes or write-read stalls.
  346  			 *
  347  			 * If FLUSH is set we do want to issue the actual
  348  			 * write.  This typically occurs in the write-behind
  349  			 * case when writing to large files.
  350  			 */
  351  			if (dio->refs & HAMMER2_DIO_FLUSH) {
  352  				hce = hammer2_cluster_write;
  353  				if (hce != 0) {
  354  					peof = (dio->pbase + HAMMER2_SEGMASK64) &
  355  					    ~HAMMER2_SEGMASK64;
  356  					peof -= dio->dbase;
  357  					bp->b_flags |= B_CLUSTEROK;
  358  					/* Is cw(devvp) valid in FreeBSD ? */
  359  					cluster_write_vn(dio->devvp,
  360  					    dio->clusterw, bp, peof, hce, 0);
  361  				} else {
  362  					bp->b_flags &= ~B_CLUSTEROK;
  363  					bawrite(bp);
  364  				}
  365  			} else {
  366  				bp->b_flags &= ~B_CLUSTEROK;
  367  				bdwrite(bp);
  368  			}
  369  			hammer2_inc_iostat(&hmp->iostat_write, dio->btype,
  370  			    dio->psize);
  371  		} else if (bp->b_flags & (B_INVAL | B_RELBUF)) {
  372  			brelse(bp);
  373  		} else {
  374  			bqrelse(bp);
  375  		}
  376  	} else if (bp) {
  377  		/* Errored disposal of buffer. */
  378  		brelse(bp);
  379  	}
  380  
  381  	/* Update iofree_count before disposing of the dio. */
  382  	atomic_add_int(&hmp->iofree_count, 1);
  383  
  384  	KKASSERT(!(dio->refs & HAMMER2_DIO_GOOD));
  385  	hammer2_mtx_unlock(&dio->lock);
  386  	/* Another process may come in and get/put this dio. */
  387  
  388  	/*
  389  	 * We cache free buffers so re-use cases can use a shared lock,
  390  	 * but if too many build up we have to clean them out.
  391  	 */
  392  	hammer2_mtx_ex(&hmp->iohash_lock);
  393  	dio_limit = hammer2_dio_limit;
  394  	if (dio_limit < 256)
  395  		dio_limit = 256;
  396  	if (dio_limit > 1024*1024)
  397  		dio_limit = 1024*1024;
  398  	if (hmp->iofree_count > dio_limit)
  399  		hammer2_io_hash_cleanup(hmp, dio_limit);
  400  	hammer2_mtx_unlock(&hmp->iohash_lock);
  401  }
```

### hammer2_io.c: hammer2_io_setflags()
```c
  461  static void
  462  hammer2_io_setflags(hammer2_io_t *dio, uint32_t flags)
  463  {
  464  	hammer2_mtx_ex(&dio->lock);
  465  	dio->refs |= flags;
  466  	hammer2_mtx_unlock(&dio->lock);
  467  }
```

### hammer2_io.c: hammer2_io_setdirty()
```c
  492  void
  493  hammer2_io_setdirty(hammer2_io_t *dio)
  494  {
  495  	hammer2_io_setflags(dio, HAMMER2_DIO_DIRTY);
  496  }
```

### hammer2_io.c: hammer2_io_bdwrite()
```c
  476  void
  477  hammer2_io_bdwrite(hammer2_io_t **diop)
  478  {
  479  	hammer2_io_setflags(*diop, HAMMER2_DIO_DIRTY);
  480  	hammer2_io_putblk(diop);
  481  }
```

### hammer2_chain.c: righe 1535-1645 (hammer2_chain_modify: COW e setdirty)
```c
 1535  	 *
 1536  	 * Clearing of NOTTESTED is allowed if the MODIFIED bit is set.
 1537  	 */
 1538  	if (chain->flags & HAMMER2_CHAIN_INITIAL) {
 1539  		atomic_clear_int(&chain->flags, HAMMER2_CHAIN_INITIAL);
 1540  		wasinitial = 1;
 1541  	} else {
 1542  		wasinitial = 0;
 1543  	}
 1544  
 1545  	/* Instantiate data buffer and possibly execute COW operation. */
 1546  	switch (chain->bref.type) {
 1547  	case HAMMER2_BREF_TYPE_VOLUME:
 1548  	case HAMMER2_BREF_TYPE_FREEMAP:
 1549  		/* The data is embedded, no copy-on-write operation needed. */
 1550  		KKASSERT(chain->dio == NULL);
 1551  		break;
 1552  	case HAMMER2_BREF_TYPE_DIRENT:
 1553  		/* The data might be fully embedded. */
 1554  		if (chain->bytes == 0) {
 1555  			KKASSERT(chain->dio == NULL);
 1556  			break;
 1557  		}
 1558  		/* fall through */
 1559  	case HAMMER2_BREF_TYPE_INODE:
 1560  	case HAMMER2_BREF_TYPE_FREEMAP_LEAF:
 1561  	case HAMMER2_BREF_TYPE_DATA:
 1562  	case HAMMER2_BREF_TYPE_INDIRECT:
 1563  	case HAMMER2_BREF_TYPE_FREEMAP_NODE:
 1564  		/*
 1565  		 * Perform the copy-on-write operation
 1566  		 *
 1567  		 * zero-fill or copy-on-write depending on whether
 1568  		 * chain->data exists or not and set the dirty state for
 1569  		 * the new buffer.  hammer2_io_new() will handle the
 1570  		 * zero-fill.
 1571  		 *
 1572  		 * If a dedup_off was supplied this is an existing block
 1573  		 * and no COW, copy, or further modification is required.
 1574  		 */
 1575  		KKASSERT(chain != &hmp->vchain && chain != &hmp->fchain);
 1576  
 1577  		if (wasinitial && dedup_off == 0)
 1578  			error = hammer2_io_new(hmp, chain->bref.type,
 1579  			    chain->bref.data_off, chain->bytes, &dio);
 1580  		else
 1581  			error = hammer2_io_bread(hmp, chain->bref.type,
 1582  			    chain->bref.data_off, chain->bytes, &dio);
 1583  
 1584  		/*
 1585  		 * If an I/O error occurs make sure callers cannot accidently
 1586  		 * modify the old buffer's contents and corrupt the filesystem.
 1587  		 */
 1588  		if (error) {
 1589  			hprintf("%s blockref I/O error %d at %016llx\n",
 1590  			    hammer2_breftype_to_str(chain->bref.type), error,
 1591  			    (long long)chain->bref.data_off);
 1592  			chain->error = HAMMER2_ERROR_EIO;
 1593  			hammer2_io_brelse(&dio);
 1594  			hammer2_io_brelse(&chain->dio);
 1595  			chain->data = NULL;
 1596  			break;
 1597  		}
 1598  		chain->error = 0;
 1599  		bdata = hammer2_io_data(dio, chain->bref.data_off);
 1600  
 1601  		if (chain->data) {
 1602  			/* COW (unless a dedup) */
 1603  			KKASSERT(chain->dio != NULL);
 1604  			if (chain->data != (void *)bdata && dedup_off == 0)
 1605  				bcopy(chain->data, bdata, chain->bytes);
 1606  		} else if (wasinitial == 0 && dedup_off == 0) {
 1607  			/*
 1608  			 * We have a problem.  We were asked to COW but
 1609  			 * we don't have any data to COW with!
 1610  			 */
 1611  			hpanic("no CoW data for %s chain %016llx/%d",
 1612  			    hammer2_breftype_to_str(chain->bref.type),
 1613  			    (long long)chain->bref.key, chain->bref.keybits);
 1614  		}
 1615  
 1616  		/*
 1617  		 * Retire the old buffer, replace with the new.  Dirty or
 1618  		 * redirty the new buffer.
 1619  		 *
 1620  		 * WARNING! The system buffer cache may have already flushed
 1621  		 *	    the buffer, so we must be sure to [re]dirty it
 1622  		 *	    for further modification.
 1623  		 *
 1624  		 *	    If dedup_off was supplied, the caller is not
 1625  		 *	    expected to make any further modification to the
 1626  		 *	    buffer.
 1627  		 *
 1628  		 * WARNING! hammer2_get_gdata() assumes dio never transitions
 1629  		 *	    through NULL in order to optimize away unnecessary
 1630  		 *	    diolk operations.
 1631  		 */
 1632  		if ((tio = chain->dio) != NULL)
 1633  			hammer2_io_bqrelse(&tio);
 1634  		chain->data = (void *)bdata;
 1635  		chain->dio = dio;
 1636  		if (dedup_off == 0)
 1637  			hammer2_io_setdirty(dio);
 1638  		break;
 1639  	default:
 1640  		hpanic("bad blockref type %d", chain->bref.type);
 1641  		break;
 1642  	}
 1643  skip:
 1644  	/*
 1645  	 * setflush on parent indicating that the parent must recurse down
```

### hammer2_flush.c: righe 719-799 (hammer2_flush_core: setcheck per tipo)
```c
  719  			hmp->voldata.icrc_sects[HAMMER2_VOL_ICRC_SECT0] =
  720  			    hammer2_icrc32((char *)&hmp->voldata +
  721  			    HAMMER2_VOLUME_ICRC0_OFF,
  722  			    HAMMER2_VOLUME_ICRC0_SIZE);
  723  			hmp->voldata.icrc_volheader =
  724  			    hammer2_icrc32((char *)&hmp->voldata +
  725  			    HAMMER2_VOLUME_ICRCVH_OFF,
  726  			    HAMMER2_VOLUME_ICRCVH_SIZE);
  727  			debug_hprintf("sync volhdr %016llx %016llx\n",
  728  			    (long long)hmp->voldata.mirror_tid,
  729  			    (long long)hmp->vchain.bref.mirror_tid);
  730  			hmp->volsync = hmp->voldata;
  731  			atomic_set_int(&chain->flags, HAMMER2_CHAIN_VOLUMESYNC);
  732  			hammer2_voldata_unlock(hmp);
  733  			hammer2_chain_unlock(&hmp->fchain);
  734  			break;
  735  		case HAMMER2_BREF_TYPE_DATA:
  736  			/*
  737  			 * Data elements have already been flushed via the
  738  			 * logical file buffer cache.  Their hash was set in
  739  			 * the bref by the vop_write code.  Do not re-dirty.
  740  			 *
  741  			 * Make sure any device buffer(s) have been flushed
  742  			 * out here (there aren't usually any to flush) XXX.
  743  			 */
  744  			break;
  745  		case HAMMER2_BREF_TYPE_INDIRECT:
  746  		case HAMMER2_BREF_TYPE_FREEMAP_NODE:
  747  		case HAMMER2_BREF_TYPE_FREEMAP_LEAF:
  748  			/*
  749  			 * Buffer I/O will be cleaned up when the volume is
  750  			 * flushed (but the kernel is free to flush it before
  751  			 * then, as well).
  752  			 */
  753  			hammer2_chain_setcheck(chain, chain->data);
  754  			break;
  755  		case HAMMER2_BREF_TYPE_DIRENT:
  756  			/*
  757  			 * A directory entry can use the check area to store
  758  			 * the filename for filenames <= 64 bytes, don't blow
  759  			 * it up!
  760  			 */
  761  			if (chain->bytes)
  762  				hammer2_chain_setcheck(chain, chain->data);
  763  			break;
  764  		case HAMMER2_BREF_TYPE_INODE:
  765  			/*
  766  			 * NOTE: We must call io_setdirty() to make any late
  767  			 *	 changes to the inode data, the system might
  768  			 *	 have already flushed the buffer.
  769  			 */
  770  			if (chain->data->ipdata.meta.op_flags &
  771  			    HAMMER2_OPFLAG_PFSROOT) {
  772  				/*
  773  				 * non-NULL pmp if mounted as a PFS.  We must
  774  				 * sync fields cached in the pmp? XXX
  775  				 */
  776  				hammer2_io_setdirty(chain->dio);
  777  				ipdata = &chain->data->ipdata;
  778  				if (chain->pmp)
  779  					ipdata->meta.pfs_inum =
  780  					    chain->pmp->inode_tid;
  781  			} else {
  782  				/* Can't be mounted as a PFS. */
  783  			}
  784  			hammer2_chain_setcheck(chain, chain->data);
  785  			break;
  786  		default:
  787  			hpanic("bad blockref type %d", chain->bref.type);
  788  			break;
  789  		}
  790  
  791  		/*
  792  		 * If the chain was destroyed try to avoid unnecessary I/O
  793  		 * that might not have yet occurred.  Remove the data range
  794  		 * from dedup candidacy and attempt to invalidation that
  795  		 * potentially dirty portion of the I/O buffer.
  796  		 */
  797  		if (chain->flags & HAMMER2_CHAIN_DESTROY)
  798  			hammer2_io_dedup_delete(hmp, chain->bref.type,
  799  			    chain->bref.data_off, chain->bytes);
```

### hammer2_flush.c: righe 1245-1390 (flush del dispositivo: fchain, vchain, VOP_FSYNC, intestazione)
```c
 1245  	chain = NULL; /* safety */
 1246  
 1247  	/*
 1248  	 * spmp transaction.  The super-root is never directly mounted so
 1249  	 * there shouldn't be any vnodes, let alone any dirty vnodes
 1250  	 * associated with it, so we shouldn't have to mess around with any
 1251  	 * vnode flushes here.
 1252  	 */
 1253  	hammer2_trans_init(hmp->spmp, HAMMER2_TRANS_ISFLUSH);
 1254  
 1255  	/*
 1256  	 * We must flush the superroot down to the PFS iroot.  Remember
 1257  	 * that hammer2_chain_setflush() stops at inode boundaries, so
 1258  	 * the pmp->iroot has been flushed and flagged down to the superroot,
 1259  	 * but the volume root (vchain) probably has not yet been flagged.
 1260  	 */
 1261  	if (hmp->spmp->iroot) {
 1262  		chain = hmp->spmp->iroot->cluster.array[0].chain;
 1263  		if (chain) {
 1264  			hammer2_chain_ref(chain);
 1265  			hammer2_chain_lock(chain, HAMMER2_RESOLVE_ALWAYS);
 1266  			flush_error |= hammer2_flush(chain,
 1267  			    HAMMER2_FLUSH_TOP | HAMMER2_FLUSH_INODE_STOP |
 1268  			    HAMMER2_FLUSH_FSSYNC);
 1269  			hammer2_chain_unlock(chain);
 1270  			hammer2_chain_drop(chain);
 1271  		}
 1272  	}
 1273  
 1274  	/*
 1275  	 * Media mounts have two 'roots', vchain for the topology
 1276  	 * and fchain for the free block table.  Flush both.
 1277  	 *
 1278  	 * Note that the topology and free block table are handled
 1279  	 * independently, so the free block table can wind up being
 1280  	 * ahead of the topology.  We depend on the bulk free scan
 1281  	 * code to deal with any loose ends.
 1282  	 *
 1283  	 * vchain and fchain do not error on-lock since their data does
 1284  	 * not have to be re-read from media.
 1285  	 */
 1286  	hammer2_chain_ref(&hmp->vchain);
 1287  	hammer2_chain_lock(&hmp->vchain, HAMMER2_RESOLVE_ALWAYS);
 1288  	hammer2_chain_ref(&hmp->fchain);
 1289  	hammer2_chain_lock(&hmp->fchain, HAMMER2_RESOLVE_ALWAYS);
 1290  	if (hmp->fchain.flags & HAMMER2_CHAIN_FLUSH_MASK) {
 1291  		/*
 1292  		 * This will also modify vchain as a side effect,
 1293  		 * mark vchain as modified now.
 1294  		 */
 1295  		hammer2_voldata_modify(hmp);
 1296  		chain = &hmp->fchain;
 1297  		flush_error |= hammer2_flush(chain, HAMMER2_FLUSH_TOP);
 1298  		KKASSERT(chain == &hmp->fchain);
 1299  	}
 1300  	hammer2_chain_unlock(&hmp->fchain);
 1301  	hammer2_chain_unlock(&hmp->vchain);
 1302  	hammer2_chain_drop(&hmp->fchain);
 1303  	/* vchain dropped down below */
 1304  
 1305  	hammer2_chain_lock(&hmp->vchain, HAMMER2_RESOLVE_ALWAYS);
 1306  	if (hmp->vchain.flags & HAMMER2_CHAIN_FLUSH_MASK) {
 1307  		chain = &hmp->vchain;
 1308  		flush_error |= hammer2_flush(chain, HAMMER2_FLUSH_TOP);
 1309  		KKASSERT(chain == &hmp->vchain);
 1310  	}
 1311  	hammer2_chain_unlock(&hmp->vchain);
 1312  	hammer2_chain_drop(&hmp->vchain);
 1313  
 1314  	/*
 1315  	 * We can't safely flush the volume header until we have
 1316  	 * flushed any device buffers which have built up.
 1317  	 *
 1318  	 * XXX this isn't being incremental
 1319  	 */
 1320  	TAILQ_FOREACH(e, &hmp->devvp_list, entry) {
 1321  		devvp = e->devvp;
 1322  		KKASSERT(devvp);
 1323  		vn_lock(devvp, LK_EXCLUSIVE | LK_RETRY);
 1324  		fsync_error = VOP_FSYNC(devvp, MNT_WAIT, 0);
 1325  		VOP_UNLOCK(devvp);
 1326  		if (fsync_error || flush_error)
 1327  			hprintf("fsync_error %d flush_error 0x%04x "
 1328  			    "device \"%s\"\n",
 1329  			    fsync_error, flush_error, e->path);
 1330  	}
 1331  
 1332  	/*
 1333  	 * The flush code sets CHAIN_VOLUMESYNC to indicate that the
 1334  	 * volume header needs synchronization via hmp->volsync.
 1335  	 *
 1336  	 * XXX synchronize the flag & data with only this flush
 1337  	 */
 1338  	if (fsync_error == 0 && flush_error == 0 &&
 1339  	    (hmp->vchain.flags & HAMMER2_CHAIN_VOLUMESYNC)) {
 1340  		/* Synchronize the disk before flushing the volume header. */
 1341  		cp = hmp->devvp->v_bufobj.bo_private;
 1342  		bio = g_alloc_bio();
 1343  		bio->bio_cmd = BIO_FLUSH;
 1344  		bio->bio_flags |= BIO_ORDERED;
 1345  		bio->bio_data = NULL;
 1346  		bio->bio_offset = cp->provider->mediasize;
 1347  		bio->bio_length = 0;
 1348  		bio->bio_done = NULL;
 1349  		bio->bio_caller1 = NULL;
 1350  		g_io_request(bio, cp);
 1351  		fsync_error = biowait(bio, "h2vol");
 1352  		g_destroy_bio(bio);
 1353  
 1354  		/*
 1355  		 * Then we can safely flush the version of the
 1356  		 * volume header synchronized by the flush code.
 1357  		 */
 1358  		j = hmp->volhdrno + 1;
 1359  		if (j < 0)
 1360  			j = 0;
 1361  		if (j >= HAMMER2_NUM_VOLHDRS)
 1362  			j = 0;
 1363  		if (j * HAMMER2_ZONE_BYTES64 + HAMMER2_SEGSIZE >
 1364  		    hmp->volsync.volu_size)
 1365  			j = 0;
 1366  		debug_hprintf("sync volhdr %d size %016llx\n",
 1367  		    j, (long long)hmp->volsync.volu_size);
 1368  
 1369  		blkno = ((off_t)j * HAMMER2_ZONE_BYTES64) / DEV_BSIZE;
 1370  		bp = getblk(hmp->devvp, blkno, HAMMER2_VOLUME_BYTES, 0, 0,
 1371  		    GB_NOWITNESS);	/* device buffer: see hammer2_bread() */
 1372  		atomic_clear_int(&hmp->vchain.flags, HAMMER2_CHAIN_VOLUMESYNC);
 1373  		bcopy(&hmp->volsync, bp->b_data, HAMMER2_VOLUME_BYTES);
 1374  		vol_error = bwrite(bp);
 1375  		hmp->volhdrno = j;
 1376  		if (vol_error)
 1377  			fsync_error = vol_error;
 1378  		else
 1379  			++hmp->volhdr_count;	/* see hammer2_ioctl_bulkfree_scan() */
 1380  	}
 1381  	if (flush_error)
 1382  		total_error = flush_error;
 1383  	if (fsync_error)
 1384  		total_error = hammer2_errno_to_error(fsync_error);
 1385  
 1386  	/* spmp trans */
 1387  	hammer2_trans_done(hmp->spmp, HAMMER2_TRANS_ISFLUSH);
 1388  skip:
 1389  	hammer2_xop_feed(&xop->head, NULL, clindex, total_error);
 1390  }
```

### vfs_vnops.c: vn_fsync_buf()
```c
 3247  int
 3248  vn_fsync_buf(struct vnode *vp, int waitfor)
 3249  {
 3250  	struct buf *bp, *nbp;
 3251  	struct bufobj *bo;
 3252  	struct mount *mp;
 3253  	int error, maxretry;
 3254  
 3255  	error = 0;
 3256  	maxretry = 10000;     /* large, arbitrarily chosen */
 3257  	mp = NULL;
 3258  	if (vp->v_type == VCHR) {
 3259  		VI_LOCK(vp);
 3260  		mp = vp->v_rdev->si_mountpt;
 3261  		VI_UNLOCK(vp);
 3262  	}
 3263  	bo = &vp->v_bufobj;
 3264  	BO_LOCK(bo);
 3265  loop1:
 3266  	/*
 3267  	 * MARK/SCAN initialization to avoid infinite loops.
 3268  	 */
 3269          TAILQ_FOREACH(bp, &bo->bo_dirty.bv_hd, b_bobufs) {
 3270  		bp->b_vflags &= ~BV_SCANNED;
 3271  		bp->b_error = 0;
 3272  	}
 3273  
 3274  	/*
 3275  	 * Flush all dirty buffers associated with a vnode.
 3276  	 */
 3277  loop2:
 3278  	TAILQ_FOREACH_SAFE(bp, &bo->bo_dirty.bv_hd, b_bobufs, nbp) {
 3279  		if ((bp->b_vflags & BV_SCANNED) != 0)
 3280  			continue;
 3281  		bp->b_vflags |= BV_SCANNED;
 3282  		if (BUF_LOCK(bp, LK_EXCLUSIVE | LK_NOWAIT, NULL)) {
 3283  			if (waitfor != MNT_WAIT)
 3284  				continue;
 3285  			if (BUF_LOCK(bp,
 3286  			    LK_EXCLUSIVE | LK_INTERLOCK | LK_SLEEPFAIL,
 3287  			    BO_LOCKPTR(bo)) != 0) {
 3288  				BO_LOCK(bo);
 3289  				goto loop1;
 3290  			}
 3291  			BO_LOCK(bo);
 3292  		}
 3293  		BO_UNLOCK(bo);
 3294  		KASSERT(bp->b_bufobj == bo,
 3295  		    ("bp %p wrong b_bufobj %p should be %p",
 3296  		    bp, bp->b_bufobj, bo));
 3297  		if ((bp->b_flags & B_DELWRI) == 0)
 3298  			panic("fsync: not dirty");
 3299  		if ((vp->v_object != NULL) && (bp->b_flags & B_CLUSTEROK)) {
 3300  			vfs_bio_awrite(bp);
 3301  		} else {
 3302  			bremfree(bp);
 3303  			bawrite(bp);
 3304  		}
 3305  		if (maxretry < 1000)
 3306  			pause("dirty", hz < 1000 ? 1 : hz / 1000);
 3307  		BO_LOCK(bo);
 3308  		goto loop2;
 3309  	}
 3310  
 3311  	/*
 3312  	 * If synchronous the caller expects us to completely resolve all
 3313  	 * dirty buffers in the system.  Wait for in-progress I/O to
 3314  	 * complete (which could include background bitmap writes), then
 3315  	 * retry if dirty blocks still exist.
 3316  	 */
 3317  	if (waitfor == MNT_WAIT) {
 3318  		bufobj_wwait(bo, 0, 0);
 3319  		if (bo->bo_dirty.bv_cnt > 0) {
 3320  			/*
 3321  			 * If we are unable to write any of these buffers
 3322  			 * then we fail now rather than trying endlessly
 3323  			 * to write them out.
 3324  			 */
 3325  			TAILQ_FOREACH(bp, &bo->bo_dirty.bv_hd, b_bobufs)
 3326  				if ((error = bp->b_error) != 0)
 3327  					break;
 3328  			if ((mp != NULL && mp->mnt_secondary_writes > 0) ||
 3329  			    (error == 0 && --maxretry >= 0))
 3330  				goto loop1;
 3331  			if (error == 0)
 3332  				error = EAGAIN;
 3333  		}
 3334  	}
 3335  	BO_UNLOCK(bo);
 3336  	if (error != 0)
 3337  		vn_printf(vp, "fsync: giving up on dirty (error = %d) ", error);
 3338  
 3339  	return (error);
 3340  }
```

## II.3 DragonFly master (sys/vfs/hammer2, scaricato il 25/11)

### dfly_hammer2_io.c: righe 170-360 (_hammer2_io_getblk)
```c
  170  }
  171  
  172  /*
  173   * Acquire the requested dio.  If DIO_GOOD is not set we must instantiate
  174   * a buffer.  If set the buffer already exists and is good to go.
  175   */
  176  hammer2_io_t *
  177  _hammer2_io_getblk(hammer2_dev_t *hmp, int btype, off_t lbase,
  178  		   int lsize, int op HAMMER2_IO_DEBUG_ARGS)
  179  {
  180  	hammer2_io_t *dio;
  181  	hammer2_off_t dev_pbase;
  182  	off_t peof;
  183  	uint64_t orefs;
  184  	uint64_t nrefs;
  185  	int isgood;
  186  	int error;
  187  	int hce;
  188  	int bflags;
  189  
  190  	bflags = ((btype == HAMMER2_BREF_TYPE_DATA) ? B_NOTMETA : 0);
  191  	bflags |= B_KVABIO;
  192  
  193  	KKASSERT((1 << (int)(lbase & HAMMER2_OFF_MASK_RADIX)) == lsize);
  194  
  195  	if (op == HAMMER2_DOP_READQ) {
  196  		dio = hammer2_io_alloc(hmp, lbase, btype, 0, &isgood);
  197  		if (dio == NULL)
  198  			return NULL;
  199  		op = HAMMER2_DOP_READ;
  200  	} else {
  201  		dio = hammer2_io_alloc(hmp, lbase, btype, 1, &isgood);
  202  	}
  203  
  204  	for (;;) {
  205  		orefs = dio->refs;
  206  		cpu_ccfence();
  207  
  208  		/*
  209  		 * Buffer is already good, handle the op and return.
  210  		 */
  211  		if (orefs & HAMMER2_DIO_GOOD) {
  212  			if (isgood == 0)
  213  				cpu_mfence();
  214  			bkvasync(dio->bp);
  215  
  216  			switch(op) {
  217  			case HAMMER2_DOP_NEW:
  218  				bzero(hammer2_io_data(dio, lbase), lsize);
  219  				/* fall through */
  220  			case HAMMER2_DOP_NEWNZ:
  221  				atomic_set_long(&dio->refs, HAMMER2_DIO_DIRTY);
  222  				break;
  223  			case HAMMER2_DOP_READ:
  224  			default:
  225  				/* nothing to do */
  226  				break;
  227  			}
  228  			DIO_RECORD(dio HAMMER2_IO_DEBUG_CALL);
  229  			return (dio);
  230  		}
  231  
  232  		/*
  233  		 * Try to own the DIO
  234  		 */
  235  		if (orefs & HAMMER2_DIO_INPROG) {
  236  			nrefs = orefs | HAMMER2_DIO_WAITING;
  237  			tsleep_interlock(dio, 0);
  238  			if (atomic_cmpset_64(&dio->refs, orefs, nrefs)) {
  239  				tsleep(dio, PINTERLOCKED, "h2dio", hz);
  240  			}
  241  			/* retry */
  242  		} else {
  243  			nrefs = orefs | HAMMER2_DIO_INPROG;
  244  			if (atomic_cmpset_64(&dio->refs, orefs, nrefs)) {
  245  				break;
  246  			}
  247  		}
  248  	}
  249  
  250  	/*
  251  	 * We break to here if GOOD is not set and we acquired INPROG for
  252  	 * the I/O.
  253  	 */
  254  	KKASSERT(dio->bp == NULL);
  255  	if (btype == HAMMER2_BREF_TYPE_DATA)
  256  		hce = hammer2_cluster_data_read;
  257  	else
  258  		hce = hammer2_cluster_meta_read;
  259  
  260  	error = 0;
  261  	dev_pbase = dio->pbase - dio->dbase;
  262  	if (dio->pbase == (lbase & ~HAMMER2_OFF_MASK_RADIX) &&
  263  	    dio->psize == lsize) {
  264  		switch(op) {
  265  		case HAMMER2_DOP_NEW:
  266  		case HAMMER2_DOP_NEWNZ:
  267  			dio->bp = getblk(dio->devvp,
  268  					 dev_pbase, dio->psize,
  269  					 GETBLK_KVABIO, 0);
  270  			if (op == HAMMER2_DOP_NEW) {
  271  				bkvasync(dio->bp);
  272  				bzero(dio->bp->b_data, dio->psize);
  273  			}
  274  			atomic_set_long(&dio->refs, HAMMER2_DIO_DIRTY);
  275  			break;
  276  		case HAMMER2_DOP_READ:
  277  		default:
  278  			KKASSERT(dio->bp == NULL);
  279  			if (hce > 0) {
  280  				/*
  281  				 * Synchronous cluster I/O for now.
  282  				 */
  283  				peof = (dio->pbase + HAMMER2_SEGMASK64) &
  284  				       ~HAMMER2_SEGMASK64;
  285  				peof -= dio->dbase;
  286  				error = cluster_readx(dio->devvp,
  287  						     peof, dev_pbase,
  288  						     dio->psize, bflags,
  289  						     dio->psize,
  290  						     HAMMER2_PBUFSIZE*hce,
  291  						     &dio->bp);
  292  			} else {
  293  				error = breadnx(dio->devvp, dev_pbase,
  294  						dio->psize, bflags,
  295  					        NULL, NULL, 0, &dio->bp);
  296  			}
  297  			break;
  298  		}
  299  	} else {
  300  		if (hce > 0) {
  301  			/*
  302  			 * Synchronous cluster I/O for now.
  303  			 */
  304  			peof = (dio->pbase + HAMMER2_SEGMASK64) &
  305  			       ~HAMMER2_SEGMASK64;
  306  			peof -= dio->dbase;
  307  			error = cluster_readx(dio->devvp,
  308  					      peof, dev_pbase, dio->psize,
  309  					      bflags,
  310  					      dio->psize, HAMMER2_PBUFSIZE*hce,
  311  					      &dio->bp);
  312  		} else {
  313  			error = breadnx(dio->devvp, dev_pbase,
  314  				        dio->psize, bflags,
  315  					NULL, NULL, 0, &dio->bp);
  316  		}
  317  		if (dio->bp) {
  318  			/*
  319  			 * Handle NEW flags
  320  			 */
  321  			switch(op) {
  322  			case HAMMER2_DOP_NEW:
  323  				bkvasync(dio->bp);
  324  				bzero(hammer2_io_data(dio, lbase), lsize);
  325  				/* fall through */
  326  			case HAMMER2_DOP_NEWNZ:
  327  				atomic_set_long(&dio->refs, HAMMER2_DIO_DIRTY);
  328  				break;
  329  			case HAMMER2_DOP_READ:
  330  			default:
  331  				break;
  332  			}
  333  
  334  			/*
  335  			 * Tell the kernel that the buffer cache is not
  336  			 * meta-data based on the btype.  This allows
  337  			 * swapcache to distinguish between data and
  338  			 * meta-data.
  339  			 */
  340  			switch(btype) {
  341  			case HAMMER2_BREF_TYPE_DATA:
  342  				dio->bp->b_flags |= B_NOTMETA;
  343  				break;
  344  			default:
  345  				break;
  346  			}
  347  		}
  348  	}
  349  
  350  	if (dio->bp) {
  351  		bkvasync(dio->bp);
  352  		BUF_KERNPROC(dio->bp);
  353  		dio->bp->b_flags &= ~B_AGE;
  354  		/* dio->bp->b_debug_info2 = dio; */
  355  	}
  356  	dio->error = error;
  357  
  358  	/*
  359  	 * Clear INPROG and WAITING, set GOOD wake up anyone waiting.
  360  	 */
```

### dfly_hammer2_io.c: righe 380-545 (_hammer2_io_putblk)
```c
  380  
  381  /*
  382   * Release our ref on *diop.
  383   *
  384   * On the 1->0 transition we clear DIO_GOOD, set DIO_INPROG, and dispose
  385   * of dio->bp.  Then we clean up DIO_INPROG and DIO_WAITING.
  386   */
  387  void
  388  _hammer2_io_putblk(hammer2_io_t **diop HAMMER2_IO_DEBUG_ARGS)
  389  {
  390  	hammer2_dev_t *hmp;
  391  	hammer2_io_t *dio;
  392  	struct buf *bp;
  393  	off_t pbase;
  394  	int psize;
  395  	int dio_limit;
  396  	uint64_t orefs;
  397  	uint64_t nrefs;
  398  
  399  	dio = *diop;
  400  	*diop = NULL;
  401  	hmp = dio->hmp;
  402  	DIO_RECORD(dio HAMMER2_IO_DEBUG_CALL);
  403  
  404  	KKASSERT((dio->refs & HAMMER2_DIO_MASK) != 0);
  405  
  406  	/*
  407  	 * Drop refs.
  408  	 *
  409  	 * On the 1->0 transition clear GOOD and set INPROG, and break.
  410  	 * On any other transition we can return early.
  411  	 */
  412  	for (;;) {
  413  		orefs = dio->refs;
  414  		cpu_ccfence();
  415  
  416  		if ((orefs & HAMMER2_DIO_MASK) == 1 &&
  417  		    (orefs & HAMMER2_DIO_INPROG) == 0) {
  418  			/*
  419  			 * Lastdrop case, INPROG can be set.  GOOD must be
  420  			 * cleared to prevent the getblk shortcut.
  421  			 */
  422  			nrefs = orefs - 1;
  423  			nrefs &= ~(HAMMER2_DIO_GOOD | HAMMER2_DIO_DIRTY);
  424  			nrefs |= HAMMER2_DIO_INPROG;
  425  			if (atomic_cmpset_64(&dio->refs, orefs, nrefs))
  426  				break;
  427  		} else if ((orefs & HAMMER2_DIO_MASK) == 1) {
  428  			/*
  429  			 * Lastdrop case, INPROG already set.  We must
  430  			 * wait for INPROG to clear.
  431  			 */
  432  			nrefs = orefs | HAMMER2_DIO_WAITING;
  433  			tsleep_interlock(dio, 0);
  434  			if (atomic_cmpset_64(&dio->refs, orefs, nrefs)) {
  435  				tsleep(dio, PINTERLOCKED, "h2dio", hz);
  436  			}
  437  			/* retry */
  438  		} else {
  439  			/*
  440  			 * Normal drop case.
  441  			 */
  442  			nrefs = orefs - 1;
  443  			if (atomic_cmpset_64(&dio->refs, orefs, nrefs))
  444  				return;
  445  			/* retry */
  446  		}
  447  		cpu_pause();
  448  		/* retry */
  449  	}
  450  
  451  	/*
  452  	 * Lastdrop (1->0 transition).  INPROG has been set, GOOD and DIRTY
  453  	 * have been cleared.  iofree_count has not yet been incremented,
  454  	 * note that another accessor race will decrement iofree_count so
  455  	 * we have to increment it regardless.
  456  	 * We can now dispose of the buffer.
  457  	 */
  458  	pbase = dio->pbase;
  459  	psize = dio->psize;
  460  	bp = dio->bp;
  461  	dio->bp = NULL;
  462  
  463  	if ((orefs & HAMMER2_DIO_GOOD) && bp) {
  464  		/*
  465  		 * Non-errored disposal of bp
  466  		 */
  467  		if (orefs & HAMMER2_DIO_DIRTY) {
  468  			dio_write_stats_update(dio, bp);
  469  
  470  			/*
  471  			 * Allows dirty buffers to accumulate and
  472  			 * possibly be canceled (e.g. by a 'rm'),
  473  			 * by default we will burst-write later.
  474  			 *
  475  			 * We generally do NOT want to issue an actual
  476  			 * b[a]write() or cluster_write() here.  Due to
  477  			 * the way chains are locked, buffers may be cycled
  478  			 * in and out quite often and disposal here can cause
  479  			 * multiple writes or write-read stalls.
  480  			 *
  481  			 * If FLUSH is set we do want to issue the actual
  482  			 * write.  This typically occurs in the write-behind
  483  			 * case when writing to large files.
  484  			 */
  485  			off_t peof;
  486  			int hce;
  487  			if (dio->refs & HAMMER2_DIO_FLUSH) {
  488  				if ((hce = hammer2_cluster_write) != 0) {
  489  					peof = (pbase + HAMMER2_SEGMASK64) &
  490  					       ~HAMMER2_SEGMASK64;
  491  					peof -= dio->dbase;
  492  					bp->b_flags |= B_CLUSTEROK;
  493  					cluster_write(bp, peof, psize, hce);
  494  				} else {
  495  					bp->b_flags &= ~B_CLUSTEROK;
  496  					bawrite(bp);
  497  				}
  498  			} else {
  499  				bp->b_flags &= ~B_CLUSTEROK;
  500  				bdwrite(bp);
  501  			}
  502  		} else if (bp->b_flags & (B_ERROR | B_INVAL | B_RELBUF)) {
  503  			brelse(bp);
  504  		} else {
  505  			bqrelse(bp);
  506  		}
  507  	} else if (bp) {
  508  		/*
  509  		 * Errored disposal of bp
  510  		 */
  511  		brelse(bp);
  512  	}
  513  
  514  	/*
  515  	 * Update iofree_count before disposing of the dio
  516  	 */
  517  	hmp = dio->hmp;
  518  	atomic_add_int(&hmp->iofree_count, 1);
  519  
  520  	/*
  521  	 * Clear INPROG, GOOD, and WAITING (GOOD should already be clear).
  522  	 *
  523  	 * Also clear FLUSH as it was handled above.
  524  	 */
  525  	for (;;) {
  526  		orefs = dio->refs;
  527  		cpu_ccfence();
  528  		nrefs = orefs & ~(HAMMER2_DIO_INPROG | HAMMER2_DIO_GOOD |
  529  				  HAMMER2_DIO_WAITING | HAMMER2_DIO_FLUSH);
  530  		if (atomic_cmpset_64(&dio->refs, orefs, nrefs)) {
  531  			if (orefs & HAMMER2_DIO_WAITING)
  532  				wakeup(dio);
  533  			break;
  534  		}
  535  		cpu_pause();
  536  	}
  537  
  538  	/*
  539  	 * We cache free buffers so re-use cases can use a shared lock, but
  540  	 * if too many build up we have to clean them out.
  541  	 */
  542  	dio_limit = hammer2_dio_limit;
  543  	if (dio_limit < 256)
  544  		dio_limit = 256;
  545  	if (dio_limit > 1024*1024)
```

### dfly_hammer2_flush.c: righe 850-905 (flush_core: setcheck)
```c
  850  			}
  851  			hmp->volsync = hmp->voldata;
  852  			atomic_set_int(&chain->flags, HAMMER2_CHAIN_VOLUMESYNC);
  853  			hammer2_voldata_unlock(hmp);
  854  			hammer2_chain_unlock(&hmp->fchain);
  855  			break;
  856  		case HAMMER2_BREF_TYPE_DATA:
  857  			/*
  858  			 * Data elements have already been flushed via the
  859  			 * logical file buffer cache.  Their hash was set in
  860  			 * the bref by the vop_write code.  Do not re-dirty.
  861  			 *
  862  			 * Make sure any device buffer(s) have been flushed
  863  			 * out here (there aren't usually any to flush) XXX.
  864  			 */
  865  			break;
  866  		case HAMMER2_BREF_TYPE_INDIRECT:
  867  		case HAMMER2_BREF_TYPE_FREEMAP_NODE:
  868  		case HAMMER2_BREF_TYPE_FREEMAP_LEAF:
  869  			/*
  870  			 * Buffer I/O will be cleaned up when the volume is
  871  			 * flushed (but the kernel is free to flush it before
  872  			 * then, as well).
  873  			 */
  874  			hammer2_chain_setcheck(chain, chain->data);
  875  			break;
  876  		case HAMMER2_BREF_TYPE_DIRENT:
  877  			/*
  878  			 * A directory entry can use the check area to store
  879  			 * the filename for filenames <= 64 bytes, don't blow
  880  			 * it up!
  881  			 */
  882  			if (chain->bytes)
  883  				hammer2_chain_setcheck(chain, chain->data);
  884  			break;
  885  		case HAMMER2_BREF_TYPE_INODE:
  886  			/*
  887  			 * NOTE: We must call io_setdirty() to make any late
  888  			 *	 changes to the inode data, the system might
  889  			 *	 have already flushed the buffer.
  890  			 */
  891  			if (chain->data->ipdata.meta.op_flags &
  892  			    HAMMER2_OPFLAG_PFSROOT) {
  893  				/*
  894  				 * non-NULL pmp if mounted as a PFS.  We must
  895  				 * sync fields cached in the pmp? XXX
  896  				 */
  897  				hammer2_inode_data_t *ipdata;
  898  
  899  				hammer2_io_setdirty(chain->dio);
  900  				ipdata = &chain->data->ipdata;
  901  				if (chain->pmp) {
  902  					ipdata->meta.pfs_inum =
  903  						chain->pmp->inode_tid;
  904  				}
  905  			} else {
```

### dfly_hammer2_flush.c: righe 1420-1500 (flush del dispositivo)
```c
 1420  	 * Note that the topology and free block table are handled
 1421  	 * independently, so the free block table can wind up being
 1422  	 * ahead of the topology.  We depend on the bulk free scan
 1423  	 * code to deal with any loose ends.
 1424  	 *
 1425  	 * vchain and fchain do not error on-lock since their data does
 1426  	 * not have to be re-read from media.
 1427  	 */
 1428  	hammer2_chain_ref(&hmp->vchain);
 1429  	hammer2_chain_lock(&hmp->vchain, HAMMER2_RESOLVE_ALWAYS);
 1430  	hammer2_chain_ref(&hmp->fchain);
 1431  	hammer2_chain_lock(&hmp->fchain, HAMMER2_RESOLVE_ALWAYS);
 1432  	if (hmp->fchain.flags & HAMMER2_CHAIN_FLUSH_MASK) {
 1433  		/*
 1434  		 * This will also modify vchain as a side effect,
 1435  		 * mark vchain as modified now.
 1436  		 */
 1437  		hammer2_voldata_modify(hmp);
 1438  		chain = &hmp->fchain;
 1439  		flush_error |= hammer2_flush(chain, HAMMER2_FLUSH_TOP);
 1440  		KKASSERT(chain == &hmp->fchain);
 1441  	}
 1442  	hammer2_chain_unlock(&hmp->fchain);
 1443  	hammer2_chain_unlock(&hmp->vchain);
 1444  	hammer2_chain_drop(&hmp->fchain);
 1445  	/* vchain dropped down below */
 1446  
 1447  	hammer2_chain_lock(&hmp->vchain, HAMMER2_RESOLVE_ALWAYS);
 1448  	if (hmp->vchain.flags & HAMMER2_CHAIN_FLUSH_MASK) {
 1449  		chain = &hmp->vchain;
 1450  		flush_error |= hammer2_flush(chain, HAMMER2_FLUSH_TOP);
 1451  		KKASSERT(chain == &hmp->vchain);
 1452  	}
 1453  	hammer2_chain_unlock(&hmp->vchain);
 1454  	hammer2_chain_drop(&hmp->vchain);
 1455  
 1456  	/*
 1457  	 * We can't safely flush the volume header until we have
 1458  	 * flushed any device buffers which have built up.
 1459  	 *
 1460  	 * XXX this isn't being incremental
 1461  	 */
 1462  	TAILQ_FOREACH(e, &hmp->devvpl, entry) {
 1463  		devvp = e->devvp;
 1464  		KKASSERT(devvp);
 1465  		vn_lock(devvp, LK_EXCLUSIVE | LK_RETRY);
 1466  		fsync_error = VOP_FSYNC(devvp, MNT_WAIT, 0);
 1467  		vn_unlock(devvp);
 1468  		if (fsync_error || flush_error) {
 1469  			kprintf("hammer2: sync error fsync=%d h2flush=0x%04x dev=%s\n",
 1470  				fsync_error, flush_error, e->path);
 1471  		}
 1472  	}
 1473  
 1474  	/*
 1475  	 * The flush code sets CHAIN_VOLUMESYNC to indicate that the
 1476  	 * volume header needs synchronization via hmp->volsync.
 1477  	 *
 1478  	 * XXX synchronize the flag & data with only this flush XXX
 1479  	 */
 1480  	if (fsync_error == 0 && flush_error == 0 &&
 1481  	    (hmp->vchain.flags & HAMMER2_CHAIN_VOLUMESYNC)) {
 1482  		struct buf *bp;
 1483  		int vol_error = 0;
 1484  
 1485  		/*
 1486  		 * Synchronize the disk before flushing the volume
 1487  		 * header.
 1488  		 */
 1489  		bp = getpbuf(NULL);
 1490  		bp->b_bio1.bio_offset = 0;
 1491  		bp->b_bufsize = 0;
 1492  		bp->b_bcount = 0;
 1493  		bp->b_cmd = BUF_CMD_FLUSH;
 1494  		bp->b_bio1.bio_done = biodone_sync;
 1495  		bp->b_bio1.bio_flags |= BIO_SYNC;
 1496  		vn_strategy(hmp->devvp, &bp->b_bio1);
 1497  		fsync_error = biowait(&bp->b_bio1, "h2vol");
 1498  		relpbuf(bp, NULL);
 1499  
 1500  		/*
```

## II.4 Script DTrace

### /mnt/linuxulator2/vm/hammer2/banco/g0/misura_ordine3.sh
```sh
#!/bin/sh
# misura_ordine3.sh -- (corsa 3: anche le cancellazioni, e le scritture disallineate) DENTRO la VM: un blocco INDIRETTO da 16 KiB riferito dall'intestazione N arriva sul disco
# DOPO N?  Corsa 2 della misura dell'ordine (la corsa 1 contava anche i blocchi superati).
#   pend[dev,b]   blocco b (data_off & ~0x3f) di un indiretto da 16 KiB: hs+1 al setcheck (l'intestazione che
#                 deve seguirlo)
#   superato      la catena entra in hammer2_chain_modify mentre pend[dev,b] > hs (la sua intestazione non e' ancora
#                 scritta): l'intestazione riferira' la copia nuova, b non deve andare sul disco -> pend = 0
#   TARDI3        bufwrite del buffer da 64 KiB che contiene b con hs >= pend[dev,b]: b e' andato sul disco dopo
#                 un'intestazione che lo riferiva
# Previsioni: registri/crash-g0-500-k14-20261125/PREVISIONI-ordine.txt (corsa 2).
# Carico = crash_carico.sh, senza crash. Uso: sh misura_ordine2.sh [secondi] [giro-fittizio]   [claude 25/11/2026]
set -u
SEC=${1:-300}
GIRO=${2:-9987}
G=/root/g0
OUT=$G/crash/ordine3-$(date +%Y%m%d-%H%M%S)
kldstat -q -m dtrace || kldload dtraceall
for c in a:vtbd1 b:vtbd2; do
	m="/mnt/h2${c%%:*}"; d="/dev/${c#*:}"
	mount | grep -q " on $m " || mount_hammer2 "$d@DATA" "$m" || { echo "mount fallito $m"; exit 1; }
done
dtrace -q -x dynvarsize=128m -o "$OUT.dtrace.txt" -n '
long hs[struct vnode *];
int dev[struct vnode *];
long pend[struct vnode *, long];
fbt::hammer2_chain_setcheck:entry, fbt::hammer2_chain_modify:entry
{
	this->c = (hammer2_chain_t *)arg0;
	this->ind = this->c->bref.type == 2 && (this->c->bref.data_off & 0x3f) == 14;
	this->v = this->c->hmp->devvp;
	this->b = (long)(this->c->bref.data_off & ~0x3fULL);
}
fbt::hammer2_chain_setcheck:entry
/this->ind/
{ dev[this->v] = 1; @n["setcheck di indiretti 16K"] = count(); }
fbt::hammer2_chain_setcheck:entry
/this->ind && pend[this->v, this->b] == 0/
{ pend[this->v, this->b] = hs[this->v] + 1; }
fbt::hammer2_chain_modify:entry
/this->ind && pend[this->v, this->b] != 0 && pend[this->v, this->b] > hs[this->v]/
{ pend[this->v, this->b] = 0; @n["superati prima della loro intestazione"] = count(); }
fbt::_hammer2_chain_delete_helper:entry
{
	this->d = (hammer2_chain_t *)arg1;
	this->dind = this->d->bref.type == 2 && (this->d->bref.data_off & 0x3f) == 14;
	this->dv = this->d->hmp->devvp;
	this->db = (long)(this->d->bref.data_off & ~0x3fULL);
}
fbt::_hammer2_chain_delete_helper:entry
/this->dind && pend[this->dv, this->db] != 0 && pend[this->dv, this->db] > hs[this->dv]/
{ pend[this->dv, this->db] = 0; @n["cancellati prima della loro intestazione"] = count(); }
fbt::bufwrite:entry
{ this->h = 0; this->w = args[0]->b_vp; this->q = (long)(args[0]->b_lblkno * 512); }
fbt::bufwrite:entry
/dev[this->w] && (this->q & 0xffff) != 0/
{ @n["bufwrite DISALLINEATE (offset non multiplo di 64K)"] = count(); @st[args[0]->b_bcount, stack(16)] = count(); }
fbt::bufwrite:entry
/dev[this->w] && args[0]->b_bcount == 65536 && (args[0]->b_lblkno == 0 || args[0]->b_lblkno == 4194304 ||
  args[0]->b_lblkno == 8388608 || args[0]->b_lblkno == 12582912)/
{ this->h = 1; hs[this->w]++; @n["intestazioni"] = count(); }
fbt::bufwrite:entry
/dev[this->w] && !this->h && args[0]->b_bcount != 65536/
{ @n["scritture NON da 64 KiB (non controllate)"] = count(); }
fbt::bufwrite:entry
/dev[this->w] && !this->h && pend[this->w, this->q] != 0 && hs[this->w] >= pend[this->w, this->q]/
{ @n["TARDI3"] = count(); printf("TARDI3 %d blocco %x atteso-prima-di %d scritte %d\n", timestamp / 1000,
  this->q, pend[this->w, this->q], hs[this->w]); }
fbt::bufwrite:entry
/dev[this->w] && !this->h && pend[this->w, this->q + 0x4000] != 0 && hs[this->w] >= pend[this->w, this->q + 0x4000]/
{ @n["TARDI3"] = count(); printf("TARDI3 %d blocco %x atteso-prima-di %d scritte %d\n", timestamp / 1000,
  this->q + 0x4000, pend[this->w, this->q + 0x4000], hs[this->w]); }
fbt::bufwrite:entry
/dev[this->w] && !this->h && pend[this->w, this->q + 0x8000] != 0 && hs[this->w] >= pend[this->w, this->q + 0x8000]/
{ @n["TARDI3"] = count(); printf("TARDI3 %d blocco %x atteso-prima-di %d scritte %d\n", timestamp / 1000,
  this->q + 0x8000, pend[this->w, this->q + 0x8000], hs[this->w]); }
fbt::bufwrite:entry
/dev[this->w] && !this->h && pend[this->w, this->q + 0xc000] != 0 && hs[this->w] >= pend[this->w, this->q + 0xc000]/
{ @n["TARDI3"] = count(); printf("TARDI3 %d blocco %x atteso-prima-di %d scritte %d\n", timestamp / 1000,
  this->q + 0xc000, pend[this->w, this->q + 0xc000], hs[this->w]); }
fbt::bufwrite:entry
/dev[this->w] && !this->h/
{
	pend[this->w, this->q] = 0; pend[this->w, this->q + 0x4000] = 0;
	pend[this->w, this->q + 0x8000] = 0; pend[this->w, this->q + 0xc000] = 0;
}
tick-1s /++n == '"$SEC"'/ { exit(0); }
END { printa("%-55s %@d\n", @n); trunc(@st, 6); printa(@st); }
' &
DT=$!
sleep 3
sh "$G/crash_carico.sh" "$GIRO" > "$OUT.marcatori-grezzi.txt" 2>&1 &
CARICO=$!
wait $DT
kill $CARICO 2>/dev/null
pkill -f '^/root/g0/src/fsx/fsx -q -S 0' ; pkill -f '^/bin/sh -c while :; do cp -R' ; pkill -f '^/bin/sh -c while :; do hammer2 bulkfree'
pkill -x fsx; sleep 3
for m in /mnt/h2a /mnt/h2b; do umount "$m" || echo "SMONTAGGIO FALLITO $m"; done
echo "registro: $OUT.dtrace.txt"
grep -v '^TARDI3 ' "$OUT.dtrace.txt"
echo "righe TARDI3: $(grep -c '^TARDI3 ' "$OUT.dtrace.txt")"
grep '^TARDI3 ' "$OUT.dtrace.txt" | head -5
```

### /mnt/linuxulator2/vm/hammer2/banco/g0/misura_dirty2.sh
```sh
#!/bin/sh
# misura_dirty2.sh -- DENTRO la VM: scritture perse per un DIRTY cancellato (ipotesi del giro 3012), definizione
# esatta. sd[dio] = 1 al ritorno di hammer2_io_setdirty. Dentro hammer2_io_putblk (self->dio dall'ingresso al
# ritorno) il rilascio finale chiama bdwrite/bawrite/cluster_write se DIRTY c'e' (sd = 0), bqrelse/brelse se
# no: bqrelse/brelse con sd[dio] = 1 = buffer modificato rilasciato PULITO = scrittura persa.
# Previsioni: registri/crash-g0-500-k13-20261125/PREVISIONI-dirty.txt (corsa 2).
# Carico = crash_carico.sh, senza crash. Uso: sh misura_dirty2.sh [secondi] [giro-fittizio]   [claude 25/11/2026]
set -u
SEC=${1:-300}
GIRO=${2:-9999}
G=/root/g0
OUT=$G/crash/dirty2-$(date +%Y%m%d-%H%M%S)
kldstat -q -m dtrace || kldload dtraceall
for c in a:vtbd1 b:vtbd2; do
	m="/mnt/h2${c%%:*}"; d="/dev/${c#*:}"
	mount | grep -q " on $m " || mount_hammer2 "$d@DATA" "$m" || { echo "mount fallito $m"; exit 1; }
done
dtrace -Z -q -x dynvarsize=64m -o "$OUT.dtrace.txt" -n '
self hammer2_io_t *sdio;
self hammer2_io_t *pdio;
int sd[hammer2_io_t *];
fbt::hammer2_io_setdirty:entry
{ self->sdio = (hammer2_io_t *)arg0; @n["setdirty"] = count(); }
fbt::hammer2_io_setdirty:return
/self->sdio/
{ sd[self->sdio] = 1; self->sdio = 0; }
fbt::hammer2_io_putblk:entry
{ self->pdio = *(hammer2_io_t **)arg0; }
fbt::bdwrite:entry, fbt::bawrite:entry, fbt::cluster_write:entry
/self->pdio/
{ sd[self->pdio] = 0; @n["rilascio finale SCRITTO (bdwrite/bawrite/cluster)"] = count(); }
fbt::bqrelse:entry, fbt::brelse:entry
/self->pdio && sd[self->pdio]/
{
	@n["E1 rilascio finale PULITO dopo setdirty (scrittura persa)"] = count();
	printf("PERSA %d dio %p pbase %x %s\n", timestamp / 1000, self->pdio, self->pdio->pbase, probefunc);
	sd[self->pdio] = 0;
}
fbt::bqrelse:entry, fbt::brelse:entry
/self->pdio/
{ @n["rilascio finale pulito (totale)"] = count(); }
fbt::hammer2_io_putblk:return
/self->pdio/
{ self->pdio = 0; }
tick-1s /++n == '"$SEC"'/ { exit(0); }
END { printa("%-58s %@d\n", @n); }
' &
DT=$!
sleep 3
sh "$G/crash_carico.sh" "$GIRO" > "$OUT.marcatori-grezzi.txt" 2>&1 &
CARICO=$!
wait $DT
kill $CARICO 2>/dev/null
pkill -f '^/root/g0/src/fsx/fsx -q -S 0' ; pkill -f '^/bin/sh -c while :; do cp -R' ; pkill -f '^/bin/sh -c while :; do hammer2 bulkfree'
pkill -x fsx; sleep 3
for m in /mnt/h2a /mnt/h2b; do umount "$m" || echo "SMONTAGGIO FALLITO $m"; done
echo "registro: $OUT.dtrace.txt"
grep -v '^PERSA ' "$OUT.dtrace.txt"
echo "righe PERSA: $(grep -c '^PERSA ' "$OUT.dtrace.txt")"
```

## II.5 Previsioni ed esiti (testi integrali)

### /mnt/linuxulator2/vm/hammer2/registri/crash-g0-500-k14-20261125/PREVISIONI-ordine.txt
```
Ordine blocco -> intestazione (ipotesi dei giri 3012/4047), previsioni scritte PRIMA della misura -- 25/11/2026 [claude]
Contesto: il #14 (DIRTY sotto lock, 3832 -> 0 rilasci puliti dopo setdirty) NON ha tolto il guasto: giro 4047 =
stesso schema del 3012 (vtbd1, zona PENULTIMA, indiretti con checksum sbagliato). L'attribuzione del 3012 al DIRTY
perso era incompleta o sbagliata.
Ipotesi: un buffer diventa scrittura differita (bdwrite) solo all'ULTIMO rilascio del dio; se al VOP_FSYNC(devvp)
prima dell'intestazione un altro thread tiene ancora il dio (catena bloccata), il buffer non e' nella lista dei
sporchi e l'intestazione va sul disco prima del blocco che riferisce.
Misura: banco/g0/misura_ordine.sh, 300 s di crash_carico senza crash, kernel #14.
O1 (media) TARDI > 0: blocchi passati da setcheck per l'intestazione N scritti DOPO N.
   Se TARDI = 0 l'ipotesi e' falsa (o la misura non la vede): si cerca altrove (prossimo passo: confrontare il
   contenuto dei blocchi del 4047 come per il 3012).
O2 (nessun valore) distribuzione dei buffer ancora pendenti a ogni intestazione.
Limite noto: un setcheck di un flush concorrente di un'altra PFS fra l'fsync e l'intestazione darebbe un TARDI
che non riguarda quell'intestazione: se TARDI > 0 si guarda chi tiene il dio (pila) prima di concludere.

== Corsa 1 (14:48-14:53, #14, 300 s): TARDI = 10 808 su 1 820 380 setcheck, 1662 intestazioni ==
NON conclusiva: un blocco passato da setcheck e poi modificato di nuovo (COW) PRIMA della sua intestazione e'
superato (l'intestazione riferisce la copia nuova): non deve andare sul disco, ma restava pendente -> falsi TARDI.
Buffer pendenti a ogni intestazione: per lo piu' 512-4096.

== Corsa 2, previsioni scritte PRIMA ==
Solo INDIRECT (bref.type 2) da 16 KiB, seguiti per blocco; un blocco esce dai pendenti se la sua catena entra in
hammer2_chain_modify prima che la sua intestazione sia scritta (superato); bufwrite di un buffer da 64 KiB azzera i
4 blocchi da 16 KiB che contiene.
O1' (media) TARDI2 > 0 (blocco indiretto scritto DOPO un'intestazione che lo riferiva). TARDI2 = 0 -> la corsa 1
    erano blocchi superati e l'ipotesi dell'ordine e' falsa per gli indiretti.

== Corsa 2 (14:54-15:00, #14): 291 righe TARDI2 su 54 242 setcheck di indiretti 16K, 8221 superati, 1402 intest. ==
Da verificare prima di crederci: (a) i blocchi CANCELLATI prima della loro intestazione (rm -rf del rumore) non
sono riferiti ma restavano pendenti -> possibili falsi TARDI2; (b) le scritture segnalate partono da offset NON
allineati a 64 KiB (es. 0x26338000), mentre i dio sono allineati a 64 KiB: buffer di dispositivo sovrapposti?
(stessi byte in due buffer = scritture vecchie che coprono le nuove).

== Corsa 3, previsioni scritte PRIMA ==
Come la 2, piu': pend azzerato anche in _hammer2_chain_delete_helper (arg1 = catena) se la sua intestazione non e'
ancora scritta; conteggio e pile (stack 16) delle bufwrite sul devvp di HAMMER2 con offset NON multiplo di 64 KiB.
O3 (media) esistono bufwrite disallineate sul devvp; le loro pile dicono chi le crea.
O4 (nessun valore) TARDI3 dopo la correzione delle cancellazioni (se resta > 0 l'ordine e' violato davvero).

== ESITO corsa 3 (15:01-15:06, #14) ==
O3 SMENTITA: 0 bufwrite disallineate sul devvp (gli offset «strani» della corsa 2 erano q+0x8000, lo slot del
blocco, letto male da me).
TARDI3 = 189 (tolti 6436 superati e 15 035 cancellati prima della loro intestazione), su 45 791 setcheck di
indiretti 16K e 1132 intestazioni. Ritardo (intestazioni scritte - attesa): 183 casi 0 (ambigui: un flush di PFS
concorrente col flush del volume puo' far entrare il blocco nell'intestazione dopo); 6 casi 28, 28, 45, 56, 56, 58
= indiretti mai modificati ne' cancellati, riferiti da decine di intestazioni, scritti SECONDI dopo.
Meccanismo (dal codice): vn_fsync_buf(MNT_WAIT) ATTENDE i buffer bloccati (LK_SLEEPFAIL), ma un buffer modificato
mentre il dio e' riferito ha DIRTY solo in dio->refs e non e' B_DELWRI: non e' nella lista dei sporchi, l'fsync
prima dell'intestazione non lo vede. Il bdwrite avviene solo all'ultimo rilascio del dio. DragonFly: stesso disegno
(BUF_KERNPROC, bdwrite all'ultimo rilascio).
```

### /mnt/linuxulator2/vm/hammer2/registri/crash-g0-500-k13-20261125/PREVISIONI-dirty.txt
```
Bit DIRTY perso nei dio (ipotesi del giro 3012), previsioni scritte PRIMA della misura -- 25/11/2026 [claude]
Ipotesi: hammer2_io_setdirty/bdwrite/bawrite/bwrite fanno atomic_set_32(&dio->refs, DIRTY..) SENZA dio->lock,
mentre getblk/putblk/hash_lookup/hash_enter fanno refs++/--/|=/&= NON atomici (sotto dio->lock, hash_enter
neanche quello): un RMW concorrente cancella il DIRTY appena acceso; il buffer viene rilasciato pulito e mai
scritto. chain_modify (COW di una catena esistente) = io_bread del blocco NUOVO + bcopy + setdirty: se il DIRTY
si perde, sul disco resta il contenuto precedente del blocco (osservato a 0x2c534000).
Misura: banco/g0/misura_dirty.sh, 600 s di crash_carico senza crash, kernel #13 (difetto presente).
  sd[dio] = 1 al RITORNO di hammer2_io_setdirty; a ogni hammer2_io_putblk:entry con sd[dio] e senza DIRTY in
  dio->refs -> PERSO; sd azzerato all'ultimo rilascio (refs & 0xFFFFFF == 1).
D1 (media) PERSO > 0 in 600 s sul #13. Se PERSO = 0 l'ipotesi NON e' confermata da questa misura (puo' essere
   troppo rara): si resta alla dimostrazione dal codice e al ciclo dei crash.
D2 (nessun valore) quante chiamate a setdirty e quanti ultimi rilasci con DIRTY (denominatori).
Dopo la correzione (kernel #14: ogni modifica di refs sotto dio->lock): D3 (dura) PERSO = 0 nella stessa misura.

== Corsa 1 (13:39-13:49, #13): D1 = 11 966 «PERSO» su 21 147 730 setdirty e 170 015 643 putblk ==
NON conclusiva: il test decide «ultimo rilascio» leggendo refs SENZA lock all'ingresso di putblk; con due rilasci
concorrenti nessuno vede 1, sd non si azzera e un uso successivo (anche una lettura) risulta PERSO: falsi positivi.

== Corsa 2, definizione esatta, previsioni scritte PRIMA ==
Dentro putblk (self->dio dall'ingresso al ritorno): bdwrite/bawrite/cluster_write_vn = DIRTY consumato (sd=0);
bqrelse/brelse con sd[dio]=1 = buffer rilasciato PULITO dopo un setdirty mai scritto = scrittura persa VERA.
E1 (media) E1 > 0 in 300 s sul #13 (conferma il meccanismo). E1 = 0 -> ipotesi NON confermata (resta il codice).
E2 (dura, poi) sul #14 E1 = 0 nella stessa misura.

== ESITO corsa 2 (13:50-13:55, #13, 300 s): E1 CONFERMATA ==
E1 = 3832 rilasci finali PULITI di dio con setdirty mai scritto, su 8 802 723 setdirty, 6 483 257 rilasci finali
scritti e 50 679 627 rilasci finali puliti. (hash_cleanup non tocca i buffer: dentro putblk bqrelse/brelse vengono
solo dal rilascio finale.) Perche' quasi mai un fsck sporco: il buffer da 64 KiB resta in cache col contenuto
giusto e viene scritto per intero alla prossima modifica di un'altra catena dello stesso buffer; il danno resta solo
se il buffer pulito esce dalla cache o se un crash arriva prima, con un'intestazione che riferisce il blocco.

== ESITO corsa 3 (13:59-14:04, kernel #14, 300 s): E2 CONFERMATA ==
E1 = 0 (nessuna riga PERSA) su 9 093 905 setdirty, 6 414 722 rilasci finali scritti, 52 396 985 rilasci finali
puliti (denominatori come sul #13). Console: 0 panic, 0 LOR. Dopo: fsck -f rc=0 x2 (la zona guasta del giro 3012
sovrascritta), 643/643 marcatori.
```

### Righe TARDI3 con ritardo > 0 (registro completo: registri/crash-g0-500-k14-20261125/ordine3-k14.dtrace.txt)
```
TARDI3 20538969887 blocco 19bcc000 atteso-prima-di 31 scritte 89
TARDI3 20595874631 blocco 24a68000 atteso-prima-di 243 scritte 271
TARDI3 20595874634 blocco 24a6c000 atteso-prima-di 243 scritte 271
TARDI3 20631245017 blocco 24884000 atteso-prima-di 333 scritte 378
TARDI3 20669546267 blocco 202c8000 atteso-prima-di 435 scritte 491
TARDI3 20669546270 blocco 202cc000 atteso-prima-di 435 scritte 491
```

### Prime 20 righe TARDI3 con ritardo 0
```
TARDI3 20525361591 blocco 20be0000 atteso-prima-di 46 scritte 46
TARDI3 20525361595 blocco 20be4000 atteso-prima-di 46 scritte 46
TARDI3 20525361596 blocco 20be8000 atteso-prima-di 46 scritte 46
TARDI3 20525361598 blocco 20bec000 atteso-prima-di 46 scritte 46
TARDI3 20525361618 blocco 20bf0000 atteso-prima-di 46 scritte 46
TARDI3 20525361619 blocco 20bf4000 atteso-prima-di 46 scritte 46
TARDI3 20525361620 blocco 20bf8000 atteso-prima-di 46 scritte 46
TARDI3 20525361620 blocco 20bfc000 atteso-prima-di 46 scritte 46
TARDI3 20525361640 blocco 24800000 atteso-prima-di 46 scritte 46
TARDI3 20525361641 blocco 24804000 atteso-prima-di 46 scritte 46
TARDI3 20525361642 blocco 24808000 atteso-prima-di 46 scritte 46
TARDI3 20525361642 blocco 2480c000 atteso-prima-di 46 scritte 46
TARDI3 20525361659 blocco 24810000 atteso-prima-di 46 scritte 46
TARDI3 20525361660 blocco 24814000 atteso-prima-di 46 scritte 46
TARDI3 20525361661 blocco 24818000 atteso-prima-di 46 scritte 46
TARDI3 20525361662 blocco 2481c000 atteso-prima-di 46 scritte 46
TARDI3 20534126841 blocco 19560000 atteso-prima-di 72 scritte 72
TARDI3 20534126844 blocco 19564000 atteso-prima-di 72 scritte 72
TARDI3 20534126846 blocco 19568000 atteso-prima-di 72 scritte 72
TARDI3 20534126859 blocco 19574000 atteso-prima-di 72 scritte 72
```

## II.6 Analisi dei giri

### /mnt/linuxulator2/vm/hammer2/registri/crash-g0-500-k13-20261125/ANALISI-giro-3012.md
```markdown
# Giro 3012 (25/11/2026 13:27, kernel #13 b0e0cb29e): SCRITTURA PERSA di un indiretto registrato — analisi [claude]

Ciclo crash-g0-500-k13-20261125, 11 giri puliti prima (3001-3011).

## Fatti (OSS)
- fsck -f vtbd1 (h2a: marcatori con fsync + rumore cp -R/rm -rf di /usr/share/man) rc=1, SOLO zona 0:
  `2c53400e indirect f800000000000000/59 Bad XXHASH64` e `2c62000e indirect 8000000000000000/57 Bad XXHASH64`.
  vtbd2 pulito. Volumi NON montati (correzione di crash_verifica). Copia di prova (sha256 identico, 444):
  /mnt/da0p2/Backup/vm/hammer2-immagini/disco-h2-g0a-giro3012-20261125.img
  sha256 64ceb605d801c36e06e3bdc0d313f45aa69e3a10f9acc8f06eb9289246be3831.
- Intestazioni (show-3012-vtbd1.txt): zona 2 fb92, zona 3 fb93, zona 0 fb94, zona 1 fb95 (migliore). La zona
  guasta e' la PENULTIMA.
- Directory inode 0x741842 (man3 del rumore), indirect.127 chiave f800000000000000/59, una copia per zona (COW):
    fb92 0x2c3f8000   fb93 0x2c4f4000   fb94 0x2c534000 (FAILED, atteso f04b9eca.. letto fd644580..)   fb95 0x2c6c0000
- Freemap segmento 0x2c400000, parola 2 (elementi 64-95), elemento 77 = 0x2c534000 (bit 26-27):
    fb92 0x33000000 -> 00 (libero)   fb93 0x33000fff -> 00   fb94 ffff.. -> 11   fb95 ffff.. -> 11
- Contenuto ATTUALE di 0x2c534000 (blockref_tid.py sui blocchi estratti dalla copia): 79 blockref, mirror_tid max
  fa0e, modify_tid max 719f060 = un indiretto VECCHIO (~390 sync prima). Le copie buone: fb92 max fb92/72ace99,
  fb93 max fb93/72ae059, fb95 max fb95/72af9dd. Il secondo errore (2c62000e) sta sotto il primo (letto dal
  contenuto vecchio).

## Ricostruzione (INF)
0x2c534000 era libero a fb93, allocato per indirect.127 nel flush di fb94, e l'intestazione fb94 lo riferisce col
checksum del contenuto nuovo; ma il contenuto nuovo NON e' mai stato scritto sul disco: c'e' ancora quello di
quando il blocco era stato usato l'ultima volta. Ne' durante fb94 (prima dell'intestazione) ne' dopo (fb95 scritta,
poi il crash). Il destroy della VM non perde scritture emesse dal guest (immagine su file dell'host): la scrittura
non e' stata emessa. Non e' bulkfree (il blocco resta 11 anche nella migliore).
Sospetti: il buffer di dispositivo da 64 KiB (0x2c530000-0x2c53ffff) contiene anche altri blocchi (0x2c53c000 =
l'indiretto vecchio fa0e citato dal contenuto vecchio): un buffer riletto dal disco o invalidato dopo la modifica
e prima della scrittura (hammer2_io del port: io_new/bread parziali, setinval) perderebbe la scrittura. Le sync in
piu' del kernel #13 (fino a 4 per passata di bulkfree, ogni 5 s, sui due volumi) aumentano la concorrenza fra
flush e frontend: forse difetto preesistente reso piu' probabile (mai visto in ~1500 giri prima).

## Prossimo passo
Misura senza crash dell'invariante «ogni blocco finalizzato in un flush (hammer2_chain_setcheck, data_off) e'
scritto sul dispositivo (bufwrite/bawrite del buffer che lo contiene) PRIMA dell'intestazione di quel flush».
```

### Giro 4047: blockref nelle 4 versioni (blockref_tid.py sui blocchi estratti dalla copia di prova)
```
blk-2c0b4000.bin: brefs=73 max_mirror=12c37 max_modify=9922f1b top_modify=['0x9922f1b', '0x9922dae', '0x9922d2d']
blk-2c230000.bin: brefs=74 max_mirror=12c39 max_modify=9923375 top_modify=['0x9923375', '0x9923348', '0x9922f1b']
blk-2c358000.bin: brefs=79 max_mirror=12b28 max_modify=9866f56 top_modify=['0x9866f56', '0x9866db2', '0x9866c0e']
blk-2c484000.bin: brefs=86 max_mirror=12c3b max_modify=9924d89 top_modify=['0x9924d89', '0x9924cb1', '0x99242dc']
blk-2c360000.bin: brefs=79 max_mirror=12c3a max_modify=9924278 top_modify=['0x9924278', '0x99241da', '0x9923ee2']
```

### Giro 4047: l indiretto 8c00000000000000/58 della directory 0xa70366 nelle 4 zone (hammer2 show)
```
volume.0:  indirect.76 000000002c35800e 8c00000000000000/58   vol=0 mir=0000000000012c3a mod=00000000099242dc lfcnt=166   (xxhash64 xxhash64|none:default e078b374abf83d61/4e88912412492166 failed) { 
volume.1:  indirect.77 000000002c48400e 8c00000000000000/58   vol=0 mir=0000000000012c3b mod=0000000009924d89 lfcnt=170   meth=xxhash64|none:default xxh=8a3825dd3dac000c { 
volume.2:  indirect.63 000000002c0b400e 8c00000000000000/58   vol=0 mir=0000000000012c37 mod=0000000009922f1b lfcnt=142   meth=xxhash64|none:default xxh=9205934e4e3b68bc { 
volume.3:  indirect.64 000000002c23000e 8c00000000000000/58   vol=0 mir=0000000000012c39 mod=0000000009923375 lfcnt=144   meth=xxhash64|none:default xxh=57d2b9f370710bba { 
```

### /mnt/linuxulator2/vm/hammer2/banco/g0/blockref_tid.py
```python
#!/usr/bin/env python3
# blockref_tid.py -- legge blocchi indiretti HAMMER2 (128 blockref da 128 byte) estratti in file da 16 KiB e
# stampa, per ciascuno: blockref non vuoti, mirror_tid massimo, modify_tid massimo, e i 3 modify_tid piu' alti.
# Layout (hammer2_disk.h, struct hammer2_blockref): type u8 @0, key u64 @8, mirror_tid u64 @16,
# modify_tid u64 @24, data_off u64 @32.  Uso: blockref_tid.py file...   [claude 25/11/2026]
import struct
import sys

for path in sys.argv[1:]:
    with open(path, 'rb') as f:
        b = f.read()
    refs = []
    for i in range(len(b) // 128):
        r = b[i * 128:(i + 1) * 128]
        t = r[0]
        if t == 0:
            continue
        key, mir, mod, off = struct.unpack_from('<QQQQ', r, 8)
        refs.append((t, key, mir, mod, off))
    if not refs:
        print(f'{path}: nessun blockref')
        continue
    mods = sorted({x[3] for x in refs}, reverse=True)[:3]
    print(f'{path}: brefs={len(refs)} max_mirror={max(x[2] for x in refs):x} '
          f'max_modify={max(x[3] for x in refs):x} top_modify={[hex(m) for m in mods]}')
```
