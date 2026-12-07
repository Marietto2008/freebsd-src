# HAMMER2 come filesystem radice di FreeBSD 16

3 dicembre 2026

> **Aggiornamento del 6 dicembre 2026.** Tre limiti elencati sotto non valgono più. L'avvio BIOS funziona: nuovo primo stadio gpthammer2boot (derivato da gptzfsboot) e lettore HAMMER2 in libsa32 per il loader BIOS (commit 4c0c3d1dd, 6b017cb60, 0b1fc1e46). Una radice HAMMER2 dentro GELI (`geli init -g`) si avvia con UEFI e con BIOS, senza modifiche al codice per GELI: il loader chiede la passphrase una volta e passa la chiave al kernel. È girata su hardware vero: un disco fisico con partizione EFI, partizione freebsd-boot e partizione GELI ha avviato un PC con il suo firmware, una volta in modo UEFI e una in modo legacy (CSM). Provata anche la radice su gmirror (due dischi): si avvia, funziona degradata con un disco mancante e poi si risincronizza; dà ridondanza, non autoriparazione. Le righe cambiate sono segnate «(aggiornato il 6 dicembre)»; il resto è il testo del 3 dicembre.

> **Aggiornamento del 7 dicembre 2026.** Bulkfree ora parte da solo: ogni volume montato in scrittura ha un thread del kernel che libera lo spazio dei blocchi vecchi quando lo spazio libero scende sotto il 20%, e una scrittura che trova il volume sotto la riserva lo aspetta invece di fallire con ENOSPC (una prova con fsx segnalata da uno sviluppatore FreeBSD si fermava così). Un difetto vero faceva consumare alle scritture sequenziali piccole molte volte la dimensione del file prima di bulkfree (11 volte con scritture da 4 KB, 5 volte con tar -x): corretto. Corretti anche: S_ISGID lasciato sui file creati da chi non è nel gruppo (lo stesso problema di DragonFly cb7c9133 e di FreeBSD-SA-26:94.tmpfs), ctime non aggiornato dalla scrittura, un panic montando la copia di un volume già montato, e due correzioni prese da DragonFly. Il limite dei boot environment su BIOS e il loader che chiedeva la passphrase GELI di ogni disco sono stati tolti il 6 dicembre. Dettagli (in inglese): hammer2-project/rapporti/fixes-20261207-en.md e GELI-BIOS-mirror-20261206-en.md. Le righe cambiate sono segnate «(aggiornato il 7 dicembre)».

FreeBSD 16-CURRENT ora si avvia da una partizione EFI più un solo volume HAMMER2, con snapshot e boot environment, senza una riga di codice ZFS. Il lavoro è durato dal 21/11 al 03/12/2026: sei fasi a gate, tutte superate, più soak e interoperabilità con DragonFly.

## Perché l'abbiamo fatto

HyperBSD vuole una radice con snapshot e boot environment, ma senza codice derivato da OpenSolaris (licenza CDDL): il sistema deve compilare e avviarsi con ZFS disattivato.

- **Il vuoto in FreeBSD.** Le radici possibili sono UFS e ZFS. ZFS è escluso dal requisito di licenza. UFS ha snapshot pensati per dump e fsck in background, non per tornare a una versione precedente del sistema; non ha checksum dei dati né compressione.
- **Perché HAMMER2.** È il filesystem di DragonFly BSD: licenza BSD, copy-on-write, snapshot istantanei, più PFS (sottovolumi) su un volume, compressione LZ4/zlib, checksum su ogni blocco.
- **Il punto di partenza.** Esisteva un port per FreeBSD (kusumi/freebsd_hammer2 v1.2.13), ma come modulo per FreeBSD 14, non avviabile come radice e mai provato sotto carico pesante.
- **L'obiettivo della brief (21/11).** HAMMER2 «di prima classe» nell'albero di FreeBSD: kernel, mountroot, GEOM, loader, userland e boot environment, non un modulo appoggiato sopra. Scorciatoie vietate esplicitamente (opzioni di montaggio passate come stringa, /boot su un altro filesystem, cron al posto di periodic).
- **Il seguito per HyperBSD.** Un PFS per jail, con snapshot e ritorno indietro jail per jail.

## Come l'abbiamo fatto

Sei fasi in fila, ciascuna chiusa da un gate: un elenco di prove con esito previsto per iscritto prima di farle, un rapporto, e la decisione dell'utente. Senza il gate superato non si passava alla fase dopo.

**Le regole di lavoro**

- **Modello vendor.** Il port di kusumi è importato intatto su un ramo proprio; ogni integrazione e ogni correzione è un commit separato, con scritto chi ha trovato il difetto. In tutto 65 commit sopra FreeBSD main 5ddfe1e, 132 file toccati (la gran parte delle righe è l'import del vendor).
- **Formato su disco congelato.** Nessuna modifica al formato: un volume deve restare leggibile e scrivibile da DragonFly.
- **Niente CDDL.** Nemmeno il lz4.c di libsa, che viene da OpenSolaris: il loader usa un decompressore proprio.
- **Banco isolato.** Tutto in VM bhyve (bhyveload o UEFI) su immagini disco; mai il disco dell'host. Kernel di prova con INVARIANTS e WITNESS sempre attivi.

**Le fasi**

1. **P0, linea di base (21–29/11).** Il port compilato dentro il kernel di FreeBSD 16 e messo sotto le prove più dure prima di toccare la radice. Qui è emersa la maggior parte dei difetti (vedi sotto).
2. **P1, la radice (29–30/11).** Montaggio della radice con la sintassi volume@PFS, mountroot che aspetta tutti i dispositivi del volume, mount_hammer2 e pagina di manuale.
3. **P2, GEOM (30/11).** Un'etichetta /dev/hammer2id/\<fsid\> per trovare il volume senza dipendere dal nome del disco.
4. **P3, userland (30/11).** fsck_hammer2 col contratto di fsck(8) all'avvio, hammer2 in /rescue, pulizia periodica in periodic(8).
5. **P4, il loader (30/11–01/12).** Un lettore HAMMER2 scritto da capo in libsa (loader.efi e userboot), che verifica i checksum e rifiuta un kernel corrotto.
6. **P5, boot environment (01/12).** Lo strumento hammer2be: ogni BE è uno snapshot di PFS; scelta dal menu del loader e avvio «una tantum» su un BE nuovo.
7. **P6, immagini (01/12).** makefs -t hammer2 e mkimg: un disco UEFI avviabile costruito senza montare nulla, come per UFS e ZFS.

Dopo le fasi, la validazione finale (02–03/12): soak di tre buildworld sulla radice HAMMER2, interoperabilità con DragonFly, build di pacchetti (in corso).

## Come l'abbiamo verificato

Ogni prova obbligatoria è passata sul kernel finale o su quello della sua fase; nessuna è stata ammorbidita per farla passare.

| Prova | Cosa dimostra | Esito |
| --- | --- | --- |
| pjdfstest | Semantica POSIX (permessi, rename, link, tempi) | 230/230, ripetuto a ogni kernel nuovo |
| fsx, 24 ore | Coerenza dei dati con letture, scritture, truncate, mmap casuali | 403 milioni di operazioni, 0 errori |
| stress2, 24 ore | Scenari di filesystem concorrenti di FreeBSD | rc 0, nessun panic |
| Ciclo dei crash, 500 giri | Dopo un reset brutale nessun dato confermato da fsync va perso | 500/500, 720.848 marcatori verificati, 0 persi |
| Ciclo dei crash sulla radice | Lo stesso, con HAMMER2 come radice | 500/500, 1.023.618 marcatori, 600 montaggi della radice |
| 100 riavvii | La radice si monta sempre, senza attese | 100/100, ssh pronto in 22,9 s in media |
| KASAN e KMSAN | Accessi fuori limite e memoria non inizializzata nel kernel | 1 errore trovato e corretto, poi pulito |
| WITNESS | Ordine dei lock (rischio di deadlock) | 0 inversioni dopo le correzioni |
| Lettore del loader | Il loader legge come il kernel | 61.420 voci in 20 combinazioni di compressione e checksum, identiche |
| Fuzzing del loader | Immagini corrotte non bloccano né ingannano il loader | oltre 12 milioni di esecuzioni; 2 difetti trovati e corretti, poi 0 |
| Crash durante il cambio di BE | La scelta del BE resta coerente | 20/20 dopo la correzione |
| makefs -t hammer2 | L'immagine costruita fuori dal kernel è corretta | 12.079 voci, manifesto identico letto dal kernel |
| Soak | Tre buildworld+buildkernel -j8 sulla radice, bulkfree ogni 15 minuti | rc 0, 27 bulkfree puliti, 0 LOR, fsck pulito |
| Interop DragonFly 6.4.2 | Volumi scritti da un sistema e letti e scritti dall'altro, nei due sensi | fsck pulito su entrambi, manifesti identici (fino a 125.119 voci) |

Le previsioni di ogni prova sono state scritte prima di lanciarla, così un esito diverso dall'atteso è visibile e non si può riscrivere dopo.

## Difetti trovati e corretti

Le prove hanno trovato una trentina di difetti nel codice di partenza; sette potevano perdere o corrompere dati senza alcun messaggio. Tutti sono corretti in commit separati e coperti dalla prova che li ha scoperti. Almeno cinque valgono anche per DragonFly master (verificato leggendo il codice); il rapporto per i suoi sviluppatori è pronto ma non ancora inviato.

| Difetto | Effetto per chi lo usa | Trovato da |
| --- | --- | --- |
| fsync non durevole | Dati confermati da fsync persi dopo un crash | Ciclo dei crash |
| Freemap: un blocco scritto più volte per flush | Volume corrotto dopo un crash | Ciclo dei crash, giro 422 |
| bulkfree riusava blocchi ancora referenziati | Volume corrotto dopo un crash | Ciclo dei crash, giro 2047 |
| Buffer sporchi scritti dopo l'intestazione | Volume corrotto dopo un crash | Ciclo dei crash, giri 3012 e 4047 |
| Checksum «none» insieme a dedup | Letture di dati vecchi o a zero, in silenzio | Confronto tra lettore del loader e kernel |
| SEEK_DATA ignorava i dati ancora in memoria | cp di un file sparso appena scritto produceva una copia di zeri, senza errori | Prove di userland (P3) |
| truncate non azzerava la coda del blocco | Dopo un truncate e un'estensione ricomparivano dati vecchi | fsx |
| Stalli del bufdaemon e risvegli persi | Sistema bloccato sotto carico di scrittura | WITNESS, riproduttore dello stallo |
| Lock non rilasciato, asserzione errata nel rename | Panic (il secondo durante il soak, in buildworld) | fsx e stress2; soak |
| Ordine dei lock incoerente | Rischio di deadlock | WITNESS |
| bulkfree su un volume fermo | Lo spazio non veniva mai liberato | Prove di userland (P3) |
| Lettura oltre la stringa a ogni mount | Accesso fuori limite nel kernel | KASAN |
| Decoder LZ4 e due altri comportamenti indefiniti | Accessi non validi su dati particolari | Fuzzing, UBSan |
| renameat2 con AT_RENAME_EXCHANGE trattato come un rename normale | Il file di destinazione andava perso | Revisione dell'interfaccia del kernel (V1) |
| readdir con un buffer troppo piccolo per una voce | Panic, provocabile da qualunque utente, sui kernel con INVARIANTS | Revisione dell'interfaccia del kernel (V1) |
| vget su un vnode che nessuno teneva in vita | Panic sotto carico (uso dopo free senza INVARIANTS) | Snapshot sotto carico (V4) |
| Blocchi parziali scritti a ogni scrittura piccola (aggiunto il 7 dicembre) | Spazio prima di bulkfree fino a 11 volte la dimensione del file, ENOSPC sui volumi piccoli | Misura dello spazio con dd e tar |
| S_ISGID lasciato a chi non è nel gruppo (aggiunto il 7 dicembre) | Un utente poteva creare un file set-group-ID per un gruppo di cui non fa parte | DragonFly cb7c9133 |
| Montaggio della copia di un volume montato (aggiunto il 7 dicembre) | Panic | Immagini di disco clonate |
| ctime non aggiornato dalla scrittura (aggiunto il 7 dicembre) | Tempo di modifica vecchio in stat | Lettura del codice |
| Scelta del BE salvata con rename su FAT | Dopo un crash la scelta spariva e il sistema partiva in utente singolo | Crash durante il cambio di BE |

L'ultima riga era un difetto del nostro progetto iniziale, non del vendor: ora il file viene riscritto sul posto.

## Punti di forza

Il risultato è una radice completa, tutta a licenza BSD, con una robustezza misurata e non dichiarata.

- **Licenza.** Tutto BSD: FreeBSD compila e si avvia da HAMMER2 con ZFS disattivato, come chiede HyperBSD.
- **Integrazione vera.** Radice, etichetta GEOM, loader, fsck all'avvio, /rescue, periodic, boot environment, makefs: HAMMER2 si comporta come UFS e ZFS in ogni punto del ciclo di vita del sistema, senza nessuna delle scorciatoie vietate.
- **Robustezza provata.** Oltre mille reset brutali senza un solo dato confermato perso, 24 ore di fsx e 24 di stress2, tre buildworld di soak, KASAN, KMSAN, WITNESS e fuzzing.
- **Boot environment economici.** Un BE è uno snapshot di PFS: istantaneo, occupa spazio solo per i blocchi che poi cambiano.
- **Loader che si difende.** Il lettore del loader verifica i checksum: un kernel con un bit cambiato non parte.
- **Dati non prigionieri.** Il formato su disco è quello di DragonFly, verificato nei due sensi: un volume FreeBSD si legge e si scrive da DragonFly e viceversa.
- **Tracciabilità.** Ogni modifica è un commit separato con la prova che l'ha motivata; ogni fase ha un rapporto con le previsioni scritte prima.

## Punti deboli e limiti

Il limite più grande è l'età: è codice di tredici giorni, provato quasi solo in macchine virtuali (su hardware vero dal 6 dicembre, solo l'avvio) e mai usato in produzione.

- **Poco hardware vero** (aggiornato il 7 dicembre). Quasi tutto è girato in bhyve. Su hardware vero: l'avvio (un PC, un disco, UEFI e BIOS) e, su quel disco, la cifratura sul posto di una radice HAMMER2 già installata.
- **Solo amd64** (aggiornato il 7 dicembre). arm64 è stato escluso per scelta. L'avvio UEFI e quello BIOS funzionano, anche con la radice dentro GELI, e hammer2be activate funziona anche su un disco solo BIOS (la scelta sta nell'ultimo settore della partizione freebsd-boot).
- **Un solo disco, nessuna autoriparazione.** I checksum scoprono un blocco corrotto ma non possono ripararlo da una copia; mirror e RAID sono possibili solo con GEOM sotto il filesystem (aggiornato il 6 dicembre: radice su gmirror provata, compresi l'avvio degradato e la risincronizzazione).
- **Lo spazio si libera in differita** (aggiornato il 7 dicembre). Cancellare o riscrivere un file non restituisce subito lo spazio: serve bulkfree, due passate. Ora parte da solo sotto il 20% di spazio libero, e una scrittura sotto la riserva lo aspetta; fino ad allora df conta anche i blocchi vecchi.
- **Prestazioni deboli in due casi** (aggiornato il 7 dicembre). I programmi che fanno fsync dopo ogni scrittura vanno 14 volte più piano che su UFS, e le letture casuali piccole leggono un blocco da 64 KB per 4 KB (vedi «Prestazioni rispetto a UFS e ZFS» qui sotto).
- **Un fork da mantenere.** Le correzioni non sono ancora state proposte a monte (FreeBSD, kusumi, DragonFly). Finché restano qui, ogni aggiornamento del port o di FreeBSD main va riportato a mano.
- **Pochi occhi.** HAMMER2 ha una comunità piccola: pochi utenti, pochi revisori, poca esperienza raccolta su FreeBSD.
- **Verifiche aperte** (aggiornato il 7 dicembre). V1, V4 e V8 della brief e la build di pacchetti sulla radice sono state chiuse il 3 dicembre e hanno trovato altri tre difetti, ora corretti. V3 richiede un firmware vero: ora c'è un disco di prova, ma V3 resta da fare.

## Vantaggi e svantaggi rispetto a UFS e ZFS

HAMMER2 offre quasi tutto ciò che serve dei boot environment di ZFS con una licenza BSD, ma senza autoriparazione, send/receive e anni di uso in produzione.

| Caratteristica | UFS | ZFS | HAMMER2 (questo progetto) |
| --- | --- | --- | --- |
| Licenza | BSD | CDDL | BSD |
| Avvio con ZFS disattivato | Sì | No | Sì |
| Boot environment | No | Sì (bectl) | Sì (hammer2be, nuovo) |
| Snapshot | Per dump e fsck in background | Sì | Sì, anche per PFS |
| Checksum dei dati | No (solo metadati) | Sì, con riparazione dalle copie | Sì, rileva ma non ripara |
| Compressione | No | Sì | Sì (LZ4, zlib) |
| Ridondanza | Con GEOM sotto | Integrata (mirror, RAIDZ) | Con GEOM sotto (gmirror provato) |
| Invio di snapshot ad altre macchine | No | Sì (send/receive) | No |
| Spazio dopo una cancellazione | Libero subito | Libero subito | Dopo bulkfree |
| Anni di uso su FreeBSD | Decenni | Oltre quindici | Tredici giorni (anni su DragonFly) |
| Volumi leggibili da DragonFly | No | No | Sì, in lettura e scrittura |

In sintesi: rispetto a UFS si guadagnano snapshot, boot environment, checksum e compressione; rispetto a ZFS si guadagna la licenza e si perdono autoriparazione, replica e maturità.

## Prestazioni rispetto a UFS e ZFS

Misurate il 3 dicembre in una VM (4 CPU, 4 GB di RAM) su un SSD SATA (Crucial BX500), con un kernel senza debug, tre dischi virtuali identici da 40 GB aperti senza la cache dell'host, impostazioni predefinite per ogni filesystem e tre giri con l'ordine ruotato. I valori sono mediane.

| Prova | HAMMER2 | UFS | ZFS |
| --- | --- | --- | --- |
| Scrittura sequenziale, 6 GB (MiB/s) | 148 | 77 | 89 |
| Lettura sequenziale, cache fredda (MiB/s) | 439 | 284 | 253 |
| Letture casuali da 4 KB, 4 processi (IOPS) | 2.586 | 15.647 | 2.357 |
| Scritture da 4 KB con fsync dopo ognuna (IOPS) | 222 | 3.130 | 545 |
| Riscritture casuali da 64 KB (MiB/s) | 105 | 93 | 34 |
| Creazione di 100.000 file piccoli (file/s) | 10.353 | 1.317 | 41.983 |
| Lettura di 100.000 file piccoli, cache fredda (file/s) | 32.739 | 3.258 | 2.877 |
| Cancellazione di 100.000 file piccoli (file/s) | 20.353 | 177.840 | 72.959 |
| Estrazione dell'albero dei ports, 248.599 voci (s) | 36,7 | 187,6 | 28,1 |
| Rilettura di tutto l'albero dei ports, cache fredda (s) | 22,1 | 94,7 | 85,0 |
| Spazio occupato dall'albero dei ports (MiB) | 708 | 1.986 | 340 |
| Creazione di uno snapshot (s) | 0,01 | 0,1 | 0,01 |

**Dove vince HAMMER2.** I/O sequenziale, da 1,6 a 1,9 volte gli altri due, e alberi di file piccoli: mette i blocchi dei file piccoli uno accanto all'altro, così una lettura da 64 KB porta dentro molti file. Leggere, cercare e rileggere un albero di sorgenti è da 4 a 10 volte più veloce che su UFS e ZFS.

**Dove perde.** I programmi che fanno fsync dopo ogni scrittura: ogni fsync riscrive la catena di blocchi fino all'intestazione del volume, quindi è 14 volte più lento di UFS e 2,5 volte più lento di ZFS. Oggi è il peggiore dei tre per i database. Perde anche sulle letture casuali piccole, dove legge un blocco da 64 KB per 4 KB, e sulle cancellazioni.

**Spazio** (aggiornato il 7 dicembre). Su HAMMER2 df conta anche i blocchi morti lasciati dal copy-on-write finché bulkfree non è passato due volte: l'albero dei ports mostrava 1.489 MiB in df e 708 MiB dopo averli liberati. Una parte di quella differenza veniva probabilmente dal difetto dei blocchi parziali corretto il 7 dicembre (con tar -x di /usr/lib lo spazio prima di bulkfree è sceso da 4,9 a 1,15 volte i dati); l'albero dei ports non è stato rimisurato. vfs.hammer2.bulkfree_tps ora vale 100000 per default, così una passata di bulkfree su un milione di file dura circa 10 secondi invece di 215.

**Limiti.** Una sola macchina, un SSD SATA senza DRAM raggiunto attraverso file immagine in una VM, solo impostazioni predefinite: su NVMe o su dischi rotanti i rapporti possono cambiare. Rapporto completo: hammer2-project/rapporti/PRESTAZIONI-rapporto-20261203.md (traduzione inglese: PERFORMANCE-report-20261203-en.md).

## Cosa resta da fare

Prima di proporre HAMMER2 come radice di HyperBSD manca soprattutto l'invio delle correzioni a monte (aggiornato il 7 dicembre).

- [ ] Proporre le correzioni a monte: kusumi/freebsd_hammer2, DragonFly, FreeBSD (serve l'approvazione).
- [ ] Rendere fsync meno costoso: oggi riscrive ogni volta la catena fino all'intestazione del volume.
- [ ] Verifica V3 della brief sul firmware vero.
- [ ] Capire un ENOSPC visto in una cartella dopo una pulizia in modalità di emergenza (sparito dopo un riavvio).
- [ ] Per HyperBSD: un PFS per jail, con snapshot e ritorno indietro per jail.
- [x] Build di pacchetti sulla radice HAMMER2 e verifiche V1, V4 e V8 (3 dicembre).
- [x] Misure di velocità contro UFS e ZFS sullo stesso disco (3 dicembre).
- [x] Avvio da hardware vero, UEFI e BIOS, anche con la radice cifrata (6 dicembre).
- [x] Bulkfree automatico sotto una soglia di spazio libero, con le scritture che lo aspettano vicino alla riserva (7 dicembre). Resta aperto: create e mkdir sotto la riserva falliscono subito.
