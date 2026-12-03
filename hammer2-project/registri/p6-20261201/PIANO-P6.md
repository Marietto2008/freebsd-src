# P6 — Immagini e installatore, piano e previsioni (01/12/2026)

Brief P6: (a) contratto per l'installatore grafico e il manifesto (6 passi); (b) `makefs -t hammer2` dai sorgenti del
kernel nell'albero attraverso uno strato di compatibilita' in userland, senza una seconda copia del codice (F19).
La brief non definisce un gate per P6. Ordine (deciso e detto all'utente, «ok»): prima (a), poi (b) col suo progetto
presentato all'utente PRIMA di costruirlo.

## (a) Contratto dell'installatore

- Documento: hammer2(4), nuova sezione «Installing a HAMMER2 root» (6 passi) e «Root file system» riscritta (loader
  UEFI, hammer2_be/ROOT, vfs.root.mountfrom dal loader via hammer2id, niente "/" in fstab ne' mountfrom in loader.conf).
- Implementazione di riferimento: tools/tools/hammer2/install-root.sh [-F] [-b be] [-e espsize] [-s swapsize] disco
  dist... Etichette GPT efiboot0, swap0, hammer2root0; fstab: ESP su /boot/efi (dove la cerca hammer2be), swap; con -b
  installa in ROOT, ne fa uno snapshot ROOT.<be> e scrive loader.env (512 byte, senza virgolette) -> ROOT resta un
  ripiego avviabile.
- **PREVISIONE (scritta prima, 12:15):** world e kernel #33 (HEAD) in un tar (radice-h2-tar.sh); in h2prova
  `install-root.sh -s 1g -b prova vtbd1 radice.tar` su un'immagine nuova p6-inst.img: partizioni efi/swap/hammer2,
  messaggio «installed: ...». Avvio UEFI (g4.sh): currdev hammer2:disk0p3@ROOT.prova:, kernel #33 (prima volta che
  gira: correzione di LZ4), radice /dev/hammer2id/<fsid>@ROOT.prova, swap attivo, ESP su /boot/efi, `hammer2be list`:
  ROOT.prova NR, ROOT -. `hammer2be activate ROOT` + riavvio: @ROOT. Lo script rifiuta un disco con partizioni senza -F.

## Esiti (a)

- **(a) CONFERMATA (01/12 11:00-11:30).** World + kernel #33 da HEAD, tar radice-h2-tar.sh (sha bb98a72b...). In h2prova
  install-root.sh -s 1g -b prova vtbd1: «installed: /dev/vtbd1p3 (ROOT, active ROOT.prova), ESP /dev/vtbd1p1, swap
  /dev/vtbd1p2» in 47 s, GPT efiboot0 / swap0 / hammer2root0; il secondo giro senza -F rifiuta («has a partition table»).
  Difetto trovato e corretto: rc 1 a fine installazione riuscita (con set -e il primo umount fallito della trap di
  uscita chiudeva lo script con 1); poi -F: rc 0. Avvio UEFI del sistema installato: «Reading loader env vars from
  /efi/freebsd/loader.env», currdev hammer2:disk0p3@ROOT.prova:, kernel #33 (prima volta: correzione di LZ4), radice
  /dev/hammer2id/7edb2aa6-...@ROOT.prova, /dev/gpt/efiboot0 su /boot/efi, swap /dev/gpt/swap0 attivo, fstab senza "/",
  hammer2be list ROOT.prova NR; activate ROOT + riavvio: @ROOT (ogni BE ha le sue chiavi host ssh: create al primo avvio).
- Su richiesta dell'utente («Se non mi apri una finestra vnc, non vedo niente»): g4.sh con framebuffer VNC su
  127.0.0.1:5926 (+ tavoletta xhci), console doppia (console="comconsole,efi", boot_multicons) nel loader.conf dei BE
  (banco/p6/console_doppia.sh); visore aperto in primo piano: la finestra mostra la console fino a «login:» su ttyv0.

## Avvisi WITNESS (aperto di G0), 01/12
- Riferimento #33 (avvio UEFI, radice HAMMER2): 4 «acquiring duplicate lock of same type» (h2ch, h2ch_core, h2ch_fm, h2ip), 0 LOR.
- PREVISIONE #34 (DUPOK solo su quelle quattro classi, scritta prima): avvio con 0 «duplicate lock» e 0 LOR; pjdfstest e un ciclo di crash senza messaggi WITNESS nuovi.
- pjdfstest col #34 nella VM UEFI (radice HAMMER2): 230/230, 0 messaggi WITNESS durante il test. CONFERMATA (prima parte).
- PREVISIONE ciclo dei crash col #34 (radice di G1, 30 giri da 8701): 30/30 puliti, 0 «duplicate lock», 0 LOR.
- **ESITO (12:50): CONFERMATA.** Avvio #34: 0 duplicate / 0 LOR (il #33: 4 / 0); pjdfstest 230/230 con 0 messaggi WITNESS; ciclo dei crash 30/30 (8701-8730), 30 avvii, 0 duplicate, 0 LOR, 0 panic. Commit in fondo al registro.
