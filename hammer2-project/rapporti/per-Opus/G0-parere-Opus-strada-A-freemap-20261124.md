# Parere richiesto a Opus — HAMMER2 su FreeBSD 16: la freemap ruota oltre le 4 intestazioni del volume. Valutazione della «strada A»

**Data:** 24/11/2026. **Autore:** Claude (sessione dell'host), su richiesta dell'utente.
**Destinatario:** Opus (revisore). **Progetto:** HAMMER2 come radice nativa di FreeBSD 16 (amd64), ramo `hammer2-root`
sopra main 5ddfe1e, vendor kusumi/freebsd_hammer2 v1.2.13 (3df307f). Albero: `/mnt/linuxulator2/vm/hammer2/src`, HEAD
`44039cf01`. Il formato su disco e' congelato (compatibile con DragonFly).

**Cosa chiedo:** un giudizio sulla correzione proposta (strada A, §7), con le risposte alle domande del §8, **prima**
che scriva il codice. Ti consegno i dati grezzi (Parte II). Dove scrivo «INFERITO» e' una mia deduzione, non una misura:
trattala come ipotesi da verificare.

---

# PARTE I — Rapporto

## 1. Contesto: il gate G0 e il ciclo dei crash

Il gate G0 della brief chiede, fra l'altro, 500 giri di un ciclo dei crash: un carico scrive marcatori con
`write -> fsync -> rename -> fsync della cartella` (piu' rumore: fsx, copia e cancellazione di `/usr/share/man`,
`hammer2 bulkfree` a ciclo), poi `bhyvectl --destroy` uccide la VM in un punto casuale (5-60 s). Dopo ogni crash:
`fsck_hammer2 -f` completo dei due volumi non montati (tutte e 4 le zone delle intestazioni), montaggio, verifica
sha256 di ogni marcatore il cui fsync era tornato. Kernel di prova: GENERIC + INVARIANTS + WITNESS + `options HAMMER2`.

Prima di questo, il ciclo aveva trovato un altro difetto, gia' corretto: `fsync` non era durevole (57/170 marcatori
persi al primo crash; commit `44039cf01`: per un fsync `MNT_WAIT` si fa `hammer2_vfs_sync_pmp()` sotto `vfs_busy()`).
**Nota: con quella correzione ogni fsync scrive un'intestazione del volume**: nel carico del ciclo sono ~2,5-3,6
intestazioni al secondo per volume.

## 2. Il fatto (OSSERVATO)

Giri 201-421: 221 crash puliti (80.736 verifiche di marcatori, 0 persi). **Giro 422**, `fsck_hammer2 -f /dev/vtbd1`
eseguito PRIMA di qualunque montaggio dopo il crash:

    freemap
    zone.0 0000000000000010
    zone.1 0000000080000010 (best)
    zone.2 0000000100000010
            000000000015000f freemap_leaf 0000000000000000/30 Bad HAMMER2_CHECK_FREEMAP
    zone.3 0000000180000010

Zona migliore pulita, sezione «volume» pulita in tutte e 4 le zone, vtbd2 pulito, nessun marcatore perso.

Le 4 intestazioni (`HAMMER2_SHOW_ALL_VOLUME_HEADERS=1 hammer2 -v freemap /dev/vtbd1`) sono **4 sync consecutive**;
la foglia 0 (key 0, keybits 30) di ciascuna punta a (copia = (blocco − 1) / 5, `HAMMER2_ZONE_FREEMAP_00` = 1,
`_INC` = 5):

| zona | mirror_tid | freemap_node.0 | freemap_leaf.0 | copia della foglia | CRC |
|---|---|---|---|---|---|
| 2 (piu' vecchia) | 96c7 | blocco 0x1b | blocco 0x15 = 21 | **4** | **fallito** (66241751/f1acf904) |
| 3 | 96c8 | 0x25 | 0x1f = 31 | 6 | ok |
| 0 | 96c9 | 0x02 | 0x24 = 36 | 7 | ok |
| 1 (migliore) | 96ca | 0x0c | 0x06 = 6 | 1 (= 9) | ok |

Lettura grezza dei blocchi della zona riservata: i blocchi **11, 16, 21** (copie 2, 3, 4 = 10, 11, 12) differiscono
fra loro di 1-2 byte e di 17 byte dal blocco 6: **tre versioni consecutive della foglia, piu' recenti della 96ca**.
Le intestazioni non sono cambiate fra il crash e la mia lettura (migliore sempre 96ca), e il fsck che ha visto
l'errore e' anteriore al montaggio. ⇒ **fra la scrittura dell'intestazione 96ca e il crash, la foglia e' stata
scritta su disco tre volte senza che nessuna nuova intestazione venisse confermata**, e la terza ha sovrascritto la
copia 4, referenziata dalla zona 2. (Nessun `fsync_error`/`flush_error` in console.)

## 3. L'invariante di progetto

`hammer2_disk.h` righe 208-215: «The freemap utilizes blocks #1-40 in 8 sets of 5 blocks [...] Eight sets exist to
prevent live updates from disturbing the state of the freemap were a crash/reboot to occur. That is, a live update
is not committed until the update's flush reaches the volume root. There are FOUR volume roots representing the last
four synchronization points, so the freemap must be consistent no matter which volume root is chosen by the mount
code.»

`hammer2_freemap_reserve()` (hammer2_freemap.c:69): ogni nuova allocazione di un blocco della freemap prende la copia
**successiva** (`if (++index == HAMMER2_NFREEMAPS) index = 0`). Con 8 copie e 4 intestazioni l'invariante regge se
ogni blocco avanza di **al massimo 2 copie per intestazione** (INFERITO dall'aritmetica: 4 intestazioni × 2 = 8; la
copia della piu' vecchia viene riusata all'ottavo avanzamento successivo).

## 4. Misure con DTrace, sotto lo stesso carico, SENZA crash (OSSERVATO)

Script e uscite in Parte II. Kernel #8 (HEAD 44039cf01).

**4.1 Avanzamenti della foglia 0 per intestazione** (`hammer2_freemap_alloc` sulla foglia key 0 vs `bufwrite`
dell'intestazione), 120 s:

| volume | intestazioni | prenotazioni per intestazione | copie-foglia distinte scritte fra due intestazioni | max in 4 consecutive |
|---|---|---|---|---|
| vtbd1 | 436 | 0:81, 1:250, **2:94, 3:11** | 1:251, 2:164, **3:21** | **7** |
| vtbd2 | 14 | 0:3, 1:8, 2:2, 3:1 | 0:2, 1:8, 2:3, 3:1 | 5 |

**4.2 Chi scrive le foglie:** su 158 flush di foglie (`hammer2_flush_core` su `bref.type` 6), **158 hanno come
radice `hammer2_flush(&hmp->fchain)`**. Nessun altro percorso.

**4.3 Flush di fchain per intestazione:** 317 intestazioni su 317 con **esattamente un** `hammer2_flush(fchain)`.
Chiamanti: `hammer2_vfs_sync_pmp` da `hammer2_fsync` (300), dall'ioctl di bulkfree (15), da `hammer2_sync` (2).

**4.4 Passate del caso FREEMAP** (`hammer2_flush_core` sulla `fchain` stessa) per `hammer2_flush(fchain)`: **1**
(57/57).

**4.5 Chi modifica la foglia:** prenotazioni (pile in Parte II) da `hammer2_xop_inode_create_det` (45),
`hammer2_chain_create`/`hammer2_assign_physical` (12+4), `hammer2_xop_inode_chain_sync` (8+2), delete (2), mkdirent.
**Modifiche della foglia fatte dal thread stesso del flush di fchain: 0.** ⇒ vengono da **altri thread**, mentre il
flush di fchain e' in corso.

**4.6 Sequenza** (estratto, ms; misurata con il kernel del tentativo ritirato del §6, ma il percorso e' lo stesso):

    602279690 FLUSH-FCHAIN
    602279690 FLUSH-FOGLIA  catena=..42a00 blocco=16
    602279690 MODIFICA      catena=..42000 blocco=16   (MODIFIED era 0 -> copia nuova)
    602279690 FLUSH-FOGLIA  catena=..42000 blocco=21
    602279690 MODIFICA      catena=..42200 blocco=21   (-> 26)
    602279891 FLUSH-FCHAIN

Due scritture della stessa foglia **dentro un solo** flush di fchain, con una modifica in mezzo. E l'oggetto catena
della foglia cambia quasi a ogni modifica (la catena pulita viene rilasciata e riletta).

## 5. Il codice che spiega le misure (OSSERVATO nel sorgente; il nesso causale e' INFERITO)

- `hammer2_flush_recurse()` (hammer2_flush.c:975, sblocco a :1006): per scendere in un figlio **sblocca il
  genitore** (`hammer2_chain_unlock(parent); hammer2_chain_lock(child, ...)`). Quando il genitore e' la fchain o un
  nodo della freemap, in quella finestra un thread del frontend puo' bloccare fchain (tutti i percorsi di modifica
  della freemap partono da `hammer2_chain_lock(&hmp->fchain)`: freemap.c:230, :833, bulkfree.c:866) e modificare una
  foglia appena scritta.
- `hammer2_flush_core()` :505: «We may have to do this twice to catch any indirect block maintenance»: seconda
  `RB_SCAN` se ONFLUSH e' stato rimesso durante la prima.
- `hammer2_flush()` :325: ciclo `for (;;)` che «[re]flush chain as the deep recursion may have generated additional
  modifications».
- `hammer2_chain_modify()` hammer2_chain.c:1465: `chain->bref.mirror_tid = hmp->voldata.mirror_tid + 1`.
  `voldata.mirror_tid` viene incrementato solo nel caso FREEMAP (flush.c:654), cioe' **alla fine** del flush di
  fchain ⇒ una modifica fatta DURANTE il flush di fchain ha lo stesso mirror_tid delle modifiche che il flush sta
  scrivendo: **non e' distinguibile**.
- Il commento di `hammer2_flush_recurse` (:966) dice «Flushes the children [...] **restricted by sync_tid**», ma
  nel flush non esiste piu' nessun `sync_tid`: INFERITO che un meccanismo di rinvio sia esistito ed e' stato tolto.
- DragonFly master ha `hammer2_freemap_reserve` identica; l'ultimo commit sulla freemap (2925b96d0a, 7/5/2026,
  «Handle error path in certain freemap sequences») non tocca la rotazione.

Catena INFERITA: frontend modifica la foglia dopo che il flush l'ha scritta (finestra di :1006) → COW su copia nuova
→ ONFLUSH → seconda RB_SCAN o nuovo giro di `for (;;)` → la foglia viene riscritta → ancora una modifica → ancora
una copia. Fino a 3 copie per una sola intestazione.

## 6. Tentativo ritirato (per completezza, e perche' non lo ripeta)

Epoca per-dispositivo `hmp->fmepoch` (++ nel caso FREEMAP), epoca per-catena registrata in `hammer2_freemap_reserve`,
e in `hammer2_chain_modify` modifica sul posto (`newmod = 0`) se la copia era stata prenotata nell'epoca corrente.
Previsione scritta prima della misura: ≤1 avanzamento per intestazione, ≤4 su 4 consecutive. **Smentita** (kernel
#9: 2-3 per intestazione, massimo 9 su 4): la catena della foglia viene ricreata, con epoca 0. **E non sicuro**: una
modifica sul posto di una copia gia' scritta nello stesso flush, se cade fra l'ultima scrittura della foglia e il caso
FREEMAP, lascerebbe nel blockset dell'intestazione un CRC che non corrisponde al blocco su disco. Ritirato, sorgente
riportato a 44039cf01, VM di nuovo sul kernel #8. Diff in Parte II.

## 7. La strada A (proposta)

**Idea:** dentro un flush di fchain, scrivere ogni blocco della freemap **una sola volta**; le modifiche che il
frontend fa DURANTE il flush restano MODIFIED e vengono scritte dal flush **successivo**, come oggi succede per la
topologia principale dopo il `++voldata.mirror_tid` del caso FREEMAP (flush.c:643-654, «make sure modifications made
during the flush under vchain use a new transaction id»).

**Due varianti:**

- **A1 (tid):** all'inizio del flush di fchain, con fchain bloccata, fissare `sync_tid = voldata.mirror_tid + 1` e
  incrementare subito `voldata.mirror_tid`, cosi' ogni modifica successiva ha `bref.mirror_tid > sync_tid`; in
  `hammer2_flush_recurse`/`hammer2_flush_core`, per le catene della freemap con `bref.mirror_tid > sync_tid`, non
  scrivere: rimettere ONFLUSH sul genitore e lasciare nel genitore il blockref della copia gia' scritta (che il
  genitore aggiorna solo quando il figlio viene scritto).
- **A2 (minima):** solo per il flush di fchain, niente seconda `RB_SCAN` e niente nuovo giro di `for (;;)`:
  ogni blocco della freemap viene visitato una volta; cio' che e' stato rimodificato nel frattempo resta per il flush
  successivo.

**Effetto atteso (INFERITO):** ogni blocco avanza al massimo di 1 copia per intestazione (quella scritta) piu' una
in attesa (la COW delle modifiche tardive) ⇒ copie vive: 4 referenziate + 1 in attesa = 5 ≤ 8.

**Come lo verificherei** (previsioni da fissare prima di misurare): stessa misura DTrace del §4.1 con prenotazioni
per intestazione ≤ 1 nel ~100% dei casi e max su 4 consecutive ≤ 4; poi WITNESS (0 LOR), pjdfstest 230/230,
fsx/stress2, e i 500 giri del ciclo dei crash **da capo**.

## 8. Domande

1. **Correttezza del rinvio (A1).** Se un figlio della freemap viene rinviato, il genitore resta con il blockref
   (data_off + CRC) della copia scritta prima nello stesso flush, o di quella del flush precedente: e' garantito che
   il blockset che finisce in `voldata` (e quindi nell'intestazione) sia coerente con cio' che e' su disco? Esiste un
   caso in cui il genitore abbia gia' assorbito il blockref della copia NUOVA (COW tardiva) prima del rinvio?
2. **Il flusher modifica a sua volta i nodi** (aggiornamento del blockref nel genitore, con eventuale COW del nodo).
   Con A1, quelle modifiche fatte dal flusher dopo l'incremento anticipato di `voldata.mirror_tid` avrebbero
   `mirror_tid > sync_tid` e verrebbero rinviate anch'esse. Serve un tid esplicito per le modifiche del flusher (come?),
   o A1 e' sbagliata in partenza?
3. **Recupero al montaggio.** `hammer2_recovery()` (vfsops.c:1356-1485) scandisce i blockref con
   `mirror_tid > voldata.freemap_tid` per rimarcare allocati i blocchi («Updates to the free block table are allowed
   to lag flushes by one transaction»). Spostare l'incremento di `voldata.mirror_tid` all'inizio del flush di fchain
   rompe quella relazione (freemap_tid / mirror_tid nell'intestazione)?
4. **A2 basta ed e' sicura?** Togliere la seconda RB_SCAN e il nuovo giro solo per fchain: puo' lasciare un nodo
   della freemap scritto con un blockref di un figlio non ancora scritto (o viceversa), o un ONFLUSH perso? Il
   commento «indirect block maintenance» riguarda anche la freemap?
5. **Altri attori:** `h2_bulkfree_sync` (bulkfree.c:~866-960) modifica le foglie sotto fchain e gira insieme ai
   flush; `hammer2_freemap_adjust` (recupero, dedup). Cambia qualcosa per loro?
6. **Ruolo della correzione di fsync (44039cf01).** Moltiplica le intestazioni (2,5-3,6/s per volume). Il difetto
   e' nel rapporto copie/intestazione, che non dipende dalla frequenza — ma sto sottovalutando un'interazione (sync
   concorrenti da piu' thread, serializzati da `hammer2_trans_init(pmp, ISFLUSH)`)? Vale la pena misurare 4.1 anche
   con 44039cf01 tolta?
7. **Prove:** le previsioni del §7 sono quelle giuste? Manca una prova piu' diretta dell'invariante (per esempio
   rovinare di proposito l'intestazione migliore dopo un crash e verificare che il montaggio sulla zona successiva
   regga)? `fsck_hammer2 -f` su tutte le zone a ogni giro e' sufficiente?
8. **Verdetto:** A1, A2, un'altra strada (per esempio non sbloccare fchain durante il flush dei suoi figli; o un
   lock di freemap preso dai percorsi di allocazione e dal flush di fchain), o «non e' un difetto»?

Formato di risposta gradito: per ogni punto OSSERVATO / INFERITO / DA MISURARE, con righe di codice.

---

# PARTE II — Allegati (estratti automatici dai file; nessuna trascrizione a mano)

## A. Codice (albero /mnt/linuxulator2/vm/hammer2/src/sys/fs/hammer2, HEAD 44039cf01)

### Invariante delle 8 copie — `hammer2_disk.h` righe 205-220

```c
  205   *
  206   *			Freemap (see the FREEMAP document)
  207   *
  208   * The freemap utilizes blocks #1-40 in 8 sets of 5 blocks.  Each block in
  209   * a set represents a level of depth in the freemap topology.  Eight sets
  210   * exist to prevent live updates from disturbing the state of the freemap
  211   * were a crash/reboot to occur.  That is, a live update is not committed
  212   * until the update's flush reaches the volume root.  There are FOUR volume
  213   * roots representing the last four synchronization points, so the freemap
  214   * must be consistent no matter which volume root is chosen by the mount
  215   * code.
  216   *
  217   * Each freemap set is 5 x 64K blocks and represents the 1GB, 256GB, 64TB,
  218   * 16PB and 4EB indirect map.  The volume header itself has a set of 4 freemap
  219   * blockrefs representing another 2 bits, giving us a total 64 bits of
  220   * representable address space.
```

### Rotazione delle copie — `hammer2_freemap.c` righe 69-100

```c
   69  hammer2_freemap_reserve(hammer2_chain_t *chain, int radix)
   70  {
   71  	hammer2_blockref_t *bref = &chain->bref;
   72  	hammer2_off_t off;
   73  	int index, index_inc;
   74  #ifdef INVARIANTS
   75  	size_t bytes;
   76  
   77  	/* Physical allocation size. */
   78  	bytes = (size_t)1 << radix;
   79  #endif
   80  	/*
   81  	 * Calculate block selection index 0..7 of current block.  If this
   82  	 * is the first allocation of the block (verses a modification of an
   83  	 * existing block), we use index 0, otherwise we use the next rotating
   84  	 * index.
   85  	 */
   86  	if ((bref->data_off & ~HAMMER2_OFF_MASK_RADIX) == 0) {
   87  		index = 0;
   88  	} else {
   89  		off = bref->data_off & ~HAMMER2_OFF_MASK_RADIX &
   90  		    HAMMER2_SEGMASK;
   91  		off = off / HAMMER2_PBUFSIZE;
   92  		KKASSERT(off >= HAMMER2_ZONE_FREEMAP_00 &&
   93  		    off < HAMMER2_ZONE_FREEMAP_END);
   94  		index = (int)(off - HAMMER2_ZONE_FREEMAP_00) /
   95  		    HAMMER2_ZONE_FREEMAP_INC;
   96  		KKASSERT(index >= 0 && index < HAMMER2_NFREEMAPS);
   97  		if (++index == HAMMER2_NFREEMAPS)
   98  			index = 0;
   99  	}
  100  
```

### hammer2_flush: il ciclo di re-flush — `hammer2_flush.c` righe 292-345

```c
  292  hammer2_flush(hammer2_chain_t *chain, int flags)
  293  {
  294  	hammer2_flush_info_t info;
  295  	int loops;
  296  
  297  	/*
  298  	 * Execute the recursive flush and handle deferrals.
  299  	 *
  300  	 * Chains can be ridiculously long (thousands deep), so to
  301  	 * avoid blowing out the kernel stack the recursive flush has a
  302  	 * depth limit.  Elements at the limit are placed on a list
  303  	 * for re-execution after the stack has been popped.
  304  	 */
  305  	bzero(&info, sizeof(info));
  306  	info.flags = flags & ~HAMMER2_FLUSH_TOP;
  307  
  308  	/*
  309  	 * Calculate parent (can be NULL), if not NULL the flush core
  310  	 * expects the parent to be referenced so it can easily lock/unlock
  311  	 * it without it getting ripped up.
  312  	 */
  313  	if ((info.parent = chain->parent) != NULL)
  314  		hammer2_chain_ref(info.parent);
  315  
  316  	/*
  317  	 * Extra ref needed because flush_core expects it when replacing
  318  	 * chain.
  319  	 */
  320  	hammer2_chain_ref(chain);
  321  	loops = 0;
  322  
  323  	for (;;) {
  324  		/*
  325  		 * [re]flush chain as the deep recursion may have generated
  326  		 * additional modifications.
  327  		 */
  328  		if (info.parent != chain->parent) {
  329  			hprintf("lost child4\n");
  330  			hammer2_chain_drop(info.parent);
  331  			info.parent = chain->parent;
  332  			hammer2_chain_ref(info.parent);
  333  		}
  334  		if (hammer2_flush_core(&info, chain, flags) == 0)
  335  			break;
  336  
  337  		if (++loops % 1000 == 0)
  338  			hprintf("excessive loops\n");
  339  	}
  340  #ifdef HAMMER2_SCAN_DEBUG
  341  	if (info.scan_count >= 10)
  342  		hprintf("scan_count %ld (%ld,%ld,%ld,%ld) "
  343  		    "bt(%ld,%ld,%ld,%ld,%ld,%ld)\n",
  344  		    info.scan_count,
  345  		    info.scan_mod_count,
```

### hammer2_flush_core: discesa e doppia RB_SCAN — `hammer2_flush.c` righe 480-535

```c
  480  	} else if (info->depth == HAMMER2_FLUSH_DEPTH_LIMIT) {
  481  		/* Recursion depth reached. */
  482  		hpanic("flush depth limit");
  483  	} else if (chain->flags &
  484  	    (HAMMER2_CHAIN_ONFLUSH | HAMMER2_CHAIN_DESTROY)) {
  485  		/*
  486  		 * Downward recursion search (actual flush occurs bottom-up).
  487  		 * pre-clear ONFLUSH.  It can get set again due to races or
  488  		 * flush errors, which we want so the scan finds us again in
  489  		 * the next flush.
  490  		 *
  491  		 * We must also recurse if DESTROY is set so we can finally
  492  		 * get rid of the related children, otherwise the node will
  493  		 * just get re-flushed on lastdrop.
  494  		 *
  495  		 * WARNING!  The recursion will unlock/relock info->parent
  496  		 *	     (which is 'chain'), potentially allowing it
  497  		 *	     to be ripped up.
  498  		 */
  499  		atomic_clear_int(&chain->flags, HAMMER2_CHAIN_ONFLUSH);
  500  		save_error = info->error;
  501  		info->error = 0;
  502  		info->parent = chain;
  503  
  504  		/*
  505  		 * We may have to do this twice to catch any indirect
  506  		 * block maintenance that occurs.
  507  		 */
  508  		hammer2_spin_ex(&chain->core.spin);
  509  		RB_SCAN(hammer2_chain_tree, &chain->core.rbtree, NULL,
  510  		    hammer2_flush_recurse, info);
  511  		if (chain->flags & HAMMER2_CHAIN_ONFLUSH) {
  512  			atomic_clear_int(&chain->flags, HAMMER2_CHAIN_ONFLUSH);
  513  			RB_SCAN(hammer2_chain_tree, &chain->core.rbtree, NULL,
  514  			    hammer2_flush_recurse, info);
  515  		}
  516  		hammer2_spin_unex(&chain->core.spin);
  517  		info->parent = parent;
  518  
  519  		/*
  520  		 * Re-set the flush bits if the flush was incomplete or
  521  		 * an error occurred.  If an error occurs it is typically
  522  		 * an allocation error.  Errors do not cause deferrals.
  523  		 */
  524  		if (info->error)
  525  			hammer2_chain_setflush(chain);
  526  		info->error |= save_error;
  527  
  528  		/*
  529  		 * If we lost the parent->chain association we have to
  530  		 * stop processing this chain because it is no longer
  531  		 * in this recursion.  If it moved, it will be handled
  532  		 * by the ONFLUSH flag elsewhere.
  533  		 */
  534  		if (chain->parent != parent) {
  535  			hprintf("lost child2\n");
```

### hammer2_flush_core: caso FREEMAP e caso VOLUME — `hammer2_flush.c` righe 626-712

```c
  626  		 * NOTE: Volume headers are NOT flushed here as they require
  627  		 *	 special processing.
  628  		 */
  629  		switch (chain->bref.type) {
  630  		case HAMMER2_BREF_TYPE_FREEMAP:
  631  			/*
  632  			 * Update the volume header's freemap_tid to the
  633  			 * freemap's flushing mirror_tid.
  634  			 *
  635  			 * (note: embedded data, do not call setdirty)
  636  			 */
  637  			KKASSERT(hmp->vchain.flags & HAMMER2_CHAIN_MODIFIED);
  638  			KKASSERT(chain == &hmp->fchain);
  639  			hmp->voldata.freemap_tid = chain->bref.mirror_tid;
  640  			debug_hprintf("sync freemap mirror_tid %016llx\n",
  641  			    (long long)chain->bref.mirror_tid);
  642  
  643  			/*
  644  			 * The freemap can be flushed independently of the
  645  			 * main topology, but for the case where it is
  646  			 * flushed in the same transaction, and flushed
  647  			 * before vchain (a case we want to allow for
  648  			 * performance reasons), make sure modifications
  649  			 * made during the flush under vchain use a new
  650  			 * transaction id.
  651  			 *
  652  			 * Otherwise the mount recovery code will get confused.
  653  			 */
  654  			++hmp->voldata.mirror_tid;
  655  			break;
  656  		case HAMMER2_BREF_TYPE_VOLUME:
  657  			/*
  658  			 * The free block table is flushed by
  659  			 * hammer2_vfs_sync() before it flushes vchain.
  660  			 * We must still hold fchain locked while copying
  661  			 * voldata to volsync, however.
  662  			 *
  663  			 * These do not error per-say since their data does
  664  			 * not need to be re-read from media on lock.
  665  			 *
  666  			 * (note: embedded data, do not call setdirty)
  667  			 */
  668  			hammer2_chain_lock(&hmp->fchain,
  669  			    HAMMER2_RESOLVE_ALWAYS);
  670  			hammer2_voldata_lock(hmp);
  671  			debug_hprintf("sync volume mirror_tid %016llx\n",
  672  			    (long long)chain->bref.mirror_tid);
  673  
  674  			/*
  675  			 * Update the volume header's mirror_tid to the
  676  			 * main topology's flushing mirror_tid.  It is
  677  			 * possible that voldata.mirror_tid is already
  678  			 * beyond bref.mirror_tid due to the bump we made
  679  			 * above in BREF_TYPE_FREEMAP.
  680  			 */
  681  			if (hmp->voldata.mirror_tid < chain->bref.mirror_tid)
  682  				hmp->voldata.mirror_tid =
  683  				    chain->bref.mirror_tid;
  684  
  685  			/*
  686  			 * The volume header is flushed manually by the
  687  			 * syncer, not here.  All we do here is adjust the
  688  			 * crc's.
  689  			 */
  690  			KKASSERT(chain->data != NULL);
  691  			KKASSERT(chain->dio == NULL);
  692  
  693  			hmp->voldata.icrc_sects[HAMMER2_VOL_ICRC_SECT1] =
  694  			    hammer2_icrc32((char *)&hmp->voldata +
  695  			    HAMMER2_VOLUME_ICRC1_OFF,
  696  			    HAMMER2_VOLUME_ICRC1_SIZE);
  697  			hmp->voldata.icrc_sects[HAMMER2_VOL_ICRC_SECT0] =
  698  			    hammer2_icrc32((char *)&hmp->voldata +
  699  			    HAMMER2_VOLUME_ICRC0_OFF,
  700  			    HAMMER2_VOLUME_ICRC0_SIZE);
  701  			hmp->voldata.icrc_volheader =
  702  			    hammer2_icrc32((char *)&hmp->voldata +
  703  			    HAMMER2_VOLUME_ICRCVH_OFF,
  704  			    HAMMER2_VOLUME_ICRCVH_SIZE);
  705  			debug_hprintf("sync volhdr %016llx %016llx\n",
  706  			    (long long)hmp->voldata.mirror_tid,
  707  			    (long long)hmp->vchain.bref.mirror_tid);
  708  			hmp->volsync = hmp->voldata;
  709  			atomic_set_int(&chain->flags, HAMMER2_CHAIN_VOLUMESYNC);
  710  			hammer2_voldata_unlock(hmp);
  711  			hammer2_chain_unlock(&hmp->fchain);
  712  			break;
```

### hammer2_flush_recurse: sblocco del genitore — `hammer2_flush.c` righe 960-1075

```c
  960  }
  961  
  962  /*
  963   * Flush recursion helper, called from flush_core, calls flush_core.
  964   *
  965   * Flushes the children of the caller's chain (info->parent), restricted
  966   * by sync_tid.  This function may set info->error as a side effect.
  967   *
  968   * WARNING! If we do not call hammer2_flush_core() we must update
  969   *	    bref.mirror_tid ourselves to indicate that the flush has
  970   *	    processed the child.
  971   *
  972   * WARNING! parent->core spinlock is held on entry and return.
  973   */
  974  static int
  975  hammer2_flush_recurse(hammer2_chain_t *child, void *data)
  976  {
  977  	hammer2_flush_info_t *info = data;
  978  	hammer2_chain_t *parent = info->parent;
  979  
  980  #ifdef HAMMER2_SCAN_DEBUG
  981  	++info->scan_count;
  982  	if (child->flags & HAMMER2_CHAIN_MODIFIED)
  983  		++info->scan_mod_count;
  984  	if (child->flags & HAMMER2_CHAIN_UPDATE)
  985  		++info->scan_upd_count;
  986  	if (child->flags & HAMMER2_CHAIN_ONFLUSH)
  987  		++info->scan_onf_count;
  988  #endif
  989  	/*
  990  	 * (child can never be fchain or vchain so a special check isn't
  991  	 *  needed).
  992  	 *
  993  	 * We must ref the child before unlocking the spinlock.
  994  	 *
  995  	 * The caller has added a ref to the parent so we can temporarily
  996  	 * unlock it in order to lock the child.  However, if it no longer
  997  	 * winds up being the child of the parent we must skip this child.
  998  	 *
  999  	 * NOTE! chain locking errors are fatal.  They are never out-of-space
 1000  	 *	 errors.
 1001  	 */
 1002  	hammer2_chain_ref(child);
 1003  	hammer2_spin_unex(&parent->core.spin);
 1004  
 1005  	hammer2_chain_ref_hold(parent);
 1006  	hammer2_chain_unlock(parent);
 1007  	hammer2_chain_lock(child, HAMMER2_RESOLVE_MAYBE);
 1008  	if (child->parent != parent) {
 1009  		hprintf("lost child1\n");
 1010  		goto done;
 1011  	}
 1012  	if (child->error) {
 1013  		hprintf("child error %d during flush lock\n", child->error);
 1014  		info->error |= child->error;
 1015  		goto done;
 1016  	}
 1017  
 1018  	/*
 1019  	 * Must propagate the DESTROY flag downwards, otherwise the
 1020  	 * parent could end up never being removed because it will
 1021  	 * be requeued to the flusher if it survives this run due to
 1022  	 * the flag.
 1023  	 */
 1024  	if (parent && (parent->flags & HAMMER2_CHAIN_DESTROY))
 1025  		atomic_set_int(&child->flags, HAMMER2_CHAIN_DESTROY);
 1026  #ifdef HAMMER2_SCAN_DEBUG
 1027  	if (child->flags & HAMMER2_CHAIN_DESTROY)
 1028  		++info->scan_del_count;
 1029  #endif
 1030  	/*
 1031  	 * Special handling of the root inode.  Because the root inode
 1032  	 * contains an index of all the inodes in the PFS in addition to
 1033  	 * its normal directory entries, any flush that is not part of a
 1034  	 * filesystem sync must only flush the directory entries, and not
 1035  	 * anything else.
 1036  	 *
 1037  	 * The child might be an indirect block, but H2 guarantees that
 1038  	 * the key-range will fully partition the inode index from the
 1039  	 * directory entries so the case just works naturally.
 1040  	 */
 1041  	if ((parent->bref.flags & HAMMER2_BREF_FLAG_PFSROOT) &&
 1042  	    (child->flags & HAMMER2_CHAIN_DESTROY) == 0 &&
 1043  	    parent->bref.type == HAMMER2_BREF_TYPE_INODE &&
 1044  	    (info->flags & HAMMER2_FLUSH_FSSYNC) == 0)
 1045  		if ((child->bref.key & HAMMER2_DIRHASH_VISIBLE) == 0) {
 1046  			if (child->flags & HAMMER2_CHAIN_FLUSH_MASK)
 1047  				hammer2_chain_setflush(parent);
 1048  			goto done;
 1049  		}
 1050  
 1051  	/*
 1052  	 * Recurse and collect deferral data.  We're in the media flush,
 1053  	 * this can cross PFS boundaries.
 1054  	 */
 1055  	if (child->flags & HAMMER2_CHAIN_FLUSH_MASK) {
 1056  #ifdef HAMMER2_SCAN_DEBUG
 1057  		if (child->bref.type < 7)
 1058  			++info->scan_btype[child->bref.type];
 1059  #endif
 1060  		++info->depth;
 1061  		hammer2_flush_core(info, child, info->flags);
 1062  		--info->depth;
 1063  	}
 1064  
 1065  done:
 1066  	/* Relock to continue the loop. */
 1067  	hammer2_chain_unlock(child);
 1068  	hammer2_chain_lock(parent, HAMMER2_RESOLVE_MAYBE);
 1069  	hammer2_chain_drop_unhold(parent);
 1070  	if (parent->error) {
 1071  		hprintf("parent error %d during flush lock\n", parent->error);
 1072  		info->error |= parent->error;
 1073  	}
 1074  	hammer2_chain_drop(child);
 1075  	KKASSERT(info->parent == parent);
```

### Flush del dispositivo: fchain, vchain, intestazione — `hammer2_flush.c` righe 1200-1305

```c
 1200  	 *
 1201  	 * Note that the topology and free block table are handled
 1202  	 * independently, so the free block table can wind up being
 1203  	 * ahead of the topology.  We depend on the bulk free scan
 1204  	 * code to deal with any loose ends.
 1205  	 *
 1206  	 * vchain and fchain do not error on-lock since their data does
 1207  	 * not have to be re-read from media.
 1208  	 */
 1209  	hammer2_chain_ref(&hmp->vchain);
 1210  	hammer2_chain_lock(&hmp->vchain, HAMMER2_RESOLVE_ALWAYS);
 1211  	hammer2_chain_ref(&hmp->fchain);
 1212  	hammer2_chain_lock(&hmp->fchain, HAMMER2_RESOLVE_ALWAYS);
 1213  	if (hmp->fchain.flags & HAMMER2_CHAIN_FLUSH_MASK) {
 1214  		/*
 1215  		 * This will also modify vchain as a side effect,
 1216  		 * mark vchain as modified now.
 1217  		 */
 1218  		hammer2_voldata_modify(hmp);
 1219  		chain = &hmp->fchain;
 1220  		flush_error |= hammer2_flush(chain, HAMMER2_FLUSH_TOP);
 1221  		KKASSERT(chain == &hmp->fchain);
 1222  	}
 1223  	hammer2_chain_unlock(&hmp->fchain);
 1224  	hammer2_chain_unlock(&hmp->vchain);
 1225  	hammer2_chain_drop(&hmp->fchain);
 1226  	/* vchain dropped down below */
 1227  
 1228  	hammer2_chain_lock(&hmp->vchain, HAMMER2_RESOLVE_ALWAYS);
 1229  	if (hmp->vchain.flags & HAMMER2_CHAIN_FLUSH_MASK) {
 1230  		chain = &hmp->vchain;
 1231  		flush_error |= hammer2_flush(chain, HAMMER2_FLUSH_TOP);
 1232  		KKASSERT(chain == &hmp->vchain);
 1233  	}
 1234  	hammer2_chain_unlock(&hmp->vchain);
 1235  	hammer2_chain_drop(&hmp->vchain);
 1236  
 1237  	/*
 1238  	 * We can't safely flush the volume header until we have
 1239  	 * flushed any device buffers which have built up.
 1240  	 *
 1241  	 * XXX this isn't being incremental
 1242  	 */
 1243  	TAILQ_FOREACH(e, &hmp->devvp_list, entry) {
 1244  		devvp = e->devvp;
 1245  		KKASSERT(devvp);
 1246  		vn_lock(devvp, LK_EXCLUSIVE | LK_RETRY);
 1247  		fsync_error = VOP_FSYNC(devvp, MNT_WAIT, 0);
 1248  		VOP_UNLOCK(devvp);
 1249  		if (fsync_error || flush_error)
 1250  			hprintf("fsync_error %d flush_error 0x%04x "
 1251  			    "device \"%s\"\n",
 1252  			    fsync_error, flush_error, e->path);
 1253  	}
 1254  
 1255  	/*
 1256  	 * The flush code sets CHAIN_VOLUMESYNC to indicate that the
 1257  	 * volume header needs synchronization via hmp->volsync.
 1258  	 *
 1259  	 * XXX synchronize the flag & data with only this flush
 1260  	 */
 1261  	if (fsync_error == 0 && flush_error == 0 &&
 1262  	    (hmp->vchain.flags & HAMMER2_CHAIN_VOLUMESYNC)) {
 1263  		/* Synchronize the disk before flushing the volume header. */
 1264  		cp = hmp->devvp->v_bufobj.bo_private;
 1265  		bio = g_alloc_bio();
 1266  		bio->bio_cmd = BIO_FLUSH;
 1267  		bio->bio_flags |= BIO_ORDERED;
 1268  		bio->bio_data = NULL;
 1269  		bio->bio_offset = cp->provider->mediasize;
 1270  		bio->bio_length = 0;
 1271  		bio->bio_done = NULL;
 1272  		bio->bio_caller1 = NULL;
 1273  		g_io_request(bio, cp);
 1274  		fsync_error = biowait(bio, "h2vol");
 1275  		g_destroy_bio(bio);
 1276  
 1277  		/*
 1278  		 * Then we can safely flush the version of the
 1279  		 * volume header synchronized by the flush code.
 1280  		 */
 1281  		j = hmp->volhdrno + 1;
 1282  		if (j < 0)
 1283  			j = 0;
 1284  		if (j >= HAMMER2_NUM_VOLHDRS)
 1285  			j = 0;
 1286  		if (j * HAMMER2_ZONE_BYTES64 + HAMMER2_SEGSIZE >
 1287  		    hmp->volsync.volu_size)
 1288  			j = 0;
 1289  		debug_hprintf("sync volhdr %d size %016llx\n",
 1290  		    j, (long long)hmp->volsync.volu_size);
 1291  
 1292  		blkno = ((off_t)j * HAMMER2_ZONE_BYTES64) / DEV_BSIZE;
 1293  		bp = getblk(hmp->devvp, blkno, HAMMER2_VOLUME_BYTES, 0, 0,
 1294  		    GB_NOWITNESS);	/* device buffer: see hammer2_bread() */
 1295  		atomic_clear_int(&hmp->vchain.flags, HAMMER2_CHAIN_VOLUMESYNC);
 1296  		bcopy(&hmp->volsync, bp->b_data, HAMMER2_VOLUME_BYTES);
 1297  		vol_error = bwrite(bp);
 1298  		hmp->volhdrno = j;
 1299  		if (vol_error)
 1300  			fsync_error = vol_error;
 1301  	}
 1302  	if (flush_error)
 1303  		total_error = flush_error;
 1304  	if (fsync_error)
 1305  		total_error = hammer2_errno_to_error(fsync_error);
```

### hammer2_chain_modify: decisione COW e mirror_tid — `hammer2_chain.c` righe 1271-1340

```c
 1271  	 * allocation is required when modifying a chain.
 1272  	 *
 1273  	 * Set UPDATE to ensure that the blockref is updated in the parent.
 1274  	 *
 1275  	 * If MODIFIED is already set determine if we can reuse the assigned
 1276  	 * data block or if we need a new data block.
 1277  	 */
 1278  	if ((chain->flags & HAMMER2_CHAIN_MODIFIED) == 0) {
 1279  		/* Must set modified bit. */
 1280  		atomic_add_int(&hammer2_count_chain_modified, 1);
 1281  		atomic_set_int(&chain->flags, HAMMER2_CHAIN_MODIFIED);
 1282  		setmodified = 1;
 1283  
 1284  		/*
 1285  		 * We may be able to avoid a copy-on-write if the chain's
 1286  		 * check mode is set to NONE and the chain's current
 1287  		 * modify_tid is beyond the last explicit snapshot tid.
 1288  		 *
 1289  		 * This implements HAMMER2's overwrite-in-place feature.
 1290  		 *
 1291  		 * NOTE! This data-block cannot be used as a de-duplication
 1292  		 *	 source when the check mode is set to NONE.
 1293  		 */
 1294  		if ((chain->bref.type == HAMMER2_BREF_TYPE_DATA ||
 1295  		    chain->bref.type == HAMMER2_BREF_TYPE_DIRENT) &&
 1296  		    (chain->flags & HAMMER2_CHAIN_INITIAL) == 0 &&
 1297  		    (chain->flags & HAMMER2_CHAIN_DEDUPABLE) == 0 &&
 1298  		    HAMMER2_DEC_CHECK(chain->bref.methods) ==
 1299  		    HAMMER2_CHECK_NONE && chain->pmp &&
 1300  		    chain->bref.modify_tid >
 1301  		    chain->pmp->iroot->meta.pfs_lsnap_tid) {
 1302  			/* Sector overwrite allowed. */
 1303  			newmod = 0;
 1304  		} else if ((hmp->hflags & HMNT2_EMERG) && chain->pmp &&
 1305  		    chain->bref.modify_tid >
 1306  		    chain->pmp->iroot->meta.pfs_lsnap_tid) {
 1307  			/*
 1308  			 * If in emergency delete mode then do a modify-in-
 1309  			 * place on any chain type belonging to the PFS as
 1310  			 * long as it doesn't mess up a snapshot.  We might
 1311  			 * be forced to do this anyway a little further down
 1312  			 * in the code if the allocation fails.
 1313  			 *
 1314  			 * Also note that in emergency mode, these modify-in-
 1315  			 * place operations are NOT SAFE.  A storage failure,
 1316  			 * power failure, or panic can corrupt the filesystem.
 1317  			 */
 1318  			newmod = 0;
 1319  		} else {
 1320  			/* Sector overwrite not allowed, must copy-on-write. */
 1321  			newmod = 1;
 1322  		}
 1323  	} else if (chain->flags & HAMMER2_CHAIN_DEDUPABLE) {
 1324  		/*
 1325  		 * If the modified chain was registered for dedup we need
 1326  		 * a new allocation.  This only happens for delayed-flush
 1327  		 * chains (i.e. which run through the front-end buffer
 1328  		 * cache).
 1329  		 */
 1330  		newmod = 1;
 1331  		setmodified = 0;
 1332  	} else {
 1333  		/* Already flagged modified, no new allocation is needed. */
 1334  		newmod = 0;
 1335  		setmodified = 0;
 1336  	}
 1337  
 1338  	/* Flag parent update required. */
 1339  	if ((chain->flags & HAMMER2_CHAIN_UPDATE) == 0) {
 1340  		atomic_set_int(&chain->flags, HAMMER2_CHAIN_UPDATE);
```

### hammer2_chain_modify: mirror_tid — `hammer2_chain.c` righe 1458-1468

```c
 1458  	/*
 1459  	 * Update mirror_tid and modify_tid.  modify_tid is only updated
 1460  	 * if not passed as zero (during flushes, parent propagation passes
 1461  	 * the value 0).
 1462  	 *
 1463  	 * NOTE: chain->pmp could be the device spmp.
 1464  	 */
 1465  	chain->bref.mirror_tid = hmp->voldata.mirror_tid + 1;
 1466  	if (mtid)
 1467  		chain->bref.modify_tid = mtid;
 1468  
```

### Recupero al montaggio — `hammer2_vfsops.c` righe 1355-1530

```c
 1355  /*
 1356   * Mount-time recovery (RW mounts)
 1357   *
 1358   * Updates to the free block table are allowed to lag flushes by one
 1359   * transaction.  In case of a crash, then on a fresh mount we must do an
 1360   * incremental scan of the last committed transaction id and make sure that
 1361   * all related blocks have been marked allocated.
 1362   */
 1363  struct hammer2_recovery_elm {
 1364  	TAILQ_ENTRY(hammer2_recovery_elm) entry;
 1365  	hammer2_chain_t *chain;
 1366  	hammer2_tid_t sync_tid;
 1367  };
 1368  
 1369  TAILQ_HEAD(hammer2_recovery_list, hammer2_recovery_elm);
 1370  
 1371  struct hammer2_recovery_info {
 1372  	struct hammer2_recovery_list list;
 1373  	hammer2_tid_t mtid;
 1374  	int depth;
 1375  };
 1376  
 1377  static int hammer2_recovery_scan(hammer2_dev_t *, hammer2_chain_t *,
 1378      struct hammer2_recovery_info *, hammer2_tid_t);
 1379  
 1380  #define HAMMER2_RECOVERY_MAXDEPTH	10
 1381  
 1382  static int
 1383  hammer2_recovery(hammer2_dev_t *hmp)
 1384  {
 1385  	struct hammer2_recovery_info info;
 1386  	struct hammer2_recovery_elm *elm;
 1387  	hammer2_chain_t *parent;
 1388  	hammer2_tid_t sync_tid, mirror_tid;
 1389  	int error;
 1390  
 1391  	hammer2_trans_init(hmp->spmp, 0);
 1392  
 1393  	sync_tid = hmp->voldata.freemap_tid;
 1394  	mirror_tid = hmp->voldata.mirror_tid;
 1395  
 1396  	if (sync_tid >= mirror_tid)
 1397  		debug_hprintf("no recovery needed\n");
 1398  	else
 1399  		hprintf("freemap recovery %016llx-%016llx\n",
 1400  		    (long long)sync_tid + 1, (long long)mirror_tid);
 1401  
 1402  	TAILQ_INIT(&info.list);
 1403  	info.depth = 0;
 1404  	parent = hammer2_chain_lookup_init(&hmp->vchain, 0);
 1405  	error = hammer2_recovery_scan(hmp, parent, &info, sync_tid);
 1406  	hammer2_chain_lookup_done(parent);
 1407  
 1408  	while ((elm = TAILQ_FIRST(&info.list)) != NULL) {
 1409  		TAILQ_REMOVE(&info.list, elm, entry);
 1410  		parent = elm->chain;
 1411  		sync_tid = elm->sync_tid;
 1412  		hfree(elm, M_HAMMER2, sizeof(*elm));
 1413  
 1414  		hammer2_chain_lock(parent, HAMMER2_RESOLVE_ALWAYS);
 1415  		error |= hammer2_recovery_scan(hmp, parent, &info,
 1416  		    hmp->voldata.freemap_tid);
 1417  		hammer2_chain_unlock(parent);
 1418  		hammer2_chain_drop(parent); /* drop elm->chain ref */
 1419  	}
 1420  
 1421  	hammer2_trans_done(hmp->spmp, 0);
 1422  
 1423  	return (error);
 1424  }
 1425  
 1426  static int
 1427  hammer2_recovery_scan(hammer2_dev_t *hmp, hammer2_chain_t *parent,
 1428      struct hammer2_recovery_info *info, hammer2_tid_t sync_tid)
 1429  {
 1430  	hammer2_chain_t *chain;
 1431  	hammer2_blockref_t bref;
 1432  	struct hammer2_recovery_elm *elm;
 1433  	const hammer2_inode_data_t *ripdata;
 1434  	int tmp_error, rup_error, error, first;
 1435  
 1436  	/* Adjust freemap to ensure that the block(s) are marked allocated. */
 1437  	if (parent->bref.type != HAMMER2_BREF_TYPE_VOLUME)
 1438  		hammer2_freemap_adjust(hmp, &parent->bref,
 1439  		    HAMMER2_FREEMAP_DORECOVER);
 1440  
 1441  	/* Check type for recursive scan. */
 1442  	switch (parent->bref.type) {
 1443  	case HAMMER2_BREF_TYPE_VOLUME:
 1444  		/* data already instantiated */
 1445  		break;
 1446  	case HAMMER2_BREF_TYPE_INODE:
 1447  		/*
 1448  		 * Must instantiate data for DIRECTDATA test and also
 1449  		 * for recursion.
 1450  		 */
 1451  		hammer2_chain_lock(parent, HAMMER2_RESOLVE_ALWAYS);
 1452  		ripdata = &parent->data->ipdata;
 1453  		if (ripdata->meta.op_flags & HAMMER2_OPFLAG_DIRECTDATA) {
 1454  			/* not applicable to recovery scan */
 1455  			hammer2_chain_unlock(parent);
 1456  			return (0);
 1457  		}
 1458  		hammer2_chain_unlock(parent);
 1459  		break;
 1460  	case HAMMER2_BREF_TYPE_INDIRECT:
 1461  		/* Must instantiate data for recursion. */
 1462  		hammer2_chain_lock(parent, HAMMER2_RESOLVE_ALWAYS);
 1463  		hammer2_chain_unlock(parent);
 1464  		break;
 1465  	case HAMMER2_BREF_TYPE_DIRENT:
 1466  	case HAMMER2_BREF_TYPE_DATA:
 1467  	case HAMMER2_BREF_TYPE_FREEMAP:
 1468  	case HAMMER2_BREF_TYPE_FREEMAP_NODE:
 1469  	case HAMMER2_BREF_TYPE_FREEMAP_LEAF:
 1470  		/* not applicable to recovery scan */
 1471  		return (0);
 1472  		break;
 1473  	default:
 1474  		return (HAMMER2_ERROR_BADBREF);
 1475  	}
 1476  
 1477  	/* Defer operation if depth limit reached. */
 1478  	if (info->depth >= HAMMER2_RECOVERY_MAXDEPTH) {
 1479  		elm = hmalloc(sizeof(*elm), M_HAMMER2, M_ZERO | M_WAITOK);
 1480  		elm->chain = parent;
 1481  		elm->sync_tid = sync_tid;
 1482  		hammer2_chain_ref(parent);
 1483  		TAILQ_INSERT_TAIL(&info->list, elm, entry);
 1484  		/* unlocked by caller */
 1485  		return (0);
 1486  	}
 1487  
 1488  	/*
 1489  	 * Recursive scan of the last flushed transaction only.  We are
 1490  	 * doing this without pmp assignments so don't leave the chains
 1491  	 * hanging around after we are done with them.
 1492  	 *
 1493  	 * error	Cumulative error this level only
 1494  	 * rup_error	Cumulative error for recursion
 1495  	 * tmp_error	Specific non-cumulative recursion error
 1496  	 */
 1497  	chain = NULL;
 1498  	first = 1;
 1499  	rup_error = 0;
 1500  	error = 0;
 1501  
 1502  	for (;;) {
 1503  		error |= hammer2_chain_scan(parent, &chain, &bref, &first,
 1504  		    HAMMER2_LOOKUP_NODATA);
 1505  		/* Problem during scan or EOF. */
 1506  		if (error)
 1507  			break;
 1508  
 1509  		/* If this is a leaf. */
 1510  		if (chain == NULL) {
 1511  			if (bref.mirror_tid > sync_tid)
 1512  				hammer2_freemap_adjust(hmp, &bref,
 1513  				    HAMMER2_FREEMAP_DORECOVER);
 1514  			continue;
 1515  		}
 1516  
 1517  		/* This may or may not be a recursive node. */
 1518  		atomic_set_int(&chain->flags, HAMMER2_CHAIN_RELEASE);
 1519  		if (bref.mirror_tid > sync_tid) {
 1520  			++info->depth;
 1521  			tmp_error = hammer2_recovery_scan(hmp, chain, info,
 1522  			    sync_tid);
 1523  			--info->depth;
 1524  		} else {
 1525  			tmp_error = 0;
 1526  		}
 1527  
 1528  		/*
 1529  		 * Flush the recovery at the PFS boundary to stage it for
 1530  		 * the final flush of the super-root topology.
```

## B. Il giro 422

### Esito della verifica — `/mnt/linuxulator2/vm/hammer2/registri/crash-g0-500-20261123/verifica-422.txt`

```
FSCK vtbd1 rc=1
checkvolu header 0 0000000400000000/0000000400000000
volume header
zone.0 0000000000000010
zone.1 0000000080000010 (best)
zone.2 0000000100000010
zone.3 0000000180000010
freemap
zone.0 0000000000000010
zone.1 0000000080000010 (best)
zone.2 0000000100000010
        000000000015000f freemap_leaf 0000000000000000/30 Bad HAMMER2_CHECK_FREEMAP
zone.3 0000000180000010
volume
zone.0 0000000000000010
zone.1 0000000080000010 (best)
zone.2 0000000100000010
zone.3 0000000180000010
FSCK vtbd2 rc=0
ESITO fsck con errori
```

### Le 4 intestazioni e la foglia 0 — estratto di `/mnt/linuxulator2/vm/hammer2/registri/crash-g0-500-20261123/freemap-422-vtbd1.txt` (righe con header, nodo 0, foglia 0)

```
Volume 0 header 0: mirror_tid=00000000000096c9
             meth=none|none:default mirror_tid=00000000000096c9 freemap_tid=00000000000096c9 {
  freemap_node.0   000000000002000f 0000000000000000/38 

Volume 0 header 1: mirror_tid=00000000000096ca
             meth=none|none:default mirror_tid=00000000000096ca freemap_tid=00000000000096ca {
  freemap_node.0   00000000000c000f 0000000000000000/38 

Volume 0 header 2: mirror_tid=00000000000096c7
             meth=none|none:default mirror_tid=00000000000096c7 freemap_tid=00000000000096c7 {
  freemap_node.0   00000000001b000f 0000000000000000/38 

Volume 0 header 3: mirror_tid=00000000000096c8
             meth=none|none:default mirror_tid=00000000000096c8 freemap_tid=00000000000096c8 {
  freemap_node.0   000000000025000f 0000000000000000/38 

```

## C. Misure DTrace (VM h2prova, 4 vCPU, carico = crash_carico.sh)

Nota sul filtro: `bufwrite` con `b_lblkno` 0/2/4/6 GB prende anche blocchi logici di file normali; l'analisi tiene solo i `b_vp` uguali ai `hmp->devvp` visti nelle righe PRENOTA (stampati da `%p` senza `0x`).

### Script: rotazione della foglia per intestazione — `/mnt/linuxulator2/vm/hammer2/banco/g0/rotazione_freemap.sh`

```sh
#!/bin/sh
# rotazione_freemap.sh -- DENTRO la VM: misura quante copie (0-7) avanza la foglia 0 della freemap per ogni
# intestazione del volume scritta, sotto lo stesso carico del ciclo dei crash (crash_carico.sh), SENZA crash.
# Difetto del giro 422 (24/11): fra due intestazioni la foglia e' avanzata di 3 copie e ha sovrascritto quella
# della riserva piu' vecchia. Il progetto (8 copie, 4 intestazioni) regge solo fino a 2 per intestazione.
# Uso: sh rotazione_freemap.sh [secondi]   -> /root/g0/crash/rotazione-<data>.txt   [claude 24/11/2026]
set -u
SEC=${1:-120}
G=/root/g0
OUT=$G/crash/rotazione-$(date +%Y%m%d-%H%M%S).txt
kldstat -q -m dtrace || kldload dtraceall
for c in a:vtbd1 b:vtbd2; do
	m="/mnt/h2${c%%:*}"; d="/dev/${c#*:}"
	mount | grep -q " on $m " || mount_hammer2 "$d@DATA" "$m" || { echo "mount fallito $m"; exit 1; }
done
# blocchi in unita' di DEV_BSIZE: intestazioni a 0, 2, 4, 6 GB; zona riservata della zona 0 = primi 4 MB
dtrace -q -o "$OUT" -n '
fbt::hammer2_freemap_alloc:entry
/((hammer2_chain_t *)arg0)->bref.type == 6 && ((hammer2_chain_t *)arg0)->bref.key == 0/
{ self->c = (hammer2_chain_t *)arg0; self->vecchio = self->c->bref.data_off; }
fbt::hammer2_freemap_alloc:return
/self->c/
{ printf("%d PRENOTA dev=%p foglia blocco %d -> %d\n", timestamp / 1000000, self->c->hmp->devvp,
    (self->vecchio >> 16) & 0x3f, (self->c->bref.data_off >> 16) & 0x3f); self->c = 0; }
fbt::bufwrite:entry
/args[0]->b_bcount == 65536 && (args[0]->b_lblkno == 0 || args[0]->b_lblkno == 4194304 ||
  args[0]->b_lblkno == 8388608 || args[0]->b_lblkno == 12582912)/
{ printf("%d INTESTAZIONE dev=%p zona %d\n", timestamp / 1000000, args[0]->b_vp, args[0]->b_lblkno / 4194304); }
fbt::bufwrite:entry
/args[0]->b_lblkno > 0 && args[0]->b_lblkno < 8192/
{ printf("%d SCRIVE dev=%p blocco %d byte %d\n", timestamp / 1000000, args[0]->b_vp, args[0]->b_lblkno / 128,
    args[0]->b_bcount); }
tick-1s /++n == '"$SEC"'/ { exit(0); }
' &
DT=$!
sleep 3
# il carico vero, uscita marcatori buttata; tutto in un gruppo di processi da fermare alla fine
sh "$G/crash_carico.sh" 9999 > /dev/null 2>&1 &
CARICO=$!
wait $DT
kill $CARICO 2>/dev/null
pkill -f '^/root/g0/src/fsx/fsx -q -S 0' ; pkill -f '^/bin/sh -c while :; do cp -R' ; pkill -f '^/bin/sh -c while :; do hammer2 bulkfree'
pkill -x fsx; sleep 2
umount /mnt/h2a; umount /mnt/h2b
echo "registro: $OUT"
echo "prenotazioni: $(grep -c PRENOTA "$OUT")  intestazioni: $(grep -c INTESTAZIONE "$OUT")  scritture zona riservata: $(grep -c SCRIVE "$OUT")"
```

### Script di analisi — `/mnt/linuxulator2/vm/hammer2/banco/g0/analisi_rotazione.py`

```python
import sys, re, collections
righe=open(sys.argv[1]).read().split('\n')
for d in sorted(set(re.findall(r'PRENOTA dev=([0-9a-f]+)', '\n'.join(righe)))):
    ev=[]
    for l in righe:
        m=re.match(r'(\d+) (PRENOTA|INTESTAZIONE|SCRIVE) dev=([0-9a-f]+) (.*)', l)
        if m and m.group(3)==d: ev.append((int(m.group(1)), m.group(2), m.group(4)))
    ev.sort(key=lambda e:e[0])
    avanz=0; per_int=[]; scritte=set(); n=0
    for t,k,r in ev:
        if k=='PRENOTA': avanz+=1; n+=1
        elif k=='SCRIVE':
            b=int(re.search(r'blocco (\d+)',r).group(1))
            if 1<=b<41 and (b-1)%5==0: scritte.add(b)
        elif k=='INTESTAZIONE':
            per_int.append((avanz,len(scritte))); avanz=0; scritte=set()
    w=[a for a,_ in per_int]
    mx=max((sum(w[i:i+4]) for i in range(max(1,len(w)-3))), default=0)
    print(f'dev {d}: intestazioni {len(per_int)}, prenotazioni foglia 0 {n}')
    print('   prenotazioni per intestazione:', dict(sorted(collections.Counter(w).items())))
    print('   copie-foglia scritte fra due intestazioni:', dict(sorted(collections.Counter(s for _,s in per_int).items())))
    print('   MASSIMO in 4 intestazioni consecutive:', mx)
```

### Analisi — kernel #8 (HEAD 44039cf01), `rotazione-20261124-171442.txt` (1,7 MB, prime 12 righe sotto)

```
dev fffff8003aba01b8: intestazioni 436, prenotazioni foglia 0 471
   prenotazioni per intestazione: {0: 81, 1: 250, 2: 94, 3: 11}
   copie-foglia scritte fra due intestazioni: {1: 251, 2: 164, 3: 21}
   MASSIMO in 4 intestazioni consecutive: 7
dev fffff8003abc2528: intestazioni 14, prenotazioni foglia 0 16
   prenotazioni per intestazione: {0: 3, 1: 8, 2: 2, 3: 1}
   copie-foglia scritte fra due intestazioni: {0: 2, 1: 8, 2: 3, 3: 1}
   MASSIMO in 4 intestazioni consecutive: 5
```

### Prime righe grezze — `/mnt/linuxulator2/vm/hammer2/registri/crash-g0-500-20261123/rotazione-20261124-171442.txt`

```
600838606 PRENOTA dev=fffff8003aba01b8 foglia blocco 6 -> 11
600838691 SCRIVE dev=fffff8003ab39dc0 blocco 0 byte 32768
600838751 SCRIVE dev=fffff80003765370 blocco 10 byte 32768
600838848 SCRIVE dev=fffff8003aba01b8 blocco 11 byte 65536
600838848 SCRIVE dev=fffff8003aba01b8 blocco 17 byte 65536
600838849 INTESTAZIONE dev=fffff8003aba01b8 zona 2
600838901 SCRIVE dev=fffff8003ab39dc0 blocco 0 byte 32768
600838901 SCRIVE dev=fffff80003765370 blocco 10 byte 32768
600839127 PRENOTA dev=fffff8003aba01b8 foglia blocco 11 -> 16
600839211 INTESTAZIONE dev=fffff8003af94c08 zona 0
600839408 SCRIVE dev=fffff8003aba01b8 blocco 16 byte 65536
600839408 SCRIVE dev=fffff8003aba01b8 blocco 22 byte 65536
```

### Analisi — kernel #9 (tentativo RITIRATO del §6), `rotazione-kernel9.txt`

```
dev fffff80024822528: intestazioni 16, prenotazioni foglia 0 22
   prenotazioni per intestazione: {0: 4, 1: 5, 2: 5, 3: 2}
   copie-foglia scritte fra due intestazioni: {1: 7, 2: 4, 3: 5}
   MASSIMO in 4 intestazioni consecutive: 9
dev fffff80024822c08: intestazioni 314, prenotazioni foglia 0 325
   prenotazioni per intestazione: {0: 32, 1: 243, 2: 36, 3: 3}
   copie-foglia scritte fra due intestazioni: {1: 214, 2: 91, 3: 9}
   MASSIMO in 4 intestazioni consecutive: 7
```

### Script: radice del flush delle foglie — `/mnt/linuxulator2/vm/hammer2/banco/g0/radice_flush_foglia.sh`

```sh
#!/bin/sh
# radice_flush_foglia.sh -- DENTRO la VM: per ogni flush di una foglia della freemap (hammer2_flush_core su
# bref.type 6), quale catena e' la RADICE del hammer2_flush in corso: fchain, vchain o altro.  [claude 24/11/2026]
set -u
G=/root/g0
kldstat -q -m dtrace || kldload dtraceall
for c in a:vtbd1 b:vtbd2; do
	m="/mnt/h2${c%%:*}"; d="/dev/${c#*:}"
	mount | grep -q " on $m " || mount_hammer2 "$d@DATA" "$m" || { echo "mount fallito $m"; exit 1; }
done
sh "$G/crash_carico.sh" 9997 > /dev/null 2>&1 &
CARICO=$!
dtrace -q -o $G/crash/radice-flush-foglia.txt -n '
fbt::hammer2_flush:entry { self->radice = (hammer2_chain_t *)arg0; }
fbt::hammer2_flush:return { self->radice = 0; }
fbt::hammer2_flush_core:entry /self->radice && ((hammer2_chain_t *)arg1)->bref.type == 6/
{
	@[self->radice == &self->radice->hmp->fchain ? "radice fchain" :
	  self->radice == &self->radice->hmp->vchain ? "radice vchain" : "radice ALTRA"] = count();
}
fbt::hammer2_flush_core:entry /!self->radice && ((hammer2_chain_t *)arg1)->bref.type == 6/ { @["fuori da hammer2_flush"] = count(); }
tick-40s { exit(0); }'
kill $CARICO 2>/dev/null
pkill -f '^/root/g0/src/fsx/fsx -q -S 0' ; pkill -f '^/bin/sh -c while :; do cp -R' ; pkill -f '^/bin/sh -c while :; do hammer2 bulkfree'
pkill -x fsx; sleep 3
cat $G/crash/radice-flush-foglia.txt
```

### Uscita — `/mnt/linuxulator2/vm/hammer2/registri/crash-g0-500-20261123/radice-flush-foglia.txt`

```

  radice fchain                                                   158
```

### Script: flush di fchain per intestazione — `/mnt/linuxulator2/vm/hammer2/banco/g0/fchain_per_intestazione.sh`

```sh
#!/bin/sh
# fchain_per_intestazione.sh -- DENTRO la VM: quanti flush di fchain (hammer2_flush su &hmp->fchain) avvengono fra
# due scritture d'intestazione dello stesso dispositivo, e da dove sono chiamati.  [claude 24/11/2026]
set -u
G=/root/g0
kldstat -q -m dtrace || kldload dtraceall
for c in a:vtbd1 b:vtbd2; do
	m="/mnt/h2${c%%:*}"; d="/dev/${c#*:}"
	mount | grep -q " on $m " || mount_hammer2 "$d@DATA" "$m" || { echo "mount fallito $m"; exit 1; }
done
sh "$G/crash_carico.sh" 9996 > /dev/null 2>&1 &
CARICO=$!
dtrace -q -o $G/crash/fchain-per-intestazione.txt -n '
fbt::hammer2_flush:entry /(hammer2_chain_t *)arg0 == &((hammer2_chain_t *)arg0)->hmp->fchain/
{ n[((hammer2_chain_t *)arg0)->hmp->devvp]++; @chi[stack(5)] = count(); }
fbt::bufwrite:entry /args[0]->b_bcount == 65536 && (args[0]->b_lblkno == 0 || args[0]->b_lblkno == 4194304 ||
  args[0]->b_lblkno == 8388608 || args[0]->b_lblkno == 12582912) && n[args[0]->b_vp] != 0/
{ @flush_di_fchain_per_intestazione[n[args[0]->b_vp]] = count(); n[args[0]->b_vp] = 0; }
tick-40s { exit(0); }'
kill $CARICO 2>/dev/null
pkill -f '^/root/g0/src/fsx/fsx -q -S 0' ; pkill -f '^/bin/sh -c while :; do cp -R' ; pkill -f '^/bin/sh -c while :; do hammer2 bulkfree'
pkill -x fsx; sleep 3
cat $G/crash/fchain-per-intestazione.txt
```

### Uscita (pile a 5 livelli; ultima riga = distribuzione dei flush di fchain per intestazione) — `/mnt/linuxulator2/vm/hammer2/registri/crash-g0-500-20261123/fchain-per-intestazione.txt`

```


              kernel`hammer2_xop_inode_flush+0x253
              kernel`hammer2_xop_start+0x96
              kernel`hammer2_inode_chain_flush+0x2c
              kernel`hammer2_vfs_sync_pmp+0x5bc
              kernel`hammer2_sync+0x10
                2

              kernel`hammer2_xop_inode_flush+0x253
              kernel`hammer2_xop_start+0x96
              kernel`hammer2_inode_chain_flush+0x2c
              kernel`hammer2_vfs_sync_pmp+0x5bc
              kernel`hammer2_ioctl_impl+0x4cd
               15

              kernel`hammer2_xop_inode_flush+0x253
              kernel`hammer2_xop_start+0x96
              kernel`hammer2_inode_chain_flush+0x2c
              kernel`hammer2_vfs_sync_pmp+0x5bc
              kernel`hammer2_fsync+0x123
              300
                1              317
```

### Script: chi prenota copie nuove della foglia, e passate del caso FREEMAP — `/mnt/linuxulator2/vm/hammer2/banco/g0/chi_modifica_foglia.sh`

```sh
#!/bin/sh
# chi_modifica_foglia.sh -- DENTRO la VM: pile delle prenotazioni di una copia nuova per la foglia 0 della
# freemap (hammer2_freemap_alloc su bref.type 6, key 0), e quante volte il caso FREEMAP (flush_core su fchain)
# viene eseguito per ogni hammer2_flush(fchain).  [claude 24/11/2026]
set -u
G=/root/g0
kldstat -q -m dtrace || kldload dtraceall
for c in a:vtbd1 b:vtbd2; do
	m="/mnt/h2${c%%:*}"; d="/dev/${c#*:}"
	mount | grep -q " on $m " || mount_hammer2 "$d@DATA" "$m" || { echo "mount fallito $m"; exit 1; }
done
sh "$G/crash_carico.sh" 9995 > /dev/null 2>&1 &
CARICO=$!
dtrace -q -o $G/crash/chi-modifica-foglia.txt -n '
fbt::hammer2_freemap_alloc:entry /((hammer2_chain_t *)arg0)->bref.type == 6 && ((hammer2_chain_t *)arg0)->bref.key == 0/
{ @chi[stack(9)] = count(); }
fbt::hammer2_flush:entry /(hammer2_chain_t *)arg0 == &((hammer2_chain_t *)arg0)->hmp->fchain/ { self->inf = 1; self->passi = 0; }
fbt::hammer2_flush_core:entry /self->inf && (hammer2_chain_t *)arg1 == &((hammer2_chain_t *)arg1)->hmp->fchain/ { self->passi++; }
fbt::hammer2_flush:return /self->inf/ { @passi_fchain_per_flush[self->passi] = count(); self->inf = 0; }
tick-40s { exit(0); }'
kill $CARICO 2>/dev/null
pkill -f '^/root/g0/src/fsx/fsx -q -S 0' ; pkill -f '^/bin/sh -c while :; do cp -R' ; pkill -f '^/bin/sh -c while :; do hammer2 bulkfree'
pkill -x fsx; sleep 3
cat $G/crash/chi-modifica-foglia.txt
```

### Uscita (ultima riga: passate del caso FREEMAP per flush di fchain) — `/mnt/linuxulator2/vm/hammer2/registri/crash-g0-500-20261123/chi-modifica-foglia.txt`

```


              kernel`hammer2_chain_modify+0x5b1
              kernel`hammer2_freemap_alloc+0x41c
              kernel`hammer2_chain_modify+0x5b1
              kernel`hammer2_flush_core+0x5e2
              kernel`hammer2_flush+0xbc
              kernel`hammer2_xop_inode_flush+0xa3
              kernel`hammer2_xop_start+0x96
              kernel`hammer2_inode_chain_flush+0x2c
              kernel`hammer2_vfs_sync_pmp+0x48d
                1

              kernel`hammer2_chain_modify+0x5b1
              kernel`hammer2_freemap_alloc+0x41c
              kernel`hammer2_chain_modify+0x5b1
              kernel`hammer2_chain_create+0x1306
              kernel`hammer2_xop_inode_create_det+0xfc
              kernel`hammer2_xop_start+0x96
              kernel`hammer2_inode_create_normal+0x33d
              kernel`hammer2_mkdir+0xc6
              kernel`VOP_MKDIR_APV+0x5a
                1

              kernel`hammer2_chain_modify+0x5b1
              kernel`hammer2_freemap_alloc+0x41c
              kernel`hammer2_chain_modify+0x5b1
              kernel`hammer2_chain_create+0xd1f
              kernel`hammer2_xop_inode_mkdirent+0xc5
              kernel`hammer2_xop_start+0x96
              kernel`hammer2_dirent_create+0x1ad
              kernel`hammer2_create+0x179
              kernel`VOP_CREATE_APV+0x57
                1

              kernel`hammer2_chain_modify+0x5b1
              kernel`hammer2_freemap_alloc+0x41c
              kernel`hammer2_chain_modify+0x5b1
              kernel`_hammer2_chain_delete_helper+0x85
              kernel`hammer2_chain_delete+0x41
              kernel`hammer2_xop_inode_chain_sync+0xe4
              kernel`hammer2_xop_start+0x96
              kernel`hammer2_inode_chain_sync+0xbc
              kernel`hammer2_setattr+0x1d5
                2

              kernel`hammer2_chain_modify+0x5b1
              kernel`hammer2_freemap_alloc+0x41c
              kernel`hammer2_chain_modify+0x5b1
              kernel`hammer2_xop_inode_chain_sync+0x1bc
              kernel`hammer2_xop_start+0x96
              kernel`hammer2_inode_chain_sync+0xbc
              kernel`hammer2_vfs_sync_pmp+0x472
              kernel`hammer2_fsync+0x123
              kernel`VOP_FSYNC_APV+0x5d
                2

              kernel`hammer2_chain_modify+0x5b1
              kernel`hammer2_freemap_alloc+0x41c
              kernel`hammer2_chain_modify+0x5b1
              kernel`hammer2_assign_physical+0x185
              kernel`hammer2_xop_strategy_write+0x68c
              kernel`hammer2_xop_start+0x96
              kernel`hammer2_strategy+0xcd
              kernel`VOP_STRATEGY_APV+0x5d
              kernel`bufstrategy+0x4e
                4

              kernel`hammer2_chain_modify+0x5b1
              kernel`hammer2_freemap_alloc+0x41c
              kernel`hammer2_chain_modify+0x5b1
              kernel`hammer2_xop_inode_chain_sync+0x1bc
              kernel`hammer2_xop_start+0x96
              kernel`hammer2_inode_chain_sync+0xbc
              kernel`hammer2_extend_file+0xf2
              kernel`hammer2_write_file+0x166
              kernel`hammer2_write+0xa4
                8

              kernel`hammer2_chain_modify+0x5b1
              kernel`hammer2_freemap_alloc+0x41c
              kernel`hammer2_chain_modify+0x5b1
              kernel`hammer2_chain_create+0x1306
              kernel`hammer2_assign_physical+0x11d
              kernel`hammer2_xop_strategy_write+0x68c
              kernel`hammer2_xop_start+0x96
              kernel`hammer2_strategy+0xcd
              kernel`VOP_STRATEGY_APV+0x5d
               12

              kernel`hammer2_chain_modify+0x5b1
              kernel`hammer2_freemap_alloc+0x41c
              kernel`hammer2_chain_modify+0x5b1
              kernel`hammer2_chain_create+0x1306
              kernel`hammer2_xop_inode_create_det+0xfc
              kernel`hammer2_xop_start+0x96
              kernel`hammer2_inode_create_normal+0x33d
              kernel`hammer2_create+0xb0
              kernel`VOP_CREATE_APV+0x57
               45
        1               57
```

### Script: modifiche della foglia dal thread del flush di fchain — `/mnt/linuxulator2/vm/hammer2/banco/g0/modifica_dentro_fchain.sh`

```sh
#!/bin/sh
# modifica_dentro_fchain.sh -- DENTRO la VM: pile delle modifiche della foglia 0 della freemap avvenute DENTRO un
# hammer2_flush(fchain), cioe' dal thread stesso del flush.  [claude 24/11/2026]
set -u
G=/root/g0
kldstat -q -m dtrace || kldload dtraceall
for c in a:vtbd1 b:vtbd2; do
	m="/mnt/h2${c%%:*}"; d="/dev/${c#*:}"
	mount | grep -q " on $m " || mount_hammer2 "$d@DATA" "$m" || { echo "mount fallito $m"; exit 1; }
done
sh "$G/crash_carico.sh" 9993 > /dev/null 2>&1 &
CARICO=$!
dtrace -q -o $G/crash/modifica-dentro-fchain.txt -n '
fbt::hammer2_flush:entry /(hammer2_chain_t *)arg0 == &((hammer2_chain_t *)arg0)->hmp->fchain/ { self->inf = 1; }
fbt::hammer2_flush:return /self->inf/ { self->inf = 0; }
fbt::hammer2_chain_modify:entry /self->inf && ((hammer2_chain_t *)arg0)->bref.type == 6 &&
  (((hammer2_chain_t *)arg0)->flags & 1) == 0/ { @[stack(16)] = count(); }
tick-20s { exit(0); }'
kill $CARICO 2>/dev/null
pkill -f '^/root/g0/src/fsx/fsx -q -S 0' ; pkill -f '^/bin/sh -c while :; do cp -R' ; pkill -f '^/bin/sh -c while :; do hammer2 bulkfree'
pkill -x fsx; sleep 3
cat $G/crash/modifica-dentro-fchain.txt
```

### Uscita — `/mnt/linuxulator2/vm/hammer2/registri/crash-g0-500-20261123/modifica-dentro-fchain.txt`

```
(vuota: nessuna modifica della foglia dal thread del flush in 20 s; il file ha 1 riga/e)
```

### Script: sequenza della foglia 0 (kernel #9) — `/mnt/linuxulator2/vm/hammer2/banco/g0/sequenza_foglia.sh`

```sh
#!/bin/sh
# sequenza_foglia.sh -- DENTRO la VM: sequenza temporale, per la foglia 0 della freemap di vtbd1, di modifiche
# (puntatore catena, flags, fmepoch catena/dispositivo, blocco), flush della foglia, flush di fchain.  [claude 24/11]
set -u
G=/root/g0
kldstat -q -m dtrace || kldload dtraceall
for c in a:vtbd1 b:vtbd2; do
	m="/mnt/h2${c%%:*}"; d="/dev/${c#*:}"
	mount | grep -q " on $m " || mount_hammer2 "$d@DATA" "$m" || { echo "mount fallito $m"; exit 1; }
done
sh "$G/crash_carico.sh" 9994 > /dev/null 2>&1 &
CARICO=$!
dtrace -q -o $G/crash/sequenza-foglia.txt -n '
fbt::hammer2_chain_modify:entry /((hammer2_chain_t *)arg0)->bref.type == 6 && ((hammer2_chain_t *)arg0)->bref.key == 0 &&
  (((hammer2_chain_t *)arg0)->flags & 1) == 0/
{ this->c = (hammer2_chain_t *)arg0;
  printf("%d MODIFICA dev=%p catena=%p flags=%x ep_catena=%d ep_dev=%d blocco=%d\n", timestamp/1000000, this->c->hmp->devvp,
    this->c, this->c->flags, this->c->fmepoch, this->c->hmp->fmepoch, (this->c->bref.data_off >> 16) & 0x3f); }
fbt::hammer2_flush_core:entry /((hammer2_chain_t *)arg1)->bref.type == 6 && ((hammer2_chain_t *)arg1)->bref.key == 0/
{ this->c = (hammer2_chain_t *)arg1;
  printf("%d FLUSH-FOGLIA dev=%p catena=%p blocco=%d\n", timestamp/1000000, this->c->hmp->devvp, this->c, (this->c->bref.data_off >> 16) & 0x3f); }
fbt::hammer2_flush:entry /(hammer2_chain_t *)arg0 == &((hammer2_chain_t *)arg0)->hmp->fchain/
{ printf("%d FLUSH-FCHAIN dev=%p ep_dev=%d\n", timestamp/1000000, ((hammer2_chain_t *)arg0)->hmp->devvp, ((hammer2_chain_t *)arg0)->hmp->fmepoch); }
tick-20s { exit(0); }'
kill $CARICO 2>/dev/null
pkill -f '^/root/g0/src/fsx/fsx -q -S 0' ; pkill -f '^/bin/sh -c while :; do cp -R' ; pkill -f '^/bin/sh -c while :; do hammer2 bulkfree'
pkill -x fsx; sleep 3
echo fatto
```

### Uscita, prime 60 righe di 221 — `/mnt/linuxulator2/vm/hammer2/registri/crash-g0-500-20261123/sequenza-foglia.txt`

```
602279690 FLUSH-FCHAIN dev=fffff80024822c08 ep_dev=412
602279690 FLUSH-FOGLIA dev=fffff80024822c08 catena=fffff801e7b42a00 blocco=16
602279690 MODIFICA dev=fffff80024822c08 catena=fffff801e7b42000 flags=44102 ep_catena=0 ep_dev=412 blocco=16
602279690 FLUSH-FOGLIA dev=fffff80024822c08 catena=fffff801e7b42000 blocco=21
602279690 MODIFICA dev=fffff80024822c08 catena=fffff801e7b42200 flags=44102 ep_catena=0 ep_dev=412 blocco=21
602279891 FLUSH-FCHAIN dev=fffff80024822c08 ep_dev=413
602279891 FLUSH-FOGLIA dev=fffff80024822c08 catena=fffff801e7b42200 blocco=26
602279891 MODIFICA dev=fffff80024822c08 catena=fffff80190999200 flags=44102 ep_catena=0 ep_dev=413 blocco=26
602279891 FLUSH-FOGLIA dev=fffff80024822c08 catena=fffff80190999200 blocco=31
602279891 MODIFICA dev=fffff80024822c08 catena=fffff8019099a600 flags=44102 ep_catena=0 ep_dev=414 blocco=31
602280366 FLUSH-FCHAIN dev=fffff80024822c08 ep_dev=414
602280366 FLUSH-FOGLIA dev=fffff80024822c08 catena=fffff8019099a600 blocco=36
602280366 MODIFICA dev=fffff80024822c08 catena=fffff80190991600 flags=44102 ep_catena=0 ep_dev=414 blocco=36
602280367 FLUSH-FOGLIA dev=fffff80024822c08 catena=fffff80190991600 blocco=1
602280367 MODIFICA dev=fffff80024822c08 catena=fffff8019099ba00 flags=44102 ep_catena=0 ep_dev=415 blocco=1
602280650 FLUSH-FCHAIN dev=fffff80024822c08 ep_dev=415
602280650 FLUSH-FOGLIA dev=fffff80024822c08 catena=fffff8019099ba00 blocco=6
602280736 MODIFICA dev=fffff80024822c08 catena=fffff801507c1800 flags=44102 ep_catena=0 ep_dev=416 blocco=6
602281613 FLUSH-FCHAIN dev=fffff80024822c08 ep_dev=416
602281613 FLUSH-FOGLIA dev=fffff80024822c08 catena=fffff801507c1800 blocco=11
602281613 MODIFICA dev=fffff80024822c08 catena=fffff801507c1000 flags=44102 ep_catena=0 ep_dev=416 blocco=11
602281613 FLUSH-FOGLIA dev=fffff80024822c08 catena=fffff801507c1000 blocco=16
602281613 MODIFICA dev=fffff80024822c08 catena=fffff801507c1200 flags=44102 ep_catena=0 ep_dev=416 blocco=16
602281987 FLUSH-FCHAIN dev=fffff80024822c08 ep_dev=417
602281987 FLUSH-FOGLIA dev=fffff80024822c08 catena=fffff801507c1200 blocco=21
602281987 MODIFICA dev=fffff80024822c08 catena=fffff801909bf400 flags=44102 ep_catena=0 ep_dev=418 blocco=21
602282671 FLUSH-FCHAIN dev=fffff80024822c08 ep_dev=418
602282671 FLUSH-FOGLIA dev=fffff80024822c08 catena=fffff801909bf400 blocco=26
602282671 MODIFICA dev=fffff80024822c08 catena=fffff80190a89c00 flags=44102 ep_catena=0 ep_dev=418 blocco=26
602282671 FLUSH-FOGLIA dev=fffff80024822c08 catena=fffff80190a89c00 blocco=31
602282671 MODIFICA dev=fffff80024822c08 catena=fffff80190a8aa00 flags=44102 ep_catena=0 ep_dev=419 blocco=31
602282874 FLUSH-FCHAIN dev=fffff80024822c08 ep_dev=419
602282874 FLUSH-FOGLIA dev=fffff80024822c08 catena=fffff80190a8aa00 blocco=36
602282874 MODIFICA dev=fffff80024822c08 catena=fffff80190317c00 flags=44102 ep_catena=0 ep_dev=420 blocco=36
602283492 FLUSH-FCHAIN dev=fffff80024822c08 ep_dev=420
602283492 FLUSH-FOGLIA dev=fffff80024822c08 catena=fffff80190317c00 blocco=1
602283492 MODIFICA dev=fffff80024822c08 catena=fffff80190a88200 flags=44102 ep_catena=0 ep_dev=420 blocco=1
602283492 FLUSH-FOGLIA dev=fffff80024822c08 catena=fffff80190a88200 blocco=6
602283492 MODIFICA dev=fffff80024822c08 catena=fffff80190a88e00 flags=44102 ep_catena=0 ep_dev=421 blocco=6
602283750 FLUSH-FCHAIN dev=fffff80024822c08 ep_dev=421
602283750 FLUSH-FOGLIA dev=fffff80024822c08 catena=fffff80190a88e00 blocco=11
602284472 MODIFICA dev=fffff80024822c08 catena=fffff80190a7b600 flags=44102 ep_catena=0 ep_dev=422 blocco=11
602287341 FLUSH-FCHAIN dev=fffff80024822c08 ep_dev=422
602287341 FLUSH-FOGLIA dev=fffff80024822c08 catena=fffff80190a7b600 blocco=16
602287341 MODIFICA dev=fffff80024822c08 catena=fffff80190a7b600 flags=44102 ep_catena=422 ep_dev=422 blocco=16
602287341 FLUSH-FOGLIA dev=fffff80024822c08 catena=fffff80190a7b600 blocco=16
602287341 MODIFICA dev=fffff80024822c08 catena=fffff801e7cc2200 flags=44102 ep_catena=0 ep_dev=422 blocco=16
602287341 FLUSH-FOGLIA dev=fffff80024822c08 catena=fffff801e7cc2200 blocco=21
602287341 MODIFICA dev=fffff80024822c08 catena=fffff80190a77200 flags=44102 ep_catena=0 ep_dev=423 blocco=21
602288300 FLUSH-FCHAIN dev=fffff80024822c08 ep_dev=423
602288300 FLUSH-FOGLIA dev=fffff80024822c08 catena=fffff80190a77200 blocco=26
602288300 MODIFICA dev=fffff80024822c08 catena=fffff80190a80a00 flags=44102 ep_catena=0 ep_dev=423 blocco=26
602288300 FLUSH-FOGLIA dev=fffff80024822c08 catena=fffff80190a80a00 blocco=31
602288300 MODIFICA dev=fffff80024822c08 catena=fffff8019098d200 flags=44102 ep_catena=0 ep_dev=424 blocco=31
602288837 FLUSH-FCHAIN dev=fffff80024822c08 ep_dev=424
602288837 FLUSH-FOGLIA dev=fffff80024822c08 catena=fffff8019098d200 blocco=36
602288838 MODIFICA dev=fffff80024822c08 catena=fffff801e7d98800 flags=44102 ep_catena=0 ep_dev=425 blocco=36
602288882 FLUSH-FCHAIN dev=fffff80024822c08 ep_dev=425
602288882 FLUSH-FOGLIA dev=fffff80024822c08 catena=fffff801e7d98800 blocco=1
602288882 MODIFICA dev=fffff80024822c08 catena=fffff80190a7ee00 flags=44102 ep_catena=0 ep_dev=425 blocco=1
```

## D. Il tentativo RITIRATO (diff rispetto a 44039cf01; NON applicato)

### Diff — `/mnt/linuxulator2/vm/hammer2/rapporti/tentativo-fmepoch-RITIRATO-20261124.diff`

```diff
diff --git a/sys/fs/hammer2/hammer2.h b/sys/fs/hammer2/hammer2.h
index 38732a4dd..ed945cd0c 100644
--- a/sys/fs/hammer2/hammer2.h
+++ b/sys/fs/hammer2/hammer2.h
@@ -228,6 +228,7 @@ struct hammer2_chain {
 	hammer2_chain_t		*parent;
 	hammer2_io_t		*dio;		/* physical data buffer */
 	hammer2_media_data_t	*data;		/* data pointer shortcut */
+	uint64_t		fmepoch;	/* freemap: epoch of the copy */
 	unsigned int		refs;
 	unsigned int		lockcnt;
 	unsigned int		flags;		/* for HAMMER2_CHAIN_xxx */
@@ -833,6 +834,7 @@ struct hammer2_dev {
 	int			mount_count;	/* number of actively mounted PFSs */
 	int			nvolumes;	/* total number of volumes */
 	int			volhdrno;	/* last volhdrno written */
+	uint64_t		fmepoch;	/* freemap epoch (fchain flushes) */
 	int			iofree_count;
 	int			io_iterator;
 	hammer2_lk_t		vollk;		/* lockmgr lock */
diff --git a/sys/fs/hammer2/hammer2_chain.c b/sys/fs/hammer2/hammer2_chain.c
index 770c4cd87..385801bc8 100644
--- a/sys/fs/hammer2/hammer2_chain.c
+++ b/sys/fs/hammer2/hammer2_chain.c
@@ -1316,6 +1316,28 @@ hammer2_chain_modify(hammer2_chain_t *chain, hammer2_tid_t mtid,
 			 * power failure, or panic can corrupt the filesystem.
 			 */
 			newmod = 0;
+		} else if ((chain->bref.type == HAMMER2_BREF_TYPE_FREEMAP_NODE ||
+		    chain->bref.type == HAMMER2_BREF_TYPE_FREEMAP_LEAF) &&
+		    (chain->flags & HAMMER2_CHAIN_INITIAL) == 0 &&
+		    (chain->bref.data_off & ~HAMMER2_OFF_MASK_RADIX) &&
+		    chain->fmepoch == hmp->fmepoch) {
+			/*
+			 * Freemap blocks rotate through HAMMER2_NFREEMAPS (8)
+			 * reserved copies so that each of the four volume
+			 * headers keeps a consistent freemap.  That holds
+			 * only if a block advances at most one copy per
+			 * header.  A block flushed and modified again within
+			 * the same fchain flush (or before it) used to rotate
+			 * once per modification: three copies for a single
+			 * header were measured, and the eighth rotation
+			 * overwrote the copy of the oldest header.
+			 *
+			 * This copy was reserved in the current freemap
+			 * epoch, so no volume header (written or pending)
+			 * references it: rewrite it in place.  fchain is
+			 * locked here, as it is when the epoch advances.
+			 */
+			newmod = 0;
 		} else {
 			/* Sector overwrite not allowed, must copy-on-write. */
 			newmod = 1;
diff --git a/sys/fs/hammer2/hammer2_flush.c b/sys/fs/hammer2/hammer2_flush.c
index e3342ccd5..32c5d1417 100644
--- a/sys/fs/hammer2/hammer2_flush.c
+++ b/sys/fs/hammer2/hammer2_flush.c
@@ -637,6 +637,15 @@ hammer2_flush_core(hammer2_flush_info_t *info, hammer2_chain_t *chain,
 			KKASSERT(hmp->vchain.flags & HAMMER2_CHAIN_MODIFIED);
 			KKASSERT(chain == &hmp->fchain);
 			hmp->voldata.freemap_tid = chain->bref.mirror_tid;
+
+			/*
+			 * The freemap blockset now in voldata is what the
+			 * next volume header will reference.  Start a new
+			 * freemap epoch (fchain is locked): from here on a
+			 * modified freemap block must rotate to a new copy
+			 * again.  See hammer2_freemap_reserve().
+			 */
+			++hmp->fmepoch;
 			debug_hprintf("sync freemap mirror_tid %016llx\n",
 			    (long long)chain->bref.mirror_tid);
 
diff --git a/sys/fs/hammer2/hammer2_freemap.c b/sys/fs/hammer2/hammer2_freemap.c
index cb2108e30..f3d2d6996 100644
--- a/sys/fs/hammer2/hammer2_freemap.c
+++ b/sys/fs/hammer2/hammer2_freemap.c
@@ -148,6 +148,14 @@ hammer2_freemap_reserve(hammer2_chain_t *chain, int radix)
 	}
 	bref->data_off = off | radix;
 
+	/*
+	 * Remember the freemap epoch in which this copy was reserved.  Until
+	 * the next fchain flush no volume header can reference it, so further
+	 * modifications in the same epoch rewrite it in place instead of
+	 * rotating to yet another copy (see hammer2_chain_modify()).
+	 */
+	chain->fmepoch = chain->hmp->fmepoch;
+
 	return (0);
 }
 
diff --git a/sys/fs/hammer2/hammer2_vfsops.c b/sys/fs/hammer2/hammer2_vfsops.c
index 24919c8c0..478344b64 100644
--- a/sys/fs/hammer2/hammer2_vfsops.c
+++ b/sys/fs/hammer2/hammer2_vfsops.c
@@ -748,6 +748,8 @@ hammer2_mount(struct mount *mp)
 		/* Construct volumes and link with device vnodes. */
 		hmp = hmalloc(sizeof(*hmp), M_HAMMER2, M_WAITOK | M_ZERO);
 		hmp->devvp = NULL;
+		/* Chains loaded from media keep fmepoch 0: never current. */
+		hmp->fmepoch = 1;
 		error = hammer2_init_volumes(&devvpl, hmp->volumes,
 		    &hmp->voldata, &hmp->volhdrno, &hmp->devvp);
 		if (error) {
```

## E. Il carico del ciclo dei crash

### crash_carico.sh — `/mnt/linuxulator2/vm/hammer2/banco/g0/crash_carico.sh`

```sh
#!/bin/sh
# crash_carico.sh -- G0 5.2 «crash consistency», DENTRO la VM: il carico di un giro del ciclo dei crash.
# Lancia il rumore in sottofondo (fsx su h2b, copia/cancellazione di alberi su h2a, bulkfree a ciclo sui due
# volumi), poi scrive marcatori su /mnt/h2a/crash/it<giro>/ e per ognuno stampa su stdout UNA riga
#     OK <percorso> <byte> <sha256> fine
# SOLO DOPO che il contenuto e il nome sono sul disco: file temporaneo -> fsync -> rename -> fsync della cartella.
# L'host (crash_loop.sh) legge le righe via ssh: cio' che ha ricevuto prima di bhyvectl --destroy deve
# sopravvivere al crash. Non finisce da solo: lo ferma la distruzione della VM.
# Uso: sh crash_carico.sh <giro>   [claude 23/11/2026]
set -u
G=/root/g0
GIRO=${1:?giro}
D=/mnt/h2a/crash/it$GIRO
mkdir -p "$D" /mnt/h2b/fsx /mnt/h2a/rumore
fsync /mnt/h2a/crash "$D"

# rumore, senza fsync: fsx (scritture, mmap, truncate), un albero copiato e cancellato, bulkfree
daemon -o /dev/null "$G/src/fsx/fsx" -q -S 0 /mnt/h2b/fsx/f
daemon -o /dev/null /bin/sh -c 'while :; do cp -R /usr/share/man /mnt/h2a/rumore/m; rm -rf /mnt/h2a/rumore/m; done'
daemon -o /dev/null /bin/sh -c 'while :; do hammer2 bulkfree /mnt/h2a; hammer2 bulkfree /mnt/h2b; sleep 5; done'

k=0
while :; do
	k=$((k + 1))
	n=$(jot -r 1 1 262144)
	t="$D/.tmp$k"
	f="$D/m$k"
	# meta' dei marcatori incomprimibili, meta' comprimibili (strada della compressione)
	if [ $((k % 2)) = 0 ]; then
		dd if=/dev/random of="$t" bs="$n" count=1 2>/dev/null
	else
		yes "hammer2 crash giro $GIRO marcatore $k" | head -c "$n" > "$t"
	fi
	h=$(sha256 -q "$t")
	fsync "$t"
	mv "$t" "$f"
	fsync "$D"
	echo "OK $f $n $h fine"
	sleep 0.1
done
```

---
Fine. Dati completi: `/mnt/linuxulator2/vm/hammer2/registri/crash-g0-500-20261123` (registri), istantanea ZFS `linuxulator2/vm/os@giro422-freemap-20261124` (dischi della VM allo stato del giro 422).
