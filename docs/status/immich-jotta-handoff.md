<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: docs/status/immich-jotta-handoff.md % -->
<!-- %ccm_git_object_id: docs/status/immich-jotta-handoff.md@237 % -->
<!-- %ccm_git_commit_date: 2026-11-29 12:31:45 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: nov doc update % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
# Handoff — Immich/Jotta backup and Nextcloud rebuild

**Written:** 2026-11-08
**Status:** investigation complete and reviewed. **Step 1 was executed 2026-11-08** and is
verified: group `tt-ai-storage` + setgid applied to `/gallery/immich/pics`, canary written by
`immich_server-dev1` came back `root:tt-ai-storage` and was readable as `mpegg-adm`. Folder
added to Jotta as backup `pics` with `thumbs` and `encoded-video` ignored; transfer running at
4,143 files / 20.16 GiB. **The corrupt script in §1 is still present** — remove it.
Steps 2 onward (§5) remain unimplemented.
**Read this first in a new session.** Do not re-run discovery; it is already captured.

---

## 0. Read these, in this order

| Document | Contains |
| --- | --- |
| [`docs/investigations/nextcloud-and-gallery-state.md`](../investigations/nextcloud-and-gallery-state.md) | Measured ground truth with the exact commands used to reproduce it |
| [`plans/immich-backup-permissions.md`](../../plans/immich-backup-permissions.md) | Permission options A–F, the decision, and the corrected facts about Immich non-root |
| [`plans/photo-archive-jotta-coverage.md`](../../plans/photo-archive-jotta-coverage.md) | Why hashes should not become filenames; the three kinds of duplication; the retire-a-mechanism strategy |
| [`plans/nextcloud-storage-and-jotta.md`](../../plans/nextcloud-storage-and-jotta.md) | Nextcloud clean-rebuild plan onto the ZFS array |

---

## 1. ⚠️ Known-broken file — remove before doing anything

```
scripts/immich-backup-perm-fix.sh
```

This file is **corrupt, executable, and committed to the working tree**. It was produced
by a bad write, not by a design flaw, and it is not salvageable by patching:

- `as_uploader_readable()` (line ~126) contains **preflight logic**, not its own body.
- `preflight()` is called at line ~324 but is **never defined** — the dry-run fails with
  `preflight: command not found`.
- It references `$TARGET` throughout while defining `GALLERY_ROOT` at line 72.
- `DO_CANARY` is used at line ~148 but never defined.
- Its header claims modes are applied **additively** while the code ran absolute
  `chmod 2755` / `0644`.

```bash
rm scripts/immich-backup-perm-fix.sh
```

Nothing references that path. **Do not run it, including `--apply`.** A script that
recursively `chmod`s the only copy of the photos is not something to test on faith.

---

## 2. Owner decisions already made — do not re-litigate

1. **Immich is now the sole photo store.** OneDrive and Google Drive are no longer used,
   so reliable offsite backup of Immich assets is **top priority**.
2. **Immich backup is Project 1.** Nextcloud is Project 2. `/gallery/shares` is
   Project 3, explicitly "a separate project".
3. **Nextcloud: discard the existing instance.** "Nothing worth keeping." Clean rebuild
   against host Postgres. No `occ db:convert-type`, no migration, no downtime window.
4. **Immich permissions: do step 1 only** (group + setgid). Step 2 (rootless container)
   is **deferred** to its own change window.
5. **Do not use content hashes as filenames.** Confirmed in
   [`plans/photo-archive-jotta-coverage.md`](../../plans/photo-archive-jotta-coverage.md) §3.
6. **Root is restricted.** All privileged work must be in **one** sudo invocation. The
   owner will run sudo more than once across a project, but not a chain of `sudo`
   commands in a row. Validate arguments *before* escalating so a typo never prompts.
7. **Owner stopped the session** during script implementation. Do not resume
   implementation without an explicit new instruction.

---

## 3. Measured facts (verified 2026-11-08)

### The array is ZFS, not mdadm

The owner's description — "two mirrored 4TB disks with one on standby" — is **correct**.

```
pool: gallery   state: ONLINE
  mirror-0   two 4 TB WDC WD40EFRX   (WD-WCC4E1021051, WD-WCC4E1235366)
  spares     one 4 TB WDC WD40EFRX   (WD-WCC4EHJF6EEZ)  AVAIL
```

- 3.62 T raw, **620 G used, 2.91 T available**, 16 % capacity, dedup 1.00x.
- Last scrub 2026-10-11, `repaired 0B`, 0 errors.
- Mount options: `rw,noatime,xattr,noacl,casesensitive` ← **`noacl` matters, see §6**.

| Dataset | Used |
| --- | --- |
| `gallery` | 104 K (root dataset) |
| `gallery/immich` | 68.1 G |
| `gallery/shares` | 552 G |
| `gallery/shares/mpegg` | 480 G |
| `gallery/shares/dsone` | 71.2 G |
| `gallery/shares/sdow` | 96 K |

There is **no `gallery/nextcloud` dataset yet.**

**The 4 TB spare adds no capacity.** It only joins automatically if a mirror member
fails. Growth means restructuring to RAIDZ — a separate project.

### Immich: 69 G on disk, only 19 G irreplaceable

`/gallery/immich/pics` = 69 G:

| Subtree | Size | Needed offsite |
| --- | --- | --- |
| `upload/` | **19 G** | **yes** — originals live here |
| `encoded-video/` | 38 G | no — regenerable transcodes |
| `thumbs/` | 11 G | no — regenerable |
| `backups/` | 1.9 G | **yes for the first cut** — Immich's own DB dump |
| `library/` | 1.0 K | empty |
| `profile/` | 1.0 K | empty |

Containers, all healthy and up 2 days: `immich_server-dev1` (`immich-server:v3`),
`immich_postgres-dev1`, `immich_machine_learning-dev1`, `immich_redis-dev1`.
Note the underscore in the server container name — `immich_server-dev1`, not a hyphen.

Immich's nightly DB dump **is working**: 14 rotating dumps of **137 MB each**
(`immich-db-backup-<date>-v3.0.0-pg14.19.sql.gz`), ~1.9 G total.

### Current permissions — readable by accident

```
drwxrwxrwx mpegg-adm:mpegg-adm   /gallery/immich/pics
drwxr-xr-x root:root             /gallery/immich/pics/upload   (and every sibling)
-rw-r--r-- root:root             .../upload/<uuid>/ce/7a/....jpg
```

`mpegg-adm` (uid 1000, member of `tt-ai-storage` gid 1006) can read everything, but
**only because files are world-readable**. Immich writes as root because the compose sets
no `user:`. This is not a designed grant.

### Jotta: unlimited, healthy, and blind to `/gallery`

```
Account : mpegg@hotmail.com on Jottacloud
Usage   : 11.38TiB / ( Unlimited )
Device  : monolith
Sync is not enabled
```

`jottad` is active (user unit, runs as `mpegg-adm`). Current continuous backup set:
`mealie` 8 files / 140.18 MiB, `thunderbird` 31 / 10.63 GiB, `tt-keys` 2 / 10.20 KiB,
`tthealth` 8 / 98.94 MiB. **Nothing under `/gallery`. Nothing for Nextcloud.**

`/mnt/ai_storage/backups/` contains: `mealie`, `thunderbird`, `tt-keys`, `tthealth`
(`tt-backup:tt-ai-storage 2750`).

**`jotta-cli ignores` exists** and was initially reported wrong in an earlier draft:

```
jotta-cli ignores add --pattern PATTERN --backup BACKUP
jotta-cli ignores test --pattern --path
```

Patterns are relative to the backup root and support `*` / `**`.

### Nextcloud: a dead-end install on SQLite

| Property | Value |
| --- | --- |
| Container | `nextcloud-dev1`, `nextcloud:latest`, up 2 days, `0.0.0.0:3230->80` |
| Compose project dir | `/srv/dev1/nextcloud/docker` |
| Version | 32.0.5.0, `installed: true` |
| **Database** | **`dbtype => sqlite3`**, `owncloud.db` 3.1 MB |
| `datadirectory` | `/var/www/html/data` |
| `overwrite.cli.url` | `http://nextcloud.termitetowers.ca` — **http, not https** |

The host Postgres database `nextcloud` exists but is virgin: **7,607 kB, 0 backends,
164,378 xact_commit, 0 tuples inserted ever.** The container carries `POSTGRES_*` env
vars, but Nextcloud's entrypoint only reads those at *install* time and this instance was
installed before they existed — they are dead configuration.

**The bind mount is the whole web root**, not the data dir:

```
bind /mnt/ai_storage/nextcloud/data        -> /var/www/html          rw
bind /mnt/ai_storage/nextcloud/config      -> /var/www/html/config   rw
bind /mnt/ai_storage/nextcloud/custom_apps -> /var/www/html/custom_apps rw
```

So real user data is at `/mnt/ai_storage/nextcloud/data/data/`:

| Path | Size | Files |
| --- | --- | --- |
| `data/nextcloud.log` | **2.8 G** | 1 |
| `data/mpegg` | 55 M | 64 |
| `data/mpegg-adm` | 55 M | 64 |
| `data/appdata_oc8c6sq02arn` | 19 M | — |

**Total user content: 110 MB in 128 files.** The discard decision is safe on numbers.
The 2.8 G unrotated log must be dealt with before any backup copies the tree.

`infra/docker/env/nextcloud.env` is a **0-byte file**; only the `.example` has content.

### Photo archive bookkeeping (`ttphoto_dev1`)

| Fact | Value |
| --- | --- |
| Rows in `images` | **18,835** |
| Tracked bytes | **127 GB** (avg 7,048 kB/file) |
| Distinct `image_hash` | 18,825 — **5 duplicate groups only**, all test artefacts in `003_Owen\backup` plus one genuine `(2).jpg` pair |
| `file_backups` success rows | **603**, all between 2026-05-24 and 2026-06-14, nothing since |

So the archive is **not** carrying 400 G of internal duplicates. The real gap is that
**480 G sits on disk in `shares/mpegg` versus 127 G tracked** — ~353 G is not in the
database at all, and how much is already in Jotta's **Archive** area is unmeasured.

---

## 4. Corrections to earlier claims — do not repeat these mistakes

1. **Immich DOES officially support non-root.** Its FAQ has *"How can I run Immich as a
   non-root user?"*, and the TrueNAS guide says it "can be run as any user and group".
   An earlier draft of this work claimed otherwise and was wrong. Requirements: set
   `user:` on each service, read/write on all mounts including `UPLOAD_LOCATION` and
   `/cache`, and **top-level `volumes:` must become bind mounts** (the compose declares
   a named volume `model-cache:` that would have to change).
2. **`jotta-cli ignores` exists.** An earlier draft said there was no reliable CLI
   exclude and proposed enumerating leaf folders. Use `ignores` instead.
3. **The archive is not full of duplicates.** See §3 — 5 groups in 18,835 files.
4. **Root writes the Immich dir only because no `user:` is set.** It is a default, not a
   requirement.

---

## 5. Recommended next step — NOT yet approved, NOT executed

**Project 1, step 1: Immich permission fix.** It is three commands, and a proportionate
script is ~50 lines, not 346. Use **additive** modes so nothing already set is stripped:

```bash
chgrp -R tt-ai-storage /gallery/immich/pics
find /gallery/immich/pics -type d -exec chmod g+s,g+rx {} +
find /gallery/immich/pics -type f -exec chmod g+r {} +
```

Then assert, don't assume:

```bash
# write through the container; expect root:tt-ai-storage
docker exec immich_server-dev1 sh -c 'echo probe > /data/.jotta-perm-canary'
stat -c '%A %U:%G %n' /gallery/immich/pics/.jotta-perm-canary
# read it as the uploader identity, NOT as root
runuser -u mpegg-adm -- test -r /gallery/immich/pics/.jotta-perm-canary && echo READ-OK
docker exec immich_server-dev1 rm -f /data/.jotta-perm-canary
```

If `stat` still shows `root:root`, the setgid bit did not take — fix that **before**
adding the folder to Jotta.

**Then, unprivileged, no sudo.** The order matters: `jotta-cli add` can trigger a scan
that would start uploading 49 G of thumbs and transcodes before the ignores exist.

```bash
jotta-cli add /gallery/immich/pics
jotta-cli pause pics                        # before any auto-scan uploads
jotta-cli ignores test --pattern thumbs        --path thumbs/ab/cd/x.jpg
jotta-cli ignores test --pattern encoded-video --path encoded-video/ab/cd/x.mp4
jotta-cli ignores add --pattern thumbs        --backup pics
jotta-cli ignores add --pattern encoded-video --backup pics
jotta-cli resume pics && jotta-cli scan pics
jotta-cli status
```

First cut uploads **≈21 G** (`upload/` 19 G + `backups/` 1.9 G), excludes **49 G**.
`backups/` is included deliberately: it is the index that makes opaque UUID files
restorable. Swap it out for an encrypted `backup-immich.sh` `pg_dump | age` later.

**Rollback for step 1:** `chgrp -R root` and `find … -type d -exec chmod g-s {} +`. No
data moves.

---

## 6. Hazards a fresh session will otherwise trip on

- **`/gallery` is mounted `noacl`.** POSIX ACLs — the pattern used on `/mnt/ai_storage` —
  **cannot** be used. `setfacl` will fail. The mechanism is **setgid + group**. Do not
  "fix" a script by adding ACLs unless `acltype=posixacl` is set on the dataset and
  remounted (option C in the permissions plan).
- **The Jotta permissions trap.** `jottad` uploads as `mpegg-adm`, who is in
  `tt-ai-storage` but **not** in `tt-backup`. A file that is neither group
  `tt-ai-storage` nor otherwise readable by `mpegg-adm` is **silently never uploaded** —
  `jotta-cli status` keeps listing the folder and `~/.jottad/jottabackup.log` says
  nothing. Documented in [`infra/backups/README.md`](../../infra/backups/README.md:245).
- **Never use absolute `chmod 2755`/`0644` on a live tree.** It strips bits other things
  may depend on. Use additive `g+s,g+rx` / `g+r`.
- **Do not tighten world bits** to `2750`/`0640` until the **Image Tag API user on ports
  3410-3412** is identified. If it runs as a non-root account outside `tt-ai-storage`,
  tightening breaks tagging without breaking Immich.
- **`docker exec` into these containers is root.** Verifying readability as root proves
  nothing about `jottad`.
- **The Nextcloud bind mount is the whole web root**, not `data/`. Changing the compose
  mount target requires updating `datadirectory` too.
- **Do not delete anything from Jotta Archive** until coverage is proven from
  `image_hash` + `file_backups`. Today those Archive copies are the only verified offsite
  copy of those bytes.
- **A 2 TB-ish lesson:** `file_backups` shows 603 uploads in a 3-week window in mid-2026
  then stopped, and `Sync is not enabled`. The assumption "the old photos are already in
  Jotta" is **unproven**. Enumerate `jotta-cli ls --json archive/` before planning
  exclusions — you cannot exclude duplicates you have not counted.

---

## 7. Open questions (unanswered)

1. What is the **~353 G** under `shares/mpegg` that `images` does not track? Un-renamed
   scans needing canonicalisation, or unrelated data?
2. **How much is already in Jotta `archive/`,** and under which device? Decides whether
   the pool↔Archive duplication is 400 G or 40 G.
3. Which account runs the **Image Tag API** on 3410-3412?
4. Confirm `nextcloud.analacres.ca` as the hostname, and whether to keep
   `nextcloud.termitetowers.ca` as a redirect (current vhost is on **443** with the
   `termitetowers.ca-0001` cert; the analacres family shares TLS listener **3261**).
5. Is `gallery/shares/dsone` a separate dataset mounted into `PhotoArchive/002_Dianne`?
   It appears to be — the archive tree is assembled from several datasets, which affects
   per-dataset quotas and snapshots.

---

## 8. Working agreement observed in this session

- Prefer **small, single-purpose scripts** with **one `sudo` prompt**, arguments validated
  before escalation. House precedent:
  [`scripts/www-relocate-to-srv.sh`](../../scripts/www-relocate-to-srv.sh:128),
  [`scripts/deploy-analacres-hosts.sh`](../../scripts/deploy-analacres-hosts.sh:101)
  (`exec sudo -- "$0" "$@"`).
- **Do not expand a 3-command change into a large program.** The 346-line script is what
  caused this session to stall.
- Prefer **factual, verified** statements over plausible ones. Two claims in the planning
  drafts were wrong and had to be corrected (§4); both were checkable in Immich's own docs.
- Owner will halt work explicitly. When that happens, stop; do not continue to "just
  finish" the current step.
