# Parere richiesto a Opus/Fable — HAMMER2 su FreeBSD 16: stallo del buffer cache (bufdaemon fermo dentro `hammer2_strategy` ad aspettare bufspace)

**Data:** 26/11/2026. **Autore:** Claude (sessione dell'host), su richiesta dell'utente.
**Destinatario:** Opus o Fable (revisore). **Progetto:** HAMMER2 come radice nativa di FreeBSD 16 (amd64), ramo
`hammer2-root` sopra main 5ddfe1e, vendor kusumi/freebsd_hammer2 v1.2.13 (3df307f), confronto con DragonFly master
(file scaricati il 26/11). Albero: `/mnt/linuxulator2/vm/hammer2/src`, HEAD `c14bf5afa` (kernel #19).

**Cosa chiedo:** un giudizio sul meccanismo (§3) e una scelta motivata sulla correzione (§5-§6), con le risposte alle
domande del §7, **prima** che scriva codice. L'utente ha chiesto il parere proprio sulla parte 2 (§6: come frenare lo
spazio occupato dai buffer logici sporchi). Ogni frase e' marcata OSS (osservato/misurato) o INF (mia deduzione da
verificare). La Parte II contiene sorgenti con numero di riga (estratti automatici), DDB grezzo, riproduttore e
previsioni.

---

# PARTE I — Rapporto

## 1. Contesto

Il kernel #19 contiene tutte le correzioni G0 dei giorni scorsi (fsync durevole, freemap una volta per flush,
bulkfree a 4 intestazioni, `dio->refs` sotto lock, dio tenuti sporchi scritti prima dell'intestazione = la tua A′).
Ha superato 500/500 giri del ciclo dei crash e 6/6 zone di riserva. Per le prove da 24 ore la VM (radice UFS e due
volumi HAMMER2 nuovi) e' stata spostata su un SSD SATA (ada2p2). Kernel GENERIC + INVARIANTS + WITNESS, 8 GB, 4 vCPU.

## 2. I fatti (OSS)

**Primo stallo, 26/11 ~18:30**, carico `prova_lor.sh` (fsx 200k operazioni su h2a — passato «A-OK» — poi `cp -R
/usr/share` e `/usr/lib` sui volumi): `panic: deadlres_td_sleep_q: possible deadlock detected for ... (cron), blocked
for 180123 ticks`. In DDB (II.4):
- 4 domini di buffer. **Dominio 0:** `bufspace 216498176`, `maxbufspace 216514560`, `hibufspace 216350720`,
  `cleanq 0`, `dirtyq 3309 (216465408)`, `numdirtybuffers 3309 > hidirtybuffers 3308`. Gli altri domini hanno
  buffer puliti (dominio 1: cleanq 1708 per 74 MB).
- il devvp di vtbd2 (`VCHR`, `dirtybuf 90, cleanbuf 0`) ha `bo_domain` = **0** (letto a `bufobj+144`, scostamento
  ricavato da `kernel.debug` con lldb).
- **bufdaemon** (tid 100082): `buf_daemon -> flushbufqueues -> vfs_bio_awrite -> bufwrite -> bufstrategy ->
  hammer2_strategy -> hammer2_xop_start -> hammer2_xop_strategy_write -> hammer2_io_newnz -> hammer2_io_getblk ->
  hammer2_bread -> cluster_read -> getblkx -> getnewbuf -> bufspace_wait`. Tiene `h2io` e due `h2ch`.
- **syncer**: `sched_sync -> hammer2_sync -> hammer2_vfs_sync_pmp -> hammer2_inode_chain_ins ->
  hammer2_xop_inode_create_ins -> hammer2_inode_chain -> hammer2_chain_lock -> hammer2_chain_load_data ->
  hammer2_io_bread -> ... -> bufspace_wait`. Tiene `h2io`, due `h2ch`, `h2ip` e il vnode hammer2.
- cron e sh: `ffs_update -> breadn_flags -> getblkx -> bufspace_wait` (radice UFS); cp tiene `pbufwait`.

**Riproduttore, 26/11 21:06-21:09** (II.5, II.6): stessa VM con `kern.nbuf=2048` (passato dal loader) => **un solo
dominio**: `maxbufspace 33554432`, `hibufspace 32899072`, `hidirtybuffers 532`. `cp -R /usr/share` + `rm -rf` della
copia precedente in ciclo su h2a. Lo stallo arriva in **~3-4 minuti in 2 tentativi su 2**: zero I/O sul disco, bhyve
a 0% di CPU, sshd risponde col banner ma il login resta appeso; deadlkres NON scatta (nessuno dorme su un lock). Al
secondo tentativo il sorvegliante sull'host e' entrato in DDB con `CR ~ ^B`:
- `bufspace 32804864` / hi 32899072; `dirtyq 506 (32673792)`; `cleanq 1`; numdirty 505 < hidirty 532.
- bufdaemon: `flushbufqueues -> ... -> hammer2_xop_strategy_write -> hammer2_assign_physical ->
  hammer2_dedup_lookup -> hammer2_io_getblk -> hammer2_bread -> cluster_read -> getblkx -> bufspace_wait` — cioe'
  persino la **lettura** di confronto della dedup basta.
- syncer e cp anch'essi in `bufspace_wait`.

## 3. Il meccanismo (INF, sostenuto da OSS)

1. HAMMER2 ha due livelli di buffer: i **logici** dei file (vnode VREG, `b_lblkno` = blocco logico) e quelli del
   **dispositivo** (devvp VCHR, tenuti dai dio). Scrivere un buffer logico (strategy) significa: allocare il blocco
   fisico (catene, freemap), eventualmente leggere per la dedup, e ottenere il dio del blocco dati — tutte
   `getblk()`/`bread()` sul devvp. Il port esegue la xop **in linea** nel thread chiamante (`hammer2_xop_start`).
2. `bufspace_reserve()` (II.1) lascia ai `VCHR` («metadata») il limite `bd_maxbufspace`, agli altri
   `bd_hibufspace`. La differenza e' `maxbcachebuf * 10 / buf_domains` = 640 KB con un dominio, **160 KB con
   quattro**: 2,5 buffer da 64 KB.
3. Il freno sui buffer sporchi di FreeBSD (`hidirtybuffers`, `bwillwrite`, `buf_dirty_count_severe`) conta
   **buffer**, ed e' dimensionato pensando a `BKVASIZE` = 16 KB (`hidirtybuffers = nbuf/4 + 20`, ridotto finche'
   `hidirtybuffers * BKVASIZE <= 3/4 hibufspace`). I buffer logici di HAMMER2 sono da 64 KB: `3308 * 64 KB = 211 MB`
   = tutto il dominio (216 MB). Il freno scatta quando lo spazio e' gia' finito (OSS: 3309 sporchi = 216465408 byte).
4. Quando un dominio e' pieno di buffer logici sporchi e il devvp sta in quel dominio, ogni `getblk(devvp)` va in
   `bufspace_wait`. Per un vnode VCHR `bufspace_wait` **non** «fa da bufdaemon» (`vp->v_type != VCHR`, II.1) e dorme
   su `bd_wanted`, che si sveglia solo se si libera spazio, cioe' se qualcuno pulisce buffer: il bufdaemon.
5. Il **bufdaemon** prende i buffer sporchi in ordine di coda; il primo logico lo porta dentro `hammer2_strategy`, si
   addormenta nel punto 4 e non arriva mai ai 90 buffer sporchi del devvp, che potrebbe scrivere senza allocare
   nulla e che libererebbero lo spazio. Stallo.
6. Perche' non l'avevamo mai visto: con 4 domini il devvp finisce a turno in un dominio (`bo_domain`), e serve che
   proprio quello si riempia di dati dei file HAMMER2. Con un dominio solo (riproduttore) succede sempre.

**Solo FreeBSD (OSS sul codice):** DragonFly marca i buffer logici con `bheavy(bp)` in `hammer2_write_file`
(hammer2_vnops.c:1130, 1324) e li svuota con un **secondo** bufdaemon, `bufdaemon_hw` (coda `BQUEUE_DIRTY_HW`); in
piu' `hammer2_write_file` chiama `bwillwrite(HAMMER2_PBUFSIZE)`, e il freno di DragonFly e' in **byte**
(`hidirtybufspace`, `bd_heatup`/`bd_wait`). Il port del vendor non ha nessuna delle tre cose (grep di `heavy`,
`GB_NOWAIT_BD`, `TDP_BUFNEED`, `bufspace`, `bwillwrite` nel vendor: nulla). Non entra nel rapporto per DragonFly.

## 4. Vincoli che una correzione deve rispettare (INF)

- **V1** il bufdaemon non deve mai addormentarsi dentro la scrittura di un buffer logico HAMMER2 (ne' in
  `bufspace_wait`, ne' su lock di catene tenuti da chi a sua volta aspetta bufspace).
- **V2** il bufdaemon non deve addormentarsi in `waitrunningbufspace()` (`flushbufqueues`, quando `curproc ==
  bufdaemonproc && runningbufspace > hirunningspace`; `hirunningspace` = `hibufspace/64` arrotondato: ~13 MB
  nella VM da 8 GB, 1 MB (il minimo) nel riproduttore — INF dalla formula, non letto nella VM) a causa di scritture logiche che
  non possono finire perche' aspettano bufspace.
- **V3** chi esegue davvero le scritture logiche deve poter ottenere i buffer del dispositivo: lo spazio deve potersi
  liberare senza di lui (buffer puliti da recuperare, buffer del devvp o di altri fs scrivibili senza allocare).
- **V4** non cambiare il formato su disco ne' la semantica di fsync/A′; niente sysctl di comodo (es. abbassare
  `vfs.hidirtybuffers`) al posto della correzione.

## 5. Parte 1 (proposta, nessun dubbio di principio)

Nel port, `hammer2_strategy_write()` controlla `curproc == bufdaemonproc` (simbolo globale di vfs_bio.c, non
dichiarato in `sys/buf.h`): se si', **non** esegue la xop in linea ma la accoda a un thread di HAMMER2 (taskqueue,
uno per hmp o globale) e ritorna subito; prima chiama `runningbufwakeup(bp)` (esportata), cosi' la scrittura
consegnata non conta piu' in `runningbufspace` (V2). Il thread esegue `hammer2_xop_strategy_write`, che finisce con
`bufdone(bp)` come oggi (il bp e' gia' `BUF_KERNPROC` da `bufwrite` per le scritture asincrone). E' l'equivalente
di `bufdaemon_hw`: le scritture «pesanti» girano in un thread che puo' aspettare senza fermare chi pulisce.

INF: da sola **non basta**. Se tutto lo spazio (fino a `hibufspace`) e' occupato da buffer logici — sporchi o gia'
consegnati al thread (non piu' sporchi ma ancora allocati) — al thread resta solo la riserva dei metadati (160 KB con
4 domini) per i buffer del dispositivo, e una scrittura logica puo' tenerne piu' di due insieme (dio del dato, letture
di indiretti, foglie della freemap, `cluster_read` con lettura anticipata `hce`). V3 cade.

## 6. Parte 2: il freno sullo spazio sporco (la scelta che chiedo)

Serve che i buffer logici sporchi + consegnati di HAMMER2 non possano occupare tutto un dominio, e che oltre una
soglia chi scrive (`hammer2_write_file`) scriva subito (`bawrite`, nel suo contesto: puo' aspettare, il bufdaemon no)
o si fermi finche' la coda del thread non scende. Strade:

**(a) Contatore dentro HAMMER2.** Byte dei buffer logici sporchi (e consegnati), per hmp o globali: `+` quando un
buffer diventa sporco in `hammer2_write_file` (`B_DELWRI` assente prima di `bdwrite`/`cluster_write`), `-` all'ingresso
di `hammer2_strategy_write`, e nei punti in cui buffer sporchi vengono buttati senza scrittura (`vtruncbuf` in
`hammer2_truncate_file`, `vinvalbuf` in reclaim/vgone, `brelse` con `B_INVAL`). Rischio: un caso dimenticato fa
deriva verso l'alto e il freno resta tirato (rallenta, non corrompe); `cluster_write` puo' marcare e scrivere buffer
da solo; i buffer sporcati da `putpages`/mmap passano da `hammer2_write_file` con `UIO_NOCOPY`.

**(b) Piccola KPI in vfs_bio.c.** `bd_dirtyspace` per dominio aggiornato in `bdirtyadd`/`bdirtysub` (e
`allocbuf` sui buffer gia' sporchi, come fa DragonFly con `dirtybufspace`), piu' una funzione di lettura per un
bufobj (`buf_dirty_space_severe(struct bufobj *)` o simile). Esatto per costruzione; tocca il percorso caldo di tutti
i filesystem, fuori da `sys/fs/hammer2` (commit separato).

**(c) Altre che ho scartato:** `GB_NOWAIT_BD` + ridirtare il buffer logico (un «riprova» a meta' del codice delle
catene lascerebbe catene modificate a meta' e `chain->error` appiccicoso); buffer logici piu' piccoli (cambia molto
il codice e la compressione per blocco); abbassare `vfs.hidirtybuffers` (V4).

## 7. Domande

1. Il meccanismo del §3 e' giusto e completo? Ci sono altri percorsi in cui un thread che deve **pulire** finisce a
   chiedere buffer del devvp (pagedaemon con `VOP_PUTPAGES` -> `hammer2_write_file` `UIO_NOCOPY` + `IO_SYNC|IO_ASYNC`;
   syncer in `hammer2_vfs_sync_pmp`; il «fa da bufdaemon» di `bufspace_wait` per i vnode VREG di HAMMER2)?
2. Parte 1: il criterio giusto e' `curproc == bufdaemonproc` o `td_pflags & TDP_BUFNEED` (che include i thread che
   «fanno da bufdaemon» per il proprio vnode, e che tengono il lock del vnode)? Le scritture sincrone (`bwrite` da
   fsync, senza `B_ASYNC`) restano in linea? `runningbufwakeup()` anticipata e' corretta (bufdone la richiama: con
   `b_runningbufspace` gia' a 0 non fa nulla)? Un thread per hmp o globale?
3. Parte 1 da sola basta, o il tuo ragionamento conferma che senza un limite sullo spazio logico V3 cade (riserva
   `max - hi` = 160 KB con 4 domini)?
4. Per la parte 2: (a) o (b), o una terza? Con quale soglia (frazione di `hibufspace` del dominio? del totale?), e
   cosa fa chi scrive oltre la soglia: `bawrite` subito, attesa su un evento del thread, o tutte e due?
5. L'interazione con A′: i dio tenuti hanno il buffer `BUF_KERNPROC` fuori dalle code; il thread della parte 1 tiene
   dio mentre ne chiede altri. Puo' esaurire da solo la riserva dei metadati? Serve un tetto ai dio tenuti per
   scrittura, o un ordine (prima la dedup, rilasciata, poi il dato)?
6. Il riproduttore (un dominio, `kern.nbuf=2048`, `cp -R /usr/share` a ciclo; II.6) e' una prova sufficiente per la
   correzione? Che cosa aggiungeresti (4 domini con il devvp forzato nello stesso dominio, `riproduci_bufspace2.sh`
   con file grandi casuali, pressione di memoria per il pagedaemon)?

## 8. Come verifichero' (dopo il parere)

Previsioni scritte prima (`PREVISIONI-bufspace.txt`): R1 senza correzione = stallo entro 20 minuti (**confermata**
2/2); R2 con la correzione = 20 minuti senza stallo, bufdaemon mai fermo su «newbuf» per piu' di qualche campione.
Poi riproduttore con file grandi, prova_lor, pjdfstest, e le prove da 24 ore G0 sul kernel corretto.

---
# Parte II -- estratti automatici

## II.1 FreeBSD: buffer cache (sys/kern/vfs_bio.c)

`/mnt/linuxulator2/vm/hammer2/src/sys/kern/vfs_bio.c` righe 709-767:
```c
  709  /*
  710   *	bufspace_wait:
  711   *
  712   *	Wait for bufspace, acting as the buf daemon if a locked vnode is
  713   *	supplied.  bd_wanted must be set prior to polling for space.  The
  714   *	operation must be re-tried on return.
  715   */
  716  static void
  717  bufspace_wait(struct bufdomain *bd, struct vnode *vp, int gbflags,
  718      int slpflag, int slptimeo)
  719  {
  720  	struct thread *td;
  721  	int error, fl, norunbuf;
  722  
  723  	if ((gbflags & GB_NOWAIT_BD) != 0)
  724  		return;
  725  
  726  	td = curthread;
  727  	BD_LOCK(bd);
  728  	while (bd->bd_wanted) {
  729  		if (vp != NULL && vp->v_type != VCHR &&
  730  		    (td->td_pflags & TDP_BUFNEED) == 0 &&
  731  		    vp->v_bufobj.bo_dirty.bv_cnt > 0) {
  732  			BD_UNLOCK(bd);
  733  			/*
  734  			 * getblk() is called with a vnode locked, and
  735  			 * some majority of the dirty buffers may as
  736  			 * well belong to the vnode.  Flushing the
  737  			 * buffers there would make a progress that
  738  			 * cannot be achieved by the buf_daemon, that
  739  			 * cannot lock the vnode.
  740  			 */
  741  			norunbuf = ~(TDP_BUFNEED | TDP_NORUNNINGBUF) |
  742  			    (td->td_pflags & TDP_NORUNNINGBUF);
  743  
  744  			/*
  745  			 * Play bufdaemon.  The getnewbuf() function
  746  			 * may be called while the thread owns lock
  747  			 * for another dirty buffer for the same
  748  			 * vnode, which makes it impossible to use
  749  			 * VOP_FSYNC() there, due to the buffer lock
  750  			 * recursion.
  751  			 */
  752  			td->td_pflags |= TDP_BUFNEED | TDP_NORUNNINGBUF;
  753  			fl = buf_flush(vp, bd, flushbufqtarget);
  754  			td->td_pflags &= norunbuf;
  755  			BD_LOCK(bd);
  756  			if (fl != 0)
  757  				continue;
  758  			if (bd->bd_wanted == 0)
  759  				break;
  760  		}
  761  		error = msleep(&bd->bd_wanted, BD_LOCKPTR(bd),
  762  		    PVFS | slpflag, "newbuf", slptimeo);
  763  		if (error != 0)
  764  			break;
  765  	}
  766  	BD_UNLOCK(bd);
  767  }
```

`/mnt/linuxulator2/vm/hammer2/src/sys/kern/vfs_bio.c` da riga 673:
```c
  673  static int
  674  bufspace_reserve(struct bufdomain *bd, int size, bool metadata)
  675  {
  676  	long limit, new;
  677  	long space;
  678  
  679  	if (metadata)
  680  		limit = bd->bd_maxbufspace;
  681  	else
  682  		limit = bd->bd_hibufspace;
  683  	space = atomic_fetchadd_long(&bd->bd_bufspace, size);
  684  	new = space + size;
  685  	if (new > limit) {
  686  		atomic_subtract_long(&bd->bd_bufspace, size);
  687  		return (ENOSPC);
  688  	}
  689  
  690  	/* Wake up the daemon on the transition. */
  691  	if (space < bd->bd_bufspacethresh && new >= bd->bd_bufspacethresh)
  692  		bufspace_daemon_wakeup(bd);
  693  
  694  	return (0);
  695  }
```

`/mnt/linuxulator2/vm/hammer2/src/sys/kern/vfs_bio.c` da riga 3357:
```c
 3357  static struct buf *
 3358  getnewbuf(struct vnode *vp, int slpflag, int slptimeo, int maxsize, int gbflags)
 3359  {
 3360  	struct bufdomain *bd;
 3361  	struct buf *bp;
 3362  	bool metadata, reserved;
 3363  
 3364  	bp = NULL;
 3365  	KASSERT((gbflags & (GB_UNMAPPED | GB_KVAALLOC)) != GB_KVAALLOC,
 3366  	    ("GB_KVAALLOC only makes sense with GB_UNMAPPED"));
 3367  	if (!unmapped_buf_allowed)
 3368  		gbflags &= ~(GB_UNMAPPED | GB_KVAALLOC);
 3369  
 3370  	if (vp == NULL || (vp->v_vflag & (VV_MD | VV_SYSTEM)) != 0 ||
 3371  	    vp->v_type == VCHR)
 3372  		metadata = true;
 3373  	else
 3374  		metadata = false;
 3375  	if (vp == NULL)
 3376  		bd = &bdomain[0];
 3377  	else
 3378  		bd = &bdomain[vp->v_bufobj.bo_domain];
 3379  
 3380  	counter_u64_add(getnewbufcalls, 1);
 3381  	reserved = false;
 3382  	do {
 3383  		if (reserved == false &&
 3384  		    bufspace_reserve(bd, maxsize, metadata) != 0) {
 3385  			counter_u64_add(getnewbufrestarts, 1);
 3386  			continue;
 3387  		}
 3388  		reserved = true;
 3389  		if ((bp = buf_alloc(bd)) == NULL) {
 3390  			counter_u64_add(getnewbufrestarts, 1);
 3391  			continue;
 3392  		}
 3393  		if (getnewbuf_kva(bp, gbflags, maxsize) == 0)
 3394  			return (bp);
 3395  		break;
 3396  	} while (buf_recycle(bd, false) == 0);
 3397  
 3398  	if (reserved)
 3399  		bufspace_release(bd, maxsize);
 3400  	if (bp != NULL) {
 3401  		bp->b_flags |= B_INVAL;
 3402  		brelse(bp);
 3403  	}
 3404  	bufspace_wait(bd, vp, gbflags, slpflag, slptimeo);
 3405  
 3406  	return (NULL);
 3407  }
```

`/mnt/linuxulator2/vm/hammer2/src/sys/kern/vfs_bio.c` righe 1251-1308:
```c
 1251  	/*
 1252  	 * maxbufspace is the absolute maximum amount of buffer space we are 
 1253  	 * allowed to reserve in KVM and in real terms.  The absolute maximum
 1254  	 * is nominally used by metadata.  hibufspace is the nominal maximum
 1255  	 * used by most other requests.  The differential is required to 
 1256  	 * ensure that metadata deadlocks don't occur.
 1257  	 *
 1258  	 * maxbufspace is based on BKVASIZE.  Allocating buffers larger then
 1259  	 * this may result in KVM fragmentation which is not handled optimally
 1260  	 * by the system. XXX This is less true with vmem.  We could use
 1261  	 * PAGE_SIZE.
 1262  	 */
 1263  	maxbufspace = (long)nbuf * BKVASIZE;
 1264  	hibufspace = lmax(3 * maxbufspace / 4, maxbufspace - maxbcachebuf * 10);
 1265  	lobufspace = (hibufspace / 20) * 19; /* 95% */
 1266  	bufspacethresh = lobufspace + (hibufspace - lobufspace) / 2;
 1267  
 1268  	/*
 1269  	 * Note: The upper limit for hirunningspace was chosen arbitrarily and
 1270  	 * may need further tuning. It corresponds to 128 outstanding write IO
 1271  	 * requests, which fits with many RAID controllers' tagged queuing
 1272  	 * limits.
 1273  	 *
 1274  	 * The lower 1 MiB limit is the historical upper limit for
 1275  	 * hirunningspace.
 1276  	 */
 1277  	hirunningspace = lmax(lmin(roundup(hibufspace / 64, maxbcachebuf),
 1278  	    128 * maxphys), 1024 * 1024);
 1279  	lorunningspace = roundup((hirunningspace * 2) / 3, maxbcachebuf);
 1280  
 1281  	/*
 1282  	 * Limit the amount of malloc memory since it is wired permanently into
 1283  	 * the kernel space.  Even though this is accounted for in the buffer
 1284  	 * allocation, we don't want the malloced region to grow uncontrolled.
 1285  	 * The malloc scheme improves memory utilization significantly on
 1286  	 * average (small) directories.
 1287  	 */
 1288  	maxbufmallocspace = hibufspace / 20;
 1289  
 1290  	/*
 1291  	 * Reduce the chance of a deadlock occurring by limiting the number
 1292  	 * of delayed-write dirty buffers we allow to stack up.
 1293  	 */
 1294  	hidirtybuffers = nbuf / 4 + 20;
 1295  	dirtybufthresh = hidirtybuffers * 9 / 10;
 1296  	/*
 1297  	 * To support extreme low-memory systems, make sure hidirtybuffers
 1298  	 * cannot eat up all available buffer space.  This occurs when our
 1299  	 * minimum cannot be met.  We try to size hidirtybuffers to 3/4 our
 1300  	 * buffer space assuming BKVASIZE'd buffers.
 1301  	 */
 1302  	while ((long)hidirtybuffers * BKVASIZE > 3 * hibufspace / 4) {
 1303  		hidirtybuffers >>= 1;
 1304  	}
 1305  	lodirtybuffers = hidirtybuffers / 2;
 1306  
 1307  	/*
 1308  	 * lofreebuffers should be sufficient to avoid stalling waiting on
```

`/mnt/linuxulator2/vm/hammer2/src/sys/kern/vfs_bio.c` righe 3637-3699:
```c
 3637  			brelse(bp);
 3638  			flushed++;
 3639  			continue;
 3640  		}
 3641  
 3642  		if (!LIST_EMPTY(&bp->b_dep) && buf_countdeps(bp, 0)) {
 3643  			if (flushdeps == 0) {
 3644  				BUF_UNLOCK(bp);
 3645  				continue;
 3646  			}
 3647  			hasdeps = 1;
 3648  		} else
 3649  			hasdeps = 0;
 3650  		/*
 3651  		 * We must hold the lock on a vnode before writing
 3652  		 * one of its buffers. Otherwise we may confuse, or
 3653  		 * in the case of a snapshot vnode, deadlock the
 3654  		 * system.
 3655  		 *
 3656  		 * The lock order here is the reverse of the normal
 3657  		 * of vnode followed by buf lock.  This is ok because
 3658  		 * the NOWAIT will prevent deadlock.
 3659  		 */
 3660  		vp = bp->b_vp;
 3661  		if (vn_start_write(vp, &mp, V_NOWAIT) != 0) {
 3662  			BUF_UNLOCK(bp);
 3663  			continue;
 3664  		}
 3665  		if (lvp == NULL) {
 3666  			unlock = true;
 3667  			error = vn_lock(vp, LK_EXCLUSIVE | LK_NOWAIT);
 3668  		} else {
 3669  			ASSERT_VOP_LOCKED(vp, "getbuf");
 3670  			unlock = false;
 3671  			error = VOP_ISLOCKED(vp) == LK_EXCLUSIVE ? 0 :
 3672  			    vn_lock(vp, LK_TRYUPGRADE);
 3673  		}
 3674  		if (error == 0) {
 3675  			CTR3(KTR_BUF, "flushbufqueue(%p) vp %p flags %X",
 3676  			    bp, bp->b_vp, bp->b_flags);
 3677  			if (curproc == bufdaemonproc) {
 3678  				vfs_bio_awrite(bp);
 3679  			} else {
 3680  				bremfree(bp);
 3681  				bwrite(bp);
 3682  				counter_u64_add(notbufdflushes, 1);
 3683  			}
 3684  			vn_finished_write(mp);
 3685  			if (unlock)
 3686  				VOP_UNLOCK(vp);
 3687  			flushwithdeps += hasdeps;
 3688  			flushed++;
 3689  
 3690  			/*
 3691  			 * Sleeping on runningbufspace while holding
 3692  			 * vnode lock leads to deadlock.
 3693  			 */
 3694  			if (curproc == bufdaemonproc &&
 3695  			    runningbufspace > hirunningspace)
 3696  				waitrunningbufspace();
 3697  			continue;
 3698  		}
 3699  		vn_finished_write(mp);
```

`/mnt/linuxulator2/vm/hammer2/src/sys/kern/vfs_bio.c` da riga 969:
```c
  969  void
  970  waitrunningbufspace(void)
  971  {
  972  
  973  	mtx_lock(&rbreqlock);
  974  	while (runningbufspace > hirunningspace) {
  975  		runningbufreq = 1;
  976  		msleep(&runningbufreq, &rbreqlock, PVM, "wdrain", 0);
  977  	}
  978  	mtx_unlock(&rbreqlock);
  979  }
```

`/mnt/linuxulator2/vm/hammer2/src/sys/kern/vfs_bio.c` da riga 2660:
```c
 2660  void
 2661  bwillwrite(void)
 2662  {
 2663  
 2664  	if (buf_dirty_count_severe()) {
 2665  		mtx_lock(&bdirtylock);
 2666  		while (buf_dirty_count_severe()) {
 2667  			bdirtywait = 1;
 2668  			msleep(&bdirtywait, &bdirtylock, PVFS, "flswai", 0);
 2669  		}
 2670  		mtx_unlock(&bdirtylock);
 2671  	}
 2672  }
```

`/mnt/linuxulator2/vm/hammer2/src/sys/kern/vfs_bio.c` da riga 2677:
```c
 2677  int
 2678  buf_dirty_count_severe(void)
 2679  {
 2680  
 2681  	return (!BIT_EMPTY(BUF_DOMAINS, &bdhidirty));
 2682  }
```

`/mnt/linuxulator2/vm/hammer2/src/sys/kern/vfs_bio.c` righe 2321-2397:
```c
 2321  int
 2322  bufwrite(struct buf *bp)
 2323  {
 2324  	struct vnode *vp;
 2325  	long space;
 2326  	int oldflags, retval;
 2327  	bool vp_md;
 2328  
 2329  	CTR3(KTR_BUF, "bufwrite(%p) vp %p flags %X", bp, bp->b_vp, bp->b_flags);
 2330  	if ((bp->b_bufobj->bo_flag & BO_DEAD) != 0) {
 2331  		bp->b_flags |= B_INVAL | B_RELBUF;
 2332  		bp->b_flags &= ~B_CACHE;
 2333  		brelse(bp);
 2334  		return (ENXIO);
 2335  	}
 2336  	if ((bp->b_flags & B_INVAL) != 0) {
 2337  		brelse(bp);
 2338  		return (0);
 2339  	}
 2340  
 2341  	if ((bp->b_flags & B_BARRIER) != 0)
 2342  		atomic_add_long(&barrierwrites, 1);
 2343  
 2344  	oldflags = bp->b_flags;
 2345  
 2346  	KASSERT((bp->b_vflags & BV_BKGRDINPROG) == 0,
 2347  	    ("FFS background buffer should not get here %p", bp));
 2348  
 2349  	vp = bp->b_vp;
 2350  	vp_md = vp != NULL && (vp->v_vflag & VV_MD) != 0;
 2351  
 2352  	/*
 2353  	 * Mark the buffer clean.  Increment the bufobj write count
 2354  	 * before bundirty() call, to prevent other thread from seeing
 2355  	 * empty dirty list and zero counter for writes in progress,
 2356  	 * falsely indicating that the bufobj is clean.
 2357  	 */
 2358  	bufobj_wref(bp->b_bufobj);
 2359  	bundirty(bp);
 2360  
 2361  	bp->b_flags &= ~B_DONE;
 2362  	bp->b_ioflags &= ~(BIO_ERROR | BIO_EXTERR);
 2363  	bp->b_flags |= B_CACHE;
 2364  	bp->b_iocmd = BIO_WRITE;
 2365  
 2366  	vfs_busy_pages(bp, 1);
 2367  
 2368  	/*
 2369  	 * Normal bwrites pipeline writes
 2370  	 */
 2371  	space = runningbufclaim(bp, bp->b_bufsize);
 2372  
 2373  #ifdef RACCT
 2374  	if (racct_enable) {
 2375  		PROC_LOCK(curproc);
 2376  		racct_add_buf(curproc, bp, 1);
 2377  		PROC_UNLOCK(curproc);
 2378  	}
 2379  #endif /* RACCT */
 2380  	curthread->td_ru.ru_oublock++;
 2381  	if ((oldflags & B_ASYNC) != 0)
 2382  		BUF_KERNPROC(bp);
 2383  	bp->b_iooffset = dbtob(bp->b_blkno);
 2384  	buf_track(bp, __func__);
 2385  	bstrategy(bp);
 2386  
 2387  	if ((oldflags & B_ASYNC) == 0) {
 2388  		retval = bufwait(bp);
 2389  		brelse(bp);
 2390  		return (retval);
 2391  	} else if (space > hirunningspace) {
 2392  		/*
 2393  		 * Don't allow the async write to saturate the I/O
 2394  		 * system.  We do not block here if it is the update
 2395  		 * or syncer daemon trying to clean up as that can
 2396  		 * lead to deadlock.
 2397  		 */
```

## II.2 Il port: HAMMER2 (sys/fs/hammer2)

`/mnt/linuxulator2/vm/hammer2/src/sys/fs/hammer2/hammer2_strategy.c` righe 54-79:
```c
   54  int
   55  hammer2_strategy(struct vop_strategy_args *ap)
   56  {
   57  	struct vnode *vp = ap->a_vp;
   58  	struct buf *bp = ap->a_bp;
   59  
   60  	if (vp->v_type == VBLK || vp->v_type == VCHR)
   61  		hpanic("spec %d", vp->v_type);
   62  
   63  	switch (bp->b_iocmd) {
   64  	case BIO_READ:
   65  		hammer2_strategy_read(ap);
   66  		break;
   67  	case BIO_WRITE:
   68  		hammer2_strategy_write(ap);
   69  		break;
   70  	default:
   71  		bp->b_error = EOPNOTSUPP;
   72  		bp->b_ioflags |= BIO_ERROR;
   73  		bufdone(bp);
   74  		break;
   75  	}
   76  
   77  	return (0);
   78  }
   79  
```

`/mnt/linuxulator2/vm/hammer2/src/sys/fs/hammer2/hammer2_strategy.c` righe 308-373:
```c
  308  static int
  309  hammer2_strategy_write(struct vop_strategy_args *ap)
  310  {
  311  	hammer2_xop_strategy_t *xop;
  312  	hammer2_inode_t *ip = VTOI(ap->a_vp);
  313  	hammer2_pfs_t *pmp = ip->pmp;
  314  	struct buf *bp = ap->a_bp;
  315  
  316  	atomic_set_int(&ip->flags, HAMMER2_INODE_DIRTYDATA);
  317  	hammer2_trans_assert_strategy(pmp);
  318  	hammer2_trans_init(pmp, HAMMER2_TRANS_BUFCACHE);
  319  
  320  	xop = hammer2_xop_alloc(ip,
  321  	    HAMMER2_XOP_MODIFYING | HAMMER2_XOP_STRATEGY);
  322  	xop->bp = bp;
  323  	xop->lbase = bp->b_offset;
  324  	hammer2_xop_start(&xop->head, &hammer2_strategy_write_desc);
  325  	hammer2_xop_retire(&xop->head, HAMMER2_XOPMASK_VOP);
  326  
  327  	return (0);
  328  }
  329  
  330  void
  331  hammer2_xop_strategy_write(hammer2_xop_t *arg, void *scratch, int clindex)
  332  {
  333  	hammer2_xop_strategy_t *xop = &arg->xop_strategy;
  334  	hammer2_chain_t *parent;
  335  	hammer2_inode_t *ip = xop->head.ip1; /* retained by ref */
  336  	hammer2_key_t lbase = xop->lbase;
  337  	struct buf *bp = xop->bp;
  338  	char *bio_data = scratch;
  339  	int error, lblksize, pblksize;
  340  
  341  	lblksize = hammer2_calc_logical(ip, lbase, &lbase, NULL);
  342  	pblksize = hammer2_calc_physical(ip, lbase);
  343  	KKASSERT(lblksize <= maxphys);
  344  	bcopy(bp->b_data, bio_data, lblksize);
  345  	bp = NULL; /* safety, illegal to access after unlock */
  346  
  347  	parent = hammer2_inode_chain(ip, clindex, HAMMER2_RESOLVE_ALWAYS);
  348  	hammer2_write_file_core(bio_data, ip, &parent, lbase, IO_ASYNC,
  349  	    pblksize, xop->head.mtid, &error);
  350  	if (parent) {
  351  		hammer2_chain_unlock(parent);
  352  		hammer2_chain_drop(parent);
  353  		parent = NULL; /* safety */
  354  	}
  355  	hammer2_xop_feed(&xop->head, NULL, clindex, error);
  356  
  357  	error = hammer2_xop_collect(&xop->head, HAMMER2_XOP_COLLECT_NOWAIT);
  358  	bp = xop->bp; /* now owned by us */
  359  	if (error == HAMMER2_ERROR_ENOENT || error == 0) {
  360  		bp->b_resid = 0;
  361  		bp->b_error = 0;
  362  		bufdone(bp);
  363  	} else {
  364  		hprintf("error %08x at blkno %016llx/%016llx\n",
  365  		    error, (long long)bp->b_lblkno, (long long)bp->b_blkno);
  366  		bp->b_error = EIO;
  367  		bp->b_ioflags |= BIO_ERROR;
  368  		bufdone(bp);
  369  	}
  370  	hammer2_trans_assert_strategy(ip->pmp);
  371  	hammer2_trans_done(ip->pmp, HAMMER2_TRANS_BUFCACHE);
  372  }
  373  
```

`/mnt/linuxulator2/vm/hammer2/src/sys/fs/hammer2/hammer2_strategy.c` da riga 1063:
```c
 1063  static hammer2_off_t
 1064  hammer2_dedup_lookup(hammer2_dev_t *hmp, char **datap, int pblksize)
 1065  {
 1066  	hammer2_dedup_t *dedup;
 1067  	hammer2_io_t *dio;
 1068  	hammer2_off_t off;
 1069  	char *data, *dtmp;
 1070  	uint64_t crc, mask;
 1071  	int i;
 1072  
 1073  	if (hammer2_dedup_enable == 0)
 1074  		return (0);
 1075  	data = *datap;
 1076  	if (data == NULL)
 1077  		return (0);
 1078  
 1079  	/*
 1080  	 * XXX use the built-in crc (the dedup lookup sequencing
 1081  	 * needs to be fixed so the check code is already present
 1082  	 * when dedup_lookup is called)
 1083  	 */
 1084  	crc = XXH64(data, pblksize, XXH_HAMMER2_SEED);
 1085  	dedup = &hmp->heur_dedup[crc & (HAMMER2_DEDUP_HEUR_MASK & ~3)];
 1086  
 1087  	for (i = 0; i < 4; ++i) {
 1088  		off = dedup[i].data_off;
 1089  		cpu_ccfence();
 1090  		if (dedup[i].data_crc != crc)
 1091  			continue;
 1092  		if ((1 << (int)(off & HAMMER2_OFF_MASK_RADIX)) != pblksize)
 1093  			continue;
 1094  		dio = hammer2_io_getquick(hmp, off, pblksize);
 1095  		if (dio) {
 1096  			dtmp = hammer2_io_data(dio, off),
 1097  			mask = hammer2_dedup_mask(dio, off, pblksize);
 1098  			hammer2_mtx_assert_unlocked(&dio->lock);
 1099  			hammer2_mtx_ex(&dio->lock);
 1100  			if ((dio->dedup_alloc & mask) == mask &&
 1101  			    (dio->dedup_valid & mask) == mask &&
 1102  			    bcmp(data, dtmp, pblksize) == 0) {
 1103  				hammer2_mtx_unlock(&dio->lock);
 1104  				hammer2_io_putblk(&dio);
 1105  				*datap = NULL;
 1106  				dedup[i].ticks = getticks();
 1107  				return (off);
 1108  			}
 1109  			hammer2_mtx_unlock(&dio->lock);
 1110  			hammer2_io_putblk(&dio);
 1111  		}
 1112  	}
 1113  	return (0);
 1114  }
```

`/mnt/linuxulator2/vm/hammer2/src/sys/fs/hammer2/hammer2_io.c` righe 176-287:
```c
  176  static int
  177  hammer2_bread(hammer2_dev_t *hmp, hammer2_io_t *dio, daddr_t lblkno, int hce)
  178  {
  179  	hammer2_off_t peof;
  180  	int error;
  181  
  182  	if (hce > 0) {
  183  		peof = (dio->pbase + HAMMER2_SEGMASK64) & ~HAMMER2_SEGMASK64;
  184  		peof -= dio->dbase;
  185  		error = cluster_read(dio->devvp, peof, lblkno, dio->psize,
  186  		    NOCRED, HAMMER2_PBUFSIZE * hce, hce, GB_NOWITNESS,
  187  		    &dio->bp);
  188  	} else {
  189  		error = bread_gb(dio->devvp, lblkno, dio->psize, NOCRED,
  190  		    GB_NOWITNESS, &dio->bp);
  191  	}
  192  	hammer2_inc_iostat(&hmp->iostat_read, dio->btype, dio->psize);
  193  
  194  	return (error);
  195  }
  196  
  197  /*
  198   * Acquire the requested dio.
  199   * If DIO_GOOD is set the buffer already exists and is good to go.
  200   */
  201  hammer2_io_t *
  202  hammer2_io_getblk(hammer2_dev_t *hmp, int btype, hammer2_off_t lbase, int lsize,
  203      int op)
  204  {
  205  	hammer2_io_t *dio;
  206  	daddr_t lblkno;
  207  	int error, hce;
  208  
  209  	KKASSERT((1 << (int)(lbase & HAMMER2_OFF_MASK_RADIX)) == lsize);
  210  
  211  	hammer2_mtx_ex(&hmp->iohash_lock);
  212  	if (op == HAMMER2_DOP_READQ) {
  213  		dio = hammer2_io_alloc(hmp, lbase, btype, 0);
  214  		if (dio == NULL) {
  215  			hammer2_mtx_unlock(&hmp->iohash_lock);
  216  			return (NULL);
  217  		}
  218  		op = HAMMER2_DOP_READ;
  219  	} else {
  220  		dio = hammer2_io_alloc(hmp, lbase, btype, 1);
  221  	}
  222  	KKASSERT(dio);
  223  	hammer2_assert_io_refs(dio); /* dio locked + refs > 0 */
  224  	hammer2_mtx_unlock(&hmp->iohash_lock);
  225  
  226  	/* Buffer is already GOOD, handle the op and return. */
  227  	if (dio->refs & HAMMER2_DIO_GOOD) {
  228  		switch (op) {
  229  		case HAMMER2_DOP_NEW:
  230  			bzero(hammer2_io_data(dio, lbase), lsize);
  231  			/* fall through */
  232  		case HAMMER2_DOP_NEWNZ:
  233  			dio->refs |= HAMMER2_DIO_DIRTY;
  234  			break;
  235  		default:
  236  			break;
  237  		}
  238  		hammer2_mtx_unlock(&dio->lock);
  239  		return (dio);
  240  	}
  241  
  242  	/* GOOD is not set. */
  243  	KKASSERT(dio->bp == NULL);
  244  	if (btype == HAMMER2_BREF_TYPE_DATA)
  245  		hce = hammer2_cluster_data_read;
  246  	else
  247  		hce = hammer2_cluster_meta_read;
  248  
  249  	error = 0;
  250  	lblkno = (dio->pbase - dio->dbase) / DEV_BSIZE;
  251  
  252  	if (dio->pbase == (lbase & ~HAMMER2_OFF_MASK_RADIX) &&
  253  	    dio->psize == lsize) {
  254  		switch (op) {
  255  		case HAMMER2_DOP_NEW:
  256  		case HAMMER2_DOP_NEWNZ:
  257  			dio->bp = getblk(dio->devvp, lblkno, dio->psize, 0, 0,
  258  			    GB_NOWITNESS);
  259  			if (op == HAMMER2_DOP_NEW)
  260  				bzero(dio->bp->b_data, dio->psize);
  261  			dio->refs |= HAMMER2_DIO_DIRTY;
  262  			break;
  263  		default:
  264  			error = hammer2_bread(hmp, dio, lblkno, hce);
  265  			break;
  266  		}
  267  	} else {
  268  		error = hammer2_bread(hmp, dio, lblkno, hce);
  269  		if (dio->bp) {
  270  			KKASSERT(error == 0);
  271  			switch (op) {
  272  			case HAMMER2_DOP_NEW:
  273  				bzero(hammer2_io_data(dio, lbase), lsize);
  274  				/* fall through */
  275  			case HAMMER2_DOP_NEWNZ:
  276  				dio->refs |= HAMMER2_DIO_DIRTY;
  277  				break;
  278  			default:
  279  				break;
  280  			}
  281  		}
  282  	}
  283  	KKASSERT(error == 0 || dio->bp == NULL);
  284  
  285  	if (dio->bp)
  286  		BUF_KERNPROC(dio->bp);
  287  	dio->error = error;
```

`/mnt/linuxulator2/vm/hammer2/src/sys/fs/hammer2/hammer2_vnops.c` righe 925-1116:
```c
  925  static int
  926  hammer2_write_file(hammer2_inode_t *ip, struct uio *uio, int ioflag,
  927      struct ucred *cred)
  928  {
  929  	struct vnode *vp = ip->vp;
  930  	struct buf *bp;
  931  	hammer2_key_t old_eof, new_eof, lbase;
  932  	daddr_t lbn;
  933  	size_t n;
  934  	ssize_t resid = uio->uio_resid;
  935  	uint64_t mtime;
  936  	int lblksize, loff, trivial, endofblk;
  937  	int modified = 0, seqcount = 0, error = 0;
  938  	int tr_held = 1;	/* truncate_lock held at the end of the loop */
  939  
  940  	KKASSERT(uio->uio_rw == UIO_WRITE);
  941  	KKASSERT(uio->uio_offset >= 0);
  942  	KKASSERT(uio->uio_resid >= 0);
  943  
  944  	if (ioflag)
  945  		seqcount = ioflag >> IO_SEQSHIFT;
  946  
  947  	error = vn_rlimit_fsize(vp, uio, uio->uio_td);
  948  	if (error)
  949  		return (error);
  950  
  951  	/*
  952  	 * Setup if append.
  953  	 *
  954  	 * WARNING! Assumes that the kernel interlocks size changes at the
  955  	 *	    vnode level.
  956  	 */
  957  	hammer2_mtx_ex(&ip->lock);
  958  	if (ioflag & IO_APPEND)
  959  		uio->uio_offset = ip->meta.size;
  960  	if ((ip->meta.uflags & APPEND) &&
  961  	    uio->uio_offset != (off_t)ip->meta.size) {
  962  		hammer2_mtx_unlock(&ip->lock);
  963  		return (EPERM);
  964  	}
  965  	old_eof = ip->meta.size;
  966  
  967  	/*
  968  	 * Extend the file if necessary.  If the write fails at some point
  969  	 * we will truncate it back down to cover as much as we were able
  970  	 * to write.
  971  	 *
  972  	 * Doing this now makes it easier to calculate buffer sizes in
  973  	 * the loop.
  974  	 */
  975  	if (uio->uio_offset + uio->uio_resid > old_eof) {
  976  		new_eof = uio->uio_offset + uio->uio_resid;
  977  		modified = 1;
  978  		hammer2_extend_file(ip, new_eof, 1);
  979  	} else {
  980  		new_eof = old_eof;
  981  	}
  982  	/*
  983  	 * Lock order is ip->lock -> truncate_lock.  The truncate lock is taken
  984  	 * only now: hammer2_extend_file() drops and re-takes ip->lock, and
  985  	 * holding truncate_lock across that was a truncate_lock -> ip->lock
  986  	 * reversal reported by WITNESS (harmless only because the vnode lock
  987  	 * serializes writes and truncations).
  988  	 */
  989  	hammer2_mtx_sh(&ip->truncate_lock);
  990  	hammer2_mtx_unlock(&ip->lock);
  991  
  992  	/* UIO write loop. */
  993  	while (uio->uio_resid > 0) {
  994  		/*
  995  		 * This nominally tells us how much we can cluster and
  996  		 * what the logical buffer size needs to be.  Currently
  997  		 * we don't try to cluster the write and just handle one
  998  		 * block at a time.
  999  		 */
 1000  		lblksize = hammer2_calc_logical(ip, uio->uio_offset, &lbase,
 1001  		    NULL);
 1002  		KKASSERT(lblksize <= MAXBSIZE);
 1003  		lbn = lbase / lblksize;
 1004  		loff = (int)(uio->uio_offset - lbase);
 1005  
 1006  		/*
 1007  		 * Calculate bytes to copy this transfer and whether the
 1008  		 * copy completely covers the buffer or not.
 1009  		 */
 1010  		trivial = 0;
 1011  		n = lblksize - loff;
 1012  		if (n > uio->uio_resid) {
 1013  			n = uio->uio_resid;
 1014  			if (((hammer2_key_t)loff == lbase) &&
 1015  			    (uio->uio_offset + n == new_eof))
 1016  				trivial = 1;
 1017  			endofblk = 0;
 1018  		} else {
 1019  			if (loff == 0)
 1020  				trivial = 1;
 1021  			endofblk = 1;
 1022  		}
 1023  		if (lbase >= new_eof)
 1024  			trivial = 1;
 1025  
 1026  		/* Get the buffer. */
 1027  		if (uio->uio_segflg == UIO_NOCOPY) {
 1028  			/*
 1029  			 * Issuing a write with the same data backing the
 1030  			 * buffer.  Instantiate the buffer to collect the
 1031  			 * backing vm pages, then read-in any missing bits.
 1032  			 *
 1033  			 * This case is used by vop_stdputpages().
 1034  			 */
 1035  			bp = getblk(vp, lbn, lblksize, 0, 0, 0);
 1036  			if ((bp->b_flags & B_CACHE) == 0) {
 1037  				bqrelse(bp);
 1038  				error = bread(vp, lbn, lblksize, NOCRED, &bp);
 1039  			}
 1040  		} else if (trivial) {
 1041  			/*
 1042  			 * Even though we are entirely overwriting the buffer
 1043  			 * we may still have to zero it out to avoid a
 1044  			 * mmap/write visibility issue.
 1045  			 */
 1046  			bp = getblk(vp, lbn, lblksize, 0, 0, 0);
 1047  			if ((bp->b_flags & B_CACHE) == 0)
 1048  				vfs_bio_clrbuf(bp);
 1049  		} else {
 1050  			/*
 1051  			 * Partial overwrite, read in any missing bits then
 1052  			 * replace the portion being written.
 1053  			 *
 1054  			 * (The strategy code will detect zero-fill physical
 1055  			 * blocks for this case).
 1056  			 */
 1057  			error = bread(vp, lbn, lblksize, NOCRED, &bp);
 1058  		}
 1059  		if (error)
 1060  			break;
 1061  
 1062  		if ((ioflag & (IO_SYNC | IO_INVAL)) == (IO_SYNC | IO_INVAL))
 1063  			bp->b_flags |= B_NOCACHE;
 1064  
 1065  		/* Ok, copy the data in. */
 1066  		error = uiomove(bp->b_data + loff, n, uio);
 1067  		modified = 1;
 1068  		if (error && (bp->b_flags & B_CACHE) == 0)
 1069  			vfs_bio_clrbuf(bp);
 1070  		vfs_bio_set_flags(bp, ioflag);
 1071  
 1072  		/*
 1073  		 * WARNING: Pageout daemon will issue UIO_NOCOPY writes
 1074  		 *	    with IO_SYNC or IO_ASYNC set.  These writes
 1075  		 *	    must be handled as the pageout daemon expects.
 1076  		 *
 1077  		 * NOTE!    H2 relies on cluster_write() here because it
 1078  		 *	    cannot preallocate disk blocks at the logical
 1079  		 *	    level due to not knowing what the compression
 1080  		 *	    size will be at this time.
 1081  		 *
 1082  		 *	    We must use cluster_write() here and we depend
 1083  		 *	    on the write-behind feature to flush buffers
 1084  		 *	    appropriately.  If we let the buffer daemons do
 1085  		 *	    it the block allocations will be all over the
 1086  		 *	    map.
 1087  		 */
 1088  		if (ioflag & IO_SYNC) {
 1089  			(void)bwrite(bp);
 1090  		} else if ((ioflag & IO_DIRECT) && endofblk) {
 1091  			/* bp->b_flags |= B_CLUSTEROK; */
 1092  			bawrite(bp);
 1093  		} else if ((ioflag & IO_ASYNC) || vm_page_count_severe() ||
 1094  		    buf_dirty_count_severe()) {
 1095  			/* bp->b_flags |= B_CLUSTEROK; */
 1096  			bawrite(bp);
 1097  		} else if (vp->v_mount->mnt_flag & MNT_NOCLUSTERW) {
 1098  			bdwrite(bp);
 1099  		} else {
 1100  			bp->b_flags |= B_CLUSTEROK;
 1101  			cluster_write_vn(vp, &ip->clusterw, bp, new_eof,
 1102  			    seqcount, 0);
 1103  		}
 1104  	}
 1105  
 1106  	/*
 1107  	 * Cleanup.  If we extended the file EOF but failed to write through
 1108  	 * the entire write is a failure and we have to back-up.
 1109  	 */
 1110  	if (error && new_eof != old_eof) {
 1111  		hammer2_mtx_unlock(&ip->truncate_lock);
 1112  		hammer2_mtx_ex(&ip->lock); /* note lock order */
 1113  		hammer2_mtx_ex(&ip->truncate_lock); /* note lock order */
 1114  		hammer2_truncate_file(ip, old_eof);
 1115  		if (ip->flags & HAMMER2_INODE_MODIFIED) {
 1116  			/*
```

## II.3 DragonFly master (scaricato il 26/11/2026)

`/tmp/claude-1001/-mnt-linuxulator2-freebsd-radxa-src/5c397449-f584-4e61-9504-47b7fe6ab862/scratchpad/dfly/hammer2_vnops.c` righe 1045-1063:
```c
 1045  	 */
 1046  	while (uio->uio_resid > 0) {
 1047  		hammer2_key_t lbase;
 1048  		int trivial;
 1049  		int endofblk;
 1050  		int lblksize;
 1051  		int loff;
 1052  		int n;
 1053  
 1054  		/*
 1055  		 * Don't allow the buffer build to blow out the buffer
 1056  		 * cache.
 1057  		 */
 1058  		if ((ioflag & IO_RECURSE) == 0)
 1059  			bwillwrite(HAMMER2_PBUFSIZE);
 1060  
 1061  		/*
 1062  		 * This nominally tells us how much we can cluster and
 1063  		 * what the logical buffer size needs to be.  Currently
```

`/tmp/claude-1001/-mnt-linuxulator2-freebsd-radxa-src/5c397449-f584-4e61-9504-47b7fe6ab862/scratchpad/dfly/hammer2_vnops.c` righe 1118-1132:
```c
 1118  			if ((bp->b_flags & B_CACHE) == 0)
 1119  				vfs_bio_clrbuf(bp);
 1120  		} else {
 1121  			/*
 1122  			 * Partial overwrite, read in any missing bits then
 1123  			 * replace the portion being written.
 1124  			 *
 1125  			 * (The strategy code will detect zero-fill physical
 1126  			 * blocks for this case).
 1127  			 */
 1128  			error = bread_kvabio(ip->vp, lbase, lblksize, &bp);
 1129  			if (error == 0)
 1130  				bheavy(bp);
 1131  		}
 1132  
```

`/tmp/claude-1001/-mnt-linuxulator2-freebsd-radxa-src/5c397449-f584-4e61-9504-47b7fe6ab862/scratchpad/dfly/vfs_bio.c` righe 407-487:
```c
  407  }
  408  
  409  /*
  410   * bd_heatup()
  411   *
  412   *	Get the buf_daemon heated up when the number of running and dirty
  413   *	buffers exceeds the mid-point.
  414   *
  415   *	Return the total number of dirty bytes past the second mid point
  416   *	as a measure of how much excess dirty data there is in the system.
  417   */
  418  long
  419  bd_heatup(void)
  420  {
  421  	long mid1;
  422  	long mid2;
  423  	long totalspace;
  424  
  425  	mid1 = lodirtybufspace + (hidirtybufspace - lodirtybufspace) / 2;
  426  
  427  	totalspace = runningbufspace + dirtykvaspace;
  428  	if (totalspace >= mid1 || dirtybufcount >= nbuf / 2) {
  429  		bd_speedup();
  430  		mid2 = mid1 + (hidirtybufspace - mid1) / 2;
  431  		if (totalspace >= mid2)
  432  			return(totalspace - mid2);
  433  	}
  434  	return(0);
  435  }
  436  
  437  /*
  438   * bd_wait()
  439   *
  440   *	Wait for the buffer cache to flush (totalspace) bytes worth of
  441   *	buffers, then return.
  442   *
  443   *	Regardless this function blocks while the number of dirty buffers
  444   *	exceeds hidirtybufspace.
  445   */
  446  void
  447  bd_wait(long totalspace)
  448  {
  449  	u_int i;
  450  	u_int j;
  451  	u_int mi;
  452  	int count;
  453  
  454  	if (curthread == bufdaemonhw_td || curthread == bufdaemon_td)
  455  		return;
  456  
  457  	while (totalspace > 0) {
  458  		bd_heatup();
  459  
  460  		/*
  461  		 * Order is important.  Suppliers adjust bd_wake_index after
  462  		 * updating runningbufspace/dirtykvaspace.  We want to fetch
  463  		 * bd_wake_index before accessing.  Any error should thus
  464  		 * be in our favor.
  465  		 */
  466  		i = atomic_fetchadd_int(&bd_wake_index, 0);
  467  		if (totalspace > runningbufspace + dirtykvaspace)
  468  			totalspace = runningbufspace + dirtykvaspace;
  469  		count = totalspace / MAXBSIZE;
  470  		if (count >= BD_WAKE_SIZE / 2)
  471  			count = BD_WAKE_SIZE / 2;
  472  		i = i + count;
  473  		mi = i & BD_WAKE_MASK;
  474  
  475  		/*
  476  		 * This is not a strict interlock, so we play a bit loose
  477  		 * with locking access to dirtybufspace*.  We have to re-check
  478  		 * bd_wake_index to ensure that it hasn't passed us.
  479  		 */
  480  		tsleep_interlock(&bd_wake_ary[mi], 0);
  481  		atomic_add_int(&bd_wake_ary[mi], 1);
  482  		j = atomic_fetchadd_int(&bd_wake_index, 0);
  483  		if ((int)(i - j) >= 0)
  484  			tsleep(&bd_wake_ary[mi], PINTERLOCKED, "flstik", hz);
  485  
  486  		totalspace = runningbufspace + dirtykvaspace - hidirtybufspace;
  487  	}
```

`/tmp/claude-1001/-mnt-linuxulator2-freebsd-radxa-src/5c397449-f584-4e61-9504-47b7fe6ab862/scratchpad/dfly/vfs_bio.c` righe 1193-1212:
```c
 1193  
 1194  /*
 1195   * Set B_HEAVY, indicating that this is a heavy-weight buffer that
 1196   * needs to be flushed with a different buf_daemon thread to avoid
 1197   * deadlocks.  B_HEAVY also imposes restrictions in getnewbuf().
 1198   */
 1199  void
 1200  bheavy(struct buf *bp)
 1201  {
 1202  	if ((bp->b_flags & B_HEAVY) == 0) {
 1203  		bp->b_flags |= B_HEAVY;
 1204  		if (bp->b_flags & B_DELWRI) {
 1205  			atomic_add_long(&dirtybufcounthw, 1);
 1206  			atomic_add_long(&dirtybufspacehw, bp->b_bufsize);
 1207  		}
 1208  	}
 1209  }
 1210  
 1211  /*
 1212   * bundirty:
```

`/tmp/claude-1001/-mnt-linuxulator2-freebsd-radxa-src/5c397449-f584-4e61-9504-47b7fe6ab862/scratchpad/dfly/vfs_bio.c` righe 1855-1895:
```c
 1855  			     bp->b_xio.xio_npages);
 1856  	CPUMASK_ASSZERO(bp->b_cpumask);
 1857  	if (bp->b_bufsize) {
 1858  		atomic_add_long(&bufspace, -bp->b_bufsize);
 1859  		bp->b_bufsize = 0;
 1860  		bufspacewakeup();
 1861  	}
 1862  	bp->b_xio.xio_npages = 0;
 1863  	bp->b_flags &= ~(B_VMIO | B_TTC);
 1864  	KKASSERT (LIST_FIRST(&bp->b_dep) == NULL);
 1865  	if (bp->b_vp)
 1866  		brelvp(bp);
 1867  }
 1868  
 1869  /*
 1870   * Find and initialize a new buffer header, freeing up existing buffers
 1871   * in the bufqueues as necessary.  The new buffer is returned locked.
 1872   *
 1873   * Important:  B_INVAL is not set.  If the caller wishes to throw the
 1874   * buffer away, the caller must set B_INVAL prior to calling brelse().
 1875   *
 1876   * We block if:
 1877   *	We have insufficient buffer headers
 1878   *	We have insufficient buffer space
 1879   *
 1880   * To avoid VFS layer recursion we do not flush dirty buffers ourselves.
 1881   * Instead we ask the buf daemon to do it for us.  We attempt to
 1882   * avoid piecemeal wakeups of the pageout daemon.
 1883   */
 1884  struct buf *
 1885  getnewbuf(int blkflags, int slptimeo, int size, int maxsize)
 1886  {
 1887  	struct bufpcpu *pcpu;
 1888  	struct buf *bp;
 1889  	struct buf *nbp;
 1890  	int nqindex;
 1891  	int nqcpu;
 1892  	int slpflags = (blkflags & GETBLK_PCATCH) ? PCATCH : 0;
 1893  	int maxloops = 200000;
 1894  	int restart_reason = 0;
 1895  	struct buf *restart_bp = NULL;
```

`/tmp/claude-1001/-mnt-linuxulator2-freebsd-radxa-src/5c397449-f584-4e61-9504-47b7fe6ab862/scratchpad/dfly/vfs_bio.c` righe 2104-2132:
```c
 2104  		reinitbufbio(bp);
 2105  		KKASSERT(LIST_FIRST(&bp->b_dep) == NULL);
 2106  		buf_dep_init(bp);
 2107  		if (blkflags & GETBLK_BHEAVY)
 2108  			bp->b_flags |= B_HEAVY;
 2109  
 2110  		if (bufspace >= hibufspace)
 2111  			*flushingp = 1;
 2112  		if (bufspace < lobufspace)
 2113  			*flushingp = 0;
 2114  		if (*flushingp) {
 2115  			bp->b_flags |= B_INVAL;
 2116  			brelse(bp);
 2117  			restart_reason = 5;
 2118  			restart_bp = bp;
 2119  			goto restart;
 2120  		}
 2121  
 2122  		/*
 2123  		 * b_refs can transition to a non-zero value while we hold
 2124  		 * the buffer locked due to a findblk().  Our brelvp() above
 2125  		 * interlocked any future possible transitions due to
 2126  		 * findblk()s.
 2127  		 *
 2128  		 * If we find b_refs to be non-zero we can destroy the
 2129  		 * buffer's contents but we cannot yet reuse the buffer.
 2130  		 */
 2131  		if (bp->b_refs) {
 2132  			bp->b_flags |= B_INVAL;
```

`/tmp/claude-1001/-mnt-linuxulator2-freebsd-radxa-src/5c397449-f584-4e61-9504-47b7fe6ab862/scratchpad/dfly/vfs_bio.c` righe 2228-2320:
```c
 2228  static void
 2229  buf_daemon1(struct thread *td, int queue, int (*buf_limit_fn)(long), 
 2230  	    int *bd_req)
 2231  {
 2232  	long limit;
 2233  	struct buf *marker;
 2234  
 2235  	marker = kmalloc(sizeof(*marker), M_BIOBUF, M_WAITOK | M_ZERO);
 2236  	marker->b_flags |= B_MARKER;
 2237  	marker->b_qindex = BQUEUE_NONE;
 2238  	marker->b_qcpu = 0;
 2239  
 2240  	/*
 2241  	 * This process needs to be suspended prior to shutdown sync.
 2242  	 */
 2243  	EVENTHANDLER_REGISTER(shutdown_pre_sync, shutdown_kproc,
 2244  			      td, SHUTDOWN_PRI_LAST);
 2245  	curthread->td_flags |= TDF_SYSTHREAD;
 2246  
 2247  	/*
 2248  	 * This process is allowed to take the buffer cache to the limit
 2249  	 */
 2250  	for (;;) {
 2251  		kproc_suspend_loop();
 2252  
 2253  		/*
 2254  		 * Do the flush as long as the number of dirty buffers
 2255  		 * (including those running) exceeds lodirtybufspace.
 2256  		 *
 2257  		 * When flushing limit running I/O to hirunningspace
 2258  		 * Do the flush.  Limit the amount of in-transit I/O we
 2259  		 * allow to build up, otherwise we would completely saturate
 2260  		 * the I/O system.  Wakeup any waiting processes before we
 2261  		 * normally would so they can run in parallel with our drain.
 2262  		 *
 2263  		 * Our aggregate normal+HW lo water mark is lodirtybufspace,
 2264  		 * but because we split the operation into two threads we
 2265  		 * have to cut it in half for each thread.
 2266  		 */
 2267  		waitrunningbufspace();
 2268  		limit = lodirtybufspace / 2;
 2269  		while (buf_limit_fn(limit)) {
 2270  			if (flushbufqueues(marker, queue) == 0)
 2271  				break;
 2272  			if (runningbufspace < hirunningspace)
 2273  				continue;
 2274  			waitrunningbufspace();
 2275  		}
 2276  
 2277  		/*
 2278  		 * We reached our low water mark, reset the
 2279  		 * request and sleep until we are needed again.
 2280  		 * The sleep is just so the suspend code works.
 2281  		 */
 2282  		tsleep_interlock(bd_req, 0);
 2283  		if (atomic_swap_int(bd_req, 0) == 0)
 2284  			tsleep(bd_req, PINTERLOCKED, "psleep", hz);
 2285  	}
 2286  	/* NOT REACHED */
 2287  	/*kfree(marker, M_BIOBUF);*/
 2288  }
 2289  
 2290  static int
 2291  buf_daemon_limit(long limit)
 2292  {
 2293  	return (runningbufspace + dirtykvaspace > limit ||
 2294  		dirtybufcount - dirtybufcounthw >= nbuf / 2);
 2295  }
 2296  
 2297  static int
 2298  buf_daemon_hw_limit(long limit)
 2299  {
 2300  	return (runningbufspace + dirtykvaspace > limit ||
 2301  		dirtybufcounthw >= nbuf / 2);
 2302  }
 2303  
 2304  static void
 2305  buf_daemon(void)
 2306  {
 2307  	buf_daemon1(bufdaemon_td, BQUEUE_DIRTY, buf_daemon_limit, 
 2308  		    &bd_request);
 2309  }
 2310  
 2311  static void
 2312  buf_daemon_hw(void)
 2313  {
 2314  	buf_daemon1(bufdaemonhw_td, BQUEUE_DIRTY_HW, buf_daemon_hw_limit,
 2315  		    &bd_request_hw);
 2316  }
 2317  
 2318  /*
 2319   * Flush up to (flushperqueue) buffers in the dirty queue.  Each cpu has a
 2320   * localized version of the queue.  Each call made to this function iterates
```

## II.4 DDB, primo stallo (panic deadlkres, 26/11 ~18:30, kernel #19, 4 domini)
```
panic: deadlres_td_sleep_q: possible deadlock detected for 0xfffff80102438000 (cron), blocked for 180123 ticks

cpuid = 3
time = 1795713901
KDB: stack backtrace:
db_trace_self_wrapper() at db_trace_self_wrapper+0x36/frame 0xfffffe008c7bbd20
vpanic() at vpanic+0x149/frame 0xfffffe008c7bbe50
panic() at panic+0x43/frame 0xfffffe008c7bbeb0
deadlkres() at deadlkres+0x32a/frame 0xfffffe008c7bbef0
fork_exit() at fork_exit+0x94/frame 0xfffffe008c7bbf30
fork_trampoline() at fork_trampoline+0xe/frame 0xfffffe008c7bbf30
--- trap 0, rip = 0, rsp = 0, rbp = 0 ---
KDB: enter: panic
[ thread pid 0 tid 100073 ]
Stopped at      kdb_enter+0x33: movq    $0,0x11335c2(%rip)
db> show alllocks
Process 60656 (cron) thread 0xfffff8000556b780 (100263)
exclusive lockmgr ufs (ufs) r = 0 (0xfffff80003d56070) locked @ /mnt/linuxulator2/vm/hammer2/src/sys/kern/vfs_vnops.c:630
Process 60651 (sh) thread 0xfffff800054ff000 (100132)
exclusive lockmgr ufs (ufs) r = 0 (0xfffff80003a5f3e0) locked @ /mnt/linuxulator2/vm/hammer2/src/sys/kern/vfs_vnops.c:630
Process 60647 (cp) thread 0xfffff80102437000 (100124)
exclusive lockmgr pbufwait (pbufwait) r = 0 (0xfffffe0082d47080) locked @ /mnt/linuxulator2/vm/hammer2/src/sys/vm/vm_pager.c:473
shared lockmgr ufs (ufs) r = 0 (0xfffff801a7c70908) locked @ /mnt/linuxulator2/vm/hammer2/src/sys/kern/vfs_vnops.c:3888
Process 14 (syncer) thread 0xfffff80102e51000 (100090)
exclusive sx h2io (h2io) r = 0 (0xfffff800b3733708) locked @ /mnt/linuxulator2/vm/hammer2/src/sys/fs/hammer2/hammer2_os.h:193
exclusive sx h2ch (h2ch) r = 0 (0xfffff8014601e418) locked @ /mnt/linuxulator2/vm/hammer2/src/sys/fs/hammer2/hammer2_os.h:193
exclusive sx h2ch (h2ch) r = 0 (0xfffff800039aae18) locked @ /mnt/linuxulator2/vm/hammer2/src/sys/fs/hammer2/hammer2_os.h:193
exclusive sx h2ip (h2ip) r = 0 (0xfffffe00af32fa60) locked @ /mnt/linuxulator2/vm/hammer2/src/sys/fs/hammer2/hammer2_os.h:193
exclusive lockmgr hammer2 (hammer2) r = 0 (0xfffff801460a3750) locked @ /mnt/linuxulator2/vm/hammer2/src/sys/kern/vfs_subr.c:3420
Process 8 (bufdaemon) thread 0xfffff80102e52000 (100082)
exclusive sx h2io (h2io) r = 0 (0xfffff80169375d08) locked @ /mnt/linuxulator2/vm/hammer2/src/sys/fs/hammer2/hammer2_os.h:193
exclusive sx h2ch (h2ch) r = 0 (0xfffff800b3f3d618) locked @ /mnt/linuxulator2/vm/hammer2/src/sys/fs/hammer2/hammer2_os.h:193
exclusive sx h2ch (h2ch) r = 0 (0xfffff800b3f3d818) locked @ /mnt/linuxulator2/vm/hammer2/src/sys/fs/hammer2/hammer2_os.h:193
exclusive lockmgr hammer2 (hammer2) r = 0 (0xfffff800037ff3e0) locked @ /mnt/linuxulator2/vm/hammer2/src/sys/kern/vfs_bio.c:3667
Process 0 (kernel) thread 0xfffff80102e40780 (100073)
exclusive sleep mutex process lock (process lock) r = 0 (0xfffffe0082d58128) locked @ /mnt/linuxulator2/vm/hammer2/src/sys/kern/kern_clock.c:265
Tracing pid 8 tid 100082 td 0xfffff80102e52000
sched_ule_switch() at sched_ule_switch+0x615/frame 0xfffffe008c7de6e0
mi_switch() at mi_switch+0x172/frame 0xfffffe008c7de700
sleepq_switch() at sleepq_switch+0x109/frame 0xfffffe008c7de740
_sleep() at _sleep+0x2c1/frame 0xfffffe008c7de7f0
bufspace_wait() at bufspace_wait+0x1cd/frame 0xfffffe008c7de850
getnewbuf() at getnewbuf+0x2c8/frame 0xfffffe008c7de8c0
getblkx() at getblkx+0x56b/frame 0xfffffe008c7de980
cluster_read() at cluster_read+0x113/frame 0xfffffe008c7dea80
hammer2_bread() at hammer2_bread+0x54/frame 0xfffffe008c7dead0
hammer2_io_getblk() at hammer2_io_getblk+0x223/frame 0xfffffe008c7deb30
hammer2_io_newnz() at hammer2_io_newnz+0x14/frame 0xfffffe008c7deb50
hammer2_xop_strategy_write() at hammer2_xop_strategy_write+0x773/frame 0xfffffe008c7dec70
hammer2_xop_start() at hammer2_xop_start+0x96/frame 0xfffffe008c7decb0
hammer2_strategy() at hammer2_strategy+0xcd/frame 0xfffffe008c7dece0
VOP_STRATEGY_APV() at VOP_STRATEGY_APV+0x5d/frame 0xfffffe008c7ded10
bufstrategy() at bufstrategy+0x4e/frame 0xfffffe008c7ded50
bufwrite() at bufwrite+0x246/frame 0xfffffe008c7deda0
vfs_bio_awrite() at vfs_bio_awrite+0x250/frame 0xfffffe008c7dee10
flushbufqueues() at flushbufqueues+0x551/frame 0xfffffe008c7deeb0
--More--        buf_daemon() at buf_daemon+0x22e/frame 0xfffffe008c7deef0
--More--        fork_exit() at fork_exit+0x94/frame 0xfffffe008c7def30
fork_trampoline() at fork_trampoline+0xe/frame 0xfffffe008c7def30
--- trap 0, rip = 0, rsp = 0, rbp = 0 ---
Tracing pid 14 tid 100090 td 0xfffff80102e51000
sched_ule_switch() at sched_ule_switch+0x615/frame 0xfffffe008c7d47a0
mi_switch() at mi_switch+0x172/frame 0xfffffe008c7d47c0
sleepq_switch() at sleepq_switch+0x109/frame 0xfffffe008c7d4800
_sleep() at _sleep+0x2c1/frame 0xfffffe008c7d48b0
bufspace_wait() at bufspace_wait+0x1cd/frame 0xfffffe008c7d4910
getnewbuf() at getnewbuf+0x2c8/frame 0xfffffe008c7d4980
getblkx() at getblkx+0x56b/frame 0xfffffe008c7d4a40
cluster_read() at cluster_read+0x113/frame 0xfffffe008c7d4b40
hammer2_bread() at hammer2_bread+0x54/frame 0xfffffe008c7d4b90
hammer2_io_getblk() at hammer2_io_getblk+0x223/frame 0xfffffe008c7d4bf0
hammer2_io_bread() at hammer2_io_bread+0x14/frame 0xfffffe008c7d4c10
hammer2_chain_load_data() at hammer2_chain_load_data+0x12f/frame 0xfffffe008c7d4c50
hammer2_chain_lock() at hammer2_chain_lock+0x1d1/frame 0xfffffe008c7d4c80
hammer2_inode_chain() at hammer2_inode_chain+0x73/frame 0xfffffe008c7d4cb0
hammer2_xop_inode_create_ins() at hammer2_xop_inode_create_ins+0xa9/frame 0xfffffe008c7d4d00
hammer2_xop_start() at hammer2_xop_start+0x96/frame 0xfffffe008c7d4d40
hammer2_inode_chain_ins() at hammer2_inode_chain_ins+0x60/frame 0xfffffe008c7d4d70
hammer2_vfs_sync_pmp() at hammer2_vfs_sync_pmp+0x3f7/frame 0xfffffe008c7d4dd0
hammer2_sync() at hammer2_sync+0x10/frame 0xfffffe008c7d4de0
--More--        sync_fsync() at sync_fsync+0xfb/frame 0xfffffe008c7d4e30
--More--        VOP_FSYNC_APV() at VOP_FSYNC_APV+0x5d/frame 0xfffffe008c7d4e60
sched_sync() at sched_sync+0x454/frame 0xfffffe008c7d4ef0
fork_exit() at fork_exit+0x94/frame 0xfffffe008c7d4f30
fork_trampoline() at fork_trampoline+0xe/frame 0xfffffe008c7d4f30
--- trap 0, rip = 0, rsp = 0, rbp = 0 ---
db> show bufqueues
bqempty: 35390
Buf domain 0
        freebufs        9905
        lofreebufs      128
        hifreebufs      192

        bufspace        216498176
        maxbufspace     216514560
        hibufspace      216350720
        lobufspace      205533184
        bufspacethresh  210941952

        numdirtybuffers 3309
        lodirtybuffers  1654
        hidirtybuffers  3308
        dirtybufthresh  2977

        cleanq count    0 (0)
        dirtyq count    3309 (216465408)
        wakeup          1
        lim             66
        CPU 0, 0, 0, 0,
        Locked buffers: 3 space 163840
        Total buffers: 4625 space 216498176
Buf domain 1
        freebufs        9479
        lofreebufs      128
        hifreebufs      192

        bufspace        205524992
        maxbufspace     216514560
        hibufspace      216350720
        lobufspace      205533184
        bufspacethresh  210941952

        numdirtybuffers 1809
        lodirtybuffers  1654
        hidirtybuffers  3308
        dirtybufthresh  2977

        cleanq count    1708 (74760192)
        dirtyq count    1810 (118620160)
        wakeup          0
        lim             66
        CPU 42, 65, 54, 57,
        Locked buffers: 1 space 65536
        Total buffers: 4507 space 205524992
Buf domain 2
db> show vnode 0xfffff80020c27c08
vnode 0xfffff80020c27c08: type VCHR state VSTATE_CONSTRUCTED op 0xffffffff81aaeb40
    usecount 1, writecount 0, refcount 92 seqc users 0 rdev 0xfffff80003493000
    hold count flags ()
    flags ()
    v_object 0xfffff800055153a0 ref 0 pages 104096 cleanbuf 0 dirtybuf 90
    lock type devfs: UNLOCKED
	dev vtbd2
db> x/x 0xfffff80020c27d78,1
0xfffff80020c27d78:     0
```

## II.5 DDB, riproduttore (kern.nbuf=2048, un dominio, 26/11 21:09)
```
db> show bufqueues
bqempty: 672
Buf domain 0
        freebufs        1540
        lofreebufs      161
        hifreebufs      241

        bufspace        32804864
        maxbufspace     33554432
        hibufspace      32899072
        lobufspace      31254107
        bufspacethresh  32076589

        numdirtybuffers 505
        lodirtybuffers  266
        hidirtybuffers  532
        dirtybufthresh  478

        cleanq count    1 (65536)
        dirtyq count    506 (32673792)
        wakeup          1
        lim             10
        CPU 0, 0, 0, 0,
        Locked buffers: 3 space 196608
        Total buffers: 1376 space 32804864
Tracing command bufdaemon pid 8 tid 100082 td 0xfffff8000450b780
sched_ule_switch() at sched_ule_switch+0x615/frame 0xfffffe00583d5610
mi_switch() at mi_switch+0x172/frame 0xfffffe00583d5630
sleepq_switch() at sleepq_switch+0x109/frame 0xfffffe00583d5670
_sleep() at _sleep+0x2c1/frame 0xfffffe00583d5720
bufspace_wait() at bufspace_wait+0x1cd/frame 0xfffffe00583d5780
getnewbuf() at getnewbuf+0x2c8/frame 0xfffffe00583d57f0
getblkx() at getblkx+0x56b/frame 0xfffffe00583d58b0
cluster_read() at cluster_read+0x113/frame 0xfffffe00583d59b0
hammer2_bread() at hammer2_bread+0x54/frame 0xfffffe00583d5a00
hammer2_io_getblk() at hammer2_io_getblk+0x2e1/frame 0xfffffe00583d5a60
hammer2_dedup_lookup() at hammer2_dedup_lookup+0xd7/frame 0xfffffe00583d5ae0
hammer2_assign_physical() at hammer2_assign_physical+0xe4/frame 0xfffffe00583d5b50
hammer2_xop_strategy_write() at hammer2_xop_strategy_write+0x68c/frame 0xfffffe00583d5c70
hammer2_xop_start() at hammer2_xop_start+0x96/frame 0xfffffe00583d5cb0
hammer2_strategy() at hammer2_strategy+0xcd/frame 0xfffffe00583d5ce0
VOP_STRATEGY_APV() at VOP_STRATEGY_APV+0x5d/frame 0xfffffe00583d5d10
bufstrategy() at bufstrategy+0x4e/frame 0xfffffe00583d5d50
bufwrite() at bufwrite+0x246/frame 0xfffffe00583d5da0
vfs_bio_awrite() at vfs_bio_awrite+0x250/frame 0xfffffe00583d5e10
flushbufqueues() at flushbufqueues+0x551/frame 0xfffffe00583d5eb0
buf_daemon() at buf_daemon+0x22e/frame 0xfffffe00583d5ef0
fork_exit() at fork_exit+0x94/frame 0xfffffe00583d5f30
fork_trampoline() at fork_trampoline+0xe/frame 0xfffffe00583d5f30
--- trap 0, rip = 0, rsp = 0, rbp = 0 ---
Tracing command syncer pid 14 tid 100087 td 0xfffff8000450a780
sched_ule_switch() at sched_ule_switch+0x615/frame 0xfffffe00583cb780
mi_switch() at mi_switch+0x172/frame 0xfffffe00583cb7a0
sleepq_switch() at sleepq_switch+0x109/frame 0xfffffe00583cb7e0
_sleep() at _sleep+0x2c1/frame 0xfffffe00583cb890
bufspace_wait() at bufspace_wait+0x1cd/frame 0xfffffe00583cb8f0
getnewbuf() at getnewbuf+0x2c8/frame 0xfffffe00583cb960
getblkx() at getblkx+0x56b/frame 0xfffffe00583cba20
cluster_read() at cluster_read+0x113/frame 0xfffffe00583cbb20
hammer2_bread() at hammer2_bread+0x54/frame 0xfffffe00583cbb70
hammer2_io_getblk() at hammer2_io_getblk+0x223/frame 0xfffffe00583cbbd0
hammer2_io_bread() at hammer2_io_bread+0x14/frame 0xfffffe00583cbbf0
hammer2_chain_load_data() at hammer2_chain_load_data+0x12f/frame 0xfffffe00583cbc30
hammer2_chain_lock() at hammer2_chain_lock+0x1d1/frame 0xfffffe00583cbc60
hammer2_inode_chain() at hammer2_inode_chain+0x73/frame 0xfffffe00583cbc90
hammer2_xop_inode_flush() at hammer2_xop_inode_flush+0x48/frame 0xfffffe00583cbd10
hammer2_xop_start() at hammer2_xop_start+0x96/frame 0xfffffe00583cbd50
hammer2_inode_chain_flush() at hammer2_inode_chain_flush+0x2c/frame 0xfffffe00583cbd70
hammer2_vfs_sync_pmp() at hammer2_vfs_sync_pmp+0x5bc/frame 0xfffffe00583cbdd0
hammer2_sync() at hammer2_sync+0x10/frame 0xfffffe00583cbde0
sync_fsync() at sync_fsync+0xfb/frame 0xfffffe00583cbe30
VOP_FSYNC_APV() at VOP_FSYNC_APV+0x5d/frame 0xfffffe00583cbe60
sched_sync() at sched_sync+0x454/frame 0xfffffe00583cbef0
fork_exit() at fork_exit+0x94/frame 0xfffffe00583cbf30
fork_trampoline() at fork_trampoline+0xe/frame 0xfffffe00583cbf30
--- trap 0, rip = 0, rsp = 0, rbp = 0 ---
Tracing command cp pid 1550 tid 100132 td 0xfffff80002cfd000
sched_ule_switch() at sched_ule_switch+0x615/frame 0xfffffe00583ee3f0
mi_switch() at mi_switch+0x172/frame 0xfffffe00583ee410
sleepq_switch() at sleepq_switch+0x109/frame 0xfffffe00583ee450
_sleep() at _sleep+0x2c1/frame 0xfffffe00583ee500
bufspace_wait() at bufspace_wait+0x1cd/frame 0xfffffe00583ee560
getnewbuf() at getnewbuf+0x2c8/frame 0xfffffe00583ee5d0
getblkx() at getblkx+0x56b/frame 0xfffffe00583ee690
cluster_read() at cluster_read+0x113/frame 0xfffffe00583ee790
hammer2_bread() at hammer2_bread+0x54/frame 0xfffffe00583ee7e0
hammer2_io_getblk() at hammer2_io_getblk+0x223/frame 0xfffffe00583ee840
hammer2_io_bread() at hammer2_io_bread+0x14/frame 0xfffffe00583ee860
hammer2_chain_load_data() at hammer2_chain_load_data+0x12f/frame 0xfffffe00583ee8a0
hammer2_chain_lock() at hammer2_chain_lock+0x1d1/frame 0xfffffe00583ee8d0
hammer2_chain_lookup() at hammer2_chain_lookup+0x332/frame 0xfffffe00583ee9f0
hammer2_xop_inode_create_det() at hammer2_xop_inode_create_det+0x67/frame 0xfffffe00583eea50
hammer2_xop_start() at hammer2_xop_start+0x96/frame 0xfffffe00583eea90
hammer2_inode_create_normal() at hammer2_inode_create_normal+0x33d/frame 0xfffffe00583eeb10
hammer2_symlink() at hammer2_symlink+0xb9/frame 0xfffffe00583eebb0
VOP_SYMLINK_APV() at VOP_SYMLINK_APV+0x5a/frame 0xfffffe00583eebd0
kern_symlinkat() at kern_symlinkat+0x2ef/frame 0xfffffe00583eedf0
amd64_syscall() at amd64_syscall+0x17c/frame 0xfffffe00583eef30
fast_syscall_common() at fast_syscall_common+0xf8/frame 0xfffffe00583eef30
--- syscall (502, FreeBSD ELF64, symlinkat), rip = 0x330e27eaf7ba, rsp = 0x330e244c8738, rbp = 0x330e244c8b70 ---
```

## II.6 Riproduttore e previsioni

`/mnt/linuxulator2/vm/hammer2/banco/g0/riproduci_bufspace.sh`:
```
#!/bin/sh
# riproduci_bufspace.sh -- DENTRO la VM (avviata con LENV=kern.nbuf=2048: un solo dominio di buffer da ~32 MB):
# copia /usr/share su /mnt/h2a in ciclo (e cancella la copia precedente) per <minuti>, e ogni 5 s registra
# bufspace, buffer sporchi e lo stato del bufdaemon in /root/g0/bufspace-<data>.log.
# Lo stallo del 26/11 (bufdaemon fermo in hammer2_strategy -> getblkx -> bufspace_wait) si vede come copia che non
# avanza e, dopo 180 s, panic di deadlkres.  Uso: sh riproduci_bufspace.sh [minuti]   [claude 26/11/2026]
set -u
MIN=${1:-20}
G=/root/g0
L=$G/bufspace-$(date +%Y%m%d-%H%M%S).log
mount | grep -q ' on /mnt/h2a ' || { echo "manca /mnt/h2a"; exit 1; }
echo "nbuf $(sysctl -n kern.nbuf) maxbufspace $(sysctl -n vfs.maxbufspace) hibufspace $(sysctl -n vfs.hibufspace) hidirtybuffers $(sysctl -n vfs.hidirtybuffers)" | tee $L
(
	while :; do
		echo "$(date +%T) bufspace $(sysctl -n vfs.bufspace) dirty $(sysctl -n vfs.numdirtybuffers) bufdaemon $(ps -axo wchan,comm | awk '$2 == "bufdaemon" {print $1}' | head -1)"
		sleep 5
	done
) >> $L &
spia=$!
fine=$(( $(date +%s) + MIN * 60 ))
i=0
while [ $(date +%s) -lt $fine ]; do
	i=$((i + 1))
	cp -R /usr/share /mnt/h2a/rip$i || echo "cp $i rc=$?"
	[ $i -gt 1 ] && rm -rf /mnt/h2a/rip$((i - 1))
	echo "$(date +%T) giro $i fatto" >> $L
done
kill $spia
echo "FINE giri=$i registro $L"
```

`/mnt/linuxulator2/vm/hammer2/banco/g0/riproduci_bufspace2.sh`:
```
#!/bin/sh
# riproduci_bufspace2.sh -- variante piu' stretta di riproduci_bufspace.sh (stessa VM con kern.nbuf=2048):
# <scrittori> processi scrivono file da 256 MB con blocchi da 64 KB di dati casuali (niente blocchi a zero ne'
# compressione) su /mnt/h2a (buffer logici da 64 KB pieni,
# come i file grandi di /usr/lib nella prova del panic), mentre un altro copia /usr/lib in ciclo; per <minuti>.
# Registro ogni 5 s in /root/g0/bufspace2-<data>.log.  Uso: sh riproduci_bufspace2.sh [minuti] [scrittori]
# [claude 26/11/2026]
set -u
MIN=${1:-20}
NS=${2:-4}
G=/root/g0
L=$G/bufspace2-$(date +%Y%m%d-%H%M%S).log
mount | grep -q ' on /mnt/h2a ' || { echo "manca /mnt/h2a"; exit 1; }
echo "nbuf $(sysctl -n kern.nbuf) maxbufspace $(sysctl -n vfs.maxbufspace) hibufspace $(sysctl -n vfs.hibufspace) hidirtybuffers $(sysctl -n vfs.hidirtybuffers) scrittori $NS" | tee $L
fine=$(( $(date +%s) + MIN * 60 ))
(
	while [ $(date +%s) -lt $fine ]; do
		echo "$(date +%T) bufspace $(sysctl -n vfs.bufspace) dirty $(sysctl -n vfs.numdirtybuffers) running $(sysctl -n vfs.runningbufspace) bufdaemon $(ps -axo wchan,comm | awk '$2 == "bufdaemon" {print $1}' | head -1)"
		sleep 5
	done
) >> $L &
mkdir -p /mnt/h2a/big
for s in $(jot $NS); do
	(
		k=0
		while [ $(date +%s) -lt $fine ]; do
			k=$((k + 1))
			dd if=/dev/random of=/mnt/h2a/big/s$s bs=64k count=4096 2>/dev/null || echo "$(date +%T) dd s$s rc=$?" >> $L
			echo "$(date +%T) scrittore $s file $k" >> $L
		done
	) &
done
(
	i=0
	while [ $(date +%s) -lt $fine ]; do
		i=$((i + 1))
		cp -R /usr/lib /mnt/h2a/lib$i 2>/dev/null || echo "$(date +%T) cp $i rc=$?" >> $L
		[ $i -gt 1 ] && rm -rf /mnt/h2a/lib$((i - 1))
		echo "$(date +%T) copia $i" >> $L
	done
) &
wait
echo "FINE registro $L"
```

`/mnt/linuxulator2/vm/hammer2/banco/g0/sorveglia_stallo.sh`:
```
#!/bin/sh
# sorveglia_stallo.sh -- sull'HOST, mentre il riproduttore dello stallo del bufspace gira nella VM h2prova:
# ogni 10 s legge le scritture+letture su <disco> (iostat) e la CPU di bhyve; dopo <campioni> campioni di fila con
# zero I/O e CPU < 5% dichiara lo stallo, entra in DDB con la sequenza da console (CR ~ Ctrl-B,
# ALT_BREAK_TO_DEBUGGER di std.debug) e salva show bufqueues, show alllocks, ps e alltrace in <uscita>.
# Esce anche dopo <minuti> senza stallo.  Uso: sh sorveglia_stallo.sh <uscita> [minuti] [disco] [campioni]
# [claude 26/11/2026]
set -u
OUT=${1:?file di uscita}
MIN=${2:-30}
DISCO=${3:-ada2}
NC=${4:-6}
C=$(ls -t /mnt/linuxulator2/vm/hammer2/registri/vm-console-*.log | head -1)
pid=$(pgrep -f 'bhyve(: | .* )h2prova( |$)' | head -1)
[ -n "$pid" ] || { echo "h2prova non gira"; exit 1; }
fine=$(( $(date +%s) + MIN * 60 ))
zeri=0
while [ $(date +%s) -lt $fine ]; do
	io=$(iostat -x -w 10 -c 2 "$DISCO" | tail -1 | awk '{print $2 + $3}')
	cpu=$(ps -o %cpu= -p "$pid" | tr -d ' ')
	if [ "${io%.*}" = 0 ] && [ "${cpu%.*}" -lt 5 ]; then zeri=$((zeri + 1)); else zeri=0; fi
	[ $zeri -ge $NC ] && break
done
if [ $zeri -lt $NC ]; then echo "$(date +%T) nessuno stallo in $MIN minuti"; exit 0; fi
echo "$(date +%T) STALLO: $NC campioni di fila senza I/O su $DISCO (bhyve cpu $cpu%)"
n0=$(sudo -n wc -c < "$C")
sudo -n sh -c "printf '\r~\002' > /dev/nmdm18B"
sleep 3
sudo -n sh -c "printf 'set \$lines = 0\r' > /dev/nmdm18B"; sleep 2
for c in 'show bufqueues' 'show alllocks' 'ps' 'alltrace'; do
	sudo -n sh -c "printf '$c\r' > /dev/nmdm18B"; sleep 8
done
sleep 10
sudo -n tail -c +$((n0 + 1)) "$C" | tr -d '\r' > "$OUT"
echo "$(date +%T) DDB salvato in $OUT ($(wc -l < "$OUT") righe)"
```

`/mnt/linuxulator2/vm/hammer2/registri/lunghe-k19-20261126/PREVISIONI-bufspace.txt`:
```
PREVISIONI -- riproduttore dello stallo del bufspace (scritte PRIMA di eseguire), 26/11/2026 ~19:15  [claude]
Banco: VM h2prova su ada2p2, LENV=kern.nbuf=2048 (un dominio da ~32 MB), volumi nuovi, riproduci_bufspace.sh 20.
  R1 kernel #19 (senza correzione): lo stallo si ripresenta entro 20 minuti: la copia smette di avanzare,
     bufspace resta a ~hibufspace con dirty alto, bufdaemon con wchan «newbuf»; poi panic deadlkres. In DDB:
     bufdaemon in hammer2_strategy -> ... -> getblkx -> bufspace_wait (come alle 18:30).
  R2 kernel con la correzione: 20 minuti senza stallo (giri che continuano, nessun panic), bufdaemon mai fermo
     su «newbuf» per piu' di qualche campione consecutivo.
Falsificazione: R1 falso (niente stallo in 20 min) = il riproduttore non prova niente: R2 non sarebbe una prova;
  in quel caso si stringe (nbuf piu' piccolo, copie in parallelo) PRIMA di scrivere la correzione.

ESITO R1, primo tentativo (VM avviata ~19:11 ora della VM): STALLO dopo 26 giri (~4 min): ada2 a zero I/O, bhyve
a 0% di CPU, sshd risponde col banner ma il login resta appeso; deadlkres NON scattato in 5+ minuti (nessuno su un
lock). Ultimo campione salvato: bufspace 31461376/hi 32899072, dirty 268 (gli ultimi campioni sono andati persi
con la VM). Le pile in DDB NON ci sono: l'NMI iniettato (bhyvectl --inject-nmi) ha prodotto un double fault e DDB
non rispondeva piu'. Comportamento = R1, prova del MECCANISMO mancante -> secondo tentativo con sorvegliante
sull'host (sorveglia_stallo.sh: 6 campioni da 10 s senza I/O -> CR ~ Ctrl-B -> bufqueues/alllocks/ps/alltrace).

ESITO R1, secondo tentativo (21:06-21:09 ora dell'host): STALLO in ~3 min, DDB salvato (ddb-stallo-r1.txt):
dominio unico bufspace 32804864/hi 32899072, dirtyq 506 (32673792 byte), cleanq 1; in bufspace_wait: bufdaemon
(flushbufqueues -> hammer2_strategy -> xop_strategy_write -> assign_physical -> dedup_lookup -> io_getblk ->
cluster_read -> getblkx -> bufspace_wait), syncer, cp. R1 CONFERMATA, meccanismo compreso (anche una LETTURA del
dispositivo nella strategy, quella della dedup, basta).
```
