<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: plans/backup-drive-43-space-exhaustion-2026-12-12.md % -->
<!-- %ccm_git_object_id: plans/backup-drive-43-space-exhaustion-2026-12-12.md@240 % -->
<!-- %ccm_git_commit_date: 2026-12-14 17:49:47 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: backup: add v3 + tests; retire v1/v2 % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
# Backup drive 43: why the 2026-12-11 run wrote 765.9 GiB and kept none of it

**Status: diagnosis only. Nothing has been changed.** No script was edited, no snapshot was
pruned, no drive was formatted, mounted or unmounted. All investigation was read-only
(`stat`, `du`, `df`, `lsblk`, log reads). This file is the only write, and it is a record,
not an action.

Run investigated: `./scripts/tt-ext-bak/backup-to-external-v3.sh --label=OMP-UD4TB43`
on `2026-12-11 19:31:25` → `2026-12-12 05:48:54` (10 h 17 min).

---

## 1. Answers to the three questions asked

**Did the run save a backup?** No. The snapshot it created,
`snapshot-2026-12-11_19-31-25`, is **not on the drive**. The drive is back to exactly the
free space it had before the run (765.9 GiB). Ten hours of I/O produced nothing.

**Where did it go?** Nowhere and everywhere: the copy ran the drive to **0 bytes free**,
then the script's own retention step deleted the snapshot to recover the space. That is why
the "disk full" alerts are real but the drive now looks healthy.

**Which disk?** `/dev/sdd1`, label `OMP-UD4TB43`, a Seagate **Expansion Desk, USB, 3.6 TB,
rotating**, serial `NA4MZQS4`, mounted `/mnt/OMP-UD4TB43` as `fuseblk`
(ntfs-3g 2022.10.3). It holds **4** snapshots totalling **2.89 TiB** of a **3.64 TiB**
volume. The newest recovery point on it is **2026-08-13, 120 days old**.

**The "failing disk" alerts are not about this drive failing.** Two of the three alert
families are explained in §7 — one is a genuine hardware warning about a *different* disk
(`/dev/sdc`, 167 pending sectors), and one is a permanent false positive caused by the
USB bridge hiding SMART from `sdd`.

---

## 2. What actually happened, in order

| Time | Event |
|---|---|
| 19:31:25 | Drive verified, **765.9 GiB free**. Snapshot dir created, `.incomplete` stamped on it |
| 19:31 → 02:50 | `ai_storage` leg, rc **0** ("rsync clean"), 7 h 19 min |
| 02:50 → 04:44 | `monolith_root` leg, 1 h 54 min, dies with **rc 10** |
| 04:44:49 | `rsync: [generator] write ... No space left on device (28)` ×13, then `[sender] write error: Broken pipe (32)` → `error in socket IO (code 10)` |
| 05:04 → 05:08 | Verification: `ai_storage` 210 remaining, `monolith_root` **1,251,963** remaining |
| 05:26:52 | `snapshot kept but marked PARTIAL` — then, 0.5 s later, `pruning snapshot-2026-12-11_19-31-25` |
| 05:48:54 | Summary printed: cost **765.9 GiB**, `Free after: 3.6MiB`, `Total snapshots: 4` |
| now | Free space is **765.9 GiB again** — the prune gave it all back |

The 22 minutes between "PARTIAL" and the summary is `rm -rf` of a 765.9 GiB tree on
ntfs-3g. That deletion is the whole story of the disappearing backup.

**rc 10 is not a USB fault.** `error in socket IO (code 10)` here is rsync's local
generator/receiver pipe collapsing *because* the receiver could no longer write — the
`No space left on device` lines precede it. Nothing in the logs indicates a bridge, cable
or media failure on `sdd`.

---

## 3. Root cause: `--link-dest` has never deduplicated on this drive

Not "stopped working". **Never worked, not once.** The same relative file exists in all four
snapshots as four different inodes, each with link count 1:

```
snapshot-2026-01-23_20-26-46  inode 4129893   nlink=1
snapshot-2026-03-06_17-58-28  inode 7556850   nlink=1
snapshot-2026-04-25_14-40-12  inode 11045394  nlink=1
snapshot-2026-08-13_18-00-32  inode 15184704  nlink=1
```

Per-snapshot apparent size confirms four standalone full copies: **474.0 / 534.0 / 536.9
GiB** and the August one ≈**1.38 TiB** (derived: 2.89 TiB used − the three measured). Their
sum *is* the drive's used space. `wiki/backup-strategy.md` states the design intent — "each
snapshot is incremental (hardlinked unchanged files)" — and that intent has never been
realised on this drive.

### The mechanism

[`rsync_flags()`](../scripts/tt-ext-bak/backup-to-external-v3.sh:748) builds `-aH
--numeric-ids --protect-args`, and `-a` implies **`-p -o -g`**. The target is `fuseblk`,
which cannot store POSIX mode or ownership: everything written there reads back
`-rwxrwxrwx root:root`.

Proof, one file, both sides:

| | mode | owner | mtime |
|---|---|---|---|
| `/etc/hostname` (source) | `-rw-r--r--` | `root:root` | `2025-08-07 17:51:42.353710679` |
| `.../monolith_root/etc/hostname` (drive) | `-rwxrwxrwx` | `root:root` | `2025-08-07 17:51:42.353710600` |

Identical mtime to 100 ns. Different mode. rsync's `--link-dest` only hardlinks a file it
considers *unchanged*, and "unchanged" includes mode, uid and gid whenever `-p -o -g` are
in force. So **every file on this drive fails the test forever**, and rsync copies the
bytes instead of linking the inode.

The script already knows the target is degraded and drops ACLs and xattrs at
[line 754](../scripts/tt-ext-bak/backup-to-external-v3.sh:754), but leaves `-p -o -g`
switched on. That single mismatch — metadata preserved on behalf of a filesystem that
cannot hold it — is the primary cause. It also means the four `WARN` lines at startup
("a restore from this drive will not reproduce uid/gid, permissions...") have been true of
every run while the flags still demanded that metadata.

Files owned by `mpegg` add a second, independent blocker: the drive forces uid/gid to
`0/0`, so `-o -g` mismatch alone would stop the link even if modes matched.

### Why the verification did not catch it

[`verify_leg()`](../scripts/tt-ext-bak/backup-to-external-v3.sh:1072) runs `-anrltH` —
deliberately **without** `-p -o -g`, with the comment that those would "report a difference
on every file forever". The consequence is that the verifier is blind to the exact defect
that forces the re-copy: it compares size and mtime, finds them equal, and reports the
`ai_storage` leg nearly clean while that leg had just rewritten every byte. Verification
and copying disagree about what "unchanged" means.

---

## 4. Why the pre-flight said PASS and the drive still filled

The `--dry-run` at 19:02 finished 19:26 and was authoritative-looking:

```
ai_storage     changed 1226237 (1225211 new)  hardlinks 55500   bytes to write 130.6GiB
monolith_root  changed 1047359 (1001765 new)  hardlinks 32079   bytes to write 221.4GiB
total to write 352.1GiB  (+5% = 369.7GiB)
free 765.9GiB  reserve 200.0GiB  available 565.9GiB
VERDICT: PASS - the copy fits, 196.2GiB to spare
```

Reality: **765.9 GiB written**, then ENOSPC. The estimate was wrong by more than 2×.

[`estimate_tree()`](../scripts/tt-ext-bak/backup-to-external-v3.sh:839) runs the dry run
with the *previous snapshot as the destination*
([line 847](../scripts/tt-ext-bak/backup-to-external-v3.sh:847)) rather than into an empty
target with `--link-dest`. In that arrangement a file whose content and mtime match but
whose mode differs itemises as `.f...p.....` — an attribute-only line, **no data moved,
zero bytes counted**. In the real run the destination is empty, so the same file is not
"unchanged" against the link-dest, must be created, and **the full file is written**.

So the estimator counted only the files that *genuinely changed* (130.6 GiB + 221.4 GiB) and
silently omitted every file whose only problem was the mode/owner mismatch — which is every
file. The verification output shows the same blind spot from the other side: the samples it
printed are all `p`/`o`/`g` attribute lines (`.f...pog...`, `.f...p.....`), while its
`1,251,963` count comes from `>f` lines, i.e. genuinely missing data on the root leg.

Corroboration that the copy was a full copy, not a 352 GiB delta: the ENOSPC lines all
appear in `monolith_root/home/mpegg-adm/whisper-env/lib/python3.10/site-packages/nvidia/…`,
i.e. the `ai_storage` leg had already consumed nearly the whole drive before the root leg
got far. Measured tree sizes are ~495 GiB (`ai_storage`, from its filesystem) and ~221 GiB
(root leg, from the dry run) — ≈716 GiB, against 766 GiB free. That leaves ~50 GiB of
margin, which is not enough once NTFS slack for >2 M files and the duplicated docker
overlay `merged` views (each container's flattened rootfs copied again alongside the layers
beneath it) are added.

---

## 5. Why the snapshot was then deleted

1. [line 1167](../scripts/tt-ext-bak/backup-to-external-v3.sh:1167) stamps `.incomplete`
   when the snapshot is created.
2. On PARTIAL, [line 1207](../scripts/tt-ext-bak/backup-to-external-v3.sh:1207)
   deliberately leaves the marker: *"The marker stays: this tree is not a link target and
   not a restore point."*
3. [`prune_snapshots()`](../scripts/tt-ext-bak/backup-to-external-v3.sh:800) collects **any**
   directory containing `.incomplete` as a victim
   ([lines 808–811](../scripts/tt-ext-bak/backup-to-external-v3.sh:808)) — comment: *"not
   restorable, not a link target, pure waste"* — and
   [line 829](../scripts/tt-ext-bak/backup-to-external-v3.sh:829) `rm -rf`s it.
4. `prune_snapshots` is called unconditionally at
   [line 1224](../scripts/tt-ext-bak/backup-to-external-v3.sh:1224), **in the same run**.

So the log line "snapshot kept but marked PARTIAL" is contradicted half a second later by
the deletion of that same snapshot. The retention *count* was never the trigger — retention
is 8 and only 5 snapshots existed. The `.incomplete` marker alone was sufficient.

### Why `Free after: 3.6MiB` is misleading

`FREE_AFTER` is captured at [line 1221](../scripts/tt-ext-bak/backup-to-external-v3.sh:1221)
and the prune runs at [line 1224](../scripts/tt-ext-bak/backup-to-external-v3.sh:1224), so
the summary at [line 1240](../scripts/tt-ext-bak/backup-to-external-v3.sh:1240) prints the
free space of the drive **before** 765.9 GiB was reclaimed. `COST_BYTES`
([line 1229](../scripts/tt-ext-bak/backup-to-external-v3.sh:1229)) inherits the same skew:
it is the gross write cost, not the net cost of the run, which was zero.

---

## 6. Capacity: this drive cannot hold what the retention policy asks for

| Item | Value |
|---|---|
| Volume | 4,000,786,124,800 B = 3.64 TiB |
| Used | 3,178,383,630,336 B = **2.89 TiB** (4 full snapshots) |
| Available | 822,402,494,464 B = **765.9 GiB** |
| `MAX_SNAPSHOTS` | **8** ([line 45](../scripts/tt-ext-bak/backup-to-external-v3.sh:45)) |
| One full copy | ≈ 0.7 TiB (≈ 495 GiB ai_storage + ≈ 221 GiB root leg) |

With dedup broken, 8 snapshots need **≥ 5.7 TiB** on a 3.64 TiB drive. Even 5 full copies
do not fit. This is why the 2026-08-13 snapshot is 120 days old: the last four months of
attempts have all had to fit in the space left over from four full copies, and none did.

---

## 7. The alerts, mapped

| Alert | Source | Verdict |
|---|---|---|
| `DiskLow` (<15% free), `DiskFillingFast` (`predict_linear` → 0 within 4 days) | [`host.yml:39`](../infra/docker/prometheus/rules/host.yml:39) | **Real.** `/mnt/OMP-UD4TB43` went 21% → 0% and sat at ~0 for ~64 minutes until the prune |
| `DiskSmartHealthFailed` (`tt_disk_smart_health_ok == 0`) | [`host.yml:113`](../infra/docker/prometheus/rules/host.yml:113) | **False positive, permanent.** `sdd` cannot report SMART through the USB bridge, so the collector publishes `0` |
| `DiskSectorsPending` | [`host.yml:130`](../infra/docker/prometheus/rules/host.yml:130) | **Real, but not drive 43.** `/dev/sdc` = `WDC WD40EFRX` serial `WD-WCC4EHJF6EEZ`, **167** pending sectors, no pool/role labels (the idle former `gallery` spare) |

The false positive is visible in the live collector output:

```
tt_disk_smart_health_ok{device="sda",model="WDC WD40EFRX-68WT0N0",serial="WD-WCC4E1021051",pool="gallery",role="vdev"} 1
tt_disk_smart_health_ok{device="sdc",model="WDC WD40EFRX-68WT0N0",serial="WD-WCC4EHJF6EEZ"} 1
tt_disk_smart_health_ok{device="sdd",model="-",serial="-"} 0     <-- unreadable, not failing
```

`tt_disk.pending_sectors{device="sdc"}` is `167`; every other device is `0`.
`tt_disk.udma_crc_errors{device="sda"}` is a static `14` (cumulative — `DiskInterfaceErrors`
alerts on `delta()`, so it only fires if it climbs). The backup script itself logs
`SMART health unavailable for /dev/sdd (USB bridge); continuing`, i.e. it knew, and the
metric pipeline did not get the same memo.

---

## 8. Assessment: would reformatting 43 as ext4 fix dedup?

**Yes — that removes the primary cause, and it is the cleanest fix of the options.** But it
is neither sufficient on its own nor free.

### Why it fixes it

ext4 stores mode, uid and gid natively, so rsync's `chown`/`chmod` succeed, the destination
metadata matches the source, `unchanged_file()` returns true, and `--link-dest` links
instead of copying. The four startup `WARN` lines stop appearing, `POSIX_META` flips to 1 so
`-A -X` are kept, restore fidelity comes back, and — the point — every run after the first
becomes a genuine delta. The `~200 GB per weekly change` figure in
`wiki/backup-strategy.md` becomes reachable instead of fictional.

### Capacity after a wipe

A freshly formatted 3.64 TiB ext4 (≈3.6 TiB usable) gives: one full base ≈0.7 TiB, leaving
≈2.9 TiB for deltas. Retention 8 at a realistic 50–150 GiB per delta is comfortable — the
exact opposite of today's arithmetic. Note the 352 GiB delta the dry run predicted is
*inflated by the estimator bug in §4* and by the 120-day gap since the last base; steady-state
deltas should be much smaller.

### What it costs, and what it does not fix

- **It destroys the only off-machine copies.** All four snapshots including the 120-day-old
  August one. That is a deliberate, irreversible loss and the single biggest cost of this
  option; anything irreplaceable should be pulled off `sdd` first.
- **The label must stay `OMP-UD4TB43`** (or `BACKUP_LABEL_REGEX` must change). Discovery
  matches `^OMP-UD[0-9]+TB[0-9]+$`; a reformatted drive with a different label is invisible
  to `--list` and `--label`.
- **ext4 gives up cross-platform readability.** NTFS was presumably chosen so the archive
  can be read on Windows. ext4 cannot. If that matters, the flag fix (F1) is the only path
  that keeps NTFS.
- **It does not fix the other three defects.** Without F2 a future partial run still
  deletes itself; without F3 the summary still lies about free space; without F4 the
  pre-flight still under-estimates and can still green-light a run that cannot fit. And
  without F5 the retention count is still larger than the drive.
- **It does not help the SMART alert.** `sdd` will still be unreadable over the bridge and
  still alert CRITICAL every 5 minutes until F7.
- **First run after the wipe is a full 0.7 TiB copy** — fine on a clean volume, but it must
  be a clean volume.

### The alternative that needs no reformat

Keep NTFS and stop asking it for metadata it cannot store: when `POSIX_META=0`, build the
flags as `-rltH --numeric-ids --protect-args --no-perms --no-owner --group
--no-acls --no-xattrs --no-specials --no-devices` (F1). `-t` is safe — NTFS stores mtime,
as the `/etc/hostname` comparison shows. `--link-dest` then works today, at the cost of
permission fidelity that NTFS never had anyway. This is the faster fix; reformatting is the
better long-term fix because it also restores faithful restores.

**Do not count on `ntfs3`** (the in-kernel driver) as a shortcut: it synthesises mode and
owner from `uid=`/`gid=`/`umask=` mount options exactly as ntfs-3g does, so the same
mismatch survives. Only a filesystem that stores the metadata per file, or dropping the
preserve flags, fixes this.

---

## 9. Documented fixes (proposals only — none applied)

Ordered by value. Each is stated with its location so it can be reviewed before anyone
touches the script.

### F1 — Make the copy flags match what the target can store *(primary fix)*
[`rsync_flags()`](../scripts/tt-ext-bak/backup-to-external-v3.sh:748), the `POSIX_META=0`
branch at [line 754](../scripts/tt-ext-bak/backup-to-external-v3.sh:754).

Add `--no-perms --no-owner --group` alongside the existing `--no-specials --no-devices` (or
build from `-rltH` instead of `-aH`). Result: destination metadata can match source
metadata, `--link-dest` links, and the incremental design finally works. Either this or an
ext4 reformat (§8) — not both required, but both is best.

### F2 — Never delete the snapshot in the run that created it
[`prune_snapshots()`](../scripts/tt-ext-bak/backup-to-external-v3.sh:800), victim collection
at [line 809](../scripts/tt-ext-bak/backup-to-external-v3.sh:809), called at
[line 1224](../scripts/tt-ext-bak/backup-to-external-v3.sh:1224).

Pass the current `SNAPSHOT_DIR` in and skip it as a victim; let the *next* run decide. Or,
if discarding partials is the intent, say so plainly in the log and the summary instead of
logging "kept". Today a 10-hour run that got 90% of the way keeps nothing, which is the
worst of both policies. Also correct the misleading wording at
[line 1203](../scripts/tt-ext-bak/backup-to-external-v3.sh:1203).

### F3 — Report free space *after* pruning, and both numbers
[Lines 1221](../scripts/tt-ext-bak/backup-to-external-v3.sh:1221) and
[1228–1240](../scripts/tt-ext-bak/backup-to-external-v3.sh:1228).

Capture free space after `prune_snapshots` for the headline figure, and print the pre-prune
value separately as "reclaimed by prune". The current output reports a drive that is 100%
full when it is 21% full, which is what made this incident look like a disk-capacity
emergency rather than a dedup failure.

### F4 — Make the pre-flight estimate use the real run's decision
[`estimate_tree()`](../scripts/tt-ext-bak/backup-to-external-v3.sh:839), the rsync call at
[line 847](../scripts/tt-ext-bak/backup-to-external-v3.sh:847).

Estimate by dry-running into an **empty scratch target with `--link-dest=<prev>`**, so rsync
answers the same question the real run asks, instead of comparing source against `$prev` as
the destination. Failing that, count `%l` for any `.f` line carrying an `o`/`g`/`p`
difference as a transfer. This is the fix that prevents a repeat of "PASS with 196 GiB to
spare" followed by ENOSPC.

### F5 — Derive retention from measured snapshot size
`MAX_SNAPSHOTS` default at [line 45](../scripts/tt-ext-bak/backup-to-external-v3.sh:45), and
the verdict at [lines 994–1044](../scripts/tt-ext-bak/backup-to-external-v3.sh:994).

Refuse the run when `existing_snapshots × full_copy_size + predicted_cost` exceeds
available space (the dry run already computes the inputs at
[line 1022](../scripts/tt-ext-bak/backup-to-external-v3.sh:1022)). On this drive that means
retention **4**, not 8, until dedup actually works — and 4 is only viable if F1 or the
reformat lands.

### F6 — Stop archiving the swap image
[`backup-exclude-monolith.txt`](../scripts/tt-ext-bak/backup-exclude-monolith.txt:1) lists
`/swapfile` but not `/swap.img`, which is why verification printed
`swap.img | 8589934592` — 8 GiB rewritten on every full copy, and useless in an archive.

### F7 — Stop the SMART collector from crying wolf on USB bridges
[`emit-disk-metrics.sh`](../scripts/emit-disk-metrics.sh:188) (emits
`tt_disk_smart_health_ok`), rule at
[`host.yml:113`](../infra/docker/prometheus/rules/host.yml:113).

Publishing `0` for "could not read health" makes `DiskSmartHealthFailed` fire CRITICAL
forever on any USB-bridged drive. Omit the series when model/serial are `-`, or emit a
distinct "unknown" value and gate the rule on readability. Until then, a real SMART failure
on a USB drive is indistinguishable from this permanent false positive, which is exactly the
condition the `disk-health` group was created to prevent.

### F8 — Hardware item unrelated to this backup
`/dev/sdc` (WDC WD40EFRX, `WD-WCC4EHJF6EEZ`) carries **167 pending sectors** and no pool
membership — it is the idle former `gallery` spare, the precise scenario the rule documents
from 2026-11-28. A long self-test is the next step:
`sudo smartctl -t long /dev/sdc`. Do not put it back into service as a spare without it.

---

## 10. How to validate each fix without a full run

- **F1**: `rsync -anH --no-perms --no-owner --group --link-dest=<prev> <src>/ <empty-dir>/ -i`
  and check for `hf` lines where today's run produces `>f`. Or test the drive directly:
  create two files, `ln file1 file2`, confirm `stat -c %h file2` reports `2`.
- **F2**: a deliberately-failed short run (bad `AI_STORAGE_SOURCE`) must leave its snapshot
  directory in place, with the summary naming it.
- **F3**: compare the summary's free-after against `df -B1` immediately after exit.
- **F4**: run the fixed estimator and a real run against a small `AI_STORAGE_SOURCE`
  subtree; the predicted bytes must be within the 5% slack of what `df` actually loses.
- **F5**: `--dry-run` on this drive today must **refuse** (one more full copy cannot fit in
  765.9 GiB) instead of passing.
- **F7**: after the change, `tt_disk_smart_health_ok{device="sdd"}` must be absent or
  explicitly unknown, and `DiskSmartHealthFailed` must go quiet.

---

## 11. Open items

- **Exact bytes per leg.** The run died before rsync printed its statistics block, so the
  split between the two legs is inferred, not measured: 13 ENOSPC lines, all inside
  `monolith_root/home/mpegg-adm/whisper-env/…`, imply the `ai_storage` leg had already
  consumed nearly the whole drive. A `du -sb` of the August snapshot's two trees is still
  running at the time of writing; it would settle the per-snapshot cost table.
- **Source size at run time.** `/mnt/ai_storage` currently occupies ~495 GiB of its
  filesystem, but docker overlay churn over those 10 hours is unquantified, and the `merged`
  views are copied in addition to the layers beneath them, which is a multiplier the
  estimator and `df` both hide.
- **Which alerts were actually mailed on 11–12 Dec.** Prometheus is not reachable from this
  shell (`localhost:9090` returned nothing), so §7 maps the rules and the live metric values
  rather than the delivered messages.
- **The two earlier aborted runs** on 11 Dec (`16:29:18`, `19:00:49`, both `ABORTED /
  did not complete`, killed by signal — a `16:28` dry run also observed the drive at
  **0B free** from a previous partial) are consistent with the same failure repeating all
  day. Their `.incomplete` snapshots explain the snapshot count dropping 7 → 4. They were
  not investigated further because the 19:31 run reproduces the mechanism completely.

---

## 12. Purpose, permissions, speed and format

The questions that follow from the diagnosis, answered against what is actually in the
archive rather than against what the script's preamble claims.

### 12.1 What these USB backups are for

The archive is two trees:

| Tree | Contents | Deliberately excluded |
|---|---|---|
| `ai_storage` | docker application state — configs, volumes, databases, media, TermiteTowers-managed appdata | caches, `*/tmp/`, rotated logs |
| `monolith_root` | `/` — `/etc`, `/home`, `/usr/local`, service config and code | `/var/lib/docker`, `/var/lib/containerd`, `/var/lib/snapd`, `/var/snap`, `/var/log`, `/var/cache`, `/var/spool`, `/var/backups`, `/mnt`, `/media`, `/tmp`, `/proc`, `/sys`, `/dev`, `/run` ([`backup-exclude-monolith.txt`](../scripts/tt-ext-bak/backup-exclude-monolith.txt:1)) |

So it is **not a bare-metal image**: no container images, no package caches, no bootloader
state, no logs. It is a **configuration-plus-state archive**.

That makes the honest answer to "easy restore after a full disk failure, or lost-file
recovery" — **both, but it is genuinely good at only the second**:

- *Full-disk failure* is possible: reinstall the OS, install docker, clone TermiteTowers,
  `docker compose up` to re-pull images, then restore `/etc`, `/home` and `ai_storage`.
  That is a rebuild, not a restore, and it takes hours with a runbook in hand.
- *Lost files and app recovery* is what it is shaped for — a browsable, mountable tree with
  no tarball to unpack. That is the mealie case, and it is the use that has actually
  happened.

**Documentation gap found while checking this:** the restore runbook in
[`wiki/backup-strategy.md`](../wiki/backup-strategy.md:321) still instructs the reader to
verify snapshots under `/mnt/OMP-UD8TB61/` — a drive label no longer attached (nothing in
`lsblk` answers to it). In a real emergency that step fails immediately. It also states
retention of **4** snapshots while the script defaults to **8**
([line 45](../scripts/tt-ext-bak/backup-to-external-v3.sh:45)). Both are documentation-only
fixes; recorded here, not applied.

### 12.2 Are the dropped permissions a real concern?

Mostly not for archiving — and yes in two specific places worth being deliberate about.

- **For the archive itself: no.** A restore onto Linux re-applies ownership anyway; nothing
  in a `--link-dest` snapshot needs the mode bits *stored*.
- **At restore time: yes, for a subset.** Docker containers running with `PUID`/`PGID`
  (immich, nextcloud, mealie, jellyfin and similar) refuse to start, or silently fail to
  write, when their appdata comes back as `root:root`. That is exactly the moment of an
  emergency restore. Mitigation is a documented post-restore `chown -R <uid>:<gid>` step in
  the runbook — not a reason to preserve metadata, but not nothing either.
- **As a security property: yes, and this is the part worth noticing.** `fuseblk` does not
  merely fail to store the mode — it presents everything as `-rwxrwxrwx`. The archive
  contains `/etc` (shadow, SSH host keys, TLS private keys) and application `.env` files
  holding database and API credentials. On that drive they are **world-readable and
  world-writable on unencrypted, portable media**: a plaintext credential store that any
  machine mounting it can read or tamper with. Source permissions existed to prevent
  exactly that, and none of that protection survives the trip.

Converting the volume to ext4 removes the middle point and most of the first two for free.
Encryption is a separate, orthogonal question.

### 12.3 Would leaving NTFS behind make it faster?

Yes, measurably — but it is the *second* biggest win, not the first.

Measured from this run: ~766 GiB moved in 10 h 17 m, averaging around **21 MB/s**; the
`ai_storage` leg alone took 7 h 19 m. A USB 3.0 spinning "Expansion Desk" of that class
sustains well over 100 MB/s, so the run sat **5–7× below the hardware ceiling**.

Where the time goes:

- `ntfs-3g` is FUSE. Every `open`/`close`/`chmod`/`utime`/`link` is a userspace round-trip.
  With >2 M files touched, the metadata path dominates the byte path.
- rsync attempts a `chmod` on every one of those files and it can never succeed — millions
  of wasted syscalls, and every file then fails the "unchanged" test (F1).
- Millions of tiny files mean MFT growth and fragmentation, worsening each run.

Ranking the wins, largest first:

1. **Fix dedup (F1 or reformat)** — turns a full 766 GiB copy into a delta. An order of
   magnitude less work, not 2×.
2. **Native filesystem instead of FUSE** — removes the per-file round-trips on whatever does
   still get copied, and makes `--link-dest` one metadata op instead of a full data copy.
3. **USB link speed** — the hard floor, unchanged by any of this.

Caution: ext4 alone does not make this fast. With dedup still broken you would copy 766 GiB
per run, just more briskly.

### 12.4 If 43 is going to be wiped, what format?

**ext4 — recommended.** Hardlinks, xattrs and ACLs natively, journal replay after a yanked
cable, ubiquitous tooling, and `--link-dest` snapshots work with no ceremony. Linux-only
readability is fine, because the restore target is Linux.

Two choices worth making at `mkfs` time:

- `-m 1` instead of the default 5% root reserve. On a 3.6 TiB archive volume that returns
  roughly **180 GiB** a root-owned backup volume will never use.
- Keep the label **`OMP-UD4TB43`**, or `BACKUP_LABEL_REGEX` must change, because discovery
  matches `^OMP-UD[0-9]+TB[0-9]+$`.

Alternatives, ranked:

- **btrfs** — the only serious one, for a single reason: **checksums**, so bit rot on a USB
  archive is detectable (`btrfs scrub`), plus optional compression. Against it: COW
  snapshots duplicate what `--link-dest` already does, and btrfs on a drive that gets
  unplugged carelessly is a riskier combination than ext4. Choose it only if integrity
  checking is worth more than simplicity.
- **XFS** — fine, no advantage for this shape of data, cannot shrink, needs `xfs_repair`
  after unclean shutdowns. Skip.
- **ZFS** — already in use for `gallery` and would give checksums and `zfs send`, but
  import/export ceremony for a plug-in archive, and no redundancy with a single drive, makes
  it overkill.
- **exFAT** — strictly worse than NTFS here: no hardlinks, no permissions, no journaling,
  poor metadata performance with millions of small files.

No format is both Windows-readable and dedup-capable. Since the restore target is Linux,
dedup wins.

### 12.5 Drive 42 staying NTFS for a while

Coherent and low-risk, with two conditions.

- **42 is currently the better recovery point** — its snapshot is 2026-09-19 versus
  2026-08-13 on 43 — so protect it. Nothing should be wiped on 42 until 43 has produced a
  complete, verified snapshot. Sequence: fix, prove a clean run on 43, then 42 can be
  recycled.
- **42 has the same defect.** Its history entry (`snapshot-2026-09-19_09-52-03
  size:[1.4T] snapshots:[5]`) shows full copies there too, so it will meet the same wall.
  Whatever the filesystem, F2 (never self-delete a partial) and F5 (derive retention, refuse
  a run that cannot fit) should apply to 42 as well — those are what stop a failed run from
  destroying what it just wrote. And if 42 stays NTFS, F1's `--no-perms --no-owner --group`
  makes dedup work there despite the filesystem.

### 12.6 The largest risk is not the format

It is recency. 120 days on 43 and 84 days on 42 is a weak answer to a disk failure, and no
filesystem choice changes that. The order that matters: make a complete snapshot possible
(F1/F2/F5, or a reformat), get one verified good run, and only then optimise format and
speed. F4 is subsumed: the misestimate was a symptom of the metadata mismatch, not an
independent defect.

---

## 13. Executed 2026-12-12: drive 43 reformatted, four fixes applied

Authorised by the owner, following the assessment in §8. The drive was wiped and the script
changed; nothing else was touched.

### 13.1 The drive

| Before | After |
|---|---|
| `/dev/sdd1`, `ntfs`, label `OMP-UD4TB43`, 2.89 TiB used / 766 GiB free | `/dev/sdd1`, `ext4`, label `OMP-UD4TB43`, 28 K used / 3.6 TiB free, UUID `520114db-784c-4fdc-bcb0-51cc27a2448e` |
| four full snapshots, newest 2026-08-13 | no snapshots — `history: last good backup: never` |

Guards enforced before anything was written: disk serial `NA4MZQS4`, size 3.6 T, transport
`usb`, partition label `OMP-UD4TB43`, old fstype `ntfs`. The unmount needed `nautilus -q`
first — a file manager held an open descriptor on the mount and `umount` refused until it
exited. `wipefs` removed only the NTFS signature from `sdd1`; the partition table was never
touched.

Created with `mkfs.ext4 -L OMP-UD4TB43 -m 1 -i 65536`: 1% root reserve (~180 GiB returned
versus the 5% default) and 61,048,832 inodes.

**Proof that dedup will now work**, which is the whole point of the exercise:

```
mode=600 nlink=2 inode=12 .tt_probe1
mode=600 nlink=2 inode=12 .tt_probe2
PROBE OK: mode preserved and hardlink created
```

Mode sticks and hardlinks are created — neither was possible on the old `fuseblk` volume.
`stat -f -c %T` reports `ext2/ext3`, which maps to `POSIX_META=1` at
[line 715](../scripts/tt-ext-bak/backup-to-external-v3.sh:715), so `-AX` is kept and the
degraded-metadata branch is no longer taken.

### 13.2 The script

| Fix | Location | Change |
|---|---|---|
| F1 | [`line 762`](../scripts/tt-ext-bak/backup-to-external-v3.sh:762) | `--no-perms --no-owner --no-group` added to the `POSIX_META=0` branch only, so NTFS/exFAT targets stop failing the "unchanged" test. Also mirrored into the estimator at [line 863](../scripts/tt-ext-bak/backup-to-external-v3.sh:863) and [line 1070](../scripts/tt-ext-bak/backup-to-external-v3.sh:1070), which previously hardcoded its own rsync flags |
| F2 | [`line 820`](../scripts/tt-ext-bak/backup-to-external-v3.sh:820) | `prune_snapshots()` skips `${SNAPSHOT_DIR}`; the run that wrote a partial can no longer delete it |
| F3 | [`lines 1275–1300`](../scripts/tt-ext-bak/backup-to-external-v3.sh:1275) | free space captured before *and* after pruning; `cost` is the copy, `Reclaimed by prune` is the rest, `free after` is finally true |
| F5 | [`line 1160`](../scripts/tt-ext-bak/backup-to-external-v3.sh:1160) and [line 1186](../scripts/tt-ext-bak/backup-to-external-v3.sh:1186) | `source_ceiling_bytes()` plus a pre-copy guard that refuses a full run which cannot fit, checked before any snapshot directory exists |

`bash -n` clean. The script is **untracked in git** (`??` in `git status`), so there is no
committed diff — worth adding before further edits.

### 13.3 A fifth defect found by the dry run

With no previous snapshot, the estimator takes its full-copy branch and parses
`Total file size:` — and the slice length was off by one character:

```
old(-9)  = 51136789012      <-- last digit dropped, ~10x under-report
new(-8)  = 511367890123
```

Anchored to `RLENGTH - 9` instead of `- 8` at
[line 907](../scripts/tt-ext-bak/backup-to-external-v3.sh:907). Invisible until now because
a full copy is only estimated when no snapshot exists, which had never happened. Fixed and
unit-checked before any verdict was trusted.

### 13.4 Corrected dry run

```
ai_storage     3,474,627 files   511.4 GiB
monolith_root  1,331,864 files   312.8 GiB
total to write 824.1 GiB  (+5% = 865.3 GiB)
free 3.6TiB  reserve 200 GiB  available 3.4TiB
VERDICT: PASS - the copy fits, 2.5TiB to spare
```

This also resolves the open item in §11. A full copy is **824 GiB**, and the 2026-12-11 run
had **766 GiB** free — so the ENOSPC was arithmetic rather than mysterious, and there was no
unexplained 190 GiB. The earlier dry run's 352 GiB was fiction on two counts: the metadata
mismatch hid every perms-only re-copy, and (for full copies) the parser dropped a digit.

### 13.5 Still open

- **The real copy has not been run.** The dry run is authorised and complete; the multi-hour
  write is not.
- **History still names the wiped snapshot.** Startup now warns
  `history names .../snapshot-2026-08-13_18-00-32 but it is not on this device` and falls
  back to "none" correctly. Harmless, but the history log will read `last good backup: never`
  until the first success.
- **Cosmetic:** the pre-escalation pass emits several `Permission denied` lines trying to
  write the detail log under `/mnt/ai_storage/metadata/logs` before re-executing under
  `sudo -A`. Pre-existing, harmless, noisy.
- **F6** (`/swap.img`, 8 GiB per full copy), **F7** (the `sdd` SMART false positive) and
  **F8** (`sdc`, 167 pending sectors) remain undone.
- **Retention:** `MAX_SNAPSHOTS` is still 8. With dedup working that is now plausible
  (0.8 TiB base plus deltas in 3.6 TiB), but it should be revisited once run #1 and #2 give
  a real measured delta instead of a prediction.

---

## 14. The first real run on the new volume

`--label=OMP-UD4TB43`, 2026-12-12 12:20:26 → 14:14:18 (1 h 54 m).

| Measure | Result |
|---|---|
| Cost | **820.9 GiB**, against 824.1 GiB predicted — **0.4% error** |
| Throughput | ≈**121 MiB/s** average, against ≈21 MB/s on the old `fuseblk` volume — roughly **6×** |
| `ai_storage` leg | rc 0, clean, 67 min (3.47 M files, 511 GiB) |
| `monolith_root` leg | rc 0, clean, 42 min (1.33 M files, 313 GiB) |
| Metadata | `posix_metadata: true`; sampled file is `-rw-r--r-- root:root` on both sides |
| F3 accounting | `Cost 820.9GiB`, `Reclaimed by prune 0B`, `Free after 2.8TiB` — all three now true |
| F2 behaviour | `nothing to prune (retention 8; 0 complete snapshots, keep 8)` — the snapshot survived its own run |
| F5 guard | `full-copy space check passed: need ~897.6GiB, available 3.4TiB` |
| F1 path | rsync ran `-aH --numeric-ids --protect-args -AX`, i.e. the NTFS-only flags correctly did not apply |

### 14.1 A tenth defect: the verifier and the copy disagreed

The snapshot was marked **PARTIAL** even though both legs returned rc 0. Two independent
causes, one a bug and one real:

- **`monolith_root`: 644,580 reported missing — a verifier bug.** [`verify_leg()`](../scripts/tt-ext-bak/backup-to-external-v3.sh:1104)
  ran `-anrltH` without `-x`, while the copy ran with `-x`. So it walked into `/boot/efi` (a
  separate vfat filesystem) and `/gallery` (ZFS) and called every file there absent. The
  samples it printed say it plainly: `boot/efi/EFI/BOOT/BOOTX64.EFI`. Re-running the
  comparison with the copy's own flags gives **0 files**. Fixed: the verifier now uses
  [`rsync_flags()`](../scripts/tt-ext-bak/backup-to-external-v3.sh:748) so the two cannot
  drift apart again.
- **`ai_storage`: 154 files — real, and permanent.** The samples are
  `dns/powerdns-mysql/ibdata1`, `binlog.000080`, `undo_001`, `#ib_16384_0.dblwr`: a live
  MariaDB that kept writing while rsync read it. Re-checking 90 minutes later gave 190, not
  154 — the number is a clock, not a defect.

### 14.2 Why this matters more than a warning line

The `.incomplete` marker is still present, and
[`prev_snapshot()`](../scripts/tt-ext-bak/backup-to-external-v3.sh:782) skips incomplete
snapshots. So **the next run would ignore this 821 GiB snapshot and copy all 821 GiB again** —
and would end PARTIAL again, for the same live-database reason. The one-line fix in 14.1 does
not break that cycle on its own, because the MariaDB churn alone keeps `verify_remaining`
above zero.

The snapshot itself is sound: the root leg verifies clean, and the `ai_storage` differences
are files that changed while being read, not files that failed to copy. It is complete
enough to serve as a link-dest base — `--link-dest` only reuses a file when size, mtime and
mode all match, so a changed database file would simply be re-copied.

That leaves a policy question for the owner rather than another code change: the marker
currently conflates **"the copy was cut short"** (must never be a link target) with
**"files changed while we read them"** (expected on a live system, and safe to link
against). A hot copy of InnoDB files is also not crash-consistent in the first place, which
is a separate and pre-existing limitation of archiving live databases with rsync.

---

## 15. Policy split, and the first incremental run

### 15.1 The two meanings, separated

Owner decision: **rc 0 legs plus read-time churn counts as complete.** Implemented at
[`line 1262`](../scripts/tt-ext-bak/backup-to-external-v3.sh:1262):

| Leg exit code | Meaning | Marker |
|---|---|---|
| `0` | copied everything it was asked to | cleared |
| `24` | source files vanished mid-copy — churn | cleared |
| `23` | files genuinely could not be transferred | **kept** (not a link target) |
| fatal (`11/12/13/30`) | already `die 5` above | kept |

Verification differences are now reported as churn, logged explicitly, and recorded in
`MANIFEST.json` under `verify_remaining` plus a new `status` field. Without this split the
snapshot could never become a link-dest base, so every run would have re-copied 820.9 GiB
indefinitely.

The existing 12-20-26 snapshot had its marker cleared by hand, `latest` symlinks created, and
`MANIFEST.json` annotated with why (`completion_note`), so the record still says the
verifier had reported 644,580.

### 15.2 Run #2: the incremental that proves it

`2026-12-12 15:20:04 → 15:29:14` (9 min 10 s), `--label=OMP-UD4TB43`, no arguments changed.

| Measure | Run #1 (full) | Run #2 (incremental) | Ratio |
|---|---|---|---|
| Status | PARTIAL → accepted SUCCESS | **SUCCESS** | |
| Cost | 820.9 GiB | **6.5 GiB** | **126×** less |
| Wall clock | 1 h 54 m | **9 m 10 s** | **12×** faster |
| `ai_storage` leg | 67 min | 4 min 41 s | |
| `monolith_root` leg | 42 min | 1 min 47 s | |
| Verification | 154 / 644,580 | 36 / 72 | churn only |
| Marker | kept | cleared | |

Inodes across the two snapshots — identical inode and `nlink=2`, which is the thing that was
impossible on NTFS:

```
etc/hostname    25110683  nlink=2  (both snapshots)
usr/bin/bash    38504619  nlink=2  (both snapshots)
etc/passwd      25110718  nlink=2  (both snapshots)
```

And the opposite, correctly: the live log that changed between runs has *different* inodes
and `nlink=1`, i.e. it was genuinely re-copied rather than silently reused.

Drive now reads **828 G used of 3.7 T (23%)** for two full snapshots — 821 G base plus the
6.5 G delta. At that delta size, retention 8 fits in roughly 1 TiB, so `MAX_SNAPSHOTS=8` is
no longer a fiction.

### 15.3 What is still worth changing

- **F6, extended.** `/swap.img` (8 GiB, never excluded) plus what the churn counts actually
  named: `docker/containers/*/*-json.log` (container stdout logs, 34–104 MB each) and
  `home/*/.config/Code/Cache` / `DawnGraphiteCache`. Those are the 6.5 GiB. Excluding them
  would shrink both the delta and the churn list.
- **F7** — `DiskSmartHealthFailed` still fires CRITICAL on `sdd` every 5 minutes because
  unreadable SMART is published as `0`.
- **F8** — `/dev/sdc`, 167 pending sectors, idle former spare.
- **F9/F10/F11** are done but the script is **untracked in git**; these eleven changes have
  no reviewable history until it is added.
- **The runbook** in [`wiki/backup-strategy.md`](../wiki/backup-strategy.md:321) still points
  at `/mnt/OMP-UD8TB61` and still says retention 4.
- **Hot database copies** remain crash-inconsistent by nature. `powerdns-mysql` is currently
  archived as live InnoDB files; a dump would be the honest alternative.

---

## 16. F7 done: the SMART false positive, and what it was hiding

### 16.1 The defect

[`emit-disk-metrics.sh`](../scripts/emit-disk-metrics.sh:157) read the self-assessment as
`if (.smart_status.passed // false)`. A USB-bridged disk answers `smartctl -H` with parsable
JSON that simply has **no** `smart_status`, so the default fired and "not reported" was
published as **failed**: `tt_disk_smart_health_ok{device="sdd"} 0`. The rule
`DiskSmartHealthFailed` is `== 0`, severity **critical**, `for: 5m` — a permanent CRITICAL
every five minutes on a drive that was perfectly healthy.

Worse than noisy: `sda`'s CRC errors and `sdc`'s 167 pending sectors had to compete with it.
An alert that is always on is an alert nobody reads.

### 16.2 The fix: three states, and no invented zeros

| `smart_status.passed` | health series | `smart_readable` |
|---|---|---|
| `true` | `1` | `1` |
| `false` | `0` (real failure) | `1` |
| absent | **omitted** | `0` |

A device with no self-assessment now publishes *only* `tt_disk_info` and
`tt_disk_smart_readable 0`. The counters are omitted too, rather than defaulted to zero:
asserting "0 pending sectors" about a drive that could not be read is a claim nobody measured.

Rules: `DiskSmartHealthFailed` keeps `== 0` and now means only failure. Because that would
otherwise turn a false positive into a blind spot, `DiskSmartCoverageLost` fires (warning,
30m) when `absent(tt_disk_smart_health_ok)` while `tt_disk_info` is still published — i.e. no
disk at all is reporting health while the collector is alive. A single USB-bridged disk is
expected and does not trip it.

### 16.3 Verified in production

`tests/disk/test_emit_disk_metrics.sh` extended with a failing fixture, a no-health fixture,
and — importantly — a stubbed `lsblk`, so the device list comes from fixtures instead of
whatever hardware the test host has. **24 passed, 0 failed.**

Live regeneration and reload:

```
emit-disk-metrics: note: /dev/sdd: SMART overall-health not reported (USB bridge or
                   unsupported); health and counters omitted, not published as zeros
emit-disk-metrics: published 6 device(s)

tt_disk_info{device="sdd",...} 1
tt_disk_smart_readable{device="sdd",...} 0     <- no health series at all

POST /-/reload -> HTTP 200
DiskSmartHealthFailed : no longer firing
DiskSmartCoverageLost : loaded
```

Prometheus is on `127.0.0.1:3720` (not 9090), with `infra/docker/prometheus` bind-mounted at
`/etc/prometheus`, so the rule edit was live the moment it was reloaded.

### 16.4 `DiskFillingFast` is still firing, and it is right

Not a leftover. `predict_linear` uses a 6-hour window; at 00:09 UTC that window starts 18:09
UTC and therefore still contains the 820.9 GiB write. Measured over it:
`max 3307 GiB`, `min 2845 GiB`, `deriv -10.5 MB/s`, projection negative.

```
17:39 UTC  avail=3531.4 GiB
19:09 UTC  avail=2859.2 GiB   <- run #1 writing
19:39 UTC  avail=2852.0 GiB   <- flat ever since
00:09 UTC  avail=2845.4 GiB
```

It resolves on its own around **01:14 UTC (20:14 EST)**, when the window start passes the
burst. Worth remembering rather than silencing: any 800 GiB backup will trip this rule for
six hours afterwards, because the rule cannot tell a one-off copy from a runaway log. If that
becomes annoying, the honest tuning is a longer window (or a `deriv` floor) rather than an
exclusion.

### 16.5 The blind spot this exposed

Drive 43 now has **no SMART coverage at all** — not a false alarm, genuinely no early
warning, because no tool on this host can read SMART through that USB bridge. Nothing in this
change fixes that; it only stops pretending otherwise (`smart_readable 0` makes the gap
visible). Options if it matters: `smartctl -d sat` against the bridge, a periodic
`e2fsck -fn` after each backup run, or moving the archive to a directly-attached enclosure.
