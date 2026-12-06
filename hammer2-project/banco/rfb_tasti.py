#!/usr/bin/env python3
"""rfb_tasti.py -- scrive del testo sulla tastiera di una VM bhyve attraverso il suo VNC (RFB 3.8, senza password).
Serve quando l'input della console arriva solo dalla tastiera video (es. utente singolo con la console doppia).

    python3 rfb_tasti.py [--porta 5926] TESTO      \\n nel testo = Invio

[claude 06/12/2026]
"""
import socket, struct, sys, time

def tasti(porta, testo):
    s = socket.create_connection(("127.0.0.1", porta), timeout=10)
    ver = s.recv(12)
    s.sendall(b"RFB 003.008\n")
    n = s.recv(1)[0]
    tipi = s.recv(n)
    if 1 not in tipi:
        raise SystemExit("il server vuole un'autenticazione: tipi %r (versione %r)" % (list(tipi), ver))
    s.sendall(bytes([1]))
    esito = struct.unpack(">I", s.recv(4))[0]
    if esito != 0:
        raise SystemExit("autenticazione rifiutata")
    s.sendall(bytes([1]))                      # ClientInit: condiviso
    w, h = struct.unpack(">HH", s.recv(4))
    s.recv(16)                                 # formato dei pixel
    lun = struct.unpack(">I", s.recv(4))[0]
    s.recv(lun)                                # nome
    # bhyve traduce il keysym nel tasto senza applicare Shift ('$' arrivava come '4'): per i caratteri con
    # Shift (tastiera USA) si preme Shift_L e si manda il tasto base
    base = dict(zip('~!@#$%^&*()_+{}|:"<>?', '`1234567890-=[]\\;\',./'))
    for c in testo:
        maiusc = c.isupper() or c in base
        k = 0xff0d if c == "\n" else ord(base.get(c, c.lower()))
        if maiusc:
            s.sendall(struct.pack(">BBxxI", 4, 1, 0xffe1))
        for giu in (1, 0):
            s.sendall(struct.pack(">BBxxI", 4, giu, k))
        if maiusc:
            s.sendall(struct.pack(">BBxxI", 4, 0, 0xffe1))
        time.sleep(0.03)
    time.sleep(0.2)
    s.close()
    return w, h

if __name__ == "__main__":
    a = sys.argv[1:]
    porta = 5926
    if a[:1] == ["--porta"]:
        porta = int(a[1]); a = a[2:]
    testo = " ".join(a).encode().decode("unicode_escape")
    w, h = tasti(porta, testo)
    print("inviati %d tasti a 127.0.0.1:%d (schermo %dx%d)" % (len(testo), porta, w, h))
