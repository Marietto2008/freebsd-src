# Performance: HAMMER2 against UFS and ZFS — report (3 December 2026)

Plan and predictions (written beforehand): `registri/prestazioni-20261203/PIANO-PRESTAZIONI.md`. Raw data:
`registri/prestazioni-20261203/risultati/<round>-<fs>/` (fio json files, tempi.txt), full table `tabella.md`.
Tools: `banco/prestazioni/{prest.sh,meta.c,analizza.py}`. Italian original: `PRESTAZIONI-rapporto-20261203.md`.

**In short:** HAMMER2 is the fastest at sequential reads and writes and, by a wide margin, at working with trees
of small files (extracting, searching, re-reading: 4 to 5 times UFS). It is the slowest when a program calls fsync
after every write (14 times UFS, 2.5 times ZFS) and at small random reads, where it reads 64 KiB blocks to return
4 KiB. Its real space usage sits between ZFS and UFS, but `df` overstates it until bulkfree has run twice.

## Test bench

VM h2uefi: 4 CPUs pinned to host CPUs 4-11, 4 GiB of RAM, HAMMER2-NODEBUG kernel (GENERIC-NODEBUG + HAMMER2,
5e24683a0; `zfs.ko` built with the same kernel). Three identical 40 GiB disks, one per filesystem: image files on
ada2p2 (Crucial BX500 SATA SSD, no DRAM) opened by bhyve with `nocache` (O_DIRECT on the host). UFS2 `newfs -U`,
ZFS `zpool create` with defaults (lz4, recordsize 128K; ashift 9 because the virtual disk has 512-byte sectors),
HAMMER2 `newfs_hammer2` with defaults (LZ4, xxhash64); all mounted `noatime`. A fresh filesystem for every round,
caches dropped between writing and reading, incompressible data for fio, three rounds with the order rotated.

During the measurements the host's nightly security check (periodic) was running a `find` that kept the same SSD
75% busy: it was suspended (kill -STOP, the project owner's choice) and resumed after the tests; the round already
run was discarded (`scartato-1-h2-find-host` in the VM).

## Results (median of 3 rounds; minimum and maximum in brackets)

| Test | HAMMER2 | UFS | ZFS | Best |
|---|---|---|---|---|
| P1 sequential write, 6 GiB (MiB/s) | **148** (127-199) | 77 (66-94) | 89 (74-99) | HAMMER2 |
| P2 sequential read, cold cache (MiB/s) | **439** (172-452) | 284 (265-326) | 253 (250-287) | HAMMER2 |
| P3 random 4 KiB read, 1 process (IOPS) | 2,605 | **4,644** | 1,759 | UFS |
| P4 random 4 KiB read, 4 processes (IOPS) | 2,586 | **15,647** | 2,357 | UFS |
| P5 4 KiB write + fsync after each write (IOPS) | 222 (183-286) | **3,130** | 545 (111-627) | UFS |
| P5 mean latency per write + fsync (ms) | 4.5 | **0.3** | 1.8 | UFS |
| P6 random 64 KiB rewrite (MiB/s) | **105** (77-134) | 93 | 34 | HAMMER2 ≈ UFS |
| P7 creating 100,000 files of 4 KiB (files/s) | 10,353 | 1,317 | **41,983** (7,427-54,011) | ZFS |
| P7 stat, cold cache (files/s) | 76,065 | **157,009** | 54,005 | UFS |
| P7 readdir, cold cache (entries/s) | 106,157 | **203,385** | 106,478 | UFS |
| P7 reading the files, cold cache (files/s) | **32,739** | 3,258 | 2,877 | HAMMER2 (10x) |
| P7 deleting + sync (files/s) | 20,353 | **177,840** | 72,959 | UFS |
| P8 extracting the ports tree, 248,599 entries (s) | 36.7 | 187.6 | **28.1** | ZFS |
| P8 find, cold cache (s) | **4.2** | 18.9 | 9.2 | HAMMER2 |
| P8 re-reading the whole tree, cold cache (s) | **22.1** | 94.7 | 85.0 | HAMMER2 |
| P8 space used by the tree (MiB) | 708 (du) / 1,489 (df) | 1,986 | **340** | ZFS |
| P8 snapshot of the filesystem holding the tree (s) | 0.01 | 0.1 | 0.01 | HAMMER2 ≈ ZFS |

## Why

- **Sequential (P1, P2).** HAMMER2 writes and reads 64 KiB logical blocks with clustered read-ahead
  (cluster_read): few, large requests, which a SATA SSD serves at its best. The first round of P2 (172 MiB/s) is
  the only low one and remains unexplained.
- **Small random reads (P3, P4).** To return 4 KiB, HAMMER2 reads a 64 KiB block and ZFS a 128 KiB one: with 4
  processes both stop at about 165 and 300 MiB/s of actual reads, i.e. the disk's bandwidth limit, while UFS reads
  4 KiB and scales with the number of processes. This is the read amplification of large-block filesystems, not
  serialization.
- **fsync (P5).** A HAMMER2 fsync syncs the file all the way up to the volume header (the durability fix 44039cf01
  from G0): every write costs a chain of rewritten blocks. UFS with soft updates writes the block and little else;
  ZFS writes to its log (ZIL). For databases and programs that fsync often, HAMMER2 is currently the worst choice
  of the three.
- **64 KiB rewrite (P6).** It matches the HAMMER2 block size: copy-on-write without a read; ZFS has to read and
  recompose 128 KiB records.
- **Small files (P7, P8).** HAMMER2 packs the blocks of small files next to each other: a single 64 KiB disk read
  brings in many files at once. That is why reading 100,000 files, or re-reading and walking the ports tree, is 4
  to 10 times faster than on UFS and ZFS. UFS is very slow at creating files (soft updates on this DRAM-less SSD:
  many small writes) but the fastest at deleting them; HAMMER2 is slow at deleting.
- **Space (P8).** HAMMER2's `df` figures also count dead blocks: intermediate copies left by copy-on-write during
  the extraction, which become free only through bulkfree (in two passes). On the round 3 volume, after two
  bulkfree runs, the used space dropped from 17.7 to 7.5 GiB; `du` of the ports tree gives 708 MiB (725,347 KiB),
  against 1,489 MiB from `df`. ZFS (lz4 + 512-byte sectors) is the most compact, UFS (4 KiB fragments, no
  compression) the least.

## Predictions

| # | Prediction | Outcome |
|---|---|---|
| Q1 | Sequential: all three within ±25% | **Refuted**: HAMMER2 1.6 to 1.9 times faster |
| Q2 | Small random reads: UFS best, ZFS the most penalized | **Confirmed** (with 4 processes HAMMER2 and ZFS are equal: bandwidth limit) |
| Q3 | fsync: UFS best, HAMMER2 slowest | **Confirmed** |
| Q4 | Rewrite: UFS best | **Refuted**: HAMMER2 ≈ UFS, ZFS far behind |
| Q5 | Metadata: UFS best at creating, HAMMER2 competitive at readdir, ZFS slowest at creating | **Refuted** on creation (ZFS the fastest, UFS the slowest); readdir: HAMMER2 = ZFS, half of UFS |
| Q6 | Space: HAMMER2 and ZFS use less than UFS | **Confirmed** for real space (du); with `df` before bulkfree HAMMER2 looks close to UFS |
| Q7 | Snapshots: HAMMER2 and ZFS instant, UFS seconds | **Partly**: UFS 0.1 s on this volume |

## Limits

- A single piece of hardware (a SATA SSD without DRAM, through image files and O_DIRECT, in a VM): on NVMe or on a
  spinning disk the ratios can change, especially for UFS file creation and for random reads.
- Default settings: ZFS with a smaller recordsize, UFS without soft updates or HAMMER2 with another compression
  would give different numbers; measuring the variants is separate work.
- Not measured: kernel memory used by each filesystem, long mixed workloads, multiple disks.

## Side observation (to be investigated)

After cleaning up a full HAMMER2 root with emergency mode, creating files in the `/var` directory alone (where the
in-place deletions had happened) returned ENOSPC with 50 GiB free, even after bulkfree; the rest of the volume
could be written. A reboot made the problem disappear (in-memory state). To be reproduced on a small image: full
volume -> emergency-mode-enable -> rm -> emergency-mode-disable -> bulkfree -> create files in the affected
directories.
