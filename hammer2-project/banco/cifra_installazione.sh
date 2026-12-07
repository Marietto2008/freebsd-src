#!/bin/sh
# cifra_installazione.sh -- cifra con GELI, SUL POSTO, la radice di un'installazione di FreeBSD che c'e' gia'
# (UFS o HAMMER2), su un disco che in questo momento non e' in uso: niente reinstallazione, i file restano.
#
#   sh cifra_installazione.sh [DISCO]          (da root; senza DISCO si sceglie da un menu)
#
# Cosa fa, da solo:
#  1. menu dei dischi (quelli in uso non compaiono), poi la partizione radice (UFS o HAMMER2) se ce n'e' piu' d'una;
#  2. trova un settore libero in fondo alla partizione per i metadati di GELI: o il filesystem non lo usa, o la
#     partizione viene allungata di 4 KB nello spazio libero che la segue, o la swap che la segue parte 4 KB dopo;
#  3. chiede la passphrase (due volte), geli init e attach: per UFS con -g (la chiede il loader all'avvio); per HAMMER2
#     SENZA -g, cosi' i loader di serie di altri sistemi non chiedono la sua passphrase quando avviano un altro disco,
#     e la chiedono i loader del ramo che stanno su questo disco (lo script controlla che ci siano);
#  4. riscrive la partizione cifrata sul posto, un blocco dopo l'altro, a pezzi da 256 MB: se si interrompe, rilanciato
#     sullo stesso disco riprende dal pezzo dove si era fermato (stato in /var/db/cifra_installazione.<partizione>);
#  5. nel sistema cifrato aggiunge geom_eli_load="YES" a /boot/loader.conf (in ogni boot environment, per HAMMER2) e,
#     per UFS, mette /dev/<partizione>.eli nella riga di / di /etc/fstab.
# Il codice d'avvio non cambia: gptboot, gpthammer2boot e loader.efi sanno gia' aprire GELI.
# Gira su qualunque FreeBSD (anche una chiavetta d'installazione): per UFS lo monta; per HAMMER2, se il sistema non lo
# sa montare, il punto 5 si salta, perche' il loader del ramo hammer2-root carica geom_eli da solo quando ha aperto la
# radice cifrata (il loader del disco deve essere del 07/12/2026 o piu' recente).
# Variabili: PASSFILE (passphrase da file, per le prove), SI=1 (nessuna conferma, per le prove).   [claude 06/12/2026]
set -eu
STATO_DIR=/var/db
PEZZO=256			# MiB per pezzo
GSEC=4096			# settore di GELI

[ "$(id -u)" = 0 ] || { echo "serve root (sudo sh $0)"; exit 1; }
command -v geli >/dev/null && command -v gpart >/dev/null || { echo "mancano geli o gpart"; exit 1; }
DLG=; command -v bsddialog >/dev/null && [ -t 0 ] && DLG=bsddialog
TITOLO="Cifra un'installazione esistente"

# --- dialoghi (bsddialog se c'e' un terminale, altrimenti testo) ---
msg() { if [ -n "$DLG" ]; then bsddialog --title "$TITOLO" --msgbox "$1" 0 0; else printf '%s\n' "$1"; fi; }
fine() { msg "$1"; exit 1; }
chiedi_si() {
	[ "${SI:-}" = 1 ] && return 0
	if [ -n "$DLG" ]; then bsddialog --title "$TITOLO" --defaultno --yesno "$1" 0 0; return $?; fi
	printf '%s\nScrivi SI per continuare: ' "$1"; read -r r; [ "$r" = SI ]
}
menu() {	# menu "testo" tag voce tag voce ...  -> stampa il tag scelto
	t=$1; shift
	if [ -n "$DLG" ]; then bsddialog --title "$TITOLO" --menu "$t" 0 0 0 "$@" 3>&1 1>&2 2>&3; return; fi
	printf '%s\n' "$t" >&2
	while [ $# -ge 2 ]; do printf '  %s  %s\n' "$1" "$2" >&2; shift 2; done
	printf 'scelta: ' >&2; read -r r; printf '%s' "$r"
}
passphrase() {
	if [ -n "${PASSFILE:-}" ]; then head -1 "$PASSFILE"; return; fi
	while :; do
		if [ -n "$DLG" ]; then
			a=$(bsddialog --title "$TITOLO" --insecure --passwordbox "Passphrase (la chiedera' il loader a ogni avvio).\nNel loader la tastiera e' americana." 0 0 3>&1 1>&2 2>&3) || exit 1
			b=$(bsddialog --title "$TITOLO" --insecure --passwordbox "Ripeti la passphrase" 0 0 3>&1 1>&2 2>&3) || exit 1
		else
			stty -echo; printf 'Passphrase: ' >&2; read -r a; printf '\nRipeti: ' >&2; read -r b; stty echo; echo >&2
		fi
		[ -n "$a" ] && [ "$a" = "$b" ] && { printf '%s' "$a"; return; }
		msg "Le due passphrase sono vuote o diverse: di nuovo."
	done
}
in_uso() {	# un disco (o un md, per le prove su un'immagine) aperto da qualcuno
	m=$(geom disk list "$1" 2>/dev/null | awk '/Mode:/ {print $2; exit}')
	[ -n "$m" ] || m=$(geom md list "$1" 2>/dev/null | awk '/Mode:/ {print $2; exit}')
	[ "$m" != r0w0e0 ]
}
part_tipo() { gpart show -p "$1" 2>/dev/null | awk -v p="$2" '$3 == p {print $4}'; }

# --- 1. disco ---
DISCO=${1:-}
if [ -z "$DISCO" ]; then
	set --; esclusi=""
	for d in $(sysctl -n kern.disks); do
		if in_uso "$d"; then esclusi="$esclusi $d"; continue; fi
		gpart show "$d" >/dev/null 2>&1 || continue
		descr=$(diskinfo -v "$d" | awk -F'\t' '/Disk descr/ {print $2}' | sed 's/ *$//')
		gb=$(diskinfo "$d" | awk '{printf "%.0f GB", $3/1e9}')
		set -- "$@" "$d" "$descr, $gb"
	done
	[ $# -gt 0 ] || fine "Nessun disco libero da cifrare (in uso:$esclusi)."
	DISCO=$(menu "Quale disco contiene l'installazione da cifrare?\n(non compaiono quelli in uso:$esclusi)" "$@") || exit 1
fi
DISCO=${DISCO#/dev/}
[ -c "/dev/$DISCO" ] || fine "/dev/$DISCO non esiste."
in_uso "$DISCO" && fine "/dev/$DISCO e' in uso (montato, radice, swap o GELI attivo): non lo tocco."
if gpart status "$DISCO" 2>/dev/null | grep -q CORRUPT; then
	# per esempio un'immagine allungata: la copia di riserva della GPT non e' in fondo e lo spazio dopo non si vede
	chiedi_si "La tabella GPT di /dev/$DISCO risulta danneggiata (la copia di riserva non e' in fondo al disco). La riparo con gpart recover? Le partizioni non cambiano." || exit 1
	gpart recover "$DISCO" >/dev/null
fi
SERIALE=$(diskinfo -v "$DISCO" | awk '/Disk ident/ {print $1}')
DESCR=$(diskinfo -v "$DISCO" | awk -F'\t' '/Disk descr/ {print $2}' | sed 's/ *$//')

# --- partizione radice ---
set --
for p in $(gpart show -p "$DISCO" | awk '$4 == "freebsd-ufs" || $4 == "dragonfly-hammer2" {print $3}'); do
	if geli dump "$p" >/dev/null 2>&1 && [ ! -f "$STATO_DIR/cifra_installazione.$p" ]; then continue; fi
	set -- "$@" "$p" "$(part_tipo "$DISCO" "$p"), $(diskinfo "$p" | awk '{printf "%.1f GB", $3/1e9}')"
done
[ $# -gt 0 ] || fine "Su /dev/$DISCO non c'e' una radice UFS o HAMMER2 da cifrare (o e' gia' cifrata)."
if [ $# -eq 2 ]; then P=$1; else P=$(menu "Quale partizione e' la radice?" "$@") || exit 1; fi
TIPO=$(part_tipo "$DISCO" "$P")
IDX=${P##*p}
STATO=$STATO_DIR/cifra_installazione.$P
PSIZE=$(diskinfo "$P" | awk '{print $3}')
SECT=$(diskinfo "$P" | awk '{print $2}')

# --- ripresa di una cifratura interrotta ---
RIPRESA=0
if [ -f "$STATO" ]; then
	RIPRESA=1
	. "$STATO"	# FSBYTES, FATTI (pezzi gia' riscritti)
	chiedi_si "Su $P c'e' una cifratura interrotta ($FATTI pezzi da $PEZZO MB su $(( (FSBYTES + PEZZO*1048576 - 1) / (PEZZO*1048576) )) gia' fatti). Riprendo?" || exit 1
fi

if [ $RIPRESA = 0 ]; then
	# --- 2. dimensione del filesystem e posto per i metadati ---
	case $TIPO in
	freebsd-ufs)
		frag=$(dumpfs "$P" 2>/dev/null | awk '$1 == "fsize" {print $2; exit}')
		nfr=$(dumpfs "$P" 2>/dev/null | awk '$1 == "ncg" {print $4; exit}')
		[ -n "$frag" ] && [ -n "$nfr" ] || fine "$P non sembra UFS (dumpfs non lo legge)."
		FSBYTES=$((frag * nfr)) ;;
	dragonfly-hammer2)
		magic=$(dd if="/dev/$P" bs=512 count=1 2>/dev/null | od -An -t x8 -N 8 | tr -d ' ')
		[ "$magic" = 48414d3205172011 ] || fine "$P non sembra un volume HAMMER2."
		FSBYTES=$(dd if="/dev/$P" bs=512 count=1 2>/dev/null | od -An -t u8 -j 40 -N 8 | tr -d ' ')
		# La radice HAMMER2 si cifra SENZA -g: i loader di serie degli altri sistemi guardano solo le partizioni
		# GELI con quel flag, e cosi' non chiedono la sua passphrase quando avviano un altro disco. La aprono i
		# loader del ramo che stanno su questo disco (dal 07/12/2026): controllo che ci siano.
		AVVIO=""
		esp=$(gpart show -p "$DISCO" | awk '$4 == "efi" {print $3; exit}')
		if [ -n "$esp" ]; then
			E=$(mktemp -d /tmp/cifra_esp.XXXXXX)
			if mount -t msdosfs -o ro "/dev/$esp" "$E" 2>/dev/null; then
				strings "$E/EFI/BOOT/BOOTX64.EFI" 2>/dev/null | grep -q 'has no boot flag' && AVVIO="UEFI"
				umount "$E"
			fi
		fi
		fbb=$(gpart show -p "$DISCO" | awk '$4 == "freebsd-boot" {print $3; exit}')
		if [ -n "$fbb" ] && strings "/dev/$fbb" 2>/dev/null | grep -q 'has no boot flag'; then
			AVVIO="${AVVIO:+$AVVIO e }BIOS"
		fi
		[ -n "$AVVIO" ] || fine "I loader di /dev/$DISCO (ESP e freebsd-boot) sono di una versione che non apre una radice HAMMER2 cifrata senza il flag -g: prima vanno aggiornati con quelli del ramo hammer2-root del 07/12/2026 o piu' recenti."
		GFLAG="" ;;
	esac
	[ "$TIPO" = freebsd-ufs ] && GFLAG="-g" && AVVIO="loader del disco (geli -g)"
	[ $((PSIZE % GSEC)) = 0 ] || fine "La dimensione di $P non e' multipla di 4 KB: non la so cifrare."
	COME=""
	if [ "$FSBYTES" -le $((PSIZE - GSEC)) ]; then
		COME="il filesystem non usa l'ultimo settore della partizione"
	else
		# la riga che segue la partizione in gpart show -p: «inizio lunghezza - free -» oppure «inizio lunghezza nome tipo»
		dopo=$(gpart show -p "$DISCO" | awk -v p="$P" 'trovata {print $3, $4, $2; exit} $3 == p {trovata=1}')
		dtag=$(echo "$dopo" | awk '{print $1}'); dtipo=$(echo "$dopo" | awk '{print $2}')
		dlen=$(echo "$dopo" | awk '{print $3}')
		if [ "$dtag" = "-" ] && [ "$dtipo" = free ] && [ "${dlen:-0}" -ge $((GSEC / SECT)) ]; then
			COME="allungo $P di 4 KB nello spazio libero che la segue"
		elif [ "$dtipo" = freebsd-swap ] && [ "${dlen:-0}" -gt $((2 * GSEC / SECT)) ]; then
			COME="la swap $dtag che segue $P partira' 4 KB dopo (perde 4 KB)"
		fi
		[ -n "$COME" ] || fine "Il filesystem usa tutta $P e dopo non c'e' ne' spazio libero ne' swap: per i metadati di GELI servono 4 KB in fondo alla partizione."
	fi
	FS_GB=$(echo "$FSBYTES" | awk '{printf "%.1f", $1/1e9}')
	chiedi_si "Disco: /dev/$DISCO ($DESCR, seriale $SERIALE)
Radice: $P ($TIPO, $FS_GB GB da riscrivere)
Metadati GELI: $COME.
Chi chiedera' la passphrase: $AVVIO.

La partizione viene cifrata SUL POSTO: i file restano, ma se il PC si spegne a meta' bisogna rilanciare questo script sullo stesso disco, che riprende da dove era arrivato. Conviene avere una copia.

Continuare?" || exit 1

	# --- posto per i metadati ---
	case $COME in
	allungo*) gpart resize -i "$IDX" -s $((PSIZE / SECT + GSEC / SECT)) "$DISCO" >/dev/null ;;
	"la swap"*)
		sw=$dtag; swidx=${sw##*p}
		swstart=$(gpart show -p "$DISCO" | awk -v p="$sw" '$3 == p {print $1}')
		swlab=$(gpart show -l "$DISCO" | awk -v i="$swidx" '$3 == i {print $4}')
		gpart delete -i "$swidx" "$DISCO" >/dev/null
		gpart add -t freebsd-swap -i "$swidx" -b $((swstart + GSEC / SECT)) -s $((dlen - GSEC / SECT)) \
		    ${swlab:+-l "$swlab"} "$DISCO" >/dev/null
		gpart resize -i "$IDX" -s $((PSIZE / SECT + GSEC / SECT)) "$DISCO" >/dev/null ;;
	esac

	# --- 3. GELI ---
	PW=$(passphrase)
	printf '%s\n' "$PW" | geli init $GFLAG -s "$GSEC" -J - "$P" >/dev/null
	FATTI=0
	printf 'FSBYTES=%s\nFATTI=0\n' "$FSBYTES" > "$STATO"
else
	[ -c "/dev/$P.eli" ] || PW=$(passphrase)
fi
if [ ! -c "/dev/$P.eli" ]; then
	printf '%s\n' "$PW" | geli attach -j - "$P" || fine "Passphrase sbagliata: rilancia lo script, riprende da qui."
fi
PW=
# qualunque cosa vada storta da qui in poi: smontare e chiudere il volume, lo stato resta per la ripresa
M=
pulisci() {
	[ -z "$M" ] || umount "$M" 2>/dev/null || true
	[ ! -c "/dev/$P.eli" ] || geli detach "$P.eli" 2>/dev/null || true
}
trap pulisci EXIT

# --- 4. cifratura sul posto, a pezzi ---
ELISIZE=$(diskinfo "$P.eli" | awk '{print $3}')
[ "$FSBYTES" -le "$ELISIZE" ] || { geli detach "$P.eli"; fine "Errore interno: il filesystem ($FSBYTES) e' piu' grande di $P.eli ($ELISIZE)."; }
NPEZZI=$(( (FSBYTES + PEZZO*1048576 - 1) / (PEZZO*1048576) ))
riscrivi() {	# pezzo i: da i*PEZZO MiB, fino a FSBYTES (l'ultimo pezzo a blocchi di 4 KB per non uscire da .eli)
	i=$1; da=$((i * PEZZO * 1048576)); fino=$(( (i + 1) * PEZZO * 1048576 ))
	[ "$fino" -le "$FSBYTES" ] || fino=$(( (FSBYTES + GSEC - 1) / GSEC * GSEC ))
	mb=$(( (fino - da) / 1048576 ))		# MiB interi, poi il resto a blocchi di 4 KB
	[ "$mb" = 0 ] || dd if="/dev/$P" of="/dev/$P.eli" bs=1m skip=$((da / 1048576)) seek=$((da / 1048576)) \
	    count=$mb conv=notrunc 2>/dev/null
	da=$((da + mb * 1048576))
	[ "$da" -ge "$fino" ] || dd if="/dev/$P" of="/dev/$P.eli" bs=$GSEC skip=$((da / GSEC)) seek=$((da / GSEC)) \
	    count=$(( (fino - da) / GSEC )) conv=notrunc 2>/dev/null
}
avanza() {
	i=$FATTI
	while [ "$i" -lt "$NPEZZI" ]; do
		echo $(( i * 100 / NPEZZI ))
		riscrivi "$i"
		i=$((i + 1))
		printf 'FSBYTES=%s\nFATTI=%s\n' "$FSBYTES" "$i" > "$STATO.nuovo"
		mv "$STATO.nuovo" "$STATO"
		sync
	done
	echo 100
}
if [ -n "$DLG" ]; then
	# bsddialog --gauge legge «XXX», la percentuale, il testo, «XXX» ... e si chiude con «EOF»
	{ avanza | while read -r pc; do
		printf 'XXX\n%s\nCifro %s sul posto: non spegnere il PC.\nXXX\n' "$pc" "$P"
	done; echo EOF; } | bsddialog --title "$TITOLO" --gauge "Cifro $P sul posto: non spegnere il PC." 8 60 0 || true
else
	avanza | while read -r pc; do printf '\r%3s%%' "$pc"; done; echo
fi
. "$STATO"
[ "$FATTI" -ge "$NPEZZI" ] || { geli detach "$P.eli"; fine "La cifratura si e' fermata al pezzo $FATTI di $NPEZZI: rilancia lo script per riprendere."; }

# --- 5. configurazione del sistema cifrato ---
M=$(mktemp -d /tmp/cifra_installazione.XXXXXX)
eli_load() {	# $1 = radice montata
	f=$1/boot/loader.conf
	grep -q '^geom_eli_load=' "$f" 2>/dev/null || echo 'geom_eli_load="YES"' >> "$f"
}
case $TIPO in
freebsd-ufs)
	mount "/dev/$P.eli" "$M"
	eli_load "$M"
	# la riga di / nomina la partizione con il nome che ha quando quel sistema parte (vtbd0p3, ada0p2, gpt/...),
	# che sotto GELI non vale piu': al suo posto l'identificatore di UFS, che compare sul volume cifrato qualunque
	# nome abbia il disco
	id=$(dumpfs "$P.eli" | awk '/superblock location/ {print $6 $7; exit}')
	[ -n "$id" ] || { umount "$M"; geli detach "$P.eli"; fine "Non leggo l'identificatore di UFS di $P.eli: fstab non corretto."; }
	awk -v nuovo="/dev/ufsid/$id" '$1 !~ /^#/ && $2 == "/" { sub(/^[^ \t]+/, nuovo) } { print }' \
	    "$M/etc/fstab" > "$M/etc/fstab.nuovo"
	mv "$M/etc/fstab.nuovo" "$M/etc/fstab"
	umount "$M" ;;
dragonfly-hammer2)
	kldstat -q -m hammer2 || kldload hammer2 2>/dev/null || true
	if ! lsvfs 2>/dev/null | awk '$1 == "hammer2" {t = 1} END {exit !t}'; then	# lsvfs X esce 0 anche se X manca
		# questo sistema non sa montare HAMMER2 (un FreeBSD di serie, una chiavetta d'installazione): non serve,
		# il loader del ramo hammer2-root carica geom_eli da solo quando ha aperto la radice cifrata
		NOTA="
Questo sistema non monta HAMMER2, quindi loader.conf non e' stato toccato: non serve, il loader carica geom_eli da solo."
		geli detach "$P.eli"
		mv "$STATO" "$STATO.finito"
		msg "Fatto: $P ($TIPO) di /dev/$DISCO e' cifrata con GELI.
Al prossimo avvio da questo disco il loader chiedera' la passphrase (tastiera americana).$NOTA"
		exit 0
	fi
	mount -t hammer2 "/dev/$P.eli@ROOT" "$M"
	pfs=$(hammer2 -s "$M" pfs-list 2>/dev/null | awk 'NR > 1 && ($NF == "ROOT" || $NF ~ /^ROOT\./) {print $NF}')
	umount "$M"
	for f in ${pfs:-ROOT}; do
		mount -t hammer2 "/dev/$P.eli@$f" "$M"
		eli_load "$M"
		umount "$M"
	done ;;
esac
geli detach "$P.eli"
mv "$STATO" "$STATO.finito"
msg "Fatto: $P ($TIPO) di /dev/$DISCO e' cifrata con GELI.
Al prossimo avvio da questo disco il loader chiedera' la passphrase (tastiera americana).
Lo stato e' in $STATO.finito."
