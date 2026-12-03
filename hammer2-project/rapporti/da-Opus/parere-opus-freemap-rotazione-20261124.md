# Parere di Opus — HAMMER2, la freemap ruota oltre le 4 intestazioni: valutazione della strada A

**Data:** 24/11/2026. **Destinatario:** la sessione dell'host (autrice del rapporto) e il proprietario del progetto.
**Sorgenti letti:** kusumi/freebsd_hammer2 v1.2.13 (3df307f, lo stesso vendor del ramo); DragonFly master
(`sys/vfs/hammer2`, `sys/sys/tree.h`); storia git di DragonFly per `hammer2_flush.c`, `hammer2_freemap.c`,
`hammer2_disk.h`. L'albero `hammer2-root` (44039cf01) non l'ho visto: i numeri di riga sono del vendor.
In `hammer2_flush.c` coincidono con i tuoi fino a ~1292. In `hammer2_chain.c` attorno a `hammer2_chain_modify`
i tuoi sono +17 (1448 → 1465). In `hammer2_vfsops.c` sono +21 (recovery 1335 → 1356).

Legenda: **OSS** = letto nel codice o nella storia git; **INF** = mia deduzione; **MIS** = da misurare.

---

## 0. In breve

1. **È un difetto, ed è a monte.** **OSS**: nel dicembre 2013 Dillon portò le copie da 4 a 15
   (DragonFly a3fd5153b4, 9/12/2013). Motivo, testuale: «to ensure that any of the four volume header backups
   (which are rotated on each flush) can be used at mount-time». La rotazione era legata alle transazioni, con
   delete-duplicate e `sync_tid`. Il 30/7/2014 (da6f36f44b) delete-duplicate e la sequenza degli xid furono
   tolti. Cinque giorni dopo (a71db85d9a, 4/8/2014) si passò a 8 copie con «a straight iterator»: è il
   `++index` di oggi. Da allora niente garantisce una sola COW per blocco fra due intestazioni. DragonFly master
   ha lo stesso codice (flush.c:607-615 doppia `RB_SCAN`, :786 incremento, :1196 sblocco del genitore).
2. **Gravità (INF).** Al montaggio si sceglie l'intestazione con il mirror_tid più alto e CRC valido. Una
   scrittura d'intestazione interrotta tocca lo slot della più vecchia (flush.c:1281-1288). Quindi il
   recupero dopo un crash normale non è toccato. Si rompe la ridondanza promessa dal formato: le intestazioni di
   riserva servono solo se la migliore diventa illeggibile, o se si sceglie a mano una radice più vecchia.
   Il gate G0 che controlla tutte e 4 le zone lo rileva correttamente: non va allentato.
3. **A1: no.** Così come è scritta è insicura (§2, D1-D3): rinvierebbe anche contenuto anteriore al flush, che
   `freemap_tid` dichiara già su disco.
4. **A2: sì nella sostanza, ma non da sola.** Togliere la seconda `RB_SCAN` lascia acceso un ONFLUSH spurio che
   il flusher stesso mette sul nonno. Se l'ultimo flush dello smontaggio scrive anche una sola
   foglia, questo fa scattare il `KKASSERT(0)` di vfsops.c:1252-1257. La variante giusta, che chiamo **A2′**, fa una sola passata che scrive
   più una passata che ricalcola ONFLUSH dai figli, senza scrivere. Sono ~30 righe in
   `hammer2_flush_core`, senza tid, senza cambiare il formato su disco (§3).
5. **Da correggere nel rapporto:** l'aritmetica del §3 («≤ 2 per intestazione» non basta); il §5 (il
   `for (;;)` non c'entra); le previsioni del §7 (una correzione giusta le smentirebbe). Vedi §1 e §4.
6. **Fuori dalle domande, nello stesso codice:** la `RB_SCAN` del port non segue le rimozioni durante la
   scansione, a differenza di DragonFly. È una possibile use-after-free nel flush (§5).

---

## 1. Correzioni al rapporto

### 1.1 L'aritmetica del §3: la condizione giusta

**OSS.** Il blocco della freemap prende una copia nuova solo al passaggio MODIFIED 0→1
(chain.c:1261-1305, `newmod = 1`). Il MODIFIED si spegne solo quando il flush lo scrive (flush.c:599-602).
Quindi **fra due scritture di un blocco c'è al più una prenotazione**.

Sia `x_k` l'indice (non ridotto mod 8) della copia scritta nel flush k, cioè quella referenziata da H_k. La
copia della più vecchia viva, H_{n-3}, viene riscritta se, prima che H_{n+1} sia su disco, l'indice di
prenotazione arriva a `x_{n-3} + 8`. Basta la prenotazione: `hammer2_chain_modify` sporca subito il buffer
(chain.c:1595). Il `VOP_FSYNC(devvp)` di flush.c:1247 lo scrive prima dell'intestazione, in ogni caso.

Con al più `w` scritture del blocco per flush di fchain, la distanza massima è `4w + 1`. Il «+1» è la
prenotazione in attesa dopo l'ultima scrittura. Con w = 2 fa 9 > 7: **due per intestazione non bastano**.
Il giro 422 è esattamente +2 +1 +2 +3 = 8. Con w = 1 fa 5: margine 2.

Il «MASSIMO in 4 intestazioni consecutive: 7» del §4.1 era quindi già al limite.

### 1.2 Il §5: da dove vengono le scritture multiple

- **OSS**: `hammer2_flush()` rifà il giro solo se `hammer2_flush_core` ritorna `retry`. `retry` vale 1 solo nel
  ramo «lost child3» (flush.c:576-581). Per fchain `parent == NULL == chain->parent`, quindi mai. Il tuo 4.4
  (1 passata su 57) lo conferma: il `for (;;)` è fuori causa.
- **OSS**: la doppia `RB_SCAN` (flush.c:508-516) c'è **a ogni livello**: in fchain sul nodo, nel nodo sulle
  foglie. **INF**: una foglia può quindi essere scritta fino a **4 volte** per flush di fchain, il nodo fino
  a 2.
- **OSS**: la seconda scansione di **fchain** parte ogni volta che il flush scrive una foglia, e la provoca il
  flusher stesso. In
  `hammer2_flush_core(foglia)` l'aggiornamento del genitore chiama `hammer2_chain_modify(nodo)` (flush.c:881).
  Alla fine questa esegue `hammer2_chain_setflush(nodo->parent)` (chain.c:1606-1607), cioè ONFLUSH su fchain
  durante la sua prima scansione. Senza attività del frontend la seconda scansione trova il nodo pulito e non
  fa nulla (flush.c:421). Se nel frattempo una foglia è stata rimodificata, rivisita il nodo, riscrive la
  foglia e fa una COW nuova del nodo.
- **INF**: è il quadro del giro 422: foglia +2 +1 +2, nodo +2 +1 +2 (blocchi 0x1b → 0x25 → 0x02 → 0x0c, copie
  5 → 7 → 0 → 2).

### 1.3 `sync_tid`: la tua inferenza è giusta

**OSS** (git di DragonFly), in tre tappe:
- fino al 29/3/2014 il flush saltava i figli con `child->modify_tid > trans->sync_tid`; un esempio è
  `hammer2_flush.c` a 504565062f^, righe ~1030 e ~1131. Lo reggeva delete-duplicate: il flush scriveva la
  versione vecchia, il frontend lavorava su un duplicato;
- 504565062f (29/3/2014) passò agli xid in memoria (`modify_xid > sync_xid`);
- da6f36f44b (30/7/2014, «Remove delete-duplicate, ownerq [...] and most of the xid lo/hi sequencing») tolse il
  rinvio.

Il commento «restricted by sync_tid» di flush.c:965-966 è un residuo.

### 1.4 Le misure «copie scritte fra due intestazioni»

**OSS**: il buffer è sporcato a ogni modifica (chain.c:1595). Uno sporco al rilascio dell'ultimo riferimento
diventa `bdwrite` (io.c:324-357). `VOP_FSYNC(devvp)` (flush.c:1247) scrive tutti i buffer sporchi del
dispositivo. Quindi la copia **in attesa** (prenotata dopo la scrittura del flush) arriva spesso su disco già
nello stesso intervallo, con contenuto provvisorio e non referenziata. Il conteggio con `bufwrite` mescola le
scritture del flush e queste scritture anticipate. Con una correzione giusta, «2 copie scritte per intervallo»
resta normale.

### 1.5 Perché fmepoch è fallito, e cosa avrebbe tenuto

**OSS**: il ritiro era giusto. Lo mostrano chain.c:1595 (buffer sporcato alla modifica sul posto) e
flush.c:1247 (scritto prima dell'intestazione). L'epoca si perdeva perché era timbrata alla prenotazione:
alla modifica successiva la catena è pulita, e una catena pulita viene liberata e riletta (chain.c:541-628).

Una catena **MODIFIED** invece non viene mai liberata (chain.c:423-435). Un timbro messo al passaggio
MODIFIED 0→1 sopravvive. Serve solo come controprova di D2: A2′ non ne ha bisogno.

---

## 2. Le domande

### D1 — Correttezza del rinvio: il blockref nel genitore

- **OSS**: il genitore riceve il blockref di un figlio della freemap solo in `hammer2_flush_core(figlio)`, nel
  ramo UPDATE (flush.c:827-950): `hammer2_chain_modify(parent)` a :881, poi `hammer2_base_insert` a :943-948.
  Prima c'è `hammer2_chain_setcheck` (:731), che calcola il CRC sul contenuto in quel momento. Il frontend non
  tocca mai la tabella del genitore per le foglie della freemap. Non le cancella, e `hammer2_chain_create` non
  modifica il genitore salvo `create_indirect`, raro per la freemap.
- **OSS**: dopo la scrittura il figlio è pulito. Una modifica successiva fa COW su un dio nuovo
  (chain.c:1590-1593). Il dio vecchio resta sporco con il contenuto di cui è stato calcolato il CRC, e
  `VOP_FSYNC(devvp)` lo scrive prima di `BIO_FLUSH` e dell'intestazione.
- **INF**: quindi, se un figlio non viene (ri)scritto, il genitore conserva la coppia (data_off, CRC) dell'ultima
  copia scritta: in questo flush o in uno precedente. In entrambi i casi è coerente con il disco. Un genitore
  non può assorbire il blockref della copia nuova senza passare dalla scrittura del figlio.
- Il rinvio in sé quindi è sicuro. Il problema di A1 è **quale** catena si rinvia (D2).

### D2 — A1 e le modifiche del flusher

**A1 è sbagliata in partenza**, per due motivi indipendenti.

- **OSS**: chain.c:1448 assegna `bref.mirror_tid = voldata.mirror_tid + 1` a **ogni** chiamata di
  `hammer2_chain_modify`, anche se MODIFIED era già acceso (`newmod = 0`). Il mirror_tid di una catena sporca
  dice quindi l'ultima modifica, non se la catena contiene stato anteriore al flush.
- **INF, il guaio grave**. Una foglia L viene modificata prima del flush, con l'allocazione di una catena C
  (tid M+1), e C entra in H_n al passo (1). Durante il passo (2), prima della visita di L, il frontend modifica
  di nuovo L sul posto, che prende M+2. A1 rinvia L, quindi H_n non contiene l'allocazione di C. Però
  `freemap_tid` = M+1, e il recupero (vfsops, ricerca `mirror_tid > freemap_tid`) non riscandisce C. Dopo un
  crash il blocco di C risulta libero e verrà riallocato: corruzione silenziosa.
- **OSS**: le modifiche di propagazione del flusher passano `mtid = 0` (flush.c:881), ma anche bulkfree passa
  0 (bulkfree.c:550, :951). Quindi `mtid == 0` non identifica il flusher. Il nodo modificato dal flusher dopo
  l'incremento anticipato avrebbe `mirror_tid > sync_tid`. Se il controllo stesse al momento della scrittura,
  il nodo verrebbe rinviato e le foglie appena scritte resterebbero orfane.
- **INF**: renderla giusta richiede di separare, per lo stesso blocco, stato anteriore e posteriore al flush.
  Era delete-duplicate. In alternativa un timbro di generazione al passaggio MODIFIED 0→1 (§1.5), controllato
  solo all'ingresso della visita: è corretto, ma non dà nulla in più di A2′.

### D3 — Recupero al montaggio

- **OSS**: la sequenza del flush del dispositivo in `hammer2_xop_inode_flush`, tutta sotto
  `hammer2_trans_init(spmp, ISFLUSH)` (flush.c:1176 → :1307):
  - (1) super-root fino alla radice del PFS (~1183-1197);
  - (2) fchain (1209-1226);
  - (3) vchain (1228-1235);
  - `VOP_FSYNC(devvp)`, `BIO_FLUSH`, intestazione.

  Le radici dei PFS montati non vengono ridiscese al passo (3) (`PFSBOUNDARY`, flush.c:435-463).
- **INF, l'invariante che il recupero presuppone**: ogni catena entrata in H_n ha la propria allocazione
  nella freemap di H_n, oppure ha `mirror_tid > H_n.freemap_tid`. Oggi regge così:
  - le catene scritte ai passi ≤ (1) hanno allocato prima che (2) cominciasse, quindi le loro foglie sono
    MODIFIED all'inizio di (2) e vengono scritte;
  - quelle del passo (3) allocano dopo l'incremento di flush.c:654, quindi hanno tid M+2;
  - le modifiche fatte dal frontend *durante* (2) (tid M+1) entrano solo in un'intestazione successiva,
    insieme alla foglia.
- **Con A1**: anticipare l'incremento e lasciare `freemap_tid = fchain.bref.mirror_tid` (flush.c:639) dà
  M+2, perché fchain è modificata dal flusher dopo l'incremento. Si dichiarerebbero coperte modifiche in
  attesa. Bisognerebbe scrivere `freemap_tid = sync_tid`. Valori più bassi sono compatibili con DragonFly:
  solo più recupero. Ma D2 rende la questione superflua.
- **Con A2′**: nessun cambiamento. Non tocca tid, `freemap_tid` né la sequenza. L'invariante regge per gli
  stessi motivi: A2′ rende solo più frequente uno stato che esiste già, la foglia rimodificata dopo l'ultima
  visita.
- **INF, caso limite preesistente**: una catena a livello di super-root modificata dal frontend durante (2) e
  scritta in (3) avrebbe tid M+1 e la foglia in attesa. `pfs_create` prende `spmp` in ISFLUSH
  (ioctl.c:281), mentre `pfs_delete` usa una transazione normale su `spmp` (ioctl.c:414). È raro, c'è anche
  oggi, e A2′ allarga la finestra di poco. **MIS** solo se si vuole chiuderlo.

### D4 — A2 basta ed è sicura?

- **Basta (INF)**: con una sola visita per livello, ogni blocco della freemap è scritto al più una volta per
  flush di fchain. Con un flush di fchain per intestazione (D6) la distanza massima è 5 (§1.1).
- **Così com'è non è sicura**:
  - **OSS**: l'ONFLUSH che il flusher mette sul nonno (§1.2) resterebbe acceso. Effetto ordinario: ogni sync
    che scrive una foglia lascia fchain sporca, e al sync dopo c'è un flush di fchain a vuoto più un'intestazione;
  - **OSS**: effetto allo smontaggio. vfsops.c:1237-1257 fa un solo flush di fchain e uno di vchain, poi
    controlla `(vchain.flags | fchain.flags) & FLUSH_MASK` e fa `KKASSERT(0)`. Se quel flush scrive anche una
    sola foglia, panic.
- **A2′ (§3)**: dopo l'unica passata che scrive, spegnere ONFLUSH e riaccenderlo solo se un figlio ha ancora
  `FLUSH_MASK` (hammer2.h:286-289). È una seconda `RB_SCAN` che non scrive e non rilascia lo spinlock.
- **ONFLUSH perso? (INF)** No. Una modifica del frontend dopo la passata di controllo chiama `setflush`, che
  risale finché trova ONFLUSH spento (chain.c:114-127). Se si ferma su un nodo già acceso, ci pensa la passata
  di controllo del livello sopra, che avviene dopo. `setflush` prende lo spinlock del genitore in modo
  condiviso. La passata di controllo lo tiene esclusivo, quindi sono serializzate.
- **Nodo scritto con il blockref di un figlio non ancora scritto? (INF)** No, per D1: il blockref entra nel
  genitore solo dopo `setcheck` del figlio, e il dio del figlio è scritto prima dell'intestazione. Il caso
  inverso (figlio scritto, genitore non aggiornato) lascia una copia non referenziata, innocua.
- **«Indirect block maintenance» (OSS)**: `hammer2_chain_indirect_maintenance` è chiamata solo per
  `HAMMER2_BREF_TYPE_INDIRECT` (flush.c:864-866). I nodi della freemap sono `FREEMAP_NODE`. La topologia della
  freemap cambia solo nel frontend (`hammer2_chain_create` → `create_indirect`, freemap.c:267-270), e
  raramente. Per la freemap la seconda scansione serve solo a inseguire le corse con il frontend, cioè
  proprio ciò che va tolto.

### D5 — bulkfree e `hammer2_freemap_adjust`

- **OSS**: `h2_bulkfree_sync` blocca fchain, poi il nodo, poi la foglia, e li tiene per tutto il suo
  intervallo (bulkfree.c:866-868, :889-903). Modifica con `mtid = 0` (:550, :951) e gira senza transazione su
  un'istantanea (ioctl.c:758-768), quindi in parallelo ai flush. Per A2′ è un attore come il frontend: ciò che
  modifica prima della visita viene scritto, ciò che modifica dopo resta in attesa.
- **OSS**: l'ioctl esegue un `hammer2_vfs_sync_pmp` di tutti i montaggi del dispositivo **prima** di ogni
  bulkfree (ioctl.c:723-738, «guarantee at least one sync inbetween bulkfrees»). Le foglie lasciate in attesa
  dal bulkfree precedente vengono scritte lì: la garanzia resta.
- **OSS**: `hammer2_freemap_adjust` serve al recupero al montaggio, prima del frontend, e al dedup
  (chain.c:1384). È lo stesso percorso di modifica, senza differenze per A2′.
- Per A1 invece bulkfree è un ostacolo in più (D2).

### D6 — Il ruolo di 44039cf01

- **OSS**: tutta la parte di dispositivo è serializzata da `hammer2_trans_init(hmp->spmp, ISFLUSH)`
  (flush.c:1176-1307), non solo per PFS. Fsync concorrenti non possono sovrapporre due flush di fchain. «Un
  flush di fchain per intestazione» è quindi strutturale, salvo un caso: con `flush_error` o `fsync_error`
  l'intestazione salta (flush.c:1261) ma fchain è già stata scritta. Ogni errore così vale +1 copia. Oggi il
  margine è zero; con A2′ ne tollera 2.
- **OSS**: in DragonFly `hammer2_vop_fsync` non arriva alla radice del volume (dfly vnops.c:248-257,
  «The inode remains on the sideq so the filesystem syncer can synchronize it»). Lì le intestazioni le scrive
  solo il syncer.
- **INF**: il meccanismo dipende da quanta attività del frontend si sovrappone al flush di fchain, non dalla
  frequenza delle intestazioni. 44039cf01 moltiplica i flush di fchain, quindi gli eventi per ora, non le
  scritture per flush.
- **MIS: sì, vale la pena.** Misura P1 (§4) con 44039cf01 tolta. Serve ad attribuire il difetto a monte con
  numeri tuoi. Previsione: scritture multiple per flush di fchain ancora presenti quando il flush si
  sovrappone ad allocazioni.

### D7 — Prove

- **Le previsioni del §7 vanno sostituite.** Una correzione giusta le smentirebbe:
  - «prenotazioni per intestazione ≤ 1»: con A2′ ne sono legittime 2 in un intervallo, una prima della visita
    e una dopo, se l'intervallo precedente non ne aveva;
  - «max su 4 consecutive ≤ 4»: può legittimamente fare 5;
  - «copie scritte per intervallo»: vale 2 per le scritture anticipate (§1.4).

  Metriche giuste in §4: P1 strutturale, P2 che è l'invariante stesso.
- **Prova diretta dell'invariante: sì**, ed è il complemento giusto di `fsck_hammer2 -f`:
  - `fsck_hammer2 -f` su tutte le zone verifica i CRC della freemap di ogni zona. È necessario (ha visto il
    422) ma non verifica che la freemap di una zona sia coerente con la topologia della stessa zona;
  - per questo: su cloni ZFS dello zvol, per ogni zona z, invalidare gli slot delle altre tre (azzerare i
    primi 64 KiB a 0/2/4/6 GiB), poi `fsck_hammer2 -f`, montaggio, `hammer2 bulkfree` e controllo in console
    di `ERR(00)->allocated 0` e di nessun «00->11 critical freemap transition» (bulkfree.c:631, :1068-1071).
    Sono il rilevatore canonico di «allocato nella topologia ma libero nella freemap»;
  - va fatto su cloni: lo dice anche a71db85d9a («must invalidate newer volumes if an older volume backup is
    mounted RW»).
- **Nel ciclo, a ogni giro**: dopo il montaggio, `grep` della console per «00->11 critical» e `ERR(00)`. Il
  carico esegue già bulkfree ogni 5 s, quindi costa zero.
- 500 giri da capo: d'accordo.

### D8 — Verdetto

- **A2′.** Una passata che scrive più una che ricalcola ONFLUSH, solo per `FREEMAP` e `FREEMAP_NODE`. È
  locale, senza nuovi lock né tid, con formato invariato e scrive meno di oggi.
- **A1 no** (D2).
- **Ripiego: un lock della freemap** (sx per dispositivo), condiviso per `hammer2_freemap_alloc`,
  `hammer2_freemap_adjust` e `h2_bulkfree_sync`, esclusivo per tutto il flush di fchain. Rende il flush di
  fchain un'istantanea. Costo: le allocazioni si fermano per la durata del flush di fchain (breve: niente I/O
  sincrono). Lo terrei solo se P1 mostrasse scritture multiple residue con A2′.
- **Non sbloccare fchain** in `hammer2_flush_recurse` è la stessa idea, peggio realizzata: tocca il percorso
  generico di sblocco e riblocco (flush.c:558-563, :1002-1007, :1066-1069) per tutti i tipi.
- **«Non è un difetto»: no**, per il §0.1. È un'invariante del formato (disk.h:208-215), voluta
  esplicitamente, rotta dal 2014.

---

## 3. A2′ — schizzo (non compilato)

`hammer2_flush.c`: prototipo statico in testa al file, accanto a quello di `hammer2_flush_recurse`.

```c
static int hammer2_flush_pending(hammer2_chain_t *, void *);
```

In `hammer2_flush_core`, al posto delle righe 508-516:

```c
		hammer2_spin_ex(&chain->core.spin);
		RB_SCAN(hammer2_chain_tree, &chain->core.rbtree, NULL,
		    hammer2_flush_recurse, info);
		if (chain->bref.type == HAMMER2_BREF_TYPE_FREEMAP ||
		    chain->bref.type == HAMMER2_BREF_TYPE_FREEMAP_NODE) {
			/*
			 * Freemap blocks rotate through HAMMER2_NFREEMAPS
			 * reserved copies, one per copy-on-write (see
			 * hammer2_freemap_reserve()).  The freemaps of all four
			 * volume headers stay intact only if each block is
			 * written at most once per fchain flush, so do not
			 * rescan: a child modified again after its write stays
			 * MODIFIED for the next flush.
			 *
			 * Recompute ONFLUSH from the children instead.  Our own
			 * blockref updates set it spuriously: the
			 * hammer2_chain_modify() of a child's parent calls
			 * hammer2_chain_setflush() on the grandparent.
			 */
			atomic_clear_int(&chain->flags, HAMMER2_CHAIN_ONFLUSH);
			RB_SCAN(hammer2_chain_tree, &chain->core.rbtree, NULL,
			    hammer2_flush_pending, chain);
		} else if (chain->flags & HAMMER2_CHAIN_ONFLUSH) {
			atomic_clear_int(&chain->flags, HAMMER2_CHAIN_ONFLUSH);
			RB_SCAN(hammer2_chain_tree, &chain->core.rbtree, NULL,
			    hammer2_flush_recurse, info);
		}
		hammer2_spin_unex(&chain->core.spin);
```

Funzione nuova:

```c
/*
 * RB_SCAN callback for freemap parents.  Called with parent->core.spin
 * held, never releases it.  Re-flag the parent ONFLUSH if a child still
 * needs flushing, and stop at the first one.
 */
static int
hammer2_flush_pending(hammer2_chain_t *child, void *data)
{
	hammer2_chain_t *parent = data;

	if (child->flags & HAMMER2_CHAIN_FLUSH_MASK) {
		atomic_set_int(&parent->flags, HAMMER2_CHAIN_ONFLUSH);
		return (-1);
	}
	return (0);
}
```

Note:
- Un ritorno negativo ferma la scansione (hammer2_rb.h:115-123).
- La passata di controllo non rilascia lo spinlock, quindi non è esposta al problema del §5.
- Il percorso degli errori (:524-525) resta dopo e prevale.
- Non cambia nulla per inode, indiretti e vchain.
- **Irrobustimento facoltativo** (da valutare): contatore in `hmp` dei flush di fchain non seguiti da
  un'intestazione. Arrivato a 2, saltare il flush di fchain (resta sporca) e scriverlo in console. Copre il
  caso degli errori ripetuti (D6), che oggi nessuno limita.

---

## 4. Previsioni da fissare prima di misurare

**Registrazione** (DTrace, un evento per riga; identità del blocco = `devvp, bref.type, bref.key,
bref.keybits`, **non** il puntatore della catena, che cambia):

| Evento | Sonda | Filtro e dati |
|---|---|---|
| `R` prenotazione | `fbt::hammer2_freemap_alloc:entry/return` | tipo 5 o 6; `data_off` nuovo al ritorno |
| `W` scrittura del flush | `fbt::hammer2_chain_setcheck:entry` | tipo 5 o 6 (in flush.c:731 è il punto esatto della scrittura); verificare prima che la sonda esista: `dtrace -l -n fbt::hammer2_chain_setcheck:entry` |
| `F` inizio flush di fchain | `fbt::hammer2_flush:entry` | `arg0 == &hmp->fchain` |
| `H` intestazione | `fbt::bufwrite:entry` | il tuo filtro, più `b_vp == devvp` |

Tutti i blocchi della freemap, non solo la foglia 0. Le zone riservate sono all'inizio di **ogni GiB**
(`H2FMZONEBASE` usa `HAMMER2_FREEMAP_LEVEL1_MASK`, disk.h:345), quindi il filtro `b_lblkno < 8192` vede solo
il primo GiB.

**Analisi** (Python, rigiocando gli eventi):
- per blocco: contatore `r` a ogni R; a ogni W, `w = r`;
- a ogni H: per ogni blocco noto, accodare l'ultimo `w` in una coda di 4;
- a ogni R: `d = r − coda[0]` (solo a coda piena).

| | Metrica | Kernel #8 | A2′ |
|---|---|---|---|
| **P1** | W dello stesso blocco fra due F consecutivi | > 1 in una frazione misurabile (4.6: misurato su #9, ma il percorso è lo stesso) | **≤ 1 nel 100 %** |
| **P2** | massimo di `d` su tutti i blocchi (≥ 8 = violazione certa) | arriva a 8 | **≤ 5** |
| **P3** | R per intervallo; copie scritte per intervallo | | 0, 1 o 2; fino a 2 — **non** sono criteri |
| **P4** | smontaggio | | nessun «chains left over after final sync»; a riposo, al più un'intestazione in più dopo l'ultima attività |
| **P5** | WITNESS / pjdfstest / fsx, stress2 | | 0 LOR (nessun lock nuovo) / 230/230 / puliti |
| **P6** | ciclo dei crash, 500 giri da capo | | `fsck -f` su 4 zone pulito; `ERR(00)` = 0 e nessun «00->11» dopo ogni montaggio; ogni N giri la prova delle zone di riserva su cloni (D7) |

---

## 5. Fuori dalle domande, nello stesso codice: `RB_SCAN` nel port

- **OSS**: `hammer2_rb.h:114` e `:120` calcolano `info.node = RB_NEXT(best)` **prima** della callback.
  `info` non è registrata da nessuna parte. `hammer2_chain_tree` usa `RB_HEAD` e `RB_REMOVE` di FreeBSD
  (hammer2.h:115; chain.c:566, :3124, :3182), che non sanno nulla delle scansioni. In DragonFly invece
  `RB_HEAD` ha `rbh_inprog` e `RB_REMOVE` fa avanzare le scansioni in corso (dfly tree.h:311, :588-593).
- **OSS**: la callback del flush, `hammer2_flush_recurse`, rilascia lo spinlock e il lock del genitore
  (flush.c:1003, :1006). Nel frattempo:
  - `hammer2_chain_lastdrop` può togliere un fratello pulito e senza figli e liberarlo (chain.c:541-571,
    :628);
  - `_hammer2_chain_delete_helper` può toglierlo dall'albero (chain.c:3124, :3182; `rm -rf` del rumore).
- **INF**: se il fratello tolto è proprio `info.node`, la scansione riprende da memoria liberata (use-after-free)
  o da un nodo fuori dall'albero (figli saltati o rivisitati). Con INVARIANTS la memoria liberata viene
  sporcata, quindi un caso frequente avrebbe già dato panic: è raro, non assente.
- **MIS**: in DTrace, durante `hammer2_flush_recurse` (entry → return) annotare il genitore in scansione.
  Contare le `RB_REMOVE` di fratelli di quel genitore, sonde su `hammer2_chain_lastdrop` e
  `_hammer2_chain_delete_helper` con `chain->parent` uguale. È un limite superiore dell'esposizione.
- **Correzione (direzione)**: portare la semantica di DragonFly. La scansione si registra nel `core` del
  genitore; le tre `RB_REMOVE` (tutte già sotto `parent->core.spin`) fanno avanzare chi punta al nodo tolto.
  Sono ~30 righe. Vale una segnalazione a kusumi.

---

## 6. Riferimenti

- DragonFly: a3fd5153b4 (9/12/2013, 15 copie), ba8a9be007 (10/12/2013), 504565062f (29/3/2014, xid),
  da6f36f44b (30/7/2014, via delete-duplicate), a71db85d9a (4/8/2014, 8 copie e iteratore),
  2925b96d0a (6/5/2026, solo errori; non tocca la rotazione).
- Vendor v1.2.13:
  - `hammer2_flush.c`: 421, 499, 508-516, 576-581, 599-602, 639, 654, 731, 827-950, 1002-1007, 1176,
    1209-1307;
  - `hammer2_chain.c`: 110-128, 423-435, 541-628, 1261-1305, 1448, 1590-1607, 3124, 3182;
  - `hammer2_io.c`: 324-357;
  - `hammer2_freemap.c`: 86-99, 196-203, 230-232;
  - `hammer2_bulkfree.c`: 550, 631, 866-968, 1068-1071;
  - `hammer2_ioctl.c`: 281, 414, 723-768;
  - `hammer2_vfsops.c`: 1237-1257;
  - `hammer2_rb.h`: 80-126;
  - `hammer2.h`: 286-289.
