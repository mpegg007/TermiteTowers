<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: plans/backup-drive-selection-and-dryrun.md % -->
<!-- %ccm_git_object_id: plans/backup-drive-selection-and-dryrun.md@241 % -->
<!-- %ccm_git_commit_date: 2026-12-14 17:58:44 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: backup: retire v1/v2 docs; add v3 systemd entry point % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
<!-- %git_commit_history: 2026-12-14 mpegg backup: add v3 + tests; retire v1/v2 -->
> **Historical document (2026-12-14).** The v1 and v2 scripts cited here
> (`backup-to-external.sh`, `backup-to-external-v2.sh`) were removed from the repo on
> 2026-12-14; line-number links to them describe deleted code. The current script is
> [`scripts/tt-ext-bak/backup-to-external-v3.sh`](../scripts/tt-ext-bak/backup-to-external-v3.sh:1).

# Plan: backup drive selection, and a dry run that predicts space

**Status:** proposal. **Nothing has been changed.** No script was edited, no backup was
started, no drive was mounted or unmounted. The only writes were this file and
[`plans/backup-script-review.md`](backup-script-review.md).

Scope: [`scripts/tt-ext-bak/backup-to-external-v2.sh`](../scripts/tt-ext-bak/backup-to-external-v2.sh:1),
its two exclude files, and the summary log at
`/mnt/ai_storage/metadata/logs/backup-to-external.history.log`.

Companion: the good / bad / ugly review, and the models question, are in
[`plans/backup-script-review.md`](backup-script-review.md). This file is only the features
and the mechanics of building them.

---

## 1. What is being added, in the owner's words

| Ask | Mechanism in this plan |
|---|---|
| Detect whichever backup label is attached; one by default | §3 discovery over `lsblk` with a label regex, not a hardcoded string |
| If two or more are attached, list them with the last successful backup date from the history log | §4 parser + §5 table |
| Confirm the backup actually exists on the attached device | §4.4 on-disk cross-check after mount |
| Recommend the device to pick, based on the oldest current backup | §5.2 |
| Force an argument to pick one when it is not obvious | §3.2 and §5.3 |
| No drive attached → informative exit | §3.3 |
| `--dry-run` that counts files and predicts space, accounting for the previous snapshot's hardlinks | §6 |
| Predict and refuse, rather than fail halfway | §6.7 verdict, plus §7.2 prune-first |

### The failure this is aimed at

[`backup-to-external-v2.sh:164`](../scripts/tt-ext-bak/backup-to-external-v2.sh:164) prunes
**after** the copy, so peak usage is `MAX_SNAPSHOTS + 1` snapshots. Combined with a
free-space gate that is a flat 500 GB regardless of the delta
([`:111`](../scripts/tt-ext-bak/backup-to-external-v2.sh:111)), the run discovers it is out
of space hours in, having already written most of a snapshot. That is the behaviour to
remove.

---

## 2. Decisions taken, and the ones left to the owner

### Taken

| Decision | Why |
|---|---|
| Discovery is by label regex `^OMP-UD[0-9]+TB[0-9]+$`, configurable via `BACKUP_LABEL_REGEX` | The naming standard already encodes size and sequence, so one regex covers every drive without a per-drive config file |
| Exactly one candidate is used automatically | The systemd / cron path must stay unattended; requiring `--label` always would break it |
| Two or more candidates require `--label` | This is the owner's "force use of an arg". A guess here writes a snapshot onto the wrong rotation slot |
| Dry-run mounts the drive **read-only** | A dry-run is meant to be safe. Read-only makes an accidentally-missing `-n` incapable of deleting a snapshot |
| The dry-run destination is the **previous snapshot**, not the new snapshot directory | §6.1 — it yields exactly the set rsync would copy, with no writes anywhere |
| The summary log keeps every existing field | Something downstream may already parse `dst:` / `size:` / `snapshots:`; new fields are appended, none are repurposed |
| **A new `backup-to-external-v3.sh`; v2 is not edited** | Decided by the owner 2026-12-11. v2 is the running backup path. Rollback is a filename, and no in-flight or scheduled v2 run can be disturbed by this work. v2 keeps its defects until v3 has produced a verified `SUCCESS` line |
| **v3 must not write to the v2 paths it does not own** | Different default `--label` requirement, no shared lock file collision beyond a distinct lock name, no change to `/mnt/ai_storage/metadata/logs` beyond appending its own summary lines |

### Left to the owner

1. **Models tiering now, or manifest only?** The review document argues for the manifest
   first. Implementing tiers is a policy change, not a bug fix.
2. **`MAX_SNAPSHOTS` per drive.** `8` is unaffordable if the drive holds 1.4 T per snapshot
   and the free figure is smaller than one snapshot.

---

## 3. Drive discovery

### 3.1 Enumeration

`lsblk -P` emits `KEY="value"` pairs, which survives a label containing a space — unlike
`lsblk -r` and unlike parsing `blkid` output twice.

```bash
lsblk -P -p -o NAME,LABEL,FSTYPE,SIZE,TYPE,TRAN 2>/dev/null
```

Sample line:

```
NAME="/dev/sdc1" LABEL="OMP-UD4TB43" FSTYPE="ext4" SIZE="3.6T" TYPE="part" TRAN="usb"
```

Parsed in awk with a per-key extractor rather than `for i in $1..$NF` field splitting,
because `-P` values are quoted but not escaped for spaces:

```awk
function val(key,  s) {
    if (match($0, key "=\"[^\"]*\""))
        return substr($0, RSTART + length(key) + 2, RLENGTH - length(key) - 3)
    return ""
}
```

Candidate selection:

- `LABEL` matches `BACKUP_LABEL_REGEX` (default `^OMP-UD[0-9]+TB[0-9]+$`)
- `FSTYPE` non-empty (a whole-disk label with no filesystem is not mountable)
- `TYPE` is `part` or `disk`

Output per candidate, one tab-separated record: `label`, `device`, `fstype`, `size`, `tran`.

A synthetic-candidate hook (`TT_BACKUP_SYNTHETIC_CANDIDATES` pointing at a fixture file)
is worth having so §10 can test selection without a USB stick. It must be inert unless the
variable is set, and the script must say so in the log when it is used.

### 3.2 Precedence

```
0 candidates            -> exit 1, message per §3.3
1 candidate             -> select it, log which and why
>=2 candidates          -> print the §5 table, print the recommendation, then:
   --label given        -> validate it is in the candidate set, or exit 3
   --label absent       -> exit 3 with the table and the exact command to re-run
```

`--label` with 0 or 1 candidates is still validated against the actual device set, so
`--label=OMP-UD4TB44` fails loudly instead of silently using the other drive.

The lock is `flock -n /run/lock/tt-ext-bak-v3.lock`. It must not share a path with v2:
`/run/lock` is cleared at boot, and a name collision would make v3 and a still-running v2
mutually exclusive for reasons neither script reports.

The summary log is shared with v2 by design — it is the only place a run's outcome is
recorded, and the `LAST GOOD BACKUP` column must see v2's successes while v3 is being
brought up. §8 keeps every v2 field and appends, so v2 lines stay parseable and v3 lines
stay parseable by anything written against v2.

### 3.3 The no-drive path

Exit code `1`. The message names all three things a person needs to fix it: the pattern
tried, the labels that *are* present, and where the history log was read from.

```
ERROR: no backup drive attached
  pattern : ^OMP-UD[0-9]+TB[0-9]+$
  found   : (no labelled block devices)
  history : /mnt/ai_storage/metadata/logs/backup-to-external.history.log
  action  : plug in a backup drive and re-run, or run --list to see what is attached
```

This path writes **only** the host summary log. It must never touch `$LOG_DETAIL`, which
lives on the drive ([`:55`](../scripts/tt-ext-bak/backup-to-external-v2.sh:55)) — the defect
described in the review at §3.6.

A machine-readable line is appended to the history log so that a monitoring job can see
that an attempt happened and had nothing to write to:

```
[<ts>] rc:[1] status:[ABORTED] reason:[NO_DEVICE] pattern:[^OMP-UD...] found:[]
```

---

## 4. Last successful backup per label

### 4.1 The record

The one line per run already written at
[`:191`](../scripts/tt-ext-bak/backup-to-external-v2.sh:191):

```
[2026-08-14 03:54:17] rc:[AI:0|ROOT:0] status:[SUCCESS] ai_storage:[/mnt/ai_storage] monolith_root:[/] dst:[/mnt/OMP-UD4TB43/backups/snapshot-2026-08-13_18-00-32] size:[1.4T] snapshots:[6]
```

Fields that matter, and why the shape is better than it looks:

- `status:[SUCCESS]` is written **only** after both rsync legs and the symlink update, so
  its presence is a real completion signal, not a start signal.
- `dst:` carries both the label and the snapshot identity, so one field answers "which
  drive" and "how recent" together.
- `rc:[AI:0|ROOT:0]` is the two-tree form; `rc:[0]` is the older single-tree form
  ([`backup-to-external.sh:266`](../scripts/tt-ext-bak/backup-to-external.sh:266)). The
  parser must accept both and must not require the field to be numeric.
- The leading `[timestamp]` is *completion* time and can trail the snapshot directory name
  by the length of the run. Both are captured; ordering uses the snapshot directory, which
  is the backup's own identity.

### 4.2 Parse

One awk pass, no `grep`/`sed` chain:

```awk
function fld(key,  m) {
    if (match($0, key ":\\[[^]]*\\]"))
        return substr($0, RSTART + length(key) + 2, RLENGTH - length(key) - 3)
    return ""
}
/status:\[SUCCESS\]/ {
    dst = fld("dst")
    if (dst == "") next
    label = label_from_path(dst)          # §4.3
    if (label == "" || !(label in want)) next
    snap = dst; sub(/.*\/snapshot-/, "", snap)
    ts = snap; gsub(/_/, " ", ts)         # 2026-08-13 18-00-32
    if (ts > newest[label]) { newest[label] = ts; newest_path[label] = dst; done_at[label] = fld_ts() }
}
END { for (l in newest) print l "\t" newest[l] "\t" newest_path[l] "\t" done_at[l] }
```

Lexicographic max on `YYYY-MM-DD HH-MM-SS` is correct without any date maths. Seconds are
converted to an age only for display.

### 4.3 Label extraction from a path, safely

`dst:` is normally `/mnt/<LABEL>/backups/snapshot-...`, so the third path component is the
label. Two hazards:

- **Substring collision.** `OMP-UD4TB43` is a prefix of `OMP-UD4TB430`. Matching must be
  `/mnt/OMP-UD4TB43/` with the trailing boundary, i.e. compare whole path components, never
  `grep -F` the label.
- **Historical mount points.** A drive mounted somewhere other than `/mnt/<LABEL>` would
  put a different token in component three. So: if component three does not match
  `BACKUP_LABEL_REGEX`, scan components for the first one that does, and count the line
  under that label — but also emit a `WARN: dst outside /mnt/<label>` note, because the
  recommendation is then based on a path the script would not produce today.

Anything else is ignored, not guessed.

### 4.4 Confirm the backup exists on the attached device

The log is a claim; the drive is the evidence. After mounting the selected drive:

1. `SNAPSHOT_COUNT` = number of `$BACKUP_DEST/snapshot-*` directories.
2. `LOG_SNAPSHOT` = the snapshot path the parser found for this label.
3. If `LOG_SNAPSHOT` exists on the mounted device → confirmed.
4. If it does not exist → **warn, do not fail**: the newest on-disk snapshot becomes the
   reported "last good backup", and the disagreement is printed and logged. A pruned log, a
   renamed label, or a drive written by v1 all land here, and none of them should stop a
   backup from running.
5. If there are no snapshots at all on the drive → "no backup on this device", which is a
   legitimate state for a new drive and changes the estimate to a full copy (§6.6).

Also detected here and reported, because it changes what the run will cost:

- whether `$BACKUP_DEST/latest/<tree>` resolves to an existing directory, i.e. whether
  `--link-dest` will be usable at all.

---

## 5. Selection UI

### 5.1 The table

Printed for `--list`, and printed automatically when 2+ candidates are attached.

```
== attached backup drives ==
LABEL             DEVICE      FS    SIZE   FREE    LAST GOOD BACKUP     AGE    SNAPS
OMP-UD4TB43       /dev/sdc1   ext4  3.6T   220G    2026-08-13 18:00     120d   6
OMP-UD8TB61       /dev/sdd1   ext4  7.3T   4.1T    never                -      0

RECOMMENDED: OMP-UD8TB61  (oldest last successful backup)
REQUIRED   : --label=OMP-UD8TB61
```

`FREE` requires the drive mounted; for an unmounted candidate print `-` and note that free
space is read after mount. Free space is the input to the §6.7 verdict, so it is only
meaningful once mounted.

### 5.2 Recommendation rule

Sort ascending by last successful backup; the stalest drive is recommended. Two edge cases
worth deciding explicitly rather than by accident:

- **A drive with no history sorts first** (treated as infinitely old), so a brand-new drive
  outranks a 120-day-old one. That is arguably correct — it holds no backup at all — but it
  means "recommended" can mean "empty", not "most overdue". The table says which, in the
  `LAST GOOD BACKUP` column, and the recommendation line names the drive's own state.
- **Equal timestamps** (two drives written in the same run — not possible today, but cheap
  to make deterministic): break the tie on label, ascending.

### 5.3 Exit codes

| Code | Meaning |
|---|---|
| 0 | success, or `--list` / `--recommend` / a passing `--dry-run` |
| 1 | no backup drive attached |
| 2 | insufficient space for the predicted copy |
| 3 | label missing, unknown, or ambiguous |
| 4 | mount or unmount failure |
| 5 | rsync failed at a fatal exit code |
| 6 | another instance holds the lock |
| 7 | pre-flight refused (mount source mismatch, failed SMART) |

These are documented in `--help` and in the wiki section (§11). A non-zero code always
leaves a summary line behind — that contract is what makes the script monitorable.

---

## 6. The dry run

### 6.1 Why the destination is the previous snapshot

The real run copies into an empty new directory with `--link-dest=<previous snapshot>`. For
each source file rsync asks: does the destination have it (no, it is empty), and if not does
the link-dest have a size+mtime match (if yes, hardlink, transfer nothing). So the set of
files that will actually be transferred is exactly "files whose size or mtime differ from
the previous snapshot, plus files that do not exist there".

Running the dry run with the previous snapshot **as the destination** asks the same
question with the same inputs:

```
rsync -anH ... SRC/  <previous snapshot>/     ->   >f  means "will be copied"
```

It writes nothing, and — with the drive mounted read-only — it *cannot* write, which is the
point. The estimate is therefore exact with respect to rsync's own decision procedure rather
than a heuristic guess. It is not an estimate of *bytes on the wire*: a file that differs in
one byte still consumes its full length on the drive, because it becomes a new inode. That
is the right quantity to predict, because it is what fills the disk.

### 6.2 The command

Per tree, one metadata walk, no data read:

```bash
rsync -anH --delete --delete-excluded \
      --exclude-from="$EXC" \
      --itemize-changes --out-format='%i|%l|%n' \
      "$SRC/" "$PREV/" > "$PLANS/$tree.itemized"
```

Notes that matter:

- `-n` is hardcoded in the dry-run code path and asserted; `--delete` is present only so
  deletions are *reported*, which is informational (§6.5).
- `-H` is present because hardlink accounting depends on it (§6.4).
- No `--checksum`: a checksum walk reads every byte of both sides. The quick check is what
  the real run will use, so a checksum-based estimate would predict a different run.
- No `--stats`: the numbers we need come from the itemize stream, and skipping `--stats`
  keeps the output single-purpose. `--verbose` adds `--stats` for a cross-check.
- Walk cost is one `stat` per file per side. On a tree of millions of files over USB this
  is the slow part of a dry run, and it is unavoidable: it is the same walk the real run
  does first.

### 6.3 Reading `%i`

`%i` is `YXcstpoguax` — `Y` is the update type, `X` the file type.

| `%i` | Meaning | Bytes | Counted as |
|---|---|---|---|
| `>f+++++++++` | new file | `%l` | new file |
| `>f` other flags | existing file, content or mtime differs | `%l` | changed file |
| `hf+++++++++` | hardlink created to an already-transferred item | `0` | hardlink |
| `.f..t......` | metadata only | `0` | metadata |
| `cd+++++++++` | directory created | `0` (see §6.8) | new directory |
| `cL+++++++++` | symlink created | `%l` is target length | negligible |
| `*deleting` | present in the previous snapshot, absent from the source | `0` | deletion |

Parse rule: accept a line only if it matches `^[*<>ch.][fdLD.][^|]*\|[0-9]+\|`. Anything else
(rsync's trailing summary line, warnings) is not an entry and is ignored. `%n` is the
relative path, kept verbatim for the top-five report.

### 6.4 Hardlinks for free

The review's first instinct was to `stat` every changed path and dedupe by `%d:%i`. That is
unnecessary: with `-H`, rsync itemizes a hardlinked sibling as `hf`, not `>f`. So summing
`%l` over `>f` entries only, and treating `hf` as zero, gives the inode-deduped figure
exactly, with no extra syscalls. The remaining overcount is nil for hardlinked sets and
small for sparse files (§6.9).

Two figures are still reported, because they answer different questions:

- **required (deduped)** — `sum(%l for >f)`. What the drive pays. This is the verdict input.
- **upper bound** — `sum(%l for >f or hf)`. What the drive would pay if every member of a
  hardlinked set were stored separately. Only differs when the source has hardlink groups
  that changed, which for `ai_storage` means the pip/torch/HF caches and any deduped media.

### 6.5 Deletions

`*deleting` lines describe files that vanished from the source since the previous snapshot.
In the real run the destination is empty, so nothing is deleted and **no space is freed**.
They are reported as "removed from source since last snapshot: N" — useful for spotting a
mount that came up empty, which is otherwise indistinguishable from a very fast backup, and
dangerous because the run would then produce a snapshot of nothing.

That check is worth making explicit:

```
WARN: 41,208 paths present in the previous snapshot are missing from the source
      (ai_storage). If the source filesystem is not mounted, stop now.
```

### 6.6 No previous snapshot: the full-copy case

If `--link-dest` is unusable, the run costs the whole tree. Estimated with the same
itemize run against an empty scratch directory, taking `Total file size` from `--stats`:

```bash
mkdir -p "$PLANS/empty-$tree"
rsync -an --stats --exclude-from="$EXC" "$SRC/" "$PLANS/empty-$tree/" > "$PLANS/$tree.full"
```

Reported as a distinct, loud line, because a first run on an 8 TB drive is a different
decision from a weekly incremental and should never be silent:

```
ai_storage: NO PREVIOUS SNAPSHOT -> FULL COPY
  files: 4,182,004   bytes: 1.41 TiB (+ ~3.9 GiB directory inodes)
```

### 6.7 Verdict

```bash
avail_bytes  = $(df -B1 --output=avail "$BACKUP_MOUNT" | tail -1)
required     = deduped_bytes + deduped_bytes * SLACK_PCT / 100
available    = avail_bytes - RESERVE_BYTES
PASS         = required <= available
```

| Setting | Default | Purpose |
|---|---|---|
| `SLACK_PCT` | 5 | ext4 metadata, directory inodes, journal, block rounding |
| `RESERVE_BYTES` | 200 GiB | headroom for data written *during* a multi-hour copy, and for the drive to stay usable |

The reserve is not padding for pessimism: the estimate is computed before the run and the
machine keeps writing for hours afterwards. A prediction without headroom for that is a
prediction that will occasionally be wrong exactly when it matters.

Verdict output, and the refusal:

```
== ai_storage ==
  changed files    : 12,431   (312 new)
  hardlinks        : 408
  removed at source: 0
  bytes to write   : 45.9 GiB (upper bound 48.2 GiB)

== monolith_root ==
  changed files    : 2,108    (44 new)
  bytes to write   : 6.1 GiB

TOTAL required : 52.0 GiB   (+5% slack = 54.6 GiB)
Free on OMP-UD4TB43 : 220.0 GiB   reserve 200.0 GiB   available 20.0 GiB

VERDICT: FAIL - required 54.6 GiB exceeds available 20.0 GiB
  remediation:
    1. --prune-first would free up to 1.4 TiB (oldest snapshot, upper bound)
    2. another attached drive with more room: OMP-UD8TB61 (4.1 TiB free)
    3. largest changed paths:
         38.1 GiB  models/huggingface/hub/models--mistralai--Mixtral-8x7B
          4.2 GiB  docker/immich/upload
          1.1 GiB  nextcloud/data
```

The largest-changed-paths list is the part that pays for itself. It turns "the drive is
full" into "these two directories are 40 GiB of this run", which is the only information
that leads to a decision (exclude, rotate sooner, or buy a bigger drive).

`--prune-first` frees at most the pruned snapshot's total size; the true figure depends on
how much of it is shared with the next-oldest snapshot. Reporting it as an **upper bound**,
labelled as such, is honest and cheap (one `du -s` on a snapshot that is about to be
deleted anyway). The final line of the dry-run therefore says what pruning would buy before
the owner commits to it.

### 6.8 Directory inodes

On ext4 a directory costs a block or more. A first run over a tree with millions of
directories therefore consumes materially more than the file byte sum. The slack covers a
weekly incremental; for the full-copy case the estimate prints `dirs * 4096` separately so
the number is visible rather than hidden inside 5%.

### 6.9 What the estimate does not cover

Stated in the report itself, so nobody trusts it further than it goes:

1. **Quick-check blindness.** A file truncated upstream but keeping its size and mtime is
   "unchanged" to rsync, and to the estimator. That is a correctness gap in the real run
   too, not just in the prediction (review §3.13).
2. **Sparse files.** `%l` is apparent length; a sparse 100 GiB file with 1 GiB of data
   overcounts. Overcounting is the safe direction.
3. **Growth during the run** — covered by `RESERVE_BYTES`, not modelled.
4. **Deletions free nothing** until a snapshot is pruned (§6.5).
5. **Newlines in filenames** break `%n`. The repo's deploy scripts already refuse such
   paths; this script logs a count of paths containing a newline and warns rather than
   silently mis-summing.

---

## 7. Changes to the real run

Not features the owner asked for, but each one is a hole that turns a predicted-good run
into the mid-run failure this plan exists to prevent. Full evidence in the review document.

### 7.1 Exit-code capture

[`:128`](../scripts/tt-ext-bak/backup-to-external-v2.sh:128) pipes rsync into `tee` under
`set -e`, so a non-zero rsync exits the script before
[`:129`](../scripts/tt-ext-bak/backup-to-external-v2.sh:129) can record `$?`. Replace with:

```bash
set +e
rsync ... 2>&1 | tee -a "$LOG_DETAIL"
RC=${PIPESTATUS[0]}
set -e
```

and classify: `0` clean, `23`/`24` warning (a live root filesystem produces these
routinely), `11`/`12`/`13`/`30` fatal, anything else fatal. Both trees are attempted and
both codes appear in the summary line, which is already the existing format.

### 7.2 Prune before copy

`--prune-first` applies retention before the rsync legs, so peak usage is `MAX_SNAPSHOTS`
snapshots in total instead of `MAX_SNAPSHOTS + 1`. Pruning never touches the snapshot
`latest` points at, and never touches the newest snapshot.

### 7.3 Lifecycle

A single `trap` on `EXIT` writes the summary line and unmounts. Today an early exit leaves
the drive mounted and the history log with no record, because `error_exit` itself calls
`log`, which tees to a file on the drive ([`:60`](../scripts/tt-ext-bak/backup-to-external-v2.sh:60)
and [`:66`](../scripts/tt-ext-bak/backup-to-external-v2.sh:66)). Split logging in two:

- `log_host` — host-only, always available, used before mount and after unmount.
- `log_detail` — drive-only, enabled after mount and before unmount.

### 7.4 Pre-flight

| Check | Failure |
|---|---|
| `flock -n /run/lock/tt-ext-bak.lock` | exit 6 — a timer run and a manual run must not interleave |
| `findmnt -no SOURCE --target "$BACKUP_MOUNT"` equals the selected device | exit 7 — a stale mountpoint currently means writing to the wrong disk |
| `smartctl -H` on the parent disk | warn, `--force` to continue; a drive that is about to die should not be trusted with the only copy |
| label ambiguous in `blkid` | handled by §3.2, not by `blkid -l`'s arbitrary pick ([`:79`](../scripts/tt-ext-bak/backup-to-external-v2.sh:79)) |

### 7.5 rsync hardening

| Flag | Reason |
|---|---|
| `--numeric-ids` | containers use UIDs with no passwd entry; mapping by name silently changes ownership on restore |
| `--protect-args` | paths with spaces and globs survive without shell interpretation |
| `--exclude="$BACKUP_MOUNT"` on the root leg | if the drive is ever mounted outside `/mnt`, the backup currently copies itself ([`:143`](../scripts/tt-ext-bak/backup-to-external-v2.sh:143)) |
| `--one-file-system` on the root leg | decide explicitly; today any mount not listed in the exclude file is traversed |
| keep `-aAXH` | ACLs, xattrs and hardlinks are load-bearing for Docker data |

### 7.6 Telemetry

- `MANIFEST.json` per snapshot: source sizes, checksum of the exclude files in force,
  rsync stats, the measured cost, the drive serial, the script version. This is what makes
  the next dry run calibratable against what actually happened.
- A `cost:` field in the summary line — free space before minus after, adjusted for
  pruning. `size:` stays as-is (apparent snapshot size) so nothing downstream breaks, but it
  stops being the only number.
- Detail-log retention on the drive, keeping the last `LOG_RETAIN` (default 20).
- A verify pass after the copy: the same itemize run must come back empty. If it does not,
  the run is `PARTIAL`, not `SUCCESS`.

---

## 8. Proposed summary-line evolution

Append-only; every existing field keeps its position and meaning.

```
[<ts>] rc:[AI:0|ROOT:0] status:[SUCCESS] drive:[OMP-UD4TB43] ai_storage:[...] monolith_root:[/] dst:[...] size:[1.4T] snapshots:[6] cost:[52.1G] files:[12431/312] free_after:[168G] mode:[incremental]
```

New: `drive:`, `cost:`, `files:` (changed/new), `free_after:`, `mode:` (`incremental` or
`full`). `mode:[full]` on a drive that was supposed to receive an incremental is the signal
that `latest` went missing.

---

## 9. File-by-file change list

| Path | Action | Purpose |
|---|---|---|
| [`scripts/tt-ext-bak/backup-to-external-v3.sh`](../scripts/tt-ext-bak/backup-to-external-v3.sh:1) | new (or v2 edited in place, per §2) | discovery, selection, dry run, hardened run |
| [`plans/backup-script-review.md`](backup-script-review.md) | new | good / bad / ugly, models analysis — documentation only |
| [`tests/tt-ext-bak/test_backup_plan.sh`](../tests/tt-ext-bak/test_backup_plan.sh:1) | new | offline tests for the parser, the selection rules and the verdict maths |
| [`wiki/backup-strategy.md`](../wiki/backup-strategy.md:1) | appended section | CLI, exit codes, dry-run methodology |
| [`scripts/tt-ext-bak/backup-exclude.txt`](../scripts/tt-ext-bak/backup-exclude.txt:1) | verify only | CRLF, pattern anchoring — see review §4, do not change without a reason |

---

## 10. Tests

The parser, the selection rules and the verdict arithmetic are pure functions of text, so
they are testable with no USB device and no root. Style follows
[`tests/deploy/test_deploy_state.sh`](../tests/deploy/test_deploy_state.sh:42).

Fixture: a copied history log containing the owner's real SUCCESS line plus the awkward
cases.

| Case | Expected |
|---|---|
| one fixture label | selected automatically, no `--label` needed |
| two fixture labels | table printed, exit 3 without `--label`, selected with it |
| no labels | exit 1, message names the pattern and the log path |
| `OMP-UD4TB43` and `OMP-UD4TB430` both present | no cross-contamination; each gets its own last-success |
| a label whose newest line is `status:[FAILED]` | last *successful* is used, not the newest line |
| a label with only `rc:[0]` legacy lines | parsed |
| a label with no SUCCESS line | reported as `never` |
| label present in log but snapshot missing from disk | warn, fall back to newest on-disk |
| equal timestamps | deterministic tie-break on label |
| verdict maths | pass, fail, and fail-with-prune-helps |

Run: `./tests/tt-ext-bak/test_backup_plan.sh`, exit 0 on green, 1 on any failure.

---

## 11. Rollout

1. `--list` with whatever is attached. Confirms discovery and the log parser against reality
   before anything writes.
2. `--dry-run --label=<drive>` on the drive the owner intends to use. This is the run that
   answers "will it fit", including the case where the answer is no.
3. If the verdict fails: `--prune-first` and re-run the dry run, or choose the other drive.
4. First real run on a never-used drive: expect `mode:[full]`, and expect it to be the slow
   one.
5. Only after a clean `SUCCESS` line with `cost:` populated, wire the systemd timer to the
   new invocation.

---

## 12. Open questions for the owner

1. `--dry-run` on an unmounted drive: mount read-only automatically (proposed), or require
   the drive to be pre-mounted so the script never mounts during a "dry" run?
2. Should `--prune-first` become the default for unattended runs, or stay opt-in so a manual
   run never deletes a snapshot the owner did not expect? Until answered, it is opt-in.
3. Should the drive detail logs be kept on the drive at all, given they are the only thing
   that survives a host loss but are never pruned today?
4. Does anything currently parse the history log besides human eyes? If a cron job or
   journal watcher reads `size:`, the `cost:` field should be added to that consumer in the
   same change.

---

## 13. Accepted 2026-12-11

Owner approved this plan as written, with one decision made explicitly: **a new
[`backup-to-external-v3.sh`](../scripts/tt-ext-bak/backup-to-external-v3.sh:1), and nothing
that disturbs the currently running v2.**

Consequences for implementation:

- **v2 is read-only from here.** It keeps every defect in
  [`plans/backup-script-review.md`](backup-script-review.md) §3 until v3 has produced a
  verified `SUCCESS` line with `cost:` populated. The fixes are not back-ported mid-flight,
  and v2's source is not edited, reformatted, or moved.
- **Do not stop, restart, signal, or reconfigure any running v2 process**, and do not switch
  the systemd timer to v3 until rollout step 5 (§11).
- v3 takes its own lock path (§3.2) so it cannot contend with a v2 run.
- The summary log is shared intentionally, so `LAST GOOD BACKUP` sees v2's successes while
  v3 is brought up (§3.2, §8).
- Everything up to and including `--dry-run` is read-only against the drive; the first write
  is the first real run, and only after a dry run on the intended drive has been read.
