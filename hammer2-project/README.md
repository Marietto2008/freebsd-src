# HAMMER2 as a native root filesystem for FreeBSD 16: project material

This directory holds the material produced while developing the `hammer2-root` branch: the test-bench scripts, the
reports for each gate and the test plans. The source changes themselves are the commits of this branch.

Start with the project summary: `rapporti/summary-HAMMER2-20261203-en.md` (English) or
`rapporti/sintesi-HAMMER2-20261203.md` (Italian). Most of the other documents are in Italian.

GELI, BIOS boot and gmirror under the root (6 December, short, English): `rapporti/GELI-BIOS-mirror-20261206-en.md`.

Fixes of 7 and 8 December (automatic bulkfree, space used by small writes, S_ISGID, ctime, DragonFly fixes, I/O size,
duplicated code; short, English): `rapporti/fixes-20261207-en.md`.

| Directory | Contents |
| --- | --- |
| `rapporti/` | Reports for gates G0-G5 and P6, the soak and DragonFly interop reports, the original brief, design reviews (`per-Opus/`, `da-Opus/`) and the durability report prepared for DragonFly (`per-DragonFly/`, not yet sent) |
| `banco/` | Test bench: bhyve VM launchers, crash loop, reboot loop, soak, makefs image builders, interop with DragonFly, sanitizer kernel configs (`conf/`) |
| `registri/` | Only the plans and the written predictions of each test campaign (`PIANO-*`, `PREVISIONI-*`, `PROGETTO-*`); the raw logs (about 1.4 GB) are not included |

Notes:

- The scripts were written for one specific host and its paths (`/mnt/linuxulator2/vm/hammer2`, `/mnt/ada2p2`);
  they need adapting before use elsewhere.
- Private data has been replaced: the VM address is the documentation address `192.0.2.60`, the dedicated test
  disk's ident is `<DISK-IDENT>`, the SSH key path is `$HOME/.ssh/id_ed25519.pub`.
- Destructive tests run only on disk images, md(4) devices or a dedicated disk whose ident is checked first.
