# Parere di Opus — HAMMER2: blocchi riferiti da un'intestazione che arrivano sul disco dopo di essa

**Data:** 25/11/2026. **Destinatario:** la sessione dell'host e il proprietario del progetto.
**Sorgenti letti:** gli estratti del tuo albero (HEAD 284ad9467) nel dossier; il vendor kusumi/freebsd_hammer2
v1.2.13 per tutto il resto; DragonFly master (`hammer2_io.c`, `hammer2_chain.c`, `hammer2_flush.c`,
`hammer2_strategy.c`).
**Numeri di riga:** con «tuo» sono del dossier; senza indicazione sono del vendor. Nel tuo `hammer2_flush.c`
il flush del dispositivo è spostato di +69 righe rispetto al vendor.

Legenda: **OSS** = letto nel codice; **INF** = mia deduzione; **MIS** = da misurare.

---

## 0. In breve

1. **D1, il meccanismo del §5 è giusto**, con una precisazione su chi tiene il dio. Non sono le catene
   MODIFIED: alla fine dell'ultimo lock lasciano il dio anche se sporche. Sono le catene **bloccate o
   trattenute da altri thread** e gli usi transitori. Un buffer da 64 KiB contiene un solo tipo di blocco: 4
   indiretti da 16 KiB, oppure 64 inode da 1 KiB. Nel port e in DragonFly non c'è niente che garantisca il
   rilascio prima di `VOP_FSYNC(devvp)`. DragonFly ha lo stesso disegno. Lo stesso buco riguarda anche i
   **dati**: `hammer2_io_bwrite` (il percorso `IO_SYNC`) non è sincrono.
2. **D2, i 183 «ritardo 0»** probabilmente non vengono da un flush di PFS concorrente: con un solo PFS per
   volume i flush ISFLUSH sono serializzati. Vengono, in tutto o in parte, da flush **fuori** da ISFLUSH:
   quello dei sottoalberi distrutti da `rm -rf` (chain.c:464-475) e quello dell'inode in `hammer2_fsync`
   (vnops.c:167, :194). Le raffiche di 16 indiretti contigui sono la firma del primo. Si separano per thread e
   per flag DESTROY al setcheck (§2).
3. **D3, chi tiene il dio:** dal codice escono i candidati, non la risposta. La misura proposta registra la
   pila dell'**ultimo rilascio** di un dio che contiene un blocco in ritardo (§3).
4. **D4, la correzione A va bene nella sostanza, ma va rifatta (A′):**
   - un flag **SETCHECK** sul dio a ogni `setcheck`, anche per i DATA;
   - una lista per dispositivo, invece di scorrere l'hash;
   - il riferimento al dio va **tenuto fino al completamento della scrittura**;
   - la scrittura va **prima** del ciclo `VOP_FSYNC`, non dopo: dopo, c'è un buco.
5. **D5, C no:** fa aspettare l'fsync anche su modifiche che non servono all'intestazione, e sotto carico
   rischia di non finire.
6. **D6, le terze vie** sono varianti di A′ (scrittura del solo intervallo del blocco) o non aiutano (§6).
7. **D7, il #14 è corretto e necessario di per sé.** Per il 3012 (#13) le due cause oggi non si distinguono.
   Il 4047 (#14) è compatibile solo con il blocco del dio.

---

## 1. D1 — Il meccanismo

### 1.1 La catena di fatti (OSS)

- `hammer2_io_getblk` lascia il buffer bloccato con `BUF_KERNPROC` (tuo io.c:275-276). Il blocco resta finché
  `refs > 0`. Il buffer diventa `B_DELWRI` (`bdwrite`) solo al passaggio 1→0 (tuo io.c:318-368).
- `hammer2_io_setdirty`, `_bdwrite`, `_bwrite` accendono solo bit in `dio->refs` (tuo io.c:461-496; vendor
  io.c:442-468). Anche `hammer2_io_bwrite` rimanda la scrittura all'ultimo rilascio: vendor io.c:456-462,
  `return (0); /* XXX */`, e in DragonFly io.c:633-640 è identico.
- Il flush, per INDIRECT/FREEMAP/DIRENT/INODE, calcola solo il controllo (tuo flush.c:745-785). Poi esegue
  `VOP_FSYNC(devvp, MNT_WAIT)` (tuo :1320-1330) e l'intestazione (tuo :1338-1379).
- `vn_fsync_buf` scorre solo `bo_dirty` (tuo vfs_vnops.c:3269-3309):
  - un buffer **bloccato e pulito** (non `B_DELWRI`) non c'è, quindi non viene scritto;
  - un buffer **bloccato e `B_DELWRI`** c'è, e viene atteso (`LK_SLEEPFAIL`, :3282-3291).

### 1.2 Chi può tenere il dio (OSS, vendor)

- **Non le catene MODIFIED a riposo.** `hammer2_chain_unlock` all'ultimo lock chiama `hammer2_chain_drop_data`
  e `hammer2_io_bqrelse`, senza guardare MODIFIED (chain.c:991-998, 640-663). Lo stesso in DragonFly
  (chain.c:1182-1184). Il commento «the system buffer cache may have already flushed the buffer» (tuo
  chain.c:1620-1622) nasce da qui.
- **Le catene bloccate**: `hammer2_chain_lock` carica il dato con un riferimento al dio (chain.c:776-799,
  :859-863) fino all'ultimo sblocco.
- **Le catene trattenute** (`ref_hold`: lockcnt senza mutex, il dato resta fra uno sblocco e l'altro,
  chain.c:226-232):
  - `hammer2_flush_recurse` trattiene il genitore per tutta la visita dei figli (flush.c:1005, :1069) e
    `hammer2_flush_core` fa lo stesso (:558, :563). Un flush in un altro thread tiene quindi i dio di tutto
    il suo cammino;
  - `hammer2_xop_feed` trattiene ogni catena consegnata finché il frontend non la raccoglie (admin.c:537).
- **Usi transitori**: dedup (strategy.c:1092), `hammer2_write_bp`, gdata.
- **Allocazione**: `class = (bref->type << 8) | HAMMER2_PBUFRADIX` (freemap.c:265). Un buffer da 64 KiB
  contiene blocchi di un solo tipo:
  - 4 indiretti da 16 KiB, spesso di directory diverse;
  - oppure 64 inode da 1 KiB. Ogni lookup in una directory blocca l'inode della directory con
    `RESOLVE_ALWAYS`.

### 1.3 Conclusione

**INF.** Un blocco passato da `setcheck` per l'intestazione N manca all'fsync se, dalla sua modifica alla
scansione di `vn_fsync_buf`, il suo buffer non è mai sceso a 0 riferimenti. Basta un altro thread che tiene
**un'altra** catena dello stesso buffer.

Il thread del sync, al momento di `VOP_FSYNC`, non tiene niente: le catene sono già sbloccate e vchain è
sbloccata (tuo :1311).

Niente, nel port né in DragonFly, garantisce il rilascio. Il commento «Buffer I/O will be cleaned up when the
volume is flushed» (DragonFly flush.c:869-873) presuppone che al flush del volume nessun altro tenga i
buffer. In DragonFly quindi è un difetto latente (INF): si vede solo dopo un crash, e quasi nessuno controlla
tutte le zone.

**Per i DATA:** `hammer2_write_bp` fa `setcheck` e poi `hammer2_io_b[d|a]write` (strategy.c:932-947, :761-776).
Un dio di dati tenuto da un altro scrittore o lettore dello stesso buffer ha lo stesso problema. Per la
durevolezza di fsync (44039cf01) la correzione deve coprire anche loro.

---

## 2. D2 — I 183 «ritardo 0»

- **OSS: il limite (a) così com'è non vale.** `hammer2_vfs_sync_pmp` è sotto `trans_init(pmp, ISFLUSH)` da
  vfsops.c:1692 a :1961, la parte del dispositivo è sotto `spmp` ISFLUSH. Con il solo `@DATA` montato per
  volume, due flush ISFLUSH sullo stesso volume non si sovrappongono.
- **OSS: i flush fuori da ISFLUSH** possono invece sovrapporsi al flush del volume:
  - (i) `hammer2_fsync`: `hammer2_trans_init(ip->pmp, 0)` (vnops.c:167), poi
    `hammer2_inode_chain_flush(ip, INODE_STOP)` (vnops.c:194). Da verificare se 44039cf01 lo ha lasciato
    prima di `hammer2_vfs_sync_pmp`;
  - (ii) `hammer2_chain_lastdrop` di una catena DESTROY con figli chiama
    `hammer2_flush(chain, TOP | ALL)` (chain.c:464-475), nel thread che sta facendo `rm`. Le catene del
    sottoalbero passano da `setcheck` con DESTROY acceso. Non entrano in `_hammer2_chain_delete_helper`: la
    tua esclusione non le prende.
- **INF.** Le righe «ritardo 0» mostrano 16 indiretti contigui (4 buffer) scritti in ~100 µs subito dopo
  l'intestazione. È il profilo di (ii): una directory appena copiata da `cp -R` (indiretti allocati
  contigui), distrutta da `rm -rf` prima di qualunque sync. I blocchi non sono riferiti da nessuna
  intestazione e li scrive il `VOP_FSYNC` del sync successivo. Falsi positivi.
- **Come separarli (MIS)**: al `setcheck` classificare per thread e per flag, conteggi separati.

  | Classe | Condizione al `setcheck` | Trattamento |
  |---|---|---|
  | **DESTROY** | `chain->flags & 0x4` | escluso |
  | **SYNC** | il thread è dentro `hammer2_vfs_sync_pmp` (`self->sp` da entry a return) | `pend = hs + 1`, **esatto**: con un PFS per volume solo questo thread scrive la prossima intestazione, e tutto ciò che collega lo collega prima |
  | **ALTRO** | resto | conteggio e `@[stack(10)]`; non esatto (riferito da hs+1 solo se il sync ricollega il genitore dopo) |

  Più: `@[stack(12)]` della `bufwrite` tardiva. Se viene da `vn_fsync_buf` del sync dopo, il blocco era
  rilasciato in tempo per quel sync.
- **I 6 lunghi**: prima di crederci, guardare due cose.
  - Il valore del contatore «scritture NON da 64 KiB (non controllate)», che il dossier non riporta: una
    scrittura a grappolo lascia `pend` acceso e genera ritardi falsi.
  - La classe dei 6 al `setcheck`.
- **Estensione decisiva (MIS)**: misurare anche gli **INODE** (tipo 1, 1 KiB). Se il meccanismo è giusto, gli
  inode (64 per buffer, bloccati da ogni lookup nella loro directory) devono dare **più TARDI di classe SYNC
  per setcheck** degli indiretti.

---

## 3. D3 — Chi tiene il dio per secondi

- **INF dal codice.** Candidati:
  - lookup e iterazioni del frontend (genitore bloccato mentre si blocca il figlio, anche con I/O);
  - flush di altri thread, che trattengono tutto il cammino (§1.2);
  - la coda degli xop.

  **bulkfree no**, almeno non per secondi: sblocca genitore e figlio prima di ricorrere (bulkfree.c:308-309).
  Tocca però ogni buffer ogni 5 s, e quindi crea molti blocchi brevi. Un detentore di secondi non lo vedo nel
  codice: va misurato.
- **MIS, sonda del rilascio** (solo DTrace, nessuna modifica al kernel). All'`hammer2_io_putblk:entry`:
  - leggere `d = *(hammer2_io_t **)arg0`;
  - se `(d->refs & 0xffffff) == 1` (ultimo rilascio; lettura senza lock, indicativa) e uno dei 4 blocchi
    `d->pbase + k*0x4000` ha `pend` acceso con `hs >= pend`, registrare:
    - `@rilascio[stack(20)]`;
    - il ritardo in intestazioni;
    - il tempo dal `setcheck` (salvare `timestamp` al `setcheck`).

  La pila dell'ultimo rilascio è quella del detentore: `hammer2_chain_unlock` / `hammer2_chain_unhold` e il
  loro chiamante.
- **MIS, controprova**: durata di `VOP_FSYNC(devvp)` (entry/return di `vn_fsync_buf` nel thread del sync).
  Un buffer tenuto ma già `B_DELWRI` lo fa **aspettare**. Se esistono detentori di secondi, compaiono anche
  come picchi lì.

---

## 4. D4 — La correzione A, rifatta (A′)

### 4.1 Disegno

- Un flag `HAMMER2_DIO_SETCHECK` (libero: `0x04000000`; hammer2.h:175-178 usa `0x40000000`, `0x10000000`,
  `0x08000000`, `0x00FFFFFF`). Significa «contiene contenuto il cui controllo è già stato registrato, non
  ancora consegnato alla buffer cache».
- `hammer2_io_setcheck(dio)` dopo ogni `hammer2_chain_setcheck` che ha un dio:
  - flush.c:731 (`chain->dio`), :740, :762;
  - strategy.c:761-776 e :932-947 (il `dio` locale, prima di `hammer2_io_b*write`).

  I tre `setcheck` di dedup (strategy.c:532, :723, :830) non scrivono: il blocco sorgente è già marcato dal
  suo `write_bp`.
- **Come funziona `hammer2_io_setcheck`.** Sotto `dio->lock`, se il flag era spento, lo accende. Poi, sotto lo
  spin della lista e solo se `!dio->onlist`, inserisce il dio in `hmp->iosetcheck_list` e mette `onlist = 1`.
- **All'ultimo rilascio** (tuo io.c:318-320), sotto `dio->lock`: spegnere il flag; sotto lo spin, se
  `onlist`, togliere il dio dalla lista. Dopo, il buffer è `B_DELWRI` (con `bdwrite`), oppure lo era già.
- **`hammer2_io_flush_pinned(hmp)`, chiamata prima del ciclo `VOP_FSYNC` (tuo :1320):**
  1. `hammer2_mtx_ex(&hmp->iohash_lock)`: finché lo tieni nessun dio può essere liberato, perché
     `hash_cleanup` gira sotto di esso.
  2. Sotto lo spin, staccare fino a N dio dalla lista (`onlist = 0`), poi rilasciare lo spin.
  3. Per ciascuno, sotto `dio->lock`: se SETCHECK è acceso, `refs & MASK` è non nullo, GOOD è acceso e `bp`
     esiste, spegnere SETCHECK, fare `refs++` (riferimento tuo) e tenerlo.
  4. Rilasciare `iohash_lock`.
  5. Per ciascuno tenuto, una `BIO_WRITE` diretta: `bio_offset = pbase - dbase`, `bio_length = psize`,
     `bio_data = bp->b_data`, sul consumer di `dio->devvp`. Attendere tutte, poi `hammer2_io_putblk`.
     Un errore va in `fsync_error`: l'intestazione non si scrive.
  6. Ripetere finché la lista non è vuota.

### 4.2 Risposte a (a)-(d)

**(a) Scrivere il buffer intero mentre altri ne modificano altri blocchi: sicuro, a una condizione.**
- **OSS/INF**: un blocco in corso di modifica non è riferito da nessuna intestazione.
  - Una catena pulita che viene modificata fa COW su un blocco nuovo (chain.c:1261-1305, `newmod = 1`).
  - Il blockref nel genitore cambia solo quando il flush scrive il figlio (flush.c:827-950).
  - Quindi l'indirizzo corrente di una catena MODIFIED non è in nessun blockref su disco.
  - Eccezioni: la sovrascrittura sul posto con check NONE (:1285) e la modalità EMERG (:1287), già
    dichiarate insicure.
  - I blocchi passati da `setcheck` non cambiano più: dopo il `setcheck` la catena è pulita, e ogni modifica
    va altrove.
- **La condizione**: tenere il riferimento al dio **fino al completamento** della scrittura. Se lo rilasci
  prima (per esempio scrivendo una copia), il rilascio finale di un altro thread può emettere la scrittura
  del buffer **nuovo** mentre la tua, **vecchia**, è ancora in volo, sullo stesso LBA. Se arriva ultima la
  tua, sul disco resta contenuto vecchio di un blocco che l'intestazione successiva riferirà. Con il
  riferimento tenuto il buffer resta bloccato: né la buffer cache né `putblk` possono scriverlo prima.

**(b) Ordine dei lock.**
- `iohash_lock → dio->lock` è l'ordine che esiste già (tuo io.c:201-213).
- Lo spin della lista va per ultimo: si prende sotto `dio->lock` e da solo, mai il contrario.
- In quel punto il thread del sync tiene solo transazioni: nessun lock di catena (vchain sbloccata a :1311) e
  nessun lock di `devvp` (che si prende solo dentro il ciclo a :1323).
- La `biowait` avviene senza lock, con soli riferimenti al dio.

**(c) Costo.**
- **Scorrere l'hash no.** `hammer2_dio_limit = 2·nbuf`, fino a 100 000 (vfsops.c:168-170), sotto
  `iohash_lock` esclusivo, a 3-6 sync/s.
- **La lista invece costa O(dio tenuti con SETCHECK)**, presumibilmente pochi per sync (**MIS**: contatore
  sysctl dei dio scritti così).
- I/O: 64 KiB per dio tenuto, per sync.

**(d) Quali dio: solo quelli con SETCHECK**, da qualunque thread e di qualunque tipo.
- Tutti i DIRTY tenuti sarebbe sicuro ma inutile: riscriverebbe a ogni sync i buffer in modifica.
- «Solo quelli toccati dal setcheck di questo flush» non basta, per due motivi:
  - i DATA vengono da `write_bp`, prima del flush;
  - un blocco passato da `setcheck` in un flush di inode di un altro thread diventa riferito se il sync
    ricollega il genitore dopo.

### 4.3 Perché prima di `VOP_FSYNC` e non dopo

**INF.** Se la scrittura viene dopo `VOP_FSYNC`, un dio rilasciato **fra** la fine di `VOP_FSYNC` e il tuo
passaggio ha già SETCHECK spento: ha fatto `bdwrite`, il buffer è `B_DELWRI`, ma nessuno lo scrive prima
dell'intestazione. Il buco esiste ancora.

Prima di `VOP_FSYNC`:
- ciò che è tenuto lo scrivi tu;
- ciò che è rilasciato è in `bo_dirty`, e `vn_fsync_buf` lo prende (ricomincia finché la lista non si
  svuota, :3317-3330);
- un `setcheck` successivo non può riguardare N, perché il thread del sync ha già finito di collegare.

---

## 5. D5 — La C (`bdirty` al `setdirty`)

Va scartata (INF).
- **`VOP_FSYNC` aspetterebbe ogni buffer tenuto e sporco**, comprese le modifiche in corso di blocchi che
  nessuna intestazione riferisce. La latenza di fsync diventa quella del detentore più lento.
- **`vn_fsync_buf` ricomincia finché `bo_dirty` non è vuoto** (:3317-3330, `maxretry` 10 000, poi `EAGAIN`).
  Sotto carico continuo i buffer tenuti restano sporchi e non scrivibili: il ciclo rischia di inseguire un
  bersaglio che non si svuota. Il risultato è un fsync lunghissimo, oppure un errore e l'intestazione saltata.
- **Pressione sulla buffer cache**: buffer sporchi che `bufdaemon` non può bloccare né scrivere.
- **Non c'è stallo per lock** (INF): il sync in quel punto non tiene lock di catena. Il problema è il tempo.

---

## 6. D6 — Terze vie

- **«Il flush rilascia e riacquisisce i suoi dio»: non serve.** I riferimenti del flush non sono il problema:
  vengono già rilasciati allo sblocco (chain.c:991-998).
- **`bawrite` su una copia**: è A′ con una copia in più. Il riferimento va tenuto comunque fino al
  completamento (§4.2 a), quindi la copia non dà niente.
- **Scrivere solo l'intervallo del blocco passato da `setcheck`** (16 KiB, o 1 KiB per gli inode) invece del
  buffer intero.
  - Pro: meno I/O; non scrive contenuto provvisorio di altri.
  - Contro: serve ricordare gli intervalli, e su dischi a settori da 4 KiB un inode da 1 KiB va arrotondato
    al settore.

  È valida, ma più codice di A′ per un beneficio piccolo, visto che il contenuto provvisorio scritto è
  innocuo.
- **Scrivere subito al `setcheck`, nel flush, se il dio è condiviso: no.** È I/O sincrono con le catene
  bloccate: tiene i lock più a lungo e quindi crea più blocchi del dio.

---

## 7. D7 — Il #14

**Sì, corretto e utile di per sé.**
- **Un DIRTY perso** rilascia pulito un buffer modificato: la scrittura si perde, salvo che un'altra catena lo
  risporchi. Misurato: 3832 casi in 300 s.
- **Un riferimento perso** rilascia `bp` mentre una catena ha ancora `chain->data` nel buffer: uso di memoria
  liberata, cioè peggio.
- Dopo il #14 ogni modifica di `refs` avviene sotto `dio->lock`, e le letture che decidono qualcosa (GOOD in
  `getblk`, il passaggio 1→0 in `putblk`) anche. È una serializzazione equivalente ai `cmpset` di DragonFly.
- Il 3012 (#13) può venire da entrambe le cause. Il 4047 (#14) ha lo stesso schema, ed è compatibile solo con
  il §1. Servono entrambe le correzioni.

---

## 8. Previsioni da registrare prima di misurare

**Sul #14, solo DTrace:**
- **P1.** TARDI di classe **SYNC** sugli indiretti > 0. Se fa 0, il meccanismo non è confermato per i blocchi
  che l'intestazione riferisce davvero, e il 4047 va spiegato altrimenti.
- **P2.** Le raffiche contigue «ritardo 0» sono di classe DESTROY o ALTRO.
- **P3.** INODE: TARDI SYNC per setcheck > indiretti.
- **P4.** Le pile dell'ultimo rilascio tardivo sono sblocchi o rilasci di trattenute da percorsi del frontend,
  o da flush di altri thread. Nessuna previsione sul detentore di secondi: è ciò che si misura.

**Dopo A′:**
- **P5.** TARDI SYNC = 0, contando come scritture anche quelle di `hammer2_io_flush_pinned` (sonda su di essa:
  la `bufwrite` non le vede).
- **P6.** Contatore dei dio scritti da A′ > 0 sotto il carico G0. Serve a sapere che il percorso è esercitato,
  a differenza di `scan_advanced`.
- **P7.** Durata di `hammer2_vfs_sync_pmp` prima e dopo: misurarla, senza una soglia mia.
- **P8.** WITNESS senza LOR nuovi; pjdfstest; ciclo dei crash da capo con fsck di tutte le zone.

---

## 9. Riferimenti

- **Tuo albero:**
  - `hammer2_io.c`: 201-213, 275-276, 318-368, 461-496;
  - `hammer2_chain.c`: 1620-1637;
  - `hammer2_flush.c`: 745-785, 1305-1379;
  - `vfs_vnops.c`: 3269-3333.
- **Vendor v1.2.13:**
  - `hammer2_chain.c`: 226-232, 464-475, 640-663, 776-799, 859-863, 991-998, 1261-1305;
  - `hammer2_flush.c`: 558-563, 731-762, 827-950, 1005-1069;
  - `hammer2_io.c`: 442-468;
  - `hammer2_strategy.c`: 532, 723, 761-776, 830, 932-947, 1092;
  - `hammer2_admin.c`: 537;
  - `hammer2_vnops.c`: 167, 194;
  - `hammer2_vfsops.c`: 168-170, 1692, 1961;
  - `hammer2_bulkfree.c`: 308-309;
  - `hammer2_freemap.c`: 265;
  - `hammer2.h`: 175-178.
- **DragonFly master:**
  - `hammer2_chain.c`: 1182-1184;
  - `hammer2_io.c`: 618-646;
  - `hammer2_flush.c`: 866-875, 1462-1472.
