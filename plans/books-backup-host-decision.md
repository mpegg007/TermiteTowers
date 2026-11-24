<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: plans/books-backup-host-decision.md % -->
<!-- %ccm_git_object_id: plans/books-backup-host-decision.md:227 % -->
<!-- %ccm_git_commit_date: 2026-11-23 20:31:37 -0500 % -->
<!-- %ccm_git_commit_author: Matthew Pegg % -->
<!-- %ccm_git_commit_message: feat(backups): plan books backup and add Jottacloud prototype % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
# Books Backup — Host Placement Decision

## Recommendation

Run the books backup on **monolith**, reading the Windows library through a
**read-only CIFS mount** of `//192.168.4.63/media.tt.omp`.

ABS state comes from Audiobookshelf's own daily `.audiobookshelf` backup, not
from the live SQLite database.

Keep the Windows-local implementation as the reference/prototype, but do not
run the scheduled production job there.

## Why monolith wins

| Factor | Monolith | Windows workstation |
|---|---|---|
| Always on | yes | no — sleep/reboot breaks the schedule |
| age keyring and `tt-keys.sh` | local | private identity absent |
| Jottacloud | `jotta-cli` + `jottad` already authenticated | second CLI/app configuration |
| Scheduling | user systemd timers, `Linger=yes` | Task Scheduler |
| Monitoring | `tt-jotta-watch`, Prometheus, Kuma | local logs only |
| Restore/verify | identity is present | must hand off to monolith |
| Existing large-media precedent | Immich `/gallery/immich/pics` 20 GiB | PhotoArchive one-shot upload |
| Data locality | CIFS read | local disk |

The decisive points are **always-on scheduling**, **one keyring**, and
**restore/verify where the private identity lives**. The monolith already runs
the same pattern for `ttdb_dev1`, `ttphoto_dev1`, mail, and Immich.

## Why not local-only

- The Windows workstation can encrypt to the public age recipient but cannot
  decrypt for restore or verification.
- It duplicates the Jottacloud configuration, logging, retention, and monitoring
  stack.
- A sleeping workstation silently misses runs; the monolith has `Linger=yes`.
- The user would end up with two backup control planes to keep consistent.

Use the Windows-local script only for dry-run comparison and as a fallback if
CIFS throughput becomes unacceptable.

## CIFS mount contract

Target mount point: `/mnt/media`.

`/etc/fstab` entry:

```text
//192.168.4.63/media.tt.omp  /mnt/media  cifs  ro,credentials=/etc/samba/credentials/media.tt.omp,uid=2001,gid=1006,iocharset=utf8,noserverino,vers=3.1.1,soft,retry=3,actimeo=1,_netdev,nofail  0  0
```

Rules:

- `ro` is mandatory. The backup job must never write to the Windows share.
- Credentials file is `0600`, owned by the account running the backup.
- `iocharset=utf8` preserves author and title characters.
- `noserverino` avoids unstable inode numbers from SMB.
- `actimeo=1` keeps attribute caching short enough for reliable change
  detection.
- `soft,retry=3` prevents a dead share from wedging the systemd job.
- `_netdev,nofail` keeps boot independent of the workstation being online.

Preflight in the backup script:

1. `mountpoint -q /mnt/media`.
2. A sentinel file exists, e.g. `/mnt/media/allVG.txt`.
3. `stat` a known library path with a short timeout.
4. If any check fails, exit non-zero without touching the remote state.

## Change detection over CIFS

The current Windows prototype hashes every file up to 8 MiB on every plan run.
That is cheap on local disk but not over CIFS.

Monolith profile must:

- Cache `sha256` per file in SQLite keyed by `relpath, size, mtime_ns`.
- Reuse the cached hash when size and mtime are unchanged.
- Hash only new or changed small files.
- Use **second-resolution mtime** for large audio to avoid SMB nanosecond
  jitter causing churn.
- Keep `--rehash` as a deliberate full-content audit.

With that cache, the steady-state CIFS read is only the changed files, not the
whole 4.27 GB library.

## ABS database consistency

Never run the SQLite backup API against the live `absdatabase.sqlite` over
CIFS. SMB locking semantics are not a safe substitute for local SQLite locking.

Pick one:

### Option A — selected: use Audiobookshelf's own daily backup files

Audiobookshelf already writes
`C:\media.tt.omp\metadata\audiobookshelf\metadata\backups\YYYY-MM-DDTHHMM.audiobookshelf`.
Treat the newest file as the consistent ABS state chunk and read it over CIFS.

- No Windows-side helper.
- Uses the application's own backup format.
- Restore is through Audiobookshelf's restore flow or by unpacking the file.
- Requires confirming the format and size of the `.audiobookshelf` file.

### Option B — not selected: small Windows snapshot task

Add a Windows Task Scheduler job that runs the SQLite backup API daily and
writes `C:\media.tt.omp\metadata\backup\books\abs-snapshot\absdatabase.sqlite`.
The monolith reads only that snapshot over CIFS.

- Keeps the current restore logic with a plain SQLite file.
- Adds one small Windows task and one more moving part.
- Best if the native `.audiobookshelf` format is not suitable for selective
  restore.

### Option C — rejected: live SQLite over CIFS

Do not do this.

## Upload model

Use one-shot `jotta-cli archive` from a short-lived staging directory on the
monolith:

```text
CIFS read -> tar -> zstd -> age -> /mnt/ai_storage/backups/books-staging -> jotta-cli archive -> delete staging file
```

Why not `jottad` continuous backup of a local `books` folder:

- It would keep a second full copy of every encrypted chunk on the monolith.
- At 4.27 GB that is tolerable; at hundreds of GB of audiobooks it is not.
- One-shot archive matches the existing `backup-tthealth-user.sh` pattern.

Trade-off: `tt-jotta-watch` reads `jotta-cli status`, which does not include the
Archive area. Add a separate books heartbeat:

- Write `/mnt/ai_storage/metadata/logs/books-backup.history.log`.
- Add a small `books-backup` age check to the existing Prometheus
  `BackupStale` rules, or a Kuma push monitor.
- Keep `jotta-cli ls Archive/Books2025/... --json` verification in the job.

## Scheduling

Add user units, not system units, because `jotta-cli` needs `mpegg-adm`'s
`jottad` socket:

- `infra/systemd/user/tt-backup-books.service`
- `infra/systemd/user/tt-backup-books.timer`

Suggested schedule: daily 04:30, after the DB jobs, with
`RandomizedDelaySec=10m`, `Persistent=true`, `Nice=10`,
`IOSchedulingClass=idle`.

First run is a manual backfill:

```bash
systemctl --user start tt-backup-books.service
journalctl --user -u tt-backup-books.service -n 100
```

Enable the timer only after the first run and a sample restore pass.

## Restore and verify

On monolith:

```bash
infra/backups/scripts/tt-keys.sh unlock general:2026Q4 --out /dev/shm/books.key
jotta-cli download -O Archive/Books2025/books/... > /tmp/book.tar.zst.age
age -d -i /dev/shm/books.key /tmp/book.tar.zst.age | zstd -d | tar -tvf -
shred -u /dev/shm/books.key
```

Verify weekly with a sample chunk; rehearse one full book restore before
declaring the job production-ready.

## Migration path

1. Add a `profile = "monolith-cifs"` path set to the config or a separate
   `books-backup.monolith.toml`.
2. Implement the file-hash cache and second-resolution mtime.
3. Mount the share read-only and run `inventory` on monolith.
4. Compare the monolith chunk plan to the Windows dry-run: same chunk keys,
   same file counts, same fingerprints.
5. Confirm the `.audiobookshelf` archive layout and wire it as `ABS:state`.
6. Run a manual first upload and verify remote sizes.
7. Re-run and confirm zero uploads.
8. Restore one book and the ABS state.
9. Enable the timer and add monitoring.
10. Keep the Windows local profile only as a fallback.

## Decision

Selected: **monolith over read-only CIFS**, with **Audiobookshelf's own daily
`.audiobookshelf` backup** as the consistent ABS state source.

Not selected:

- A Windows SQLite snapshot task.
- Reading the live SQLite database over CIFS.
- Running the scheduled job on the Windows workstation.

## ABS native backup contract

- Source: newest
  `C:\media.tt.omp\metadata\audiobookshelf\metadata\backups\*.audiobookshelf`
  visible over CIFS.
- Treat it as an immutable, date-named object. Do not open it as SQLite over
  CIFS.
- Fail the run if the newest native backup is older than 48 hours; that means
  Audiobookshelf is not producing backups.
- Inspect the archive once during implementation. If it already contains
  `absdatabase.sqlite` and `metadata/`, use it as the single `ABS:state` chunk
  and skip separate `ABS:metadata` collection. If it does not, keep
  `ABS:metadata` for `metadata/items` and `metadata/authors`.
- Restore through Audiobookshelf's restore flow, or unpack the archive and
  restore the SQLite DB plus metadata with the service stopped.

## Flow

```mermaid
flowchart TD
    A[Windows share media.tt.omp] -->|read-only CIFS| B[/mnt/media]
    B --> C[Inventory and cached fingerprints]
    C --> D[Changed book chunks]
    D --> E[tar then zstd then age]
    E --> F[Staging on ai_storage]
    F --> G[jotta-cli archive]
    G --> H[Archive/Books2025]
    F --> I[Delete staging file]
    C --> J[Encrypted manifest and SQLite state]
```
