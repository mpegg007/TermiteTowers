<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: docs/investigations/nextcloud-and-gallery-state.md % -->
<!-- %ccm_git_object_id: docs/investigations/nextcloud-and-gallery-state.md@237 % -->
<!-- %ccm_git_commit_date: 2026-11-29 12:31:45 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: nov doc update % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
# Investigation — Nextcloud current state and the gallery array

**Date:** 2026-11-08
**Host:** monolith
**Purpose:** establish ground truth before promoting Nextcloud to a real service and
extending Jotta coverage to the photo library. Feeds
[`plans/nextcloud-storage-and-jotta.md`](../../plans/nextcloud-storage-and-jotta.md).

All commands below are read-only. Nothing was changed.

---

## 1. The gallery array is ZFS, not mdadm — and it already matches the brief

```
zpool status
  pool: gallery
 state: ONLINE
  scan: scrub repaired 0B in 01:20:02 with 0 errors on Sun Oct 11 01:44:03 2026
config:
	NAME                                          STATE     READ WRITE CKSUM
	gallery                                       ONLINE       0     0     0
	  mirror-0                                    ONLINE       0     0     0
	    ata-WDC_WD40EFRX-68WT0N0_WD-WCC4E1021051  ONLINE       0     0     0
	    ata-WDC_WD40EFRX-68WT0N0_WD-WCC4E1235366  ONLINE       0     0     0
	spares
	  ata-WDC_WD40EFRX-68WT0N0_WDC4EHJF6EEZ       AVAIL
errors: No known data errors
```

| Property | Value |
| --- | --- |
| Topology | **mirror-0, two 4 TB WDC WD40EFRX**, one 4 TB drive in `spares` marked `AVAIL` |
| Raw / usable | 3.62 T raw, **2.91 T available**, 620 G allocated, 16 % capacity |
| Health | ONLINE, last scrub 2026-10-11, 0 errors |
| Mount options | `rw,noatime,xattr,noacl,casesensitive` |
| Compression / dedup | pool `CAP 16%`, `DEDUP 1.00x`; per-dataset settings not yet inspected |

The owner's description — "two mirrored 4TB disks with one on standby" — is **correct**.
This is a ZFS 2-way mirror with a hot spare, not RAIDZ.

**Capacity consequence worth stating plainly:** a 2-way mirror cannot be grown by
adding the spare or any further disk. The `AVAIL` spare only joins automatically when a
mirror member fails; it adds no capacity. Any growth means restructuring the pool
(RAIDZ1/2 or a bigger mirror), which is a separate project.

### Datasets

```
NAME                   USED  AVAIL  REFER  MOUNTPOINT
gallery                620G  2.91T   104K  /gallery
gallery/immich        68.1G  2.91T  68.1G  /gallery/immich
gallery/shares         552G  2.91T   104K  /gallery/shares
gallery/shares/dsone  71.2G  2.91T  71.2G  /gallery/shares/dsone
gallery/shares/mpegg   480G  2.91T   480G  /gallery/shares/mpegg
gallery/shares/sdow     96K  2.91T    96K  /gallery/shares/sdow
```

There is **no `gallery/nextcloud` dataset yet** — Phase 1 creates it.

---

## 2. Immich: the library is 69 G, and only 21 G of it is irreplaceable

Immich is healthy: `immich_server-dev1` on `ghcr.io/immich-app/immich-server:v3`,
`immich_postgres-dev1`, `immich_machine_learning-dev1`, `immich_redis-dev1`, all up two
days and healthy.

```
du -sh /gallery/immich/pics/*      (total 69G)
```

| Subtree | Size | Irreplaceable | Note |
| --- | --- | --- | --- |
| `upload/` | **19 G** | **yes** | original assets live here, not in `library/` |
| `encoded-video/` | 38 G | no | transcodes, regenerable |
| `thumbs/` | 11 G | no | thumbnails, regenerable |
| `backups/` | 1.9 G | yes, but replaceable | Immich's own DB dumps |
| `library/` | 1.0 K | — | empty |
| `profile/` | 1.0 K | — | empty |

**Answer to "should I back up all Immich photos to Jotta": the actual upload is ~19 G,
not terabytes.** The 38 G of `encoded-video` and 11 G of `thumbs` are derivative and
should never be uploaded. This makes full coverage trivially affordable — the whole
discussion of headroom, throttled backfill and "new assets only" is moot.

### Immich's own DB dumps are already running

`backups/` holds 14 rotating daily dumps, `immich-db-backup-<date>-v3.0.0-pg14.19.sql.gz`,
**137 MB each**, ~1.9 G total. The job is enabled and working; that is a useful
restore point and nothing needs building for it.

137 MB/dump is a real amount of churn to push to the cloud daily, and each new filename
is a new file to Jotta, so 14 rotating dumps become a stream of uploads with deleted
copies retained for Jotta's grace period. Phase 3 should decide deliberately whether
these go to Jotta or whether the house `pg_dump | age` pattern covers the Immich
database instead.

### Permissions: readable by accident, not by design

```
drwxrwxrwx mpegg-adm:mpegg-adm  /gallery/immich/pics
drwxr-xr-x root:root            /gallery/immich/pics/upload        (and every sibling)
-rw-r--r-- root:root            .../upload/<uuid>/ce/7a/ce7aefaa-....jpg
```

`mpegg-adm` **can** read everything under `pics`, so `jottad` will upload it. But it
works because files are **world-readable `root:root 0644`**, not because of the
`tt-ai-storage` group contract that every other backup folder in this house satisfies.
That is fragile — if the Immich container is ever changed to write `0640` or `0700`,
uploads stop silently while `jotta-cli status` still reports the folder as present.
It also makes the entire photo library world-readable on the host, which is wider than
necessary on a single-user box but is not what this investigation was scoped to change.

---

## 3. Nextcloud: installed, working, and on SQLite

| Property | Value |
| --- | --- |
| Container | `nextcloud-dev1`, `nextcloud:latest`, **Up 2 days**, `0.0.0.0:3230->80` |
| Compose project | `nextcloud-dev1`, working dir `/srv/dev1/nextcloud/docker` |
| Version | **32.0.5.0**, `installed: true`, `maintenance: false`, `needsDbUpgrade: false` |
| **Database** | **`dbtype => sqlite3`** — `owncloud.db`, 3.1 MB |
| `datadirectory` | `/var/www/html/data` |
| `overwrite.cli.url` | `http://nextcloud.termitetowers.ca` — note **http**, not https |

The earlier inference holds: Nextcloud is on **SQLite inside the bind mount**, and the
host Postgres database `nextcloud` (7.6 MB, zero row inserts ever) was created and never
used. The container *does* carry `POSTGRES_DB`, `POSTGRES_HOST`, `POSTGRES_PORT`,
`POSTGRES_SCHEMA`, `POSTGRES_USER`, `POSTGRES_PASSWORD` env vars, but the Nextcloud
entrypoint only consumes those at **install** time, and this instance was installed
before they were set. They are dead configuration.

### The bind mount is wider than it looks

`docker inspect` shows a single directory mount:

```
bind /mnt/ai_storage/nextcloud/data -> /var/www/html rw=true
bind /mnt/ai_storage/nextcloud/config -> /var/www/html/config rw=true
bind /mnt/ai_storage/nextcloud/custom_apps -> /var/www/html/custom_apps rw=true
```

So the host path named "data" is the **entire web root**, not the user data directory.
Real user data lives at `/mnt/ai_storage/nextcloud/data/data/`, and the app trees
(`apps/`, `core/`) sit beside it on NVMe.

### There is almost no user data

Measured inside the container:

| Path | Size | Files |
| --- | --- | --- |
| `data/nextcloud.log` | **2.8 G** | 1 |
| `data/mpegg` | 55 M | 64 |
| `data/mpegg-adm` | 55 M | 64 |
| `data/appdata_oc8c6sq02arn` | 19 M | — |
| `data/owncloud.db` | 3.1 M | 1 |

Total user content across both accounts is **110 MB / 128 files**. The discard decision
is safe on the numbers, not just on the description.

**`nextcloud.log` is 2.8 G of the 2.9 G "data" directory.** Logging is at a level that
writes continuously and nothing rotates it — the largest single files in the instance
are all application and log artefacts, not user files. Any backup that copies the
web root would upload 2.8 G of log for every 110 MB of actual content. This must be
fixed before the backup layer exists, or it will be paid for forever.

---

## 4. Jotta: unlimited, healthy, and blind to the photo library

```
 Account   : mpegg@hotmail.com on Jottacloud
 Usage     : 11.38TiB / ( Unlimited )
 Device    : monolith
```

`jottad` is **active**. Current continuous-backup set:

| Path | Files | Size | Status |
| --- | --- | --- | --- |
| `/mnt/ai_storage/backups/mealie` | 8 | 140.18 MiB | Up to date 2026-11-07 20:43 |
| `/mnt/ai_storage/backups/thunderbird` | 31 | 10.63 GiB | Up to date 2026-11-07 20:44 |
| `/mnt/ai_storage/backups/tt-keys` | 2 | 10.20 KiB | Up to date 2026-11-07 20:44 |
| `/mnt/ai_storage/backups/tthealth` | 8 | 98.94 MiB | Up to date 2026-11-07 20:43 |

**Nothing under `/gallery` is backed up. Nothing for Nextcloud.** Existing directories
in `/mnt/ai_storage/backups/`: `mealie`, `thunderbird`, `tthealth`
(`tt-backup:tt-ai-storage 2750`), `tt-keys` — no `immich`, no `nextcloud`.

### Correction to the plan: `jotta-cli ignores` does exist

The plan claimed Jotta has no reliable CLI exclude and that the only way to skip
`thumbs/` and `encoded-video/` was to add leaf folders individually. That was wrong:

```
jotta-cli ignores add --pattern PATTERN --backup BACKUP
jotta-cli ignores test --pattern --path      # test a pattern without applying it
```

Patterns are **relative to the backup root**, support `*` and `**`, and can be scoped to
one backup with `--backup`. So the correct approach is to add `/gallery/immich/pics`
once and ignore the derivative subtrees, which is more maintainable than an enumeration
of leaf folders that silently misses any path Immich adds later.

---

## 5. What this changes in the plan

| Plan item | Was | Now |
| --- | --- | --- |
| D5 excludes | enumerate leaf folders and skip `thumbs`/`encoded-video` | **`jotta-cli add` the one root, then `jotta-cli ignores add --pattern`**; verify each with `ignores test` |
| D6/D7 headroom | gate the backfill on an unknown Jotta quota | **no gate needed** — account is Unlimited; the originals are 19 G |
| D6 backfill order | phased, throttled, oldest-first | still orderly, but no capacity risk; `encoded-video`/`thumbs` exclusion does the real saving |
| Guestimate of photo volume | unknown, possibly TBs | **19 G of originals**, 69 G total on disk |
| Immich DB dumps | include `backups/` in Jotta | **decide deliberately** — 137 MB/day of churn vs the house `pg_dump \| age` pattern |
| Nextcloud log | not known | **2.8 G and unrotated — fix before building the backup** |
| ZFS restructure | noted as separate project | unchanged, but now quantified: 2-way mirror, spare adds no capacity, 2.91 T free |

## 6. Reproducing this

```bash
# array
zpool list && zpool status && zfs list -o name,used,avail,refer,mountpoint
df -hT /gallery /mnt/ai_storage && mount | grep gallery

# immich
du -sh /gallery/immich/pics/* | sort -h
stat -c '%A %U:%G %n' /gallery/immich/pics /gallery/immich/pics/*
ls -lah /gallery/immich/pics/backups | head

# nextcloud
docker inspect nextcloud-dev1 --format '{{range .Mounts}}{{.Source}} -> {{.Destination}}{{println}}{{end}}'
docker exec -u www-data nextcloud-dev1 php occ status
docker exec nextcloud-dev1 grep -E 'dbtype|datadirectory' /var/www/html/config/config.php
docker exec nextcloud-dev1 du -sh '/var/www/html/data/'* | sort -h

# jotta
systemctl --user is-active jottad
jotta-cli status
jotta-cli ignores --help
```
