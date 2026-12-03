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
