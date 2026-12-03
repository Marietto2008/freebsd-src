# P5 — Boot environment (D12), piano e previsioni (01/12/2026)

## Decisioni

1. **loader.env senza virgolette (01/12, decisione mia su delega dell'utente: «Decidi tu»).** loader.env passa da
   boot_parse_cmdline() (stand/efi/loader/main.c, parse_loader_efi_config), che separa sugli spazi e NON toglie le
   virgolette (provato in S5 di P4: hammer2_be="LOCAL" -> PFS «"LOCAL"»). hammer2be scrive quindi
   «hammer2_be=<pfs>» senza virgolette, e accetta solo nomi di BE di [A-Za-z0-9._-] (niente spazi, virgolette, «=»),
   anche se il kernel ne ammettesse di piu' (V7): il codice d'avvio di FreeBSD resta com'e'.
2. **V7 (01/12) chiusa dal codice:** il kernel non valida i caratteri del nome di un PFS (hammer2_ioctl.c: name[NAME_MAX+1],
   NUL in fondo, strlen, nessun controllo in pfs_create/pfs_snapshot): qualunque byte tranne NUL, fino a 255. I limiti
   veri vengono da chi usa il nome: lo spec «vol@PFS» di mount e mountroot («:» separa i volumi), il devspec del loader
   «hammer2:<disco>@<pfs>:» (niente «:»), loader.env (niente spazi ne' virgolette). hammer2be accetta solo
   [A-Za-z0-9._-], massimo 255, e il nome del BE e' «ROOT» o «ROOT.<nome>».

## Passi

- **S1 hammer2be(8)** (C, come bectl): list, create [-e src] nome, activate [-t] nome, destroy, rename, mount, umount.
  Snapshot con HAMMER2IOC_PFS_SNAPSHOT; activate scrive «hammer2_be=<pfs>» in /efi/freebsd/loader.env sull'ESP
  (file temporaneo, fsync, rename, fsync della cartella: V6); activate -t scrive un file a parte e mette in
  NextLoaderEnv (variabile UEFI FreeBSD) il suo percorso (V3). Da verificare prima: come trovare l'ESP montato, come
  si rinomina un PFS (c'e' un ioctl?), come si distrugge (PFS_DELETE).
- **S2 loader:** la classe hammer2 pubblica hammer2_be_active, hammer2_be_root, bootenvs_count / bootenvs[N] (devspec).
- **S3 Lua:** i BE con un fornitore (zfs o hammer2) scelto dal prefisso di currdev; per hammer2 core.switchBE()
  imposta currdev e toglie vfs.root.mountfrom (lo ricalcola D8). Menu con ZFS compilato fuori.
- **S4 V3 e V6** sul firmware di bhyve: NextLoaderEnv vale una volta sola; rename su FAT.
- **S5 G5:** crea un BE, activate -t, avvio una volta, il successivo torna da solo al precedente, activate, rollback
  dopo un aggiornamento rotto apposta.
3. **rename senza ioctl (01/12):** HAMMER2 non ha un ioctl di rinomina dei PFS (hammer2_ioctl.h: get, create, delete,
   lookup, snapshot). hammer2be rename = snapshot col nome nuovo + distruzione del vecchio, solo per un BE non montato
   e non attivo (ne' in esecuzione ne' scelto per il prossimo avvio); lo snapshot ha un fsid nuovo (il nome e'
   l'identita' del BE). Alternativa scartata per ora: un ioctl nuovo nel kernel (reinserire l'inode del PFS nel
   super-root con la nuova chiave dirhash).
4. **ESP (01/12):** hammer2be la cerca montata su /boot/efi (come la monta bsdinstall), -E <percorso> per un'altra.
   activate scrive <ESP>/efi/freebsd/loader.env (file temporaneo, fsync, rename, fsync della cartella) e cancella
   un'eventuale NextLoaderEnv; activate -t scrive <ESP>/efi/freebsd/loader.env.next («hammer2_be=<pfs>», letto DOPO
   loader.env, quindi vince) e mette NextLoaderEnv=/efi/freebsd/loader.env.next (GUID FreeBSD cfee69ad-..., NV|BS|RT).
5. **Lato loader (01/12):** la classe hammer2 pubblica, quando sceglie currdev, hammer2_be_root=«hammer2:<disco>»,
   hammer2_be_active=«hammer2:<disco>@<pfs>», bootenvs_count e bootenvs[N]=«hammer2:<disco>@ROOT[.x]»; core.lua sceglie
   il fornitore (zfs/hammer2) dal prefisso di currdev; per hammer2 switchBE() imposta currdev e TOGLIE
   vfs.root.mountfrom, cosi' D8 lo ricalcola. Il riavvolgimento ai checkpoint resta solo ZFS.

## Previsioni G5 (scritte PRIMA, 01/12 09:35), VM h2uefi, disco p5-uefi.img (copia di p4-uefi.img)

- G5.1 `hammer2be create prova` -> «created ROOT.prova from ROOT»; list: ROOT NR /, ROOT.prova - -.
- G5.2 `hammer2be activate -t prova` -> loader.env.next = «hammer2_be=ROOT.prova», NextLoaderEnv impostata (efivar la
  mostra); list: ROOT.prova con T.
- G5.3 riavvio: console «Reading loader env vars from /efi/freebsd/loader.env.next», currdev hammer2:disk0p2@ROOT.prova:,
  radice /dev/hammer2id/...@ROOT.prova; NextLoaderEnv non c'e' piu' (cancellata dal loader); list: ROOT.prova N, ROOT R.
- G5.4 riavvio senza fare nulla: di nuovo @ROOT (V3: la variabile vale una volta sola, anche sul firmware di bhyve con
  le variabili persistite nel file .uefi-vars).
- G5.5 `hammer2be activate prova` + riavvio: @ROOT.prova, e cosi' ai riavvii successivi; list: ROOT.prova NR.
- G5.6 aggiornamento rotto: `create rotto` da ROOT.prova, montato, kernel di rotto sostituito con un file non ELF,
  `activate rotto`, riavvio: il loader non carica il kernel e si ferma al menu/prompt; dal menu «Boot Environments» si
  sceglie ROOT.prova, avvio riuscito su @ROOT.prova; `hammer2be activate prova` e `destroy rotto`. Tutto col loader.efi
  costruito SENZA ZFS (il menu dei BE deve funzionare con ZFS compilato fuori).

## Esiti G5 (01/12 09:35-10:05): TUTTI CONFERMATI (registri g5-*.txt, avvio-*.txt)
G5.1 create prova; G5.2 activate -t (dopo aver corretto il mio controllo su efi_set_variable, che rende il valore
dell'ioctl, 0, mentre efi_get_variable rende 1): loader.env.next + NextLoaderEnv; G5.3 riavvio: «Reading loader env vars
from /efi/freebsd/loader.env.next», @ROOT.prova, NextLoaderEnv sparita; G5.4 riavvio: @ROOT (V3 CONFERMATA sul firmware di
bhyve); G5.5 activate prova: due riavvii @ROOT.prova; G5.6 col loader.efi SENZA ZFS: rotto (kernel = file di testo)
attivato, riavvio: «Failed to load kernel», prompt; set autoboot_delay=NO, menu, «8. Boot Environments», «Active:
hammer2:disk0p2@ROOT.rotto (1 of 3)» -> a -> «ROOT.prova (2 of 3)», avvio @ROOT.prova; destroy rotto rifiutato finche'
attivo, poi activate prova + destroy rotto. rename: rifiuta ROOT e il BE in esecuzione, tmp1 -> tmp2 via snapshot; nome
con spazio rifiutato. Commit bbbff4787 (hammer2be), 19e2c2775 (libsa: bootenvs), 4d109bd3e (Lua: fornitore zfs/hammer2).

## PREVISIONE V6 (scritta prima, 10:10): 20 crash durante activate prova/ROOT a ciclo (VM distrutta dopo 3-12 s)
Dopo ogni crash: loader.env contiene una sola riga hammer2_be=ROOT o hammer2_be=ROOT.prova (mai vuoto ne' troncato), il
BE avviato e' quello scritto in loader.env, l'ESP e' coerente (fsck_msdosfs al boot); al piu' resta un loader.env.tmp.
Se una rinomina interrotta lasciasse loader.env assente, il loader partirebbe da ROOT (avviabile, ma non quello chiesto):
lo conterei come difetto da segnalare (V6 «non atomica»), non come prova passata.
- **ESITO V6, primo giro (10:15-10:40, scrittura con file temporaneo + rename): FALSIFICATA.** Giri 1-4 coerenti, ma al
  giro 5 l'avvio si e' fermato in utente singolo: fsck_msdosfs -p all'avvio (l'ESP ha passno 2 in fstab, come la scrive
  bsdinstall) ha trovato «Lost cluster chain at cluster 16320», «No LOST.DIR», ha rifiutato la riparazione automatica.
  Recuperata dalla console (fsck_msdosfs -y): loader.env NON ESISTEVA PIU', c'era solo loader.env.tmp (16 byte,
  «hammer2_be=ROOT»): msdosfs_rename cancella la destinazione prima di rinominare l'origine; un crash in mezzo lascia
  il loader senza loader.env (parte ROOT: qui per caso era il valore che si stava scrivendo, con prova sarebbe partito
  il BE sbagliato in silenzio) e un cluster orfano che ferma l'avvio. Registro: v6-rename.txt, v6-giro5-recupero.txt.
- **Correzione (decisione mia, contro la lettera della brief D12 «temp file, rename and fsync», che V6 doveva
  verificare):** loader.env sempre di 512 byte, riempito di a capo (boot_parse_cmdline separa su " \t\n" e salta i
  token vuoti), aggiornato SUL POSTO con un pwrite + fsync: nessun cluster allocato o liberato, contenuto = un settore.
  Solo la prima scrittura (file assente o di altra dimensione) passa da file temporaneo + rename.
- **PREVISIONE V6, secondo giro (scritta prima, 10:50):** 20 crash come sopra: loader.env sempre presente, 512 byte, una
  sola riga hammer2_be=ROOT o =ROOT.prova; BE avviato = quello di loader.env; fsck all'avvio al piu' «MARKING FILE SYSTEM
  CLEAN» (flag sporco), mai cluster persi, nessun utente singolo.
- **ESITO V6, secondo giro (10:50-11:10): NON VALIDO, errore del banco.** Giro 11: di nuovo cluster perso, utente singolo,
  loader.env assente e loader.env.tmp da 512 byte; giri 6 e 9: 496 a capo e POI hammer2_be in fondo. Causa: il nuovo
  hammer2be era installato solo nel BE ROOT; quando la VM ripartiva in ROOT.prova girava il VECCHIO binario (file
  temporaneo + rename, che tiene le «altre righe» compresi gli a capo di riempimento: file > 512 byte), e la scrittura
  successiva del nuovo binario, trovando una dimensione diversa, ripassava dal rename. Lezione vera per il rapporto: BE
  diversi possono avere versioni diverse di hammer2be che scrivono lo stesso file sull'ESP. Rifatto con il binario nuovo
  in entrambi i BE (terzo giro).
- **ESITO V6, terzo giro (11:15-11:55, scrittura sul posto, binario nuovo in entrambi i BE): CONFERMATA.** 20/20 crash
  (dopo 3-12 s) coerenti: loader.env sempre presente, 512 byte, una riga hammer2_be in cima; BE avviato = loader.env
  (11 ROOT, 9 ROOT.prova); fsck all'avvio solo «MARKING FILE SYSTEM CLEAN»; nessun cluster perso, nessun .tmp, nessun
  utente singolo (registro v6.txt).
- **01/12 ★★ G5 SUPERATO (decisione utente).** Prossimo: P6 (immagini e installatore).
