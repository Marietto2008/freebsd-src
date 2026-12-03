Toh guarda quanto è bello : 

<pasted_content id="3d2e">
# Native HAMMER2 root for FreeBSD 16: implementation brief

**Audience:** Claude Code, working in the project owner's FreeBSD 16 source tree, the base of HyperBSD.

**Provenance:** this brief comes from an analysis of the pinned sources in §8, done on 2026-11-18 and 2026-11-21. Every fact in §2 was checked in code. The items in §6 were not.

**Goal:** boot FreeBSD from an ESP plus a single HAMMER2 volume, with HAMMER2 as a first-class filesystem of the tree. "First-class" covers the kernel, mountroot, GEOM, the loader, userland and boot environments, with no workarounds anywhere in the boot chain.

---

## 0. Rules of engagement

1. **Gates.** Phases are gated (§5.3). Do not start a phase before the previous gate passes. If a gate fails, stop and write a report instead of routing around the failure.
2. **Forbidden shortcuts.** Each of these works today, and each one is what this project replaces:
   - passing `hflags` as a string option;
   - overriding `from=` through `vfs.root.mountfrom.options`;
   - using `vfs.root_mount_always_wait=1` instead of a correct device check;
   - a separate UFS, ZFS or FAT `/boot`, or `/boot` symlinks;
   - an out-of-tree module for the root filesystem;
   - `cron` instead of periodic(8);
   - fstab `passno 0` used to hide a non-conforming fsck checker.
3. **No OpenSolaris-derived code.** This is a HyperBSD requirement. New code takes nothing from `sys/cddl` (in particular not libsa's `lz4.c`) and does not depend on ZFS. Everything must build and run with ZFS disabled. Only BSD-licensed code is allowed.
4. **Frozen on-disk format.** Volumes must stay readable and writable by DragonFly BSD and by the upstream port.
5. **Vendor model.** Vendor code (kusumi/freebsd_hammer2) enters through a vendor branch. FreeBSD-integration changes and fixes to vendor code each go in separate commits, so they can be re-applied after a sync or offered upstream.
6. **Test harness.** Use plain `bhyve`, `bhyvectl` and `bhyveload` with explicit parameters, never vm-bhyve. Every setup step lives inside the script that needs it.
7. **Honest results.** Never report a test as passing without running it. Deliver verification write-ups as `.md` files.
8. **Destructive disk operations.** Run them only on image files and md(4) devices, or on the dedicated bare-metal disk (ident `<DISK-IDENT>`). For that disk, check the ident with `diskinfo -v` or `geom disk list` immediately before writing.

## 1. End state

- **Disk layout:** an `efi` partition (FAT, holding `loader.efi`), one HAMMER2 partition, and optionally swap. Nothing else.
- **Loader:** `loader.efi` reads `/boot` directly from the root PFS. That PFS is compressed (LZ4 or zlib) and the loader verifies its check codes. The loader then passes `vfs.root.mountfrom="hammer2:/dev/hammer2id/<fsid>@<PFS>"` to the kernel.
- **Kernel:** HAMMER2 is compiled in, and the kernel mounts that spec with no tunables.
- **Userland:** `/sbin` and `/rescue` carry the HAMMER2 tools. fsck(8), mount(8) and periodic(8) treat HAMMER2 like any base filesystem, and bulkfree runs from periodic by default.
- **Boot environments:** each BE is a PFS snapshot. BEs are listed in the loader menu, managed by a bectl-like tool, and support one-shot trial boots.

**Non-goals:**
- upstreaming to FreeBSD;
- BIOS boot through `gptboot` (§7);
- multi-volume root;
- HAMMER2 clustering;
- changes to the on-disk format.

## 2. Verified facts

| ID | Fact | Where |
|---|---|---|
| F1 | The vendor source is kusumi/freebsd_hammer2 v1.2.13, commit 3df307f (2025-08-22), BSD-licensed. The ports `COMMENT` says "experimental write support". It ships the kmod plus `newfs_hammer2`, `hammer2`, `mount_hammer2` and `fsck_hammer2`. | repo; ports `filesystems/hammer2/Makefile` |
| F2 | Against FreeBSD main (`__FreeBSD_version` 1600031) the only compile error is `VREF(dvp)` at `hammer2_vnops.c:1344`. Checked with `clang -fsyntax-only` on amd64; as a control, stable/15 compiles clean. Link, kldload and runtime behavior were not checked. | own check |
| F3 | `hammer2_mount()` requires a binary `int` option `hflags` and returns EINVAL when it is absent. Accepted options: async, export, force, from, noatime, noexec, noclusterr, noclusterw, nosuid, nosymfollow, suiddir, sync, hflags. Only two bits are ever tested: `HMNT2_LOCAL` (0x2, rejected) and `HMNT2_EMERG` (0x4). | `hammer2_vfsops.c` (`hammer2_opts[]`, `hammer2_mount()`), `hammer2_mount.h` |
| F4 | The spec syntax is `dev[:dev...][@PFS]`. Volumes are split on `:` (`hammer2_ondisk.c:186`), up to `HAMMER2_MAX_VOLUMES` = 64. Without `@`, both the kernel and `mount_hammer2` default to PFS `DATA`. `f_mntfromname` is the caller's `from` string (`vfs_mountedfrom(mp, fspec)`). | `hammer2_vfsops.c`, `mount_hammer2.c` |
| F5 | The ro→rw update runs `hammer2_recovery()` (`hammer2_remount_impl()`). `MNT_UPDATE` is handled before the options are parsed. | `hammer2_vfsops.c` |
| F6 | mountroot passes `fstype`, `fspath`, `from`, `errmsg` and `ro`, plus the strings of `vfs.root.mountfrom.options`. `vfs_mountroot_wait_if_neccessary()` calls `namei()` on the device for every filesystem except zfs, nfs and p9fs. | `sys/kern/vfs_mountroot.c` |
| F7 | In mount(8), hammer2 is not in `use_mountprog()`, so it goes through the generic `nmount(2)` path. `ismounted()` compares `fs_spec` with `f_mntfromname` using `strcmp`. | `sbin/mount/mount.c` |
| F8 | fsck(8) execs `fsck_<type>` from `_PATH_SYSPATH` (`/sbin:/usr/sbin`). The checker contract uses `-p`, `-F` (a non-zero exit means "wants a foreground check") and `-B`. In `fsck_hammer2`, `-p` instead means "scan each PFS separately". | `sbin/fsck/fsck.c`, `fsck.8`, `fsck_hammer2.8` |
| F9 | Space is reclaimed only by bulkfree, which needs two passes. `hammer2 cleanup` runs bulkfree on every mounted HAMMER2 filesystem. DragonFly schedules it from `periodic/daily/161.clean-hammer2`; the port installs nothing equivalent. | `hammer2.8`, `cmd_cleanup.c`, DragonFly `etc/periodic/daily/161.clean-hammer2` |
| F10 | A snapshot is a new, writable PFS of type `MASTER`, subtype `SNAPSHOT`. It is made by flushing the PFS and copying its root inode. The default label is `<PFS>.YYYYMMDD.HHMMSS`, and names are limited by `HAMMER2_INODE_MAXNAME` (256). | `hammer2_ioctl.c:512`, `cmd_snapshot.c`, `hammer2_disk.h` |
| F11 | Defaults are LZ4 compression and xxhash64 checks. A PFS named `BOOT` gets `AUTOZERO` (no compression) from both `newfs_hammer2` and `pfs-create`. An LZ4 block is stored as a native-endian `int` length followed by a raw LZ4 block. `icrc32` is iSCSI CRC32C. | `mkfs_hammer2.c`, `hammer2_ioctl.c:311`, `hammer2_strategy.c`, `icrc32.c` |
| F12 | The volume header carries `fsid` (a UUID at offset 0x40), `volu_id` and `nvolumes`. Each PFS root carries `pfs_clid` and `pfs_fsid`. | `hammer2_disk.h` |
| F13 | libsa has no HAMMER2 support. The `file_system[]` table in `stand/efi/loader/conf.c` lists zfs, zstdfs, dosfs, ufs, cd9660, efihttp, tftp, nfs, gzip, bzip2 and xz. FreeBSD's `struct fs_ops` adds `fs_flags`, `fo_preload`, `fo_mount` and `fo_unmount` to DragonFly's. libsa already builds `sha256c.c` (from `sys/crypto/sha2`) and zlib inflate. Its `lz4.c` comes from `sys/cddl` and is excluded by rule 3. `struct devsw` provides `dv_init`, `dv_strategy`, `dv_open`, `dv_close`, `dv_ioctl`, `dv_print`, `dv_cleanup`, `dv_fmtdev`, `dv_parsedev` and `dv_match`. | `stand/libsa/Makefile`, `stand/libsa/stand.h` |
| F14 | ZFS is the template for a stacked loader device:<ul><li>`DEVT_ZFS`;</li><li>`probe_zfs_currdev()` in loader.efi;</li><li>`userboot_zfs_probe()` and `extract_currdev()` in userboot;</li><li>libsa `zfs.c`, which publishes `zfs_be_active`, `zfs_be_root` and `bootenvs_count`/`bootenvs[N]`.</li></ul>`getrootmount()` succeeds only when fstab has a `/` line. Otherwise (`error` stays 1) it falls back to `currdev`, but only when that starts with `zfs:`. The Lua BE code is ZFS-only: `core.switchBE()` builds a `zfs:` spec, sets `vfs.root.mountfrom` to it and sets `currdev` to it plus `:`; `core.bootenvIter()` and `core.bootenvDefault()` use `zfs_be_root` and `zfs_be_active`. | `stand/efi/loader/main.c`, `stand/userboot/userboot/main.c`, `stand/common/boot.c`, `stand/lua/core.lua`, `stand/lua/menu.lua` |
| F15 | loader.efi reads `LoaderEnv` (by default `/efi/freebsd/loader.env` on the ESP) and `NextLoaderEnv` before `find_currdev()`. The `NextLoaderEnv` UEFI variable is deleted on read, so it acts once. | `stand/efi/loader/main.c` (`read_loader_env()`) |
| F16 | DragonFly's boot reader `stand/lib/hammer2.c` is 973 lines, with BOOT2, LIBSTAND and TESTING variants. It reads only the BOOT PFS, looks up paths with `hammer2_dirhash()`, copies data with `bcopy` without decompressing, and does I/O through `dv_strategy()` with a call that matches libsa's signature. DragonFly registers it only in its BIOS loader. DragonFly PR #51 (UEFI support, uncompressed BOOT PFS) is still under discussion. | DragonFly `stand/` |
| F17 | Existing FreeBSD hooks:<ul><li>fstyp(8) already detects hammer2.</li><li>GEOM label classes exist for ufs, ext2fs, msdosfs, iso9660, ntfs, gpt and others.</li><li>`rescue` adds the zfs tools under `MK_ZFS`.</li><li>Kernel filesystem options use `opt_dontuse.h` (for example `EXT2FS`).</li><li>The kernel zlib files are marked `optional crypto \| geom_uzip \| mxge \| ddb_ctf \| gzio \| zfs \| zlib`.</li><li>`tools/test/stress2` and `contrib/pjdfstest` are in the tree.</li><li>`bhyveload -h host-path` boots a guest kernel from a host directory.</li><li>gpart knows the `dragonfly-hammer2` partition type.</li></ul> | FreeBSD main |
| F18 | Field report from the FreeBSD forum, October 2026. One user runs a FreeBSD 15.1 root on HAMMER2 in a bhyve guest, with a separate `/boot`. Another reports a panic on the first write on 14.5/arm64 with LZ4, and a hang at umount with compression off. The cause is unknown. | forums.freebsd.org thread 104036 |
| F19 | DragonFly's `makefs` HAMMER2 backend is `hammer2.c` (2381 lines) plus about 31.5k lines of kernel code rebuilt in userland under `usr.sbin/makefs/hammer2/`. | DragonFly `usr.sbin/makefs` |

## 3. Decisions

**D1 — In-tree and first-class.**
- Add `sys/fs/hammer2` and `sys/modules/hammer2`.
- Add the kernel option `HAMMER2`: declare it in `sys/conf/options` with `opt_dontuse.h`, list its files in `sys/conf/files`, and add `hammer2` to the zlib dependency list (F17).
- Add the src.conf knob `MK_HAMMER2`. It gates the module, the tools, the rescue entries and the loader support.
- Root systems compile HAMMER2 into the kernel, so the root filesystem driver always matches the kernel.

**D2 — Vendor model.**
- Import `src/` of kusumi/freebsd_hammer2 @3df307f, pristine, on a vendor branch, then merge it into the tree layout.
- Record the upstream commit in the merge commit.
- The first integration commit is the `vref()` fix (F2).

**D3 — Mount interface uses nmount(2) string options only.**
- Remove `hflags` from both the kernel and userland (F3).
- The grammar is `spec := vol (":" vol)* "@" pfs`.
- For compatibility, a spec without `@pfs` is still accepted and means `DATA` (F4). Either way, the kernel stores the canonical form, with `@pfs` always explicit, in `f_mntfromname`. That way mount(8)'s `strcmp` (F7) and fsck(8) always see the same name.
- The generic path of mount(8) becomes the only mount path, and `mount_hammer2` is removed.
- A new `hammer2(4)` page documents the spec and the options, as `ext2fs(4)` and `tmpfs(4)` do for theirs.

**D4 — mountroot device wait.** In `vfs_mountroot_wait_if_neccessary()`, for `hammer2`, derive the device list from the spec: split on `:` and strip `@pfs`. Wait for every device node, with the same timeout semantics as other filesystems. Keep the diff small and isolated so rebases on main stay cheap.

**D5 — Stable device names.** Add a GEOM label class, `g_label_hammer2.c`.
- It tastes the volume header and verifies its CRC.
- It publishes `/dev/hammer2id/<fsid>` for single-volume filesystems (`nvolumes == 1`, F12).
- With it, loader and kernel agree on a name without having to agree on disk numbering. This is the same idea as `ufsid`.

**D6 — Loader device class.**
- Add `DEVT_HAMMER2`, stacked on disk partitions, with the devspec `hammer2:<disk-dev>@<pfs>:` (for example `hammer2:disk0p2@ROOT:`).
- `dv_init` probes partitions. `dv_parsedev` and `dv_fmtdev` handle the spec. `dv_print` lists volumes and PFSes for `lsdev`.
- Add currdev probing hooks to loader.efi and userboot, mirroring ZFS (F14).
- The fs driver serves only `DEVT_HAMMER2` devices.

**D7 — Reader.**
- Create `stand/libsa/hammer2/`. Start from DragonFly's LIBSTAND variant (F16) and complete it with:
  - PFS lookup by name;
  - compression NONE, AUTOZERO, LZ4 and ZLIB;
  - check codes NONE, DISABLED, ISCSI32, XXHASH64 and SHA192;
  - symlinks, `stat` and `readdir`;
  - a clear error that refuses volumes with `nvolumes > 1`.
- Take LZ4 and xxhash from the same files as the kernel module (the `hammer2_lz4.c` decoder and `xxhash/xxhash.c`), CRC from `icrc32.c`, and SHA-256 and zlib from libsa (F13).
- A check mismatch returns EIO. The loader never loads unverified bytes from a checked block.

**D8 — Root spec.**
- When currdev is a `hammer2:` device, `getrootmount()` sets `vfs.root.mountfrom="hammer2:/dev/hammer2id/<fsid>@<pfs>"`. This is a new branch next to the ZFS one (F14).
- A HAMMER2 root has no `/` line in fstab, following the ZFS convention. So the fallback always runs, and a BE never carries a stale root spec.
- `rc.d/root` still remounts with `mount -uw /`, which works from statfs (F5, F7).

**D9 — PFS selection.**
- If the loader variable `hammer2_be` is set, use that PFS. It is persisted in the ESP's `loader.env` (F15).
- Otherwise use `ROOT`.
- If neither exists, stop at the prompt and list the PFSes. The loader never guesses.

**D10 — Userland in base.**
- Install `/sbin/hammer2`, `/sbin/newfs_hammer2` and `/sbin/fsck_hammer2`, plus `hammer2` and `fsck_hammer2` in `/rescue` under `MK_HAMMER2`.
- `fsck_hammer2` implements fsck(8)'s contract (F8):

  | Flag | Behavior |
  |---|---|
  | `-F` | exits 0, because crash recovery runs in the kernel at the rw mount (F5) |
  | `-p` | a bounded check of the volume headers, with fsck(8) exit codes |
  | `-B` | a bounded read-only check of the mounted filesystem |

  The full scan moves behind its own flags: rename today's `-p` to a letter that does not collide.
- New root filesystems are created with `newfs_hammer2 -L ROOT`. The default label stays `DATA`.

**D11 — Space reclamation.**
- Add `usr.sbin/periodic/etc/daily/1xx.clean-hammer2`, which runs `hammer2 cleanup`.
- Set `daily_clean_hammer2_enable="YES"` by default in `periodic.conf`. With the default off, the root would fill up silently (F9).

**D12 — Boot environments.**
- A BE is a PFS named `ROOT` or `ROOT.<name>`. This matches the default snapshot label in F10.
- Add a new tool, `hammer2be(8)`, with bectl-like verbs: `list`, `create [-e src] name`, `activate [-t] name`, `destroy`, `rename`, `mount` and `umount`.
- `activate` writes `hammer2_be="<pfs>"` to `/efi/freebsd/loader.env`, using a temp file, rename and fsync.
- `activate -t` writes a separate env file and points the `NextLoaderEnv` UEFI variable at it. This gives a one-shot boot (F15).
- In the loader, the HAMMER2 device class publishes `hammer2_be_active`, `hammer2_be_root` and `bootenvs_count`/`bootenvs[N]` (as devspecs).
- In Lua, the BE functions get a provider abstraction (zfs or hammer2), chosen by the currdev prefix. For hammer2, `core.switchBE()` sets `currdev` and unsets `vfs.root.mountfrom`, so D8 recomputes it.

## 4. Phases

**P0 — Import and build.**
- Do the vendor import (D2) into `sys/fs/hammer2`, `sys/modules/hammer2`, `sbin/{hammer2,newfs_hammer2,fsck_hammer2}` and the man pages. `mount_hammer2` is imported and then removed in P1.
- Apply the `vref()` fix (F2) and the D1 build plumbing.
- Build the harness (§5.1).
- Acceptance: `buildworld` and `buildkernel` with `options HAMMER2` on amd64 and arm64, the module loads, and G0 passes.

**P1 — Mount interface and mountroot.** Implement D3 and D4 and write `hammer2(4)`. Acceptance: G1.

**P2 — GEOM label class.** Implement D5. Acceptance: G2.

**P3 — Userland integration.** Implement D10 and D11. Acceptance: G3.

**P4 — Loader.**
- Implement D6, D7, D8 and D9.
- Register the filesystem and the device class in loader.efi and userboot.
- Add the build knob `LOADER_HAMMER2_SUPPORT`, tied to `MK_HAMMER2`.
- Acceptance: G4.

**P5 — Boot environments.** Implement D12. Acceptance: G5.

**P6 — Images and installer (after G4).**
- Implement `makefs -t hammer2`, built from the in-tree `sys/fs/hammer2` sources through a userland compat layer. Do not keep a second copy of the kernel code the way DragonFly does (F19).
- Installer contract for the GUI installer and manifest:
  1. create `efi` and `dragonfly-hammer2` partitions, plus swap;
  2. run `newfs_hammer2 -L ROOT`;
  3. install world and kernel into `@ROOT`;
  4. populate the ESP;
  5. write no `/` line to fstab;
  6. write `loader.env` only when a non-default BE is wanted.

## 5. Validation

### 5.1 Harness

Write these as scripts that drive raw bhyve:

- **Image builder:** `truncate`, `mdconfig`, `gpart`, `newfs_hammer2`, then `installworld` and `installkernel` with `DESTDIR=` pointing at the mounted PFS.
- **Kernel-only boot:** `bhyveload -h <DESTDIR>` with `vfs.root.mountfrom` set through `-e`. This tests the kernel and mountroot before the loader work exists (P0–P3).
- **UEFI boot:** `bhyve` with the EDK2 firmware `BHYVE_UEFI.fd`, from P4 on.
- **Kernels:** debug configs based on GENERIC with INVARIANTS and WITNESS, plus separate KASAN and KMSAN builds on amd64.
- **arm64:** first QEMU `virt` with EDK2, to reproduce F18, then real arm64 hardware.

### 5.2 Suites

- **Functional:** pjdfstest (`contrib/pjdfstest`), fsx, and the stress2 filesystem scenarios (`tools/test/stress2`).
- **Crash consistency:** a workload writes and fsyncs marker files, and `bhyvectl --destroy` kills the VM at a random point. After each kill:
  - the volume mounts;
  - the full `fsck_hammer2` scan is clean;
  - every fsync'd marker is intact.
- **Space:**
  - fill the volume to ENOSPC;
  - recover with `hammer2 emergency-mode-enable`, a delete and a bulkfree;
  - run bulkfree under concurrent load.
- **Loader reader:**
  - A host build of the reader (TESTING-style) reads every file of the reference images in every compression and check combination. Compare the SHA-256 of each file with what the kernel reads.
  - Fuzz the host build with corrupted images using libFuzzer. The only acceptable outcome is an error: no crash, no hang.
- **Interop:** images written on FreeBSD pass DragonFly's `fsck_hammer2` and mount on DragonFly in a VM, and the reverse.
- **Soak:** run `buildworld -j` and package builds on a HAMMER2 root, with periodic bulkfree active.
- **Bare metal:** a final run on the dedicated disk (rule 8).

### 5.3 Gates

The numbers are defaults; tune them if needed.

**G0 — Baseline on the unmodified vendor code (only the `vref()` fix applied).** Run the 5.2 matrix:
- pjdfstest;
- fsx for 24 h;
- the stress2 filesystem scenarios for 24 h under INVARIANTS and WITNESS;
- 500 iterations of the crash loop;
- an attempt to reproduce F18 on arm64.

If any run shows a panic, corruption or an fsck error, fix the vendor code (separate commits, rule 5) before P1.

**G1 — Root mount through `bhyveload -h`,** with `vfs.root.mountfrom="hammer2:/dev/vtbd0p1@ROOT"` and no options:
- 100 reboot cycles;
- 500 clean iterations of the crash loop;
- `mount -a` is idempotent, with no double mounts;
- `f_mntfromname` is canonical.

**G2 — Device name.** `/dev/hammer2id/<fsid>` appears on taste, disappears on removal, and works as the root spec.

**G3 — Userland:**
- with a non-zero `passno`, fsck(8) preen and background modes follow the contract;
- `/rescue/hammer2` is usable in single-user mode;
- the periodic cleanup frees a measurable amount of space.

**G4 — Native UEFI boot** from the ESP plus a single HAMMER2 partition with an LZ4 root:
- `lsdev` shows the volume and its PFSes;
- flipping one bit in a kernel data block makes the loader refuse that file;
- the reader suites and the fuzzing are clean.

**G5 — BE lifecycle:**
1. create a BE;
2. `activate -t` it;
3. boot into it once;
4. confirm the next boot returns to the previous BE automatically;
5. `activate` it permanently;
6. roll back after a deliberately broken upgrade.

The loader menu lists and switches BEs with ZFS compiled out.

## 6. To verify, not assume

- **V1** KPI drift at runtime on 16-CURRENT beyond F2 (so far only syntax-checked).
- **V2** The root cause of F18 (arm64, LZ4 write path).
- **V3** How `NextLoaderEnv` behaves as a one-shot on bhyve's EDK2 and on the bare-metal firmware (F15).
- **V4** Consistency guarantees when snapshotting a busy, live root (F10 only says flush plus inode copy).
- **V5** Whether `iscsi_crc32()` can be replaced by the kernel's CRC32C. Only with bit-exact test vectors.
- **V6** Write atomicity of `loader.env` updates on the FAT ESP (D12).
- **V7** The character set the kernel accepts in PFS labels, which limits BE names (D12).
- **V8** Bulkfree runtime and memory use on large volumes, and its impact on interactive use.

## 7. Deferred

- **BIOS boot:** needs a HAMMER2 reader inside `gptboot`. DragonFly has a boot2 variant (F16). UEFI hardware does not need it.
- **Multi-volume root (F4):** the loader would have to assemble volumes across devices.
- **HyperBSD follow-on:** one PFS per jail or domain, with snapshot-based templates.

## 8. Pinned sources

- kusumi/freebsd_hammer2 @3df307f — https://github.com/kusumi/freebsd_hammer2
- FreeBSD main 5ddfe1e (1600031) and stable/15 8b74781 — https://github.com/freebsd/freebsd-src
- DragonFly master 7ee46dd — https://github.com/DragonFlyBSD/DragonFlyBSD
- DragonFly PR #51 — https://github.com/DragonFlyBSD/DragonFlyBSD/pull/51
- FreeBSD ports `filesystems/hammer2` (2026-11-21) — https://github.com/freebsd/freebsd-ports/tree/main/filesystems/hammer2
- Forum thread — https://forums.freebsd.org/threads/root-on-hammer2.104036/
</pasted_content id="3d2e">
