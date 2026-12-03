# Interop con DragonFly BSD (§5.2 della brief): rapporto (03/12/2026)

Voce della brief: «images written on FreeBSD pass DragonFly's `fsck_hammer2` and mount on DragonFly in a VM, and the
reverse». Regola 4 (formato su disco congelato): i volumi devono restare leggibili e scrivibili da DragonFly.
Registri: `registri/interop-20261203/`. Strumenti: `banco/interop/` (dfly.sh, rfb.py, manifesto-x.sh, dfly-popola.sh,
fbsd-popola.sh, dfly-scrive.sh, fbsd-scrive.sh).

## Banco

- **DragonFly BSD 6.4.2** (ultima release, 24/07/2025), CD live `dfly-x86_64-6.4.2_REL.iso`, MD5 fdab09ac = `md5.txt`
  ufficiale (https), SHA256 972edc4c (in `vendor/dragonfly-iso/PROVENIENZA.txt`). VM `h2dfly` (bhyve UEFI, 2 CPU, 4 GB,
  nessuna rete: i dati passano solo dai dischi AHCI), console del kernel portata sulla seriale dal prompt del loader
  (`set console=comconsole`), comandi con `dfly.sh esegui` (testo mandato a pezzi da 48 byte: tutto in un colpo la
  seriale emulata va in overflow).
- **FreeBSD**: kernel HAMMER2 **#36** (6787803d5) e userland dell'albero del progetto, VM `h2uefi` avviata dalla radice
  del soak; i volumi di prova come secondo disco virtio.
- **Manifesto portabile** (`manifesto-x.sh`): percorso|tipo|modo|uid|gid|dimensione|mtime|sha256 di ogni voce, con
  `stat -f` e `sha256 -q` identici sui due sistemi (lo sha256 dello script copiato in DragonFly e' lo stesso). Ogni
  sistema scrive il suo manifesto DENTRO il volume; l'altro lo confronta con cio' che legge. Escluse solo la radice
  `.` (cambia mtime quando il manifesto viene aggiunto) e la riga del manifesto stesso.
- Contenuto scritto da ciascun sistema: binari e pagine man (permessi, proprietari, date), tre cartelle con
  compressione zlib:9 / lz4 / none (file di testo, 8 MB di zeri, 8 MB casuali), un file casuale da 300 MB, un file
  sparso da 501 MB, collegamenti fisici e simbolici, 2000 file piccoli, 40 livelli di cartelle, uno snapshot del PFS.
  Scritture del secondo sistema: file nuovi anche in una cartella zlib:6, troncamento, sovrascrittura a meta' di un
  file lz4, rinomina di una cartella, aggiunta in coda a un collegamento fisico, un proprio snapshot e un **bulkfree**.

## Esiti

| Prova | fsck_hammer2 | blockref (stesso numero sui due lati) | Manifesto |
|---|---|---|---|
| Volume creato da **DragonFly** (newfs + kernel), letto da FreeBSD | rc 0 su entrambi | 21 916 | DATA e snapshot: 2525 voci **identiche** |
| ...poi scritto da **FreeBSD** (snapshot, bulkfree), riletto da DragonFly | rc 0 su entrambi | 32 505 | DATA e snapshot FreeBSD: 3158 identiche; snapshot DragonFly ancora identico (2525) |
| Volume creato da **FreeBSD** (newfs_hammer2 + kernel #36), letto da DragonFly | rc 0 su entrambi | 23 225 | DATA e snapshot: 2737 identiche |
| ...poi scritto da **DragonFly** (snapshot, bulkfree), riletto da FreeBSD | rc 0 su entrambi | 34 315 | DATA e snapshot DragonFly: 3320 identiche; snapshot FreeBSD ancora identico (2737) |
| **Radice del soak** (makefs + tre buildworld del kernel FreeBSD, 64 GB, partizione GPT), letta da DragonFly | rc 0 | 516 480 (157 578 inode) | `/usr/src`: 125 119 voci identiche |
| Immagine fatta solo da **makefs -t hammer2** (alberoA), letta da DragonFly | rc 0 | 24 829 | 12 078 voci identiche |

Ogni sistema monta i PFS e gli snapshot dell'altro con gli stessi identificativi (`pfs-list` uguali), legge le
compressioni impostate dall'altro (zlib:9 = 0x93, zlib:6 = 0x63, lz4 = 0x02, none = 0x00) e i suoi bulkfree non
toccano i dati e gli snapshot dell'altro.

## Note

- DragonFly 6.4.2 non ha smontato la radice del soak montata in sola lettura («Device busy», 2 riferimenti nella
  cache dei nomi): comportamento di DragonFly su un montaggio ro, senza effetti sulla prova (il volume non era in
  scrittura; fsck dopo pulito).
- `truncate -s 50m` non esiste in DragonFly: serve la dimensione in byte (corretto in dfly-scrive.sh).
- Non provato: DragonFly master (la brief cita 7ee46dd come riferimento del vendor) e volumi su piu' dischi.

**Esito: interop superato in entrambe le direzioni**, con i giri di ritorno, gli snapshot e i bulkfree di ciascun
sistema sui volumi dell'altro.
