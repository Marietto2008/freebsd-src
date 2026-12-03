# Parere di Opus — HAMMER2 su FreeBSD: stallo del buffer cache (bufdaemon dentro `hammer2_strategy`)

**Data:** 26/11/2026. **Destinatario:** la sessione dell'host e il proprietario del progetto.

**Sorgenti letti:**
- FreeBSD `main` da GitHub: `vfs_bio.c`, `vfs_cluster.c`, `vfs_subr.c`, `vnode_pager.c`, `vm_pageout.c`,
  `buf.h`, `bufobj.h`, `proc.h`. Dove il dossier cita le stesse funzioni, i numeri di riga coincidono
  (`bufspace_wait` 716, `getnewbuf` 3357, `flushbufqueues` 3576/3677).
- Il vendor kusumi/freebsd_hammer2 v1.2.13.
- DragonFly master.

Le righe del tuo albero sono indicate come «tuo». Legenda: **OSS** = letto nel codice; **INF** = deduzione;
**MIS** = da misurare.

---

## 0. In breve

1. **D1, il meccanismo è giusto.** Due aggiunte.
   - Il bufdaemon passa i domini uno dopo l'altro: una sola scrittura ferma blocca la pulizia di **tutti** i
     domini.
   - Gli altri thread che puliscono e possono finire nella strategy di HAMMER2 sono il syncer, il laundry e
     chi «fa da bufdaemon». Possono aspettare: da loro la liberazione dello spazio non dipende. Ne dipende
     solo dal bufdaemon. I bufspacedaemon non scrivono buffer sporchi.
2. **D2, il criterio per la parte 1** è `(td_pflags & TDP_BUFNEED) && (b_flags & B_ASYNC)`.
   - È KPI pubblica e seleziona esattamente le scritture del bufdaemon: chi «fa da bufdaemon» usa `bwrite`
     sincrona, quindi resta in linea.
   - La `runningbufwakeup()` anticipata è corretta.
   - Un thread per hmp.
   - La coda va concatenata sul buffer, così il bufdaemon non alloca niente.
3. **D3: la parte 1 da sola non basta.** Una sola scrittura logica può chiedere più dei 160 KB di riserva
   dei metadati.
4. **D4, per la parte 2 scelgo la (a).** Con tre accorgimenti diventa esatta per costruzione:
   - un flag sul buffer;
   - un contatore per inode;
   - la riconciliazione nei due punti in cui HAMMER2 scarta buffer sporchi.

   Il contatore deve contare **sporchi + in coda + in corso**. La (b) **non basta**: dopo la
   `runningbufwakeup()` anticipata il kernel non vede più la coda di HAMMER2. Il freno si allenterebbe a ogni
   consegna e lo stallo tornerebbe.
   - **Soglia:** 1/4 del `hibufspace` di **un** dominio, su un contatore globale.
   - **Azione:** chi scrive fa `bawrite` nel proprio contesto. Non serve nessuna attesa: il limite si dimostra
     (§4.4).
5. **D5:** A′ non alloca. Il fabbisogno per scrittura si riduce:
   - togliendo la lettura anticipata da `DOP_NEW`/`DOP_NEWNZ`;
   - facendo cercare alla dedup solo nei buffer già in memoria.
6. **D6:** il riproduttore basta per R1/R2. Vanno aggiunte cinque prove (§6).

---

## 1. D1 — Il meccanismo

**OSS, conferme:**
- Riserva dei metadati:
  - `getnewbuf` mette nella classe «metadati» i `VCHR` (vfs_bio.c:3370-3374);
  - `bufspace_reserve` dà loro il limite `bd_maxbufspace`, agli altri `bd_hibufspace` (679-682);
  - i limiti per dominio valgono `maxbufspace / buf_domains` e `hibufspace / buf_domains` (1341-1342);
  - quindi la riserva per dominio è `maxbcachebuf * 10 / buf_domains` (1264).
- `bufspace_wait` non «fa da bufdaemon» per un `VCHR` (729).
- Il freno conta buffer, non byte (1294-1304).

**OSS, due aggiunte che peggiorano il quadro:**
- **Il bufdaemon pulisce i domini in sequenza**: `for (i = 0; i < buf_domains; i++) ... buf_flush(NULL, bd, ...)`
  (3505-3519). Una scrittura ferma nel dominio 1 impedisce di scrivere i buffer del devvp nel dominio 0.
- **I domini si assegnano a rotazione**, non per hash: `bo_domain = atomic_fetchadd_int(&bufobj_cleanq, 1) %
  buf_domains` (5196-5197). Il dominio del devvp dipende dall'ordine di creazione dei bufobj. Spiega perché
  con 4 domini lo stallo è raro.

**Gli altri thread che puliscono (OSS, codice):**

| Thread | Percorso fino alla strategy di HAMMER2 | Contesto della scrittura |
|---|---|---|
| **bufspacedaemon** | nessuno: `bd_flushall` sposta solo le sottocode pulite per CPU nella coda pulita (2010-2028); non scrive buffer sporchi | — |
| **syncer** | `sync_vnode → VOP_FSYNC(MNT_LAZY) → hammer2_fsync → vop_stdfsync` (vendor vnops.c:180) `→ bawrite`; e `hammer2_sync → hammer2_vfs_sync_pmp`, che chiede da solo buffer del devvp (la tua pila del primo stallo) | in linea; ha `TDP_NORUNNINGBUF` (vfs_subr.c:3056), non `TDP_BUFNEED` |
| **laundry** | `vm_pageout_clean`: `vget` del vnode (vm_pageout.c:640) `→ VOP_PUTPAGES → vop_stdputpages → VOP_WRITE(UIO_NOCOPY, IO_SYNC o IO_ASYNC)` (vnode_pager.c:1489-1508) `→ hammer2_write_file → bwrite/bawrite` | in linea |
| **chi «fa da bufdaemon»** | `bufspace_wait` per un vnode `VREG` di HAMMER2 bloccato: `buf_flush(vp)` → `flushbufqueues(lvp)`, solo i buffer di quel vnode (3616-3617) → `bremfree; bwrite` **sincrona** (3680-3681) | in linea, con `TDP_BUFNEED` acceso (752) |
| **vnlru** | reclaim → `vinvalbuf(V_SAVE)` → `bwrite` | in linea |

**INF.** Solo il bufdaemon è indispensabile per liberare spazio, perché è l'unico che scrive i buffer sporchi
altrui senza allocare. Gli altri possono aspettare buffer del devvp, a condizione che il bufdaemon vada avanti
e che lo spazio si possa liberare (§4).

**Rischio di secondo livello:** il syncer fermo dentro HAMMER2 ferma anche la lista di lavoro di softdep della
radice UFS. È quanto mostra il primo stallo: cron e sh in `ffs_update`. Con la correzione l'attesa diventa
transitoria. Spostare in un thread di HAMMER2 anche il sync pigro (`hammer2_sync` con `MNT_LAZY`) è un
miglioramento possibile, non necessario: lo terrei per dopo le misure.

---

## 2. D2 — Parte 1

**Il criterio: `TDP_BUFNEED && B_ASYNC`.**
- **OSS:** `buf_daemon` accende `TDP_NORUNNINGBUF | TDP_BUFNEED` (vfs_bio.c:3489). Chi «fa da bufdaemon» lo
  accende solo durante `buf_flush` (752), e in quel caso scrive con `bwrite` sincrona (3680-3681): niente
  `B_ASYNC`. Le scritture del bufdaemon passano da `vfs_bio_awrite`, quindi sono asincrone.
- **INF:** il criterio seleziona esattamente le scritture del bufdaemon. `TDP_BUFNEED` è in `sys/proc.h`
  (543), senza `extern` di simboli non dichiarati. Oggi equivale a `curproc == bufdaemonproc`, perché i
  bufspacedaemon sono thread dello stesso processo ma non scrivono.

**Le scritture sincrone restano in linea.** Consegnarle non darebbe niente: il chiamante aspetterebbe in
`bufwait` comunque.

**La `runningbufwakeup()` anticipata è corretta** (OSS 925-935). Azzera `b_runningbufspace`, e la chiamata di
`bufdone` trova 0 e ritorna. Il controllo dopo `bstrategy` in `bufwrite` (2391-2399) non fa aspettare il
bufdaemon, che ha `TDP_NORUNNINGBUF`.
- **Conseguenza (INF):** da quel momento il kernel non conta più le scritture in coda. La parte 2 deve
  contarle (§4.2).

**Un thread per hmp**, perché la risorsa contesa è il dominio del devvp. Con un thread globale, un volume il
cui dominio è pieno ferma le scritture degli altri.

**Tre dettagli che contano:**
- **Il bufdaemon non deve allocare.** Oggi `hammer2_xop_alloc` gira nel suo contesto. Il buffer non è in
  nessuna coda finché la scrittura è in corso, e `b_fsprivate1` è libero nel port (grep: nessun uso). Si
  possono quindi concatenare i buffer da scrivere su `b_fsprivate1`, sotto un mutex dell'hmp, con un solo
  `struct task` per hmp. Lo xop, la transazione `BUFCACHE` e lo scratch si allocano nel thread. `BUFCACHE` non
  aspetta mai (vendor flush.c:114-121).
- **Senza lock del vnode:** il thread esegue `hammer2_xop_strategy_write` senza il lock del vnode.
  - In DragonFly le xop girano sempre così, nei thread di servizio.
  - La strategy del port non prende `truncate_lock` (grep).
  - `vtruncbuf` e `vinvalbuf` aspettano i buffer in scrittura: sono bloccati fino a `bufdone`, e
    `bufobj_wref` è già fatto in `bufwrite` (2358).
  - Un troncamento quindi aspetta che la scrittura in coda finisca, come oggi aspetta quella in linea.
- **`HAMMER2_INODE_DIRTYDATA`** va acceso all'ingresso della strategy (tuo :316), prima della consegna.
  Allo smontaggio basta che `vflush` aspetti le scritture in uscita (`bufobj_wwait`); poi si svuota la
  taskqueue.

---

## 3. D3 — La parte 1 non basta

**INF, con i numeri.**
- **La riserva dei metadati:** 160 KB con 4 domini, 640 KB con uno.
- **Il fabbisogno di una sola scrittura logica:**
  - la lettura di confronto della dedup: 64 KB. Nel riproduttore il bufdaemon era fermo proprio lì;
  - il dio del dato. Per un blocco compresso più piccolo di 64 KB, `hammer2_io_getblk` legge prima l'intero
    buffer da 64 KB (tuo io.c:267-281) con `hce = hammer2_cluster_data_read = 4` (vendor vfsops.c:74),
    quindi con lettura anticipata;
  - le letture di inode e indiretti lungo il cammino (`hce = 1`);
  - la foglia della freemap.
- **OSS sulla lettura anticipata:** in `cluster_read` i buffer letti in anticipo si ottengono con `getblk`
  normale (vfs_cluster.c:286, :419). `GB_LOCK_NOWAIT` vale per il lock del buffer, non per lo spazio, quindi
  anche quelli possono aspettare in `bufspace_wait`.

Una scrittura chiede facilmente 5-10 buffer da 64 KB. **V3 cade**, se lo spazio non occupato da buffer logici
di HAMMER2 non è garantito da altro.

---

## 4. D4 — Parte 2: la scelta

### 4.1 Perché non la (b)

- **Non conta la coda di HAMMER2 (INF, decisivo).** Con la `runningbufwakeup()` anticipata, i buffer
  consegnati non sono più sporchi (`bundirty` in `bufwrite`, 2359) e non sono in `runningbufspace`.
  1. Il bufdaemon consegna una raffica di buffer.
  2. Lo spazio sporco cala e il freno (b) si allenta.
  3. Chi scrive sporca altri buffer, e la coda cresce.
  4. Il dominio si riempie di buffer **in coda**, e lo stallo torna.

  Quindi la (b) richiede comunque il contatore della coda di HAMMER2: cioè metà della (a).
- **Conta anche gli sporchi di UFS**, che si puliscono senza allocare e non causano lo stallo. Frenerebbe
  chi scrive su HAMMER2 per colpa di UFS.
- **È fuori da `sys/fs/hammer2`**, nel percorso caldo di tutti i filesystem.

### 4.2 Che cosa contare: i byte «in attesa di scrittura»

Sporchi, in coda al thread, in corso. Il valore cresce quando un buffer logico entra nello stato, e cala solo
quando la strategy lo ha scritto, oppure quando HAMMER2 lo butta.

### 4.3 Come renderla esatta

- **Segno sul buffer.** `B_FS_FLAG1` (buf.h:239, «Available flag for FS use»; il port non lo usa). I byte
  contati vanno in `b_fsprivate3`, anch'esso libero.
- **Dove si accende** (se assente): in `hammer2_write_file` dopo `uiomove` (tuo :1066-1070), e
  nell'estensione da dati incorporati a blocco reale, che sporca con `bdwrite` fuori da `write_file`
  (vendor vnops.c:1225). In entrambi i casi il buffer è bloccato.
- **Dove si spegne:** in `hammer2_xop_strategy_write`, appena prima di `bufdone` (tuo :358-368), solo se la
  scrittura è riuscita. **In caso di errore il segno resta**: `brelse` risporca le scritture fallite tranne
  ENXIO (vfs_bio.c:2754-2775).
- **Contatore per inode** più contatore globale, entrambi atomici.
- **Riconciliazione nei punti in cui HAMMER2 butta buffer sporchi**: `vtruncbuf` in `hammer2_inactive` per
  i file cancellati (vendor vnops.c:86) e nel troncamento (:1165).
  - Prima di chiamarla, sotto `BO_RLOCK`, scorrere `bo_dirty`, sommare `b_fsprivate3` dei buffer segnati che
    stanno per essere buttati e sottrarre.
  - **È esatto**: il vnode è bloccato in esclusiva, quindi nessuno può scrivere i suoi buffer sporchi nel
    frattempo. Il bufdaemon vuole `vn_lock(LK_NOWAIT)` (3667), il laundry `vget` (vm_pageout.c:640), il
    syncer il lock.
  - Quelli già consegnati non sono in `bo_dirty`. `vtruncbuf` li aspetta, ed escono dal conto da soli.
- **Rete di sicurezza al reclaim**: sottrarre il residuo dell'inode; con INVARIANTS, `KASSERT(residuo ==
  0)`. Trova in prova ogni percorso di scarto dimenticato. La deriva non può durare più della vita di un
  vnode.
- **Proprietà importante (INF):** un errore di conto cambia solo le prestazioni, non la correttezza.
  - Un conto in eccesso fa fare `bawrite` più spesso.
  - Un conto in difetto indebolisce un po' il freno.

### 4.4 Soglia e azione

- **Soglia `S`** = 1/4 del `hibufspace` di **un** dominio, su un contatore **globale**.
  - È prudente: tutti i buffer logici di HAMMER2 messi insieme non superano 1/4 di un dominio, quindi
    nessun dominio ne ha di più.
  - Valori: 54 MB sulla VM da 8 GB, 8 MB nel riproduttore.
  - Un contatore per dominio (`bo_domain`) è un affinamento possibile per macchine grandi, non necessario.
- **Il valore per dominio.** `buf_domains` è `static` (vfs_bio.c:399).
  - **Proposta:** un accessore di sola lettura in `vfs_bio.c` (tre righe, nessun percorso caldo).
  - **Se il modulo deve restare caricabile su un kernel non modificato:** rifare la formula, cioè
    `MIN(howmany(nbuf * BKVASIZE, 256 MiB), 8)` (1263, 1331). `nbuf` e `hibufspace` sono esportati
    (buf.h:526, :530). Va ricalcolata a ogni controllo, perché `vfs.hibufspace` si può cambiare.
- **Azione sopra `S`:** in `hammer2_write_file` aggiungere la condizione al ramo che oggi fa `bawrite` con
  `buf_dirty_count_severe()` (tuo :1093-1096). Chi scrive fa la propria scrittura nel proprio contesto, dove
  può aspettare, e il buffer non resta in attesa.
- **Perché non serve un'attesa (INF, dimostrazione):**
  - il conto cresce solo quando un buffer riceve il segno: in `write_file` o nell'estensione;
  - sopra `S` ogni buffer segnato da chi scrive viene scritto in linea e perde il segno prima che quello
    vada avanti: al più un blocco per scrittore;
  - la consegna del bufdaemon sposta byte da «sporco» a «in coda» senza cambiare il conto;
  - il laundry e il syncer scrivono in linea.

  Quindi conto ≤ `S` + (scrittori in corso × 64 KB). Il dominio del devvp ha sempre almeno
  `hibufspace_dom − S − (detenuti)` di spazio libero, pulito o pulibile dal bufdaemon senza allocare: V3
  regge.

  Un'attesa con il lock del vnode tenuto sarebbe anzi pericolosa: i buffer sporchi di quel vnode non li può
  scrivere nessun altro.

### 4.5 Le altre strade (c)

D'accordo con lo scarto.
- **Mettere i vnode di HAMMER2 in un dominio diverso da quello del devvp:** con un solo dominio non funziona,
  quindi non è una correzione.
- **Riusare `runningbufspace`** (senza `runningbufwakeup` anticipata, così il bufdaemon si frena da solo in
  `waitrunningbufspace`): lega il bufdaemon alla velocità del thread di HAMMER2. Siccome `hirunningspace` è
  globale, rallenta anche tutte le scritture asincrone di UFS. È peggiore della (a).

---

## 5. D5 — A′ e il fabbisogno per scrittura

- **A′ non alloca** (OSS): la scrittura diretta usa il `b_data` del buffer già tenuto. Tiene riferimenti solo
  per la durata della `biowait`. Non consuma la riserva.
- **Il thread tiene dio mentre ne chiede altri**: genitore bloccato mentre si legge il figlio. INF: al più
  la profondità del cammino più dato e freemap, circa 6-8 × 64 KB. **Sì, da solo esaurisce la riserva dei
  metadati.** Per questo la garanzia deve venire dallo spazio lasciato libero dalla parte 2, non dalla
  riserva. Un tetto per scrittura non serve.
- **Riduzioni utili, ciascuna locale:**
  - **Niente lettura anticipata per `DOP_NEW`/`DOP_NEWNZ`.** La lettura dell'intero buffer da 64 KB serve,
    perché il dio contiene altri blocchi. Leggere in anticipo i buffer dopo, per una scrittura, no: passare
    `hce = 0` in quel ramo (tuo io.c:267-268).
  - **Dedup solo su buffer già in memoria.** `hammer2_dedup_lookup` usa `getquick` (`DOP_READQ`): se il dio
    esiste ma senza buffer, **legge dal disco** (tuo io.c:211-224, 264-268). In DragonFly è uguale
    (io.c:607-615), quindi non è un difetto del port. In questo contesto però è lavoro speculativo che
    consuma la risorsa scarsa. Un'operazione che ritorna NULL se il dio non è GOOD toglie la lettura; il
    rapporto di dedup cala un po'.
  - **L'ordine dedup prima, poi il dato, c'è già:** la dedup rilascia il dio prima di ritornare (tuo
    strategy.c:1104, :1110).

---

## 6. D6 — Prove

**Il riproduttore basta per R1 e R2 di questo stallo.** Aggiungerei:

1. **4 domini con il caso peggiore forzato.** Un sysctl di debug che, alla creazione del vnode di HAMMER2,
   mette `vp->v_bufobj.bo_domain = devvp->v_bufobj.bo_domain`. Va fatto solo prima che il bufobj abbia buffer,
   perché il dominio si rilegge al rilascio (`bufdomain(bp)`, 2411). Così la VM da 8 GB riproduce il primo
   stallo a comando.
2. **`riproduci_bufspace2.sh` con file grandi casuali**: niente compressione, buffer dati pieni, il caso più
   pesante per il dio.
3. **fsx con troncamenti su h2a con `kern.nbuf=2048`.** Prova insieme tre cose: la scrittura consegnata contro
   `vtruncbuf`, la riconciliazione al troncamento e la regola «se c'è errore il segno resta».
4. **Pressione di memoria con un file in `mmap` scritto**, per far passare il laundry da `putpages`.
5. **Il carico G0** (marcatori con fsync, bulkfree) insieme al riproduttore, più uno **smontaggio sotto
   carico** (svuotamento della coda).

**Contatori sysctl:**
- byte in attesa, corrente e massimo;
- consegne del bufdaemon;
- lunghezza massima della coda;
- `bawrite` dovute a `S`;
- residui al reclaim.

**Previsioni da registrare prima:**
- **P1:** R2.
- **P2:** massimo dei byte in attesa ≤ `S` + scrittori × 64 KB. È strutturale: se viene superato, c'è un
  produttore non visto.
- **P3:** residuo al reclaim = 0, con INVARIANTS.
- **P4:** fsx «A-OK» con `nbuf=2048`.
- **P5:** il bufdaemon non compare mai con `wchan` di HAMMER2 né con «newbuf» per più di un campione.

---

## 7. Riferimenti

- **FreeBSD `main`:**
  - `vfs_bio.c`: 399, 679-682, 716-767, 796-860, 925-945, 1263-1264, 1294-1304, 1331, 1341-1342,
    2010-2028, 2358-2359, 2391-2399, 2411, 2754-2775, 3370-3378, 3489, 3505-3519, 3576-3699, 5196-5197;
  - `vfs_cluster.c`: 121, 286, 419;
  - `vfs_subr.c`: 3056;
  - `vnode_pager.c`: 1489-1508;
  - `vm_pageout.c`: 640;
  - `buf.h`: 144-146, 239, 526-530, 547;
  - `proc.h`: 543, 558.
- **Vendor:**
  - `hammer2_vnops.c`: 86, 180, 1165, 1225;
  - `hammer2_vfsops.c`: 73-76;
  - `hammer2_flush.c`: 114-121.
- **Tuo albero:**
  - `hammer2_strategy.c`: 316, 358-368, 1104-1110;
  - `hammer2_io.c`: 211-224, 264-281;
  - `hammer2_vnops.c`: 1066-1070, 1093-1096.
- **DragonFly:** `hammer2_io.c`: 607-615.
