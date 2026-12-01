#!/bin/sh
#-
# SPDX-License-Identifier: BSD-2-Clause
#
# Copyright (c) 2026 Marietto
#
# Redistribution and use in source and binary forms, with or without
# modification, are permitted provided that the following conditions
# are met:
# 1. Redistributions of source code must retain the above copyright
#    notice, this list of conditions and the following disclaimer.
# 2. Redistributions in binary form must reproduce the above copyright
#    notice, this list of conditions and the following disclaimer in the
#    documentation and/or other materials provided with the distribution.
#
# THIS SOFTWARE IS PROVIDED BY THE AUTHOR AND CONTRIBUTORS ``AS IS'' AND
# ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
# IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
# ARE DISCLAIMED.  IN NO EVENT SHALL THE AUTHOR OR CONTRIBUTORS BE LIABLE
# FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
# DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS
# OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION)
# HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT
# LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY
# OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF
# SUCH DAMAGE.
#

#
# install-root.sh -- reference implementation of the installer contract for
# a HAMMER2 root (hammer2(4), "Installing a HAMMER2 root"):
#
#   1. GPT partitions: efi, freebsd-swap (optional), dragonfly-hammer2
#   2. newfs_hammer2 -L ROOT
#   3. world and kernel installed into <partition>@ROOT
#   4. the ESP: FAT, /EFI/BOOT/BOOTX64.EFI = the new /boot/loader.efi
#   5. fstab without a "/" line; the ESP on /boot/efi, swap
#   6. /efi/freebsd/loader.env only for a boot environment other than ROOT
#      (-b: ROOT stays as a bootable fallback, ROOT.<name> is a snapshot)
#
# usage: install-root.sh [-F] [-b be] [-e espsize] [-s swapsize] disk dist...
#
# dist: tar archives (base.txz, kernel.txz, ...) extracted in that order
# into the new root.  The disk is overwritten: without -F the script refuses
# a disk that already has a partition table.
#

set -eu

usage()
{
	echo "usage: install-root.sh [-F] [-b be] [-e espsize] [-s swapsize] disk dist..." >&2
	exit 64
}

die()
{
	echo "install-root.sh: $*" >&2
	exit 1
}

FORCE=no
BE=
ESPSIZE=260m
SWAPSIZE=
while getopts "Fb:e:s:" opt; do
	case "$opt" in
	F) FORCE=yes ;;
	b) BE=$OPTARG ;;
	e) ESPSIZE=$OPTARG ;;
	s) SWAPSIZE=$OPTARG ;;
	*) usage ;;
	esac
done
shift $((OPTIND - 1))
[ $# -ge 2 ] || usage
DISK=${1#/dev/}
shift

[ "$(id -u)" = 0 ] || die "must be run as root"
[ -c "/dev/$DISK" ] || die "/dev/$DISK: no such disk"
for d in "$@"; do
	[ -f "$d" ] || die "$d: no such file"
done
case "$BE" in
""|ROOT) BE= ;;
ROOT.*) ;;
*) BE=ROOT.$BE ;;
esac
if [ -n "$BE" ] && ! expr "$BE" : '[A-Za-z0-9._-]*$' > /dev/null; then
	die "$BE: only letters, digits, '.', '_' and '-' (hammer2be(8))"
fi
if gpart show "$DISK" > /dev/null 2>&1; then
	[ "$FORCE" = yes ] || die "$DISK has a partition table (use -F to destroy it)"
	gpart destroy -F "$DISK"
fi
if mount -p | awk '{print $1}' | grep -q "^/dev/$DISK"; then
	die "$DISK is in use"
fi

MNT=$(mktemp -d /tmp/h2inst.XXXXXX)
ESPMNT=$(mktemp -d /tmp/h2esp.XXXXXX)
# set -e applies inside the trap too: every step must be allowed to fail
trap 'umount "$ESPMNT" 2>/dev/null || :; umount "$MNT" 2>/dev/null || :; rmdir "$ESPMNT" "$MNT" 2>/dev/null || :' EXIT

# 1. partitions
gpart create -s gpt "$DISK"
gpart add -t efi -a 1m -s "$ESPSIZE" -l efiboot0 "$DISK" > /dev/null
if [ -n "$SWAPSIZE" ]; then
	gpart add -t freebsd-swap -a 1m -s "$SWAPSIZE" -l swap0 "$DISK" > /dev/null
fi
gpart add -t dragonfly-hammer2 -a 1m -l hammer2root0 "$DISK" > /dev/null
ESP=/dev/${DISK}p1
if [ -n "$SWAPSIZE" ]; then
	H2=/dev/${DISK}p3
else
	H2=/dev/${DISK}p2
fi

# 2. the volume, its PFS labeled ROOT
newfs_hammer2 -L ROOT "$H2" > /dev/null

# 3. world and kernel
mount -t hammer2 "$H2@ROOT" "$MNT"
for d in "$@"; do
	tar -C "$MNT" -xpf "$d"
done
[ -f "$MNT/boot/kernel/kernel" ] || die "no /boot/kernel/kernel in the distribution"
[ -f "$MNT/boot/loader.efi" ] || die "no /boot/loader.efi in the distribution"

# 4. the ESP
newfs_msdos -F 32 -c 1 -L EFISYS "$ESP" > /dev/null
mount -t msdosfs "$ESP" "$ESPMNT"
mkdir -p "$ESPMNT/EFI/BOOT" "$ESPMNT/efi/freebsd"
cp "$MNT/boot/loader.efi" "$ESPMNT/EFI/BOOT/BOOTX64.EFI"

# 5. fstab: no "/" line, the loader gives the root (hammer2(4))
{
	echo "# HAMMER2 root: no \"/\" line, the loader passes vfs.root.mountfrom (hammer2(4))."
	printf '/dev/gpt/efiboot0\t/boot/efi\tmsdosfs\trw\t2\t2\n'
	if [ -n "$SWAPSIZE" ]; then
		printf '/dev/gpt/swap0\tnone\tswap\tsw\t0\t0\n'
	fi
} > "$MNT/etc/fstab"
mkdir -p "$MNT/boot/efi"
if [ -f "$MNT/boot/loader.conf" ]; then
	sed -i '' '/^vfs\.root\.mountfrom=/d' "$MNT/boot/loader.conf"
fi

# 6. loader.env, only for a boot environment other than ROOT, in the form
#    hammer2be(8) keeps: unquoted, padded with newlines to 512 bytes
if [ -n "$BE" ]; then
	sync
	hammer2 snapshot "$MNT" "$BE" > /dev/null
	line="hammer2_be=$BE"
	{
		echo "$line"
		jot -b '' $((512 - ${#line} - 1))
	} > "$ESPMNT/efi/freebsd/loader.env"
	[ "$(stat -f %z "$ESPMNT/efi/freebsd/loader.env")" = 512 ] ||
	    die "loader.env is not 512 bytes"
fi

sync
umount "$ESPMNT"
umount "$MNT"
echo "installed: $H2 (ROOT${BE:+, active $BE}), ESP $ESP${SWAPSIZE:+, swap /dev/${DISK}p2}"
