# V4 (brief §6): snapshot di una radice attiva sotto carico — previsioni (03/12/2026, scritte prima della corsa)

Domanda della brief: «Consistency guarantees when snapshotting a busy, live root (F10 only says flush plus inode
copy)». Dal codice: `hammer2_ioctl_pfs_snapshot()` fa `hammer2_vfs_sync()` del PFS e copia l'inode radice; nessuna
prova dedicata finora (G5 §note: «non ho fatto una prova dedicata sotto carico»).

Banco: VM h2v4 (banco/g4v.sh, 4 CPU, 4 GB, nmdm28, tap17), disco fatto con makefs (prove-makefs/disco-20261203-133816,
64 GB), kernel #36 (6787803d5) con INVARIANTS e WITNESS. Strumenti: banco/v4/v4.c (collaudato sull'host: 0 errori su
una copia coerente, 1758 errori su una copia vecchia, 1 errore su un blocco alterato), banco/v4/v4-vm.sh.

Carico (25 min): 8 worker `v4 carico` (blocchi da 64 KiB con intestazione e contenuto derivati da
worker/file/blocco/generazione; scritture sul posto, aggiunte in coda, sostituzione con rename, fsync a caso) + un
ciclo di copie tar di /usr/lib e /usr/share in /v4copy/N. Ogni 15 s uno snapshot della radice, alternando
`hammer2 snapshot / ROOT.v4-N` e `hammer2be create v4-N`, ciascuno tra due letture di CLOCK_MONOTONIC (t0, t1).

| # | Previsione | Come si verifica |
|---|---|---|
| Q1 | Ogni snapshot riesce (rc 0) sotto carico; nessun panic, nessun LOR | snap.txt, console sorvegliata |
| Q2 | Ogni blocco di ogni file in ogni snapshot e' integro (intestazione e contenuto) | `v4 verifica` |
| Q3 | Ogni file ha una dimensione multipla di 64 KiB (nessuna aggiunta a meta') | `v4 verifica` |
| Q4 | Ogni operazione conclusa prima di t0 e' nello snapshot (anche senza fsync: lo snapshot fa il sync del PFS) | `v4 verifica`: generazione >= quella dell'ultima operazione finita prima di t0 |
| Q5 | Nessuna operazione iniziata dopo t1 e' nello snapshot | `v4 verifica`: generazione tra quelle iniziate prima di t1 |
| Q6 | Ogni snapshot si monta e fsck_hammer2 del volume (a VM spenta) e' pulito | hammer2be mount; fsck da p6-inst.img con DISCO2 |
| Q7 | Un BE creato sotto carico si avvia (activate -t, riavvio) e il suo contenuto passa la verifica | hammer2be, console |

Se Q4 fallisce, la garanzia vera e' piu' debole (solo cio' che e' stato sincronizzato): va documentata, non
nascosta. Un blocco rotto (Q2) sarebbe un difetto.
