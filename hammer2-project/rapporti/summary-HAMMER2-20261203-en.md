Hello boys.


this is my last project,that reached the working phase just right now,after weeks of tests.


HAMMER2 as the root filesystem of FreeBSD 16


3 December 2026


Update, 6 December 2026. Three limits listed below no longer hold. BIOS boot now works: a new first stage, gpthammer2boot (derived from gptzfsboot), and the HAMMER2 reader in libsa32 for the BIOS loader (commits 4c0c3d1dd, 6b017cb60, 0b1fc1e46). A HAMMER2 root inside GELI (geli init -g) boots with UEFI and with BIOS, with no code changes for GELI: the loader asks for the passphrase once and hands the key to the kernel. It ran on real hardware: one physical disk with an EFI partition, a freebsd-boot partition and the GELI partition booted a PC with its own firmware, once in UEFI mode and once in legacy (CSM) mode. Root on gmirror (two disks) was tested too: it boots, runs degraded with one disk missing and resynchronizes afterwards; it gives redundancy, not self-healing. The lines below that changed are marked "(updated 6 December)"; the rest is the text of 3 December.


Update, 7 December 2026. Bulkfree now runs by itself: each read-write volume has a kernel thread that frees the space of old blocks when the free space falls below 20%, and a write that finds the volume below its reserve waits for it instead of failing with ENOSPC (an fsx run reported by a FreeBSD developer used to stop this way). A real bug made small sequential writes use many times the file size before bulkfree (11 times with 4 KB writes, 5 times with tar -x): fixed. Also fixed: S_ISGID kept on files created by users outside the group (the same issue as DragonFly cb7c9133 and FreeBSD-SA-26:94.tmpfs), ctime not updated by write, a panic when mounting a copy of a mounted volume, and two fixes taken from DragonFly. The BIOS limit on boot environments and the loader asking for the GELI passphrase of every disk were removed on 6 December. Details: hammer2-project/rapporti/fixes-20261207-en.md and GELI-BIOS-mirror-20261206-en.md. Lines changed are marked "(updated 7 December)".


FreeBSD 16-CURRENT now boots from an EFI partition plus a single HAMMER2 volume, with snapshots and boot environments, without a single line of ZFS code. 


The work ran from 21/11 to 03/12/2026: six gated phases, all passed, followed by a soak test and interoperability testing with DragonFly.


Why we did it


HyperBSD needs a root filesystem with snapshots and boot environments, but without any code derived from OpenSolaris (CDDL licence): the system must build and boot with ZFSdisabled.


The gap in FreeBSD. The available root filesystems are UFS and ZFS. ZFS is ruled out by the licence requirement. UFS has snapshots designed for dump and background fsck, not for going back to an earlier version of the system; it has no data checksums and no compression.


Why HAMMER2. It is DragonFly BSD's filesystem: BSD licence, copy-on-write, instant snapshots, multiple PFSes (sub-volumes) on one volume, LZ4/zlib compression, a checksum on every block.


The starting point. A FreeBSD port already existed (kusumi/freebsd_hammer2 v1.2.13), but as a module for FreeBSD 14, not bootable as root and never tested under heavy load.


The goal of the brief (21/11). HAMMER2 as a "first-class" filesystem in the FreeBSD tree: kernel, mountroot, GEOM, loader, userland and boot environments,not a module bolted on top. Shortcuts were explicitly forbidden (mount options passed as a string, /boot on another filesystem, cron instead of periodic).


The follow-up for HyperBSD. One PFS per jail, with per-jail snapshots and rollback.


How we did it


Six phases in sequence, each closed by a gate: a list of tests with the expected outcome written down before running them, a report, and the project owner's decision. Without passing the gate, work did not move on to the next phase.


Working rules


Vendor model. Kusumi's port is imported untouched on its own branch; every integration step and every fix is a separate commit, recording what found the defect.

 

In total 65 commits on top of FreeBSD main 5ddfe1e, 132 files touched (most of the lines are the vendor import).


    Frozen on-disk format. No change to the format: a volume must remain readable and writable by DragonFly.


    No CDDL. Not even libsa's lz4.c, which comes from OpenSolaris: the loader uses its own decompressor.


    Isolated test bench. Everything in bhyve VMs (bhyveload or UEFI) on disk images; never the host's own disk. Test kernels always run with INVARIANTS and WITNESS enabled.


The phases

​

    1. P0, baseline (21–29/11). The port built into the FreeBSD 16 kernel and put through the hardest tests before touching the root. Most of the defects surfaced here (see below).

    2. P1, the root (29–30/11). Mounting the root with volume@PFS syntax, mountroot waiting for every device of the volume, mount_hammer2 and its manual page.

    3. P2, GEOM (30/11). A /dev/hammer2id/\<fsid\> label to find the volume without depending on the disk name.

    4. P3, userland (30/11). fsck_hammer2 following the fsck(8) contract at boot, hammer2 in /rescue, periodic clean-up in periodic(8).

    5. P4, the loader (30/11–01/12). A HAMMER2 reader written from scratch in libsa (loader.efi and userboot), which verifies checksums and refuses a corrupted kernel.

    6. P5, boot environments (01/12). The hammer2be tool: each BE is a PFS snapshot; selectable from the loader menu, with "boot once" into a new BE.

    7. P6, images (01/12). makefs -t hammer2 and mkimg: a bootable UEFI disk built without mounting anything, as for UFS and ZFS.


After the phases, the final validation (02–03/12): a soak test of three buildworlds on the HAMMER2 root, interoperability with DragonFly, a package build (7 ports and their dependencies, all clean).


How we verified it


Every mandatory test passed on the final kernel or on the kernel of its phase; none was relaxed to make it pass.


    Test | What it shows | Result


    pjdfstest | POSIX semantics (permissions, rename, link, timestamps) | 230/230, repeated on every new kernel


    fsx, 24 hours | Data consistency under random reads, writes, truncates, mmap | 403 million operations, 0 errors

    stress2, 24 hours | FreeBSD's concurrent filesystem scenarios | rc 0, no panic


    Crash loop, 500 rounds | After a hard reset no data confirmed by fsync is lost | 500/500, 720,848 markers verified, 0 lost


    Crash loop on the root | The same, with HAMMER2 as the root | 500/500, 1,023,618 markers, 600 root mounts


    100 reboots | The root always mounts, without waiting | 100/100, ssh ready in 22.9 s on average


    KASAN and KMSAN | Out-of-bounds accesses and uninitialised memory in the kernel | 1 error found and fixed, then clean


    WITNESS | Lock ordering (deadlock risk) | 0 reversals after the fixes


    Loader reader | The loader reads exactly what the kernel reads | 61,420 entries in 20 compression/checksum combinations, identical


    Loader fuzzing | Corrupted images neither hang nor fool the loader | over 12 million executions; 2 defects found and fixed, then 0


    Crash while switching BE | The BE choice stays consistent | 20/20 after the fix


    makefs -t hammer2 | An image built outside the kernel is correct | 12,079 entries, identical manifest as read by the kernel


    Soak | Three buildworld+buildkernel -j8 on the root, bulkfree every 15 minutes | rc 0, 27 clean bulkfree runs, 0 LORs, clean fsck


    DragonFly 6.4.2 interop | Volumes written by one system, read and written by the other, both ways | clean fsck on both, identical manifests (up to 125,119 entries)


    Package build | 7 ports and their dependencies built and packaged on the root | rc 0, 11 clean bulkfree runs, clean fsck (1.23 million blockrefs)


    Snapshots under load (V4) | A snapshot every 15 s of a root under constant writes and copies | 122 snapshots, all consistent; a boot environment made under load boots


    Bulkfree on large volumes (V8) | Time, memory and impact on interactive use, up to 1 TB and a million files | 215 s (10 s without the rate limit), about 40 MB, fsync p99 from 9 to 52 ms


    Kernel interface review (V1) | The 168 kernel functions HAMMER2 uses, compared between FreeBSD 14 and 16 | 2 defects found and fixed


The expected outcome of each test was written before running it, so a result different from the expectation is visible and cannot be rewritten afterwards.


Defects found and fixed


The tests found about thirty defects in the starting code; seven of them could lose or corrupt data without any message. All are fixed in separate commits and covered by the test that found them. At least five also apply to DragonFly master (checked by reading the code); the report for its developers is ready but not yet sent.


    fsync not durable | Data confirmed by fsync lost after a crash | Crash loop


    Freemap: one block written several times per flush | Volume corrupted after a crash | Crash loop, round 422


    bulkfree reused blocks still referenced | Volume corrupted after a crash | Crash loop, round 2047


    Dirty buffers written after the volume header | Volume corrupted after a crash | Crash loop, rounds 3012 and 4047


    Checksum "none" combined with dedup | Silent reads of stale or zeroed data | Comparing the loader reader with the kernel


    SEEK_DATA ignored data still in memory | cp of a freshly written sparse file produced a copy full of zeros, with no error | Userland tests (P3)


    truncate did not zero the tail of the block | After a truncate and an extension, old data reappeared | fsx


    bufdaemon stalls and lost wake-ups | System hung under write load | WITNESS, stall reproducer


    Lock not released, wrong assertion in rename | Panics (the second during the soak, in buildworld) | fsx and stress2; soak


    Inconsistent lock ordering | Deadlock risk | WITNESS


    bulkfree on an idle volume | Space was never freed | Userland tests (P3)


    Read past the string on every mount | Out-of-bounds access in the kernel | KASAN


    LZ4 decoder and two other undefined behaviours | Invalid accesses on particular data | Fuzzing, UBSan


    renameat2 with AT_RENAME_EXCHANGE treated as a plain rename | The target file was lost | Kernel interface review (V1)


    readdir with a buffer too small for one entry | Panic, triggerable by any user, on INVARIANTS kernels | Kernel interface review (V1)


    vget on a vnode nobody kept alive | Panic under load (use after free without INVARIANTS) | Snapshots under load (V4)


    Partial blocks written on every small write (added 7 December) | Space before bulkfree up to 11 times the file size, ENOSPC on small volumes | Measuring space with dd and tar


    S_ISGID kept for creators outside the group (added 7 December) | A user could create a set-group-ID file for a group they are not in | DragonFly cb7c9133


    Mounting a copy of a mounted volume (added 7 December) | Panic | Cloned disk images


    ctime not updated by write (added 7 December) | Stale change time in stat | Code reading


    BE choice saved with a rename on FAT | After a crash the choice vanished and the system booted single-user | Crash while switching BE


The last row was a defect in our own initial design, not in the vendor code: the file is now rewritten in place.


Strengths


The result is a complete root filesystem, entirely BSD-licensed, with robustness that has been measured rather than claimed.


    Licence. All BSD: FreeBSD builds and boots from HAMMER2 with ZFS disabled, as HyperBSD requires.


    Real integration. Root, GEOM label, loader, fsck at boot, /rescue, periodic, boot environments, makefs: HAMMER2 behaves like UFS and ZFS at every point of the system's life cycle, without any of the forbidden shortcuts.


    Proven robustness. Over a thousand hard resets without losing a single confirmed write, 24 hours of fsx and 24 of stress2, three soak buildworlds, KASAN, KMSAN, WITNESS and fuzzing.


    Cheap boot environments. A BE is a PFS snapshot: instant, taking space only for the blocks that change afterwards.


    A loader that defends itself. The loader reader verifies checksums: a kernel with a single flipped bit does not boot.


    Data not locked in. The on-disk format is DragonFly's, verified in both directions: a FreeBSD volume can be read and written by DragonFly and vice versa.


    Traceability. Every change is a separate commit with the test that motivated it; every phase has a report with the expectations written beforehand.


Weaknesses and limits


    The biggest limit is age: this is thirteen-day-old code, tested almost only in virtual machines (real hardware since 6 December, for booting only) and never used in production.


    Little real hardware (updated 7 December). Almost everything ran in bhyve. On real hardware: boot (one PC, one disk, UEFI and BIOS) and, on that disk, the in-place encryption of an installed HAMMER2 root.


    amd64 only (updated 7 December). arm64 was excluded by choice. UEFI and BIOS boot both work, also with root inside GELI, and hammer2be activate works on a BIOS-only disk too (the choice is kept in the last sector of the freebsd-boot partition).


    One disk, no self-healing. Checksums detect a corrupted block but cannot repair it from a copy; mirroring and RAID are possible only with GEOM underneath the filesystem (updated 6 December: root on gmirror tested, including degraded boot and resynchronization).


    Space is freed later (updated 7 December). Deleting or rewriting a file does not return the space at once: it needs bulkfree, two passes. It now runs by itself below 20% free space, and a write below the reserve waits for it; df still counts the old blocks until then.


    Weak spots in performance. Programs that fsync after every write run 14 times slower than on UFS, and small random reads read a 64 KB block for 4 KB (see "Performance compared with UFS and ZFS" below).


    A fork to maintain. The fixes have not yet been proposed upstream (FreeBSD, kusumi, DragonFly). As long as they stay here, every update of the port or of FreeBSD main has to be merged by hand.


    Few eyes. HAMMER2 has a small community: few users, few reviewers, little experience gathered on FreeBSD.


    Open checks. V1, V4 and V8 of the brief and the package build on the root were closed on 3 December and found three more defects, now fixed. V3 needs real firmware; a test disk now exists, but V3 is still to be done (updated 6 December).


Pros and cons compared with UFS and ZFS


HAMMER2 offers almost everything ZFS boot environments provide, under a BSD licence, but without self-healing, send/receive and years of production use.


    Feature | UFS | ZFS | HAMMER2 (this project)

    Licence | BSD | CDDL | BSD

    Boots with ZFS disabled | Yes | No | Yes

    Boot environments | No | Yes (bectl) | Yes (hammer2be, new)

    Snapshots | For dump and background fsck | Yes | Yes, also per PFS

    Data checksums | No (metadata only) | Yes, with repair from copies | Yes, detects but does not repair

    Compression | No | Yes | Yes (LZ4, zlib)

    Redundancy | With GEOM underneath | Built in (mirror, RAIDZ) | With GEOM underneath (gmirror tested)

    Sending snapshots to other machines | No | Yes (send/receive) | No

    Space after a deletion | Freed at once | Freed at once | After bulkfree

    Years of use on FreeBSD | Decades | Over fifteen | Thirteen days (years on DragonFly)

    Volumes usable by DragonFly | No | No | Yes, read and write


In short: compared with UFS you gain snapshots, boot environments, checksums and compression; compared with ZFS you gain the licence and lose self-healing, replication and maturity.


Performance compared with UFS and ZFS


Measured on 3 December in a VM (4 CPUs, 4 GB of RAM) on a SATA SSD (Crucial BX500), with a non-debug kernel, three identical 40 GB virtual disks opened without the host cache, default settings for each filesystem and three rounds with the order rotated. Values are medians.


    Test | HAMMER2 | UFS | ZFS

    Sequential write, 6 GB (MiB/s) | 148 | 77 | 89

    Sequential read, cold cache (MiB/s) | 439 | 284 | 253

    Random 4 KB reads, 4 processes (IOPS) | 2,586 | 15,647 | 2,357

    4 KB writes with fsync after each (IOPS) | 222 | 3,130 | 545

    Random 64 KB rewrites (MiB/s) | 105 | 93 | 34

    Creating 100,000 small files (files/s) | 10,353 | 1,317 | 41,983

    Reading 100,000 small files, cold cache (files/s) | 32,739 | 3,258 | 2,877

    Deleting 100,000 small files (files/s) | 20,353 | 177,840 | 72,959

    Extracting the ports tree, 248,599 entries (s) | 36.7 | 187.6 | 28.1

    Re-reading the whole ports tree, cold cache (s) | 22.1 | 94.7 | 85.0

    Space used by the ports tree (MiB) | 708 | 1,986 | 340

    Taking a snapshot (s) | 0.01 | 0.1 | 0.01


Where HAMMER2 wins. Sequential I/O, 1.6 to 1.9 times the other two, and trees of small files: it packs the blocks of small files next to each other, so a single 64 KB read brings in many files. Reading, searching and re-reading a source tree is 4 to 10 times faster than on UFS and ZFS.


Where it loses. Programs that fsync after every write: each fsync rewrites the chain of blocks up to the volume header, so it is 14 times slower than UFS and 2.5 times slower than ZFS. Today it is the worst of the three for databases. It also loses on small random reads, where it reads a 64 KB block for 4 KB, and on deletions.


Space (updated 7 December). On HAMMER2, df also counts the dead blocks left by copy-on-write until bulkfree has run twice: the ports tree showed 1,489 MiB in df and 708 MiB once they were freed. Part of that difference probably came from the partial-block bug fixed on 7 December (with tar -x of /usr/lib the space used before bulkfree went from 4.9 to 1.15 times the data); the ports tree was not measured again. vfs.hammer2.bulkfree_tps is now 100000 by default, so a bulkfree pass over a million files takes about 10 seconds instead of 215.


Limits. One machine, a SATA SSD without DRAM, reached through image files in a VM, default settings only: on NVMe or on spinning disks the ratios can change. Full report: hammer2-project/rapporti/PERFORMANCE-report-20261203-en.md (Italian original: PRESTAZIONI-rapporto-20261203.md).


What remains to be done


    Before proposing HAMMER2 as HyperBSD's root, the main missing piece is sending the fixes upstream.

    Propose the fixes upstream: kusumi/freebsd_hammer2, DragonFly, FreeBSD (needs approval).

    Make fsync cheaper: today it rewrites the chain up to the volume header every time.

    Done (7 December): bulkfree runs by itself below a free-space threshold, and writes wait for it near the reserve. Still open: create and mkdir below the reserve fail at once.

    Look into an ENOSPC seen in one directory after a cleanup in emergency mode (gone after a reboot).


Thanks to everyone helped and will help me to improve the code.