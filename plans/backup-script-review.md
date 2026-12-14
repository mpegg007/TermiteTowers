<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: plans/backup-script-review.md % -->
<!-- %ccm_git_object_id: plans/backup-script-review.md@241 % -->
<!-- %ccm_git_commit_date: 2026-12-14 17:58:44 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: backup: retire v1/v2 docs; add v3 systemd entry point % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
<!-- %git_commit_history: 2026-12-14 mpegg backup: add v3 + tests; retire v1/v2 -->
> **Historical document (2026-12-14).** The v1 and v2 scripts cited here
> (`backup-to-external.sh`, `backup-to-external-v2.sh`) were removed from the repo on
> 2026-12-14; line-number links to them describe deleted code. The current script is
> [`scripts/tt-ext-bak/backup-to-external-v3.sh`](../scripts/tt-ext-bak/backup-to-external-v3.sh:1).

# Review: the external backup script, and whether models belong in it

**Status: documentation only. No script was modified.** This is a reading of
[`backup-to-external-v2.sh`](../scripts/tt-ext-bak/backup-to-external-v2.sh:1),
[`backup-to-external.sh`](../scripts/tt-ext-bak/backup-to-external.sh:1) and both exclude
files. Every claim below is cited to a line; nothing is inferred from a running system,
because nothing was run.

**Companion:** the feature work (drive selection, `--dry-run` space prediction) is in
[`plans/backup-drive-selection-and-dryrun.md`](backup-drive-selection-and-dryrun.md).

**Related:** [`wiki/backup-strategy.md`](../wiki/backup-strategy.md:1) describes the
intended rotation and retention; [`wiki/script-standards.md`](../wiki/script-standards.md:33)
is the logging standard this script implements (and arguably over-implements).

---

## 0. Verification results, and what the running backup did

### 0.1 The exclude files are LF — the alarm is clear

Both exclude files declare `%ccm_git_file_eol: CRLF` in their CCM header
([`backup-exclude.txt:21`](../scripts/tt-ext-bak/backup-exclude.txt:21),
[`backup-exclude-monolith.txt:21`](../scripts/tt-ext-bak/backup-exclude-monolith.txt:21)),
which if true would mean every pattern ended in a carriage return and **no exclusion matched
at all**. Measured:

```
$ tr -cd '\r' < backup-exclude.txt | wc -c
0
$ tr -cd '\r' < backup-exclude-monolith.txt | wc -c
0
$ file backup-exclude.txt
backup-exclude.txt: ASCII text
```

The files are LF. Exclusions are live, and the CCM headers are simply stale — a smaller,
separate problem. This was the one finding that would have made everything else
unmeasurable, and it did not hold.

### 0.2 The target filesystem is NTFS, which matters more than anything in §3

```
$ findmnt -no SOURCE,FSTYPE,OPTIONS --target /mnt/OMP-UD4TB43
/dev/sdd1 fuseblk rw,relatime,user_id=0,group_id=0,allow_other,blksize=4096
```

`fuseblk` is ntfs-3g, and `/dev/sdd1` is `FSTYPE="ntfs"`. Consequences that are now
requirements rather than observations:

- **`-A` and `-X` cannot work.** NTFS stores no POSIX ACLs, and xattrs exist only when
  ntfs-3g is mounted with `streams_interface=xattr` — which is absent from those options.
  v2 passes `-aAXH` anyway, so every ACL/xattr operation is either a no-op or an error.
- **Ownership and permissions are flattened.** Everything is `user_id=0,group_id=0`. A
  restore reproduces file contents, not uid/gid or modes.
- **Filenames NTFS rejects** (`:` `*` `?` `<` `>` `|` `"`) fail on the receiving side. On a
  backup of `/` this is guaranteed to occur.
- **Hardlinks do work**, so the `--link-dest` snapshot chain is intact — the one part of the
  design that survives the filesystem choice unharmed.

The honest summary: this drive is a **data archive, not a system image**. That is a
legitimate choice, but it should be a stated one, and the restore procedure in
[`wiki/backup-strategy.md:325`](../wiki/backup-strategy.md:325) currently implies otherwise.

### 0.3 The predicted failure happened, live, while this document was being written

At 20:26 UTC on 2026-12-11 the drive had 171 G free and v2 was still inside
`models/huggingface/xet/.../chunk-cache`. By 21:24 UTC:

```
$ df -h /mnt/OMP-UD4TB43
/dev/sdd1       3.7T  3.7T     0 100% /mnt/OMP-UD4TB43

rsync: [generator] write ".../snapshot-2026-12-11_10-06-07/monolith_root/gallery/immich/
pics/encoded-video/.../....mp4.vWpcBz": No space left on device (28)
```

and the v2 process is gone. This is §3.1 and §3.3 occurring together, exactly as written:
`ENOSPC` after six hours, no `status:[FAILED]` line in the history log, drive left mounted,
and a partial snapshot directory that now counts toward `MAX_SNAPSHOTS`.

The directory being copied when it died is the HuggingFace **Xet chunk cache** — a
re-derivable cache of many small files. That is the concrete answer to the models question
in §5: the cache is the thing to exclude, not the weights.

### 0.4 Still to verify

### 0.4.1 Are the exclude patterns anchored the way they read?

### 0.2 Are the exclude patterns anchored the way they read?

In rsync, a pattern containing a `/` anywhere other than the very end is anchored to the
transfer root. So in [`backup-exclude.txt:41`](../scripts/tt-ext-bak/backup-exclude.txt:41),
which has not yet been measured:

```
*/cache/
```

matches `foo/cache` and does **not** match `foo/bar/cache`. Read as English it says "any
cache directory at any depth", which is not what it does. Likewise `*/tmp/` and `*/Cache/`.
The unanchored form `cache/` (no interior slash) matches at every depth, which is almost
certainly the intent.

```bash
rsync -an --exclude-from=scripts/tt-ext-bak/backup-exclude.txt \
      /mnt/ai_storage/ /tmp/probe/ | grep -c '/cache/'
```

Also inert in that file: `/proc/`, `/sys/`, `/dev/`, `/run/`, `/tmp/`
([`:54`-`:58`](../scripts/tt-ext-bak/backup-exclude.txt:54)) — those are anchored to
`/mnt/ai_storage` and mean `/mnt/ai_storage/proc/`, which does not exist. They were copied
from the monolith list, where they are correct.

### 0.4.2 Is anything actually backed up only under `/var/lib/docker`?

[`backup-exclude-monolith.txt:42`](../scripts/tt-ext-bak/backup-exclude-monolith.txt:42)
excludes `/var/lib/docker` wholesale. That is the right call for image layers and the wrong
call for any named volume. [`wiki/compose-conventions.md:11`](../wiki/compose-conventions.md:11)
says model caches and app data live under `/mnt/ai_storage`, which would make the exclusion
harmless — but it is worth a one-line check rather than an assumption:

```bash
docker volume ls -q | while read -r v; do
    printf '%s\t%s\n' "$v" "$(docker volume inspect -f '{{.Mountpoint}}' "$v")"
done
```

Any mountpoint under `/var/lib/docker/volumes` is currently outside every backup.

---

## 1. What the script does, in one paragraph

Detect a drive by label, mount it, rsync `/mnt/ai_storage` and `/` into a new
`snapshot-<date>` directory using the previous snapshot as `--link-dest` so unchanged files
become hardlinks, repoint `latest/<tree>` at the new snapshot, prune beyond
`MAX_SNAPSHOTS=8`, write one machine-parseable line to a history log, unmount. The design is
sound; §3 is about the ways the implementation can lose a backup without saying so.

```mermaid
flowchart LR
    L[blkid label] --> M[mount]
    M --> S1[free space gate 500G]
    S1 --> R1[rsync ai_storage to new snapshot]
    R1 --> R2[rsync root to new snapshot]
    R2 --> LT[repoint latest symlinks]
    LT --> PR[prune beyond 8]
    PR --> LOG[summary line]
    LOG --> UM[unmount]
```

Read the arrow order: `PR` comes **after** `R1`/`R2`, and `LOG` comes after `PR`. Both
orderings are the source of the failures in §3.2 and §3.5.

---

## 2. The good

Worth stating plainly, because the fixes in §3 should not be allowed to break any of these.

1. **The summary line is genuinely machine-parseable.** One line per run, stable field
   order, `key:[value]` with no ambiguous delimiters
   ([`:191`](../scripts/tt-ext-bak/backup-to-external-v2.sh:191)). It is the reason drive
   selection and last-good-backup reporting are even possible without an index file. Most
   backup scripts emit prose here.

2. **Detection by label, not by UUID or fstab.** A rotating set of drives needs no host-side
   config change
   ([`:39`](../scripts/tt-ext-bak/backup-to-external-v2.sh:39),
   [`:79`](../scripts/tt-ext-bak/backup-to-external-v2.sh:79)). This is the correct shape
   for offsite rotation; it simply needs to handle more than one candidate (plan §3).

3. **`--link-dest` hardlink snapshots.** The single highest-value decision in the script.
   - Snapshot *N* costs only the delta.
   - A restore is `cp -a` / `rsync` from a directory — no tool, no catalogue, no repository
     format. At restore time, under stress, that matters more than deduplication ratios.
   - Pruning is `rm -rf`, and it is safe by construction.
   The alternative (borg/restic) would deduplicate better and cost the ability to read the
   backup with `ls`.

4. **Mount/unmount owned by the script, with `MOUNTED_BY_SCRIPT`.** A drive that was already
   mounted is left mounted ([`:216`](../scripts/tt-ext-bak/backup-to-external-v2.sh:216)),
   so a manual inspection session is not silently ejected mid-work.

5. **Two trees, two exclude files.** `/mnt/ai_storage` and `/` have genuinely different
   runtime junk, and keeping the lists separate
   ([`:48`-`:49`](../scripts/tt-ext-bak/backup-to-external-v2.sh:48)) is why the root list
   can be aggressive without touching user data policy.

6. **`-aAXH`.** ACLs, xattrs, hardlinks, device nodes. For Docker-owned data with arbitrary
   UIDs and of course for the hardlink snapshots themselves, this is not optional.

7. **An explicit, documented free-space gate, however crude.** A flat 500 GB is a poor
   predictor but it is a real guard against starting a backup onto a drive with nothing
   left.

8. **The unmount path is better than most scripts.** Normal `umount`, then `umount -l`, then
   an explicit "safe to unplug" message
   ([`:203`-`:215`](../scripts/tt-ext-bak/backup-to-external-v2.sh:203)). `sync` and a
   settle delay before it
   ([`:201`-`:202`](../scripts/tt-ext-bak/backup-to-external-v2.sh:201)) is the detail
   people skip and then lose to write cache on a USB bridge.

9. **`size:` in the log, even though it is the wrong metric (§3.4).** Something is being
   measured and recorded. That is a starting point for the cost field.

10. **The monolith exclude list contains `/mnt`**
    ([`backup-exclude-monolith.txt:33`](../scripts/tt-ext-bak/backup-exclude-monolith.txt:33)),
    which is what prevents the obvious disaster of the root leg copying the attached backup
    drive into itself. It is load-bearing and easy to delete by accident in a cleanup.

---

## 3. The bad — defects that can cost a backup

Each entry: what the code does, the scenario that turns it into a lost backup, and the fix.
Ordered by blast radius, not by how easy it is to fix.

### 3.1 `set -e` + `rsync | tee` makes the exit code unreachable

[`:128`](../scripts/tt-ext-bak/backup-to-external-v2.sh:128) runs rsync into `tee`, and
[`:129`](../scripts/tt-ext-bak/backup-to-external-v2.sh:129) reads `$?` into
`AI_RSYNC_RC`. With `set -euo pipefail` at
[`:34`](../scripts/tt-ext-bak/backup-to-external-v2.sh:34), a non-zero rsync terminates the
shell **at the assignment**, so:

- `AI_RSYNC_RC` is never set,
- `error_exit` is never called, so no `status:[FAILED]` line is written,
- the drive is never unmounted, contradicting the comment at
  [`:71`](../scripts/tt-ext-bak/backup-to-external-v2.sh:71),
- `latest` is never advanced, and the half-written snapshot directory stays.

The history log's last line is then whatever the previous run wrote. A human reading it
sees the previous success and concludes today's run was fine.

**Fix:** `set +e`; rsync; `RC=${PIPESTATUS[0]}`; `set -e`, or wrap in `if ! …`. Plan §7.1.

### 3.2 rc 23 and 24 are treated as fatal, which on a live root filesystem they never are

v1 explicitly classified `23` (partial transfer) and `24` (source files vanished) as
warnings ([`backup-to-external.sh:191`-`:194`](../scripts/tt-ext-bak/backup-to-external.sh:191)).
**v2 dropped that handling entirely** — there is no rc classification anywhere in v2. So the
regression is not only that the codes are mishandled, it is that a deliberate decision was
lost.

Copying `/` on a machine running services guarantees files that vanish between the file-list
walk and the read: container writable layers, sockets, `.pid` files, caches being rebuilt.
rc 24 is the normal outcome, and §3.1 turns it into an abort after hours of work, with no
record. rc 23 likewise fires on any permission-denied or disappeared source and on any
`-A`/`-X` failure against an odd filesystem.

**Fix:** classify. `0` clean; `23`/`24` → `status:[SUCCESS_with_warnings]` and continue to
the root leg; everything else fatal. Also worth counting the warnings so a run that is
"successful" with 40,000 partial transfers is visibly different from a clean one.

### 3.3 Pruning after the copy sets peak usage to `MAX_SNAPSHOTS + 1`

[`:164`-`:170`](../scripts/tt-ext-bak/backup-to-external-v2.sh:164) counts snapshots and
prunes *after* the new one is fully written. To add snapshot 9 you must first have 9
snapshots' worth of space. The drive must therefore be able to hold `MAX_SNAPSHOTS + 1`
snapshots at all times — a requirement nothing in the design states, and one that a 4 TB
drive holding 1.4 T per snapshot cannot meet for long.

This is the direct mechanism behind "it fails 1/2 way through": the free-space gate at
[`:113`](../scripts/tt-ext-bak/backup-to-external-v2.sh:113) sees 500 GB free, approves, and
rsync then writes until `ENOSPC` — leaving the partial snapshot behind, which
[`:164`](../scripts/tt-ext-bak/backup-to-external-v2.sh:164) then counts as a real snapshot.

**Fix:** prune first (plan §7.2), and size the gate against the predicted delta rather than
a constant (plan §6.7).

### 3.4 `size:` in the log is apparent size, not cost

[`:180`](../scripts/tt-ext-bak/backup-to-external-v2.sh:180) is `du -sh "$SNAPSHOT_DIR"`.
Because unchanged files are hardlinks to the previous snapshot, `du` reports each inode once
*within this directory* — so it reports roughly the whole dataset every time, not what this
run added. `size:[1.4T]` is written on a run that added 40 GB.

Two consequences:

- The log cannot answer "how fast is this drive filling", which is the question that
  predicts the next failure.
- Reading it as a delta makes a week of growth look like 1.4 T, which invites the wrong
  remedy (bigger drive) instead of the right one (fewer snapshots, or less excluded-but-kept
  data).

It is also expensive: `du` over 1.4 T on a USB disk at the end of an already long run.

**Fix:** record free space before and after, and write `cost:` (plan §8). Keep `size:` for
compatibility.

### 3.5 A partial snapshot is indistinguishable from a complete one, and `latest` will happily link to it

There is no completion marker, no manifest, and no check before
[`:155`-`:158`](../scripts/tt-ext-bak/backup-to-external-v2.sh:155) repoints `latest`. If a
run gets far enough to reach that code with a partially-transferred tree — plausible for rc
23, and guaranteed for a run killed after `latest` was updated but before the root leg
finished — then:

1. `latest` now points at an incomplete tree, and
2. the **next** run uses that tree as `--link-dest`
   ([`:126`](../scripts/tt-ext-bak/backup-to-external-v2.sh:126)).

Step 2 is the dangerous one. `--link-dest` hardlinks any file whose size and mtime match. A
file that the failed run never transferred is simply *absent* from the link-dest, so the next
run copies it — that part is fine. The real damage is that the incomplete tree becomes a
"snapshot" in the rotation, counts toward `MAX_SNAPSHOTS`, and looks restorable.

**Fix:** write a `.incomplete` marker at creation, remove it only after both legs and the
verify pass succeed, prune `.incomplete` directories first, and never point `latest` at a
tree without the marker cleared. This is a 10-line change with a large payoff.

### 3.6 Logging writes to a path on the drive, before and after the drive exists

`log()` tees to `$LOG_DETAIL`
([`:55`](../scripts/tt-ext-bak/backup-to-external-v2.sh:55),
[`:60`](../scripts/tt-ext-bak/backup-to-external-v2.sh:60)), which is
`${BACKUP_MOUNT}/logs/...`. `error_exit` calls `log()`
([`:66`](../scripts/tt-ext-bak/backup-to-external-v2.sh:66)). So every failure that happens
*before* mount (no device, mount failure) or *after* unmount tries to append to a path under
an unmounted mountpoint. Under `set -e`, the failing redirect exits the shell inside the
error handler, which means the handler's own summary line may never be written.

The no-device path at
[`:80`-`:83`](../scripts/tt-ext-bak/backup-to-external-v2.sh:80) dodges this by hand-rolling
`echo | tee -a "$LOG_SUMMARY"` — evidence that the problem was hit and worked around in one
place rather than fixed in the function.

**Fix:** split `log_host` from `log_detail` (plan §7.3).

### 3.7 The mountpoint is never verified to be the selected device

[`:86`](../scripts/tt-ext-bak/backup-to-external-v2.sh:86) checks only
`mountpoint -q "$BACKUP_MOUNT"`. If the mountpoint is occupied by a *previous* drive that was
never unmounted — easily done with a lazy `umount -l` at
[`:208`](../scripts/tt-ext-bak/backup-to-external-v2.sh:208) followed by a replug — the new
device is never mounted, and the run writes this week's snapshot onto last week's drive.
`MOUNTED_BY_SCRIPT` stays `0`, so it is also never unmounted, and the operator is told
nothing.

**Fix:** `findmnt -no SOURCE --target "$BACKUP_MOUNT"` must equal the device resolved from
the label, else exit 7 (plan §7.4).

### 3.8 `blkid -l` picks arbitrarily when two drives carry the same label

[`:79`](../scripts/tt-ext-bak/backup-to-external-v2.sh:79) uses `blkid -l -t LABEL=…`, which
returns one match with no ambiguity signal. Two drives with the same label (a reflashed or
copied stick) means the script writes to whichever `blkid` happens to return.

**Fix:** enumerate and fail on ambiguity (plan §3.2).

### 3.9 No lock

Nothing prevents a systemd timer run and a manual run from both mounting, both creating
snapshot directories one second apart, and both repointing `latest` and pruning. Given
`SNAPSHOT_DATE` has one-second resolution
([`:43`](../scripts/tt-ext-bak/backup-to-external-v2.sh:43)), two runs in the same second
produce the *same* destination path — two rsyncs into one tree, and a `latest` that points
at whichever finished last.

**Fix:** `flock` (plan §7.4) and a `mktemp`-style uniqueness check on the snapshot path.

### 3.10 The root leg has no dynamic exclusion of the backup mount

[`backup-exclude-monolith.txt:33`](../scripts/tt-ext-bak/backup-exclude-monolith.txt:33)
excludes `/mnt`, which covers today's layout because
[`:40`](../scripts/tt-ext-bak/backup-to-external-v2.sh:40) mounts at `/mnt/<LABEL>`. Change
the mount point — to `/srv/backup`, to a `systemd-mount` path, to an explicit fstab target —
and the root leg copies the backup drive into itself, recursively, until the disk fills.
The coupling between a constant in the script and a pattern in a text file nobody re-reads is
the actual defect.

**Fix:** pass `--exclude="$BACKUP_MOUNT"` explicitly on the root leg (plan §7.5).

### 3.11 No `--numeric-ids`

Not present in either version. Without it, rsync maps UIDs to *names* on the receiving side,
and a UID with no passwd entry has no name. Container data routinely carries such UIDs. The
restore target — a rebuilt host — is exactly where the name mapping differs.

**Fix:** add it. There is no downside for a same-architecture restore.

### 3.12 No verification pass

Nothing after the copy asks "does the destination now match the source". `-a`'s quick check
is size + mtime, so a file truncated upstream while keeping its size and mtime is invisible
to both the copy and any later comparison.

**Fix:** re-run the itemize dry run after the copy; it must come back empty. Cheap for the
files just written, and it is the only way `status:[SUCCESS]` can mean "verified" rather than
"rsync returned zero".

### 3.13 Detail logs accumulate on the drive forever

One file per run in
`${BACKUP_MOUNT}/logs` ([`:55`](../scripts/tt-ext-bak/backup-to-external-v2.sh:55)), never
pruned, and they are the only record that survives a host loss. Fine to keep, but they should
have a retention policy, and they should not be the *only* record (the history log lives on
the host, so a host loss takes the index with it).

**Fix:** keep the last N on the drive; write the manifest (plan §7.6) as the durable summary.

### 3.14 Cosmetic but misleading

- `--delete-excluded` at
  [`:128`](../scripts/tt-ext-bak/backup-to-external-v2.sh:128) and
  [`:143`](../scripts/tt-ext-bak/backup-to-external-v2.sh:143) is a no-op: the destination is
  a fresh empty directory. Harmless, and worth keeping only because it documents intent.
- `mkdir -p "$SNAPSHOT_DIR/..."` before rsync
  ([`:118`-`:119`](../scripts/tt-ext-bak/backup-to-external-v2.sh:118)) guarantees a leftover
  directory on failure — see §3.5.
- The root source is passed as `"$MONOLITH_ROOT_SOURCE"` (i.e. `/`) with no trailing slash
  ([`:143`](../scripts/tt-ext-bak/backup-to-external-v2.sh:143)). It works because rsync
  special-cases `/`, but the two legs then have different source semantics in the same
  script, which is exactly the kind of asymmetry that gets "fixed" wrongly later.
- v2 turned `latest` from a symlink to the snapshot (v1,
  [`backup-to-external.sh:215`-`:222`](../scripts/tt-ext-bak/backup-to-external.sh:215)) into
  a directory containing two per-tree symlinks
  ([`:155`-`:158`](../scripts/tt-ext-bak/backup-to-external-v2.sh:155)). Same name, different
  on-disk meaning, and v2's `rm -rf` would delete a v1-era symlink and rebuild it as a
  directory. Any drive that has run both versions has a `latest` whose shape depends on
  history.

---

## 4. The ugly — design-level

### 4.1 Rotation is a human ritual with no machine record

The strategy document prescribes a four-disk weekly cycle
([`wiki/backup-strategy.md:52`-`:59`](../wiki/backup-strategy.md:52)). Nothing in the script
knows it exists: no notion of which drive is due, no record of which slot is offsite, no
warning that a drive has not been seen in N weeks. The staleness of the backup you own is
whatever the human last remembered.

The 120-day gap in the example log line is not a disk problem. It is the absence of this.

### 4.2 The only success signal is a line a human must read

There is no exit-code contract (`0` means "the script reached the end", including the
failures in §3.1 that never reach the end), no state file, and no metric. Meanwhile
[`wiki/backup-strategy.md:17`-`:27`](../wiki/backup-strategy.md:17) argues precisely that a
backup is not healthy until you can answer three separate questions about it — and ships
`tt_backup_last_success_timestamp_seconds` for the other dump paths. The external backup has
no equivalent publisher, so it is invisible to the monitoring that already exists.

### 4.3 No dry run, so the first feedback about space arrives hours in

§3.3 plus a constant gate means the first evidence that the run will not fit is `ENOSPC`,
partway through, on a live system, with a partial snapshot to clean up. Everything needed to
predict it (a metadata walk and a free-space read) is cheap and available before a byte is
written.

### 4.4 `size:` semantics are misleading enough to be harmful

§3.4. A log field that looks like a cost, is reported as a cost, and is not a cost will
eventually be used to make a decision about capacity. It is already the only capacity number
available.

### 4.5 Two versions, two `latest` layouts, no version marker on the drive

§3.14. A snapshot directory carries no record of which script wrote it, with what excludes,
or whether it completed. Restoring from an unknown-vintage snapshot means guessing what was
excluded.

### 4.6 Excludes are global, so no drive can have a different policy

`AI_EXCLUDE_FILE` is a single path
([`:48`](../scripts/tt-ext-bak/backup-to-external-v2.sh:48)). There is no way to say "weights
go to the cold-archive drive only" or "this drive is small, skip media". That single constant
is what blocks the models tiering in §5 from being implementable without a rewrite.

### 4.7 No integrity story beyond rsync's exit code

No checksums, no restore test, no manifest of what a snapshot contained. The
[`wiki/backup-strategy.md:352`-`:361`](../wiki/backup-strategy.md:352) monthly/quarterly
restore tests are documented as a human ritual, and nothing records that they happened.

### 4.8 The three-question principle is not applied to this backup

[`wiki/backup-strategy.md:17`](../wiki/backup-strategy.md:17) is the sharpest paragraph in
the wiki: freshness, landing, and leaving the host are separate questions, and a green
answer to one hides a red one behind it. For the external backup, only "did it land" is
answerable, and only by reading one line. "Did it leave the host" (the drive is offsite)
and "is it the drive that was due" are both unanswerable today, which is why the feature
work in the companion plan starts there.

---

## 5. Do models belong in the backup?

The owner's instinct — "I can just pull them again, so why copy them" — is correct about
bytes and wrong about risk. The two are separable, and separating them is the whole answer.

### 5.1 What rsync actually charges you for a model

Model weights are immutable once downloaded. In a `--link-dest` snapshot chain an unchanged
model file is a hardlink: **the incremental cost of keeping a model you already have is
zero, forever**, until the snapshot that holds the only copy is pruned. So the cost is not
per-run, it is:

- a one-time copy into the chain,
- a permanent floor on how large every drive must be,
- and a permanent reduction in how many snapshots fit (with `MAX_SNAPSHOTS=8` and a 1.4 T
  dataset, questionable already).

That reframes the question. It is not "do I want to pay for models every week" — you are not.
It is "how many terabytes of irreplaceable-versus-re-pullable data am I willing to keep, and
on which drive".

Where they live today, per [`wiki/compose-conventions.md:11`-`:17`](../wiki/compose-conventions.md:11):
`/mnt/ai_storage/models/{huggingface,pip,torch,whisper}` — inside `ai_storage`, so inside
every snapshot by default. `pip` and `torch` are pure caches; `huggingface` is the
interesting one.

### 5.2 What genuinely cannot be re-pulled

- **Locally authored artefacts** — merges, fine-tunes, LoRAs, quantizations you produced,
  distillation outputs. These exist nowhere else. They are also usually *small* compared
  with the base weights, which is the most useful fact in this section: the irreplaceable
  part is the cheap part.
- **Exact revisions** — a repo deleted, renamed, re-licensed, or re-uploaded with different
  weights. Third-party availability is not a property you control, and "I will pull it again
  later" is a bet on someone else.
- **Datasets you curated** — tokenized, filtered, split. Regenerating costs the pipeline and
  the source data, which may itself be gone.
- **Eval outputs, logs, adapter checkpoints** — small, and impossible to recreate after the
  fact.

### 5.3 What genuinely can be re-pulled

Base weights from a public hub, given three things recorded at download time: the repo, the
revision, and the content hash. Without those, "re-pullable" is a memory, not a property.
The Hugging Face cache is already shaped for this — `models/huggingface/hub/models--org--name/`
contains `blobs/` named by sha256 plus `snapshots/<revision>/` symlinks into them — so the
provenance data exists on disk and does not need to be invented, only extracted.

### 5.4 A manifest, not a bare exclusion

A bare exclude of `models/` leaves you at restore time with a directory you *hope* to refill.
A manifest leaves you with:

```
models.manifest.tsv
rel_path                  bytes        sha256       provenance                 pull
hub/models--x--y/...      48.2G        a1b2…        hf:x/y@8f3c2b1             hf download x/y --revision 8f3c2b1
whisper/ggml-large-v3.bin 3.1G         9c8d…        local:quantize-large-v3    (authored — not re-pullable)
loras/my-style-v7.safetensors 210M     4e5f…        local:train-2026-05        (authored — not re-pullable)
```

and the ability to print, on every run, the number that matters:

```
models: 1.21 TiB across 214 files
        1.19 TiB re-pullable with recorded provenance
        18.4 GiB has no recorded source  <-- back this up everywhere
```

`unknown` is the dangerous bucket, and today there is no bucket: everything is either copied
or not, with no record of which is which.

### 5.5 Three policies, with the honest trade-off stated

| Policy | What is stored on the drive | Fails when |
|---|---|---|
| **A. Manifest + authored files only** (recommended) | `models.manifest.tsv`, plus every file whose provenance is `local` or `unknown` | an upstream repo disappears and the file was re-pullable-only |
| **B. Everything** (current behaviour) | all weights, in every chain | the drive is too small — which is the situation being reported now |
| **C. Manifest only** | `models.manifest.tsv`, nothing else | any upstream disappearance, and any `unknown`-provenance file. Smallest and least honest |

Policy A is the defensible middle: it costs the size of the authored models (small), keeps a
verifiable shopping list for the rest, and makes the `unknown` residual visible so it can be
reduced over time rather than discovered during a restore.

### 5.6 Verification matters more than coverage for models

A truncated `.safetensors` that kept its size and mtime passes rsync's quick check forever
(§3.12). For models specifically:

- hash only files whose `(size, mtime)` changed since the last manifest, so hashing stays
  cheap instead of re-reading a terabyte weekly;
- store the hash in the manifest, which makes the next run's check a comparison, not a scan;
- `--checksum` across the whole models tree is an annual/quarterly operation, not a weekly
  one.

An unverified 1.2 TiB of weights is a large number attached to no guarantee.

### 5.7 The recommendation, in order

1. **Build the manifest first.** It is read-only, changes no policy, and produces the numbers
   needed to argue about policy instead of guessing.
2. **Let the dry run report models separately.** The plan's per-top-directory changed-bytes
   output (plan §6.7) will show `models/…` in the top five on the first run after any pull,
   which is the moment the decision is actually being made.
3. **Then choose A, B or C per drive**, using `AI_EXCLUDE_FILE` becoming a per-drive list
   (review §4.6) rather than a single global file.

### 5.8 One thing not to do

Do not exclude models to make a doomed run fit. §3.3's peak-usage defect is the actual cause
of the mid-run failure; excluding weights fixes the symptom on one drive and leaves the
prune-after-copy bug in place for the next dataset that grows. Fix the ordering, then decide
about weights on their own merits.

---

## 6. What I would change, in order

| # | Change | Why first | Risk |
|---|---|---|---|
| 1 | Verify the CRLF question (§0.1) | If excludes are dead, every other measurement in this document is wrong, including the snapshot size | none, read-only |
| 2 | Exit-code capture and rc classification (§3.1, §3.2) | Turns silent aborts into recorded outcomes; everything else is unmeasurable until the log tells the truth | low |
| 3 | Completion marker + never advance `latest` to an incomplete tree (§3.5) | Stops a bad snapshot from being relied on as a link-dest and as a restore point | low |
| 4 | Prune first (§3.3) | Removes the mid-run `ENOSPC` mechanism | low; deletes only beyond retention |
| 5 | Split host/drive logging and add the `trap` (§3.6) | Makes failures observable | low |
| 6 | Mount-source verification + flock (§3.7, §3.9) | Prevents writing to the wrong disk and to the same disk twice | low |
| 7 | `--dry-run` and the predicted-space verdict (plan §6) | Answers the owner's actual question before hours are spent | medium — new code with arithmetic |
| 8 | Drive discovery, table, recommendation, forced `--label` (plan §3-§5) | Makes rotation a machine fact instead of a memory | medium |
| 9 | `--numeric-ids`, dynamic mount exclusion, verify pass (§3.10-§3.12) | Correctness of the copy itself | low |
| 10 | Manifest, `cost:` field, log retention (§3.4, §3.13) | Makes the next prediction calibratable and the restore auditable | low |
| 11 | Models manifest, then a per-drive policy (§5) | Policy, not repair — do it with real numbers in hand | low, if manifest-first |

Steps 1-6 do not touch the snapshot format, do not change what is copied, and are each small.
Steps 7-8 are the owner's requested features. Step 11 is deliberately last: it is a decision
that should be made with the dry run's output in hand, not before.
