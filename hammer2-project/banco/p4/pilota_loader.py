#!/usr/bin/env python3
# pilota_loader.py COPIONE REGISTRO -- comando... : esegue il comando (il loader: stand/userboot/test, o bhyveload) in
# un terminale finto e segue il COPIONE, una riga per passo:
#   ATTENDI <regex>     aspetta che l'uscita (da dopo il passo precedente) contenga <regex>
#   INVIA <testo>       invia <testo> seguito da CR ('\e' = Esc, '\r' = CR in piu')
#   TASTO <testo>       invia <testo> senza CR
#   PAUSA <secondi>
#   FINE                chiude
# Tutto l'output va nel REGISTRO. Esce con 1 se un ATTENDI scade (default 60 s, TIMEOUT=n nell'ambiente).
#   [claude 30/11/2026]
import os, pty, re, select, sys, time

copione, registro, cmd = sys.argv[1], sys.argv[2], sys.argv[3:]
T = float(os.environ.get('TIMEOUT', '60'))
pid, fd = pty.fork()
if pid == 0:
    os.execvp(cmd[0], cmd)
log = open(registro, 'wb')
buf = b''

def leggi(fino):
    global buf
    while time.time() < fino:
        r, _, _ = select.select([fd], [], [], 0.2)
        if r:
            try:
                d = os.read(fd, 65536)
            except OSError:
                return False
            if not d:
                return False
            buf += d
            log.write(d); log.flush()
            return True
    return True

esito = 0
for riga in open(copione):
    riga = riga.rstrip('\n')
    if not riga or riga.startswith('#'):
        continue
    op, _, arg = riga.partition(' ')
    if op == 'ATTENDI':
        fino = time.time() + T
        pat = re.compile(arg.encode())
        while not pat.search(buf):
            if time.time() > fino or not leggi(fino):
                print(f'SCADUTO in attesa di: {arg}', file=sys.stderr)
                esito = 1
                break
        if esito:
            break
        buf = buf[pat.search(buf).end():]
    elif op in ('INVIA', 'TASTO'):
        t = arg.replace('\\e', '\x1b').replace('\\r', '\r')
        os.write(fd, (t + ('\r' if op == 'INVIA' else '')).encode())
    elif op == 'PAUSA':
        fino = time.time() + float(arg)
        while time.time() < fino:
            leggi(fino)
    elif op == 'FINE':
        break
fino = time.time() + 2
while leggi(fino) and time.time() < fino:
    pass
try:
    os.kill(pid, 9)
except OSError:
    pass
log.close()
sys.exit(esito)
