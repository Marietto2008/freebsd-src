# HAMMER2 root: GELI, BIOS boot and gmirror

6 December 2026

The summary of 3 December said "UEFI only, there is no BIOS boot" and "mirroring possible with GEOM underneath (not
tested)". Developers who keep their root on UFS inside GELI, booted by gptboot in BIOS mode, asked whether HAMMER2
could do the same, whether mirroring works and why space is freed late. This page answers those three questions.

## GELI and BIOS boot: done, tested on real hardware

BIOS boot is new:

- `stand/i386/gpthammer2boot`: a new first stage derived from gptzfsboot. pmbr loads it from the freebsd-boot
  partition. It finds the partition of the boot disk that holds a HAMMER2 volume, asks for the GELI passphrase if the
  partition was made with `geli init -g`, and reads `/boot/loader` from the volume.
- The HAMMER2 reader is now also built into libsa32, so the 32-bit BIOS loader reads HAMMER2 too (currdev
  `hammer2:diskNpM@ROOT:`).
- Commits `4c0c3d1dd` (libsa32), `6b017cb60` (BIOS loader), `0b1fc1e46` (gpthammer2boot).

GELI under UEFI needed no code changes. The loader attaches GELI in `devopen()` before any filesystem reader runs, so
the HAMMER2 reader simply sees the decrypted partition. Tools that find the root (getrootmount, the boot environment
menu) work through the `.eli` provider as well.

The test that matters: one physical disk (an 80 GB laptop drive) with this layout

```
p1  efi            loader.efi
p2  freebsd-boot   pmbr + gpthammer2boot
p3  HAMMER2 root inside GELI (geli init -g), boot environments on it
```

It booted a PC with the board's own firmware, once in UEFI mode and once in legacy (CSM) mode. Both times there was
one passphrase prompt (from loader.efi in UEFI mode, from gpthammer2boot in BIOS mode), then the menu, the kernel,
root mounted from `hammer2:/dev/hammer2id/<fsid>@ROOT` on top of `ada2p3.eli`, and login. `machdep.bootmethod` said
UEFI and BIOS respectively. The kernel receives the key from the loader, so there is no second prompt. Before that,
the same disk booted in bhyve (UEFI) and in QEMU with SeaBIOS (BIOS). Switching to a boot environment on GELI
(`hammer2be activate -t`) works too.

A setup like the one described (BIOS, root inside GELI) is roughly:

```
gpart add -t freebsd-boot -s 512k ada0
gpart bootcode -b /boot/pmbr -p /boot/gpthammer2boot -i <that index> ada0
gpart add -t dragonfly-hammer2 ada0
geli init -g -s 4096 /dev/ada0pN
geli attach /dev/ada0pN
newfs_hammer2 -L ROOT /dev/ada0pN.eli
# install the system into it, then in /boot/loader.conf:
geom_eli_load="YES"
```

Limits:

- Tested on one PC only, plus the VMs.
- On a BIOS-only disk (no ESP) a boot environment can be picked from the loader menu, but `hammer2be activate`
  cannot make the choice stick yet, because it stores it on the ESP.
- Not specific to HAMMER2: the loader prompts for the passphrase of every GELI partition that has the boot flag, on
  every attached disk, even when it boots from another one. With the test disk still connected, the normal system
  of the same PC asked for its passphrase at boot; `geli configure -G` on the test disk stopped it.
- BIOS boot in QEMU with TCG needs a QEMU with upstream commit fe12f7c8a8 (13 January 2026). Commit e661e2d7a3
  (22 November 2025) broke PUSHF: interrupts came back on after a CLI, SeaBIOS corrupted its stack, and any BIOS
  loader crashed during the menu countdown. That is QEMU, not the loader.

## Mirroring: tested, it works, but no self-healing

Root on `gmirror` with two disks (the same physical disk plus an image file), no code changes:

- The loader reads one mirror component. The HAMMER2 volume ends before the last sector, where gmirror keeps its
  metadata, so a component looks like a plain HAMMER2 partition.
- The kernel starts `mirror/gm0` before mounting root. The `hammer2id` label appears only on `gm0`, not on the
  components, so root is always mounted through the mirror.
- With one disk removed: "Force device gm0 start due to timeout", gm0 starts DEGRADED, root mounts. One configuration
  fix was needed: the fstab line for `/boot/efi` of the missing disk sent rc to single-user mode, so it needs
  `failok` and pass number 0. (bsdinstall writes the same line for ZFS mirrors.)
- After writing in degraded mode and reconnecting the disk, gmirror picked the newer component and resynchronized the
  old one, and the data written in degraded mode was there.

What it does not give is self-healing. If a block fails its checksum, HAMMER2 reports the error, but it cannot ask
gmirror for the other copy. Real repair would need redundancy inside the filesystem. The on-disk format has room for
it (block reference sets can hold up to 4 copies of a block, and inodes have an `ncopies` field), but the code says
"Not implemented", in DragonFly as well.

## Deferred freeing: the design, the same as in DragonFly

HAMMER2 is copy-on-write with snapshots, and it does not keep reference counts on blocks. Space comes back only when
bulkfree scans the whole tree and finds blocks that nothing references. To be safe against races with live writes, a
block goes from "allocated" to "staged" in one pass, and from "staged" to "free" only in the next. DragonFly's
`hammer2(8)` says it under `bulkfree`: "Note that it takes two passes to actually free space". DragonFly also runs it
from periodic daily (`161.clean-hammer2`, `hammer2 cleanup`), which is what `160.clean-hammer2` does on FreeBSD. To
get the space back right away, run `hammer2 bulkfree /` twice. One addition in this branch: a staged block that may
still be referenced by one of the volume headers on disk stays staged for one more pass, so sometimes it takes one
extra run.
