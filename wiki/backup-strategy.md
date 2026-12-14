<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: wiki/backup-strategy.md % -->
<!-- %ccm_git_object_id: wiki/backup-strategy.md@241 % -->
<!-- %ccm_git_commit_date: 2026-12-14 17:58:44 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: backup: retire v1/v2 docs; add v3 systemd entry point % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
<!-- %git_commit_history: 2026-11-29 mpegg nov doc update -->
<!-- %git_commit_history: 2025-11-30 mpegg cleanup -->
<!-- %git_commit_history: november changes % -->
# External Disk Backup Strategy

## Overview
This document outlines the backup strategy for the TermiteTowers infrastructure using external USB disks to backup the NVMe storage pools.

> **Status (2026-12-14):** The backup script is
> [`scripts/tt-ext-bak/backup-to-external-v3.sh`](../scripts/tt-ext-bak/backup-to-external-v3.sh:1).
> v1 and v2 were removed and the `/usr/local/bin/backup-to-external.sh` symlink is gone.
> Sections below that mention `/usr/local/bin/backup-to-external.sh`, `backup-to-external-v2.sh`
> or the `external-backup.*` systemd units are historical. See
> [backup-to-external-v3.sh](#backup-to-external-v3sh-drive-selection-and-the-space-dry-run)
> at the end of the page for current commands, systemd units and exit codes.

## "Is my backup current?" is three questions, not one

A backup chain has links, and a healthy link hides the broken one behind it.
Every false sense of safety this repo has had came from answering only one of
these:

| Question | Answered by | A green answer here does NOT mean |
|---|---|---|
| Is the service still **producing** data? | `tt_health_last_observed_timestamp_seconds` and `HealthIngestStale` | that the backup is fresh. A dead ingester behind a perfect dump is green on every mtime metric |
| Did a **dump land on disk**? | `tt_backup_last_success_timestamp_seconds` and `BackupStale` | that the dump contains recent data, or that it left the host |
| Did the dump reach **Jottacloud**? | `tt_jotta_root_uploading_files` and `HealthUploadLagging` | that whichever job produced it will run again tomorrow |

The `tt-health` page puts these side by side for `tthealth` on its top row:
CGM last reading → health dump age → awaiting upload. Reading left to right is
reading the chain. See
[`plans/health-ingest-freshness.md`](../plans/health-ingest-freshness.md) and
[`wiki/runbook-prometheus.md`](runbook-prometheus.md) for the series and thresholds.

The concrete lesson: 2026-11-13 has zero rows in `health.reading` and
2026-11-14 has a 2d01h gap. The backup chain was healthy throughout, so the dumps
were fresh, encrypted, uploaded, and contained nothing new.

## Current Storage Layout
- **Primary Storage:** NVMe disks (ai_storage, ...)
- **Backup Target:** external USB disk(s), label `OMP-UD<n>TB<n>` (currently `OMP-UD4TB43`)
- **Backup Method:** Incremental snapshots using rsync (v3 script)

## Backup Strategy

### Recommended External Disk Configuration
- **Minimum Disks:** 3 external disks
- **Recommended:** 4 external disks
- **Rotation Schedule:** Weekly rotation
- **Connection Model:** Plug in only during backup operations

### Disk Rotation Schedule
```
Week 1: Disk A (onsite, connected for backup)
Week 2: Disk B (onsite, connected for backup) - Disk A stored offsite
Week 3: Disk C (onsite, connected for backup) - Disk B stored offsite
Week 4: Disk D (onsite, connected for backup) - Disk C stored offsite
Week 5: Disk A returns from offsite, repeat cycle
```

### Backup Retention Policy
**On Each 8TB External Disk:**
- Keep 4 weekly snapshots (1 per week, 4 weeks retention)
- Each snapshot is incremental (hardlinked unchanged files)
- Estimated space per snapshot: ~2TB (initial) + ~200GB (weekly changes)

**Why 4 snapshots?**
- Week 1: Most recent backup
- Week 2: 1 week old
- Week 3: 2 weeks old
- Week 4: 3 weeks old (oldest, deleted when week 5 snapshot is created)

This provides 4 weeks of point-in-time recovery across all disks.

### Physical Security
- **Onsite:** 1 disk connected during backup window
- **Offsite:** 2-3 disks stored at separate physical location
- **Rotation:** Weekly physical rotation to offsite location

## Automated Backup Implementation

### Backup Script Location
`scripts/tt-ext-bak/backup-to-external-v3.sh` (units reference it as
`/srv/dev1/scripts/tt-ext-bak/backup-to-external-v3.sh`). The old
`/usr/local/bin/backup-to-external.sh` symlink and the v1/v2 scripts were removed on
2026-12-14.

### Backup Schedule
- **Frequency:** Weekly
- **Day:** Sunday at 2:00 AM
- **Duration:** ~4-6 hours (initial full backup), ~1-2 hours (incremental)
- **Method:** systemd timer `tt-backup-external.timer` (no cron job)

### Backup Scope
**Include:**
- `/mnt/ai_storage/` - All Docker volumes, application data
- `/home/` - User home directories
- `/etc/` - System configuration
- `/root/` - Root configuration
- `/usr/local/` - Custom scripts and binaries
- `/var/lib/docker/volumes/` - Docker named volumes (if any)

**Exclude:**
- `/mnt/ai_storage/plex/transcodes/` - Temporary transcoding files
- `/mnt/ai_storage/*/cache/` - Application cache directories
- `/mnt/ai_storage/*/logs/*.log` - Rotated log files (keep recent only)
- `*.tmp`, `*.temp` - Temporary files
- Docker image layers (rebuild from compose files)

### Disk Naming Convention
Label format: `OMP-UD[Size]TB[Sequence Number]` (validated by
`BACKUP_LABEL_REGEX=^OMP-UD[0-9]+TB[0-9]+$`).
- `OMP-UD4TB43` - attached ext4 drive (current)
- `OMP-UD8TB61`..`OMP-UD8TB64` - historical 8TB rotation plan

## Backup Script

> **v1 and v2 retired - 2026-12-14.** The old scripts
> (`scripts/tt-ext-bak/backup-to-external.sh` and `scripts/tt-ext-bak/backup-to-external-v2.sh`)
> were deleted from the repo and the `/usr/local/bin/backup-to-external.sh` symlink was
> removed. The legacy `external-backup.service` / `external-backup.timer` units described
> in older revisions of this page were never installed on this host; do not create them.
> The only script is
> [`scripts/tt-ext-bak/backup-to-external-v3.sh`](../scripts/tt-ext-bak/backup-to-external-v3.sh:1);
> see [the v3 section](#backup-to-external-v3sh-drive-selection-and-the-space-dry-run)
> at the end of this page for current commands and exit codes.

## Automation Setup

The v3 systemd units live in the repo and are deployed by symlink per
[`infra/systemd/README.md`](../infra/systemd/README.md):

| File | Purpose |
|---|---|
| [`infra/systemd/tt-backup-external.service`](../infra/systemd/tt-backup-external.service) | oneshot: runs `backup-to-external-v3.sh` as root |
| [`infra/systemd/tt-backup-external.timer`](../infra/systemd/tt-backup-external.timer) | Sundays 02:00, `Persistent=true` |

```bash
# one-time install
sudo ln -sf /srv/dev1/systemd/tt-backup-external.service /etc/systemd/system/
sudo ln -sf /srv/dev1/systemd/tt-backup-external.timer   /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now tt-backup-external.timer

# verify
systemctl list-timers --all | grep tt-backup-external
journalctl -u tt-backup-external.service -n 40
```

There is no cron entry for the external backup. With exactly one backup drive attached
the script selects it automatically, so the timer runs unattended; with two or more
attached it exits 3 and requires `--label`.

## Manual Backup Procedure

v3 mounts and unmounts the drive itself; there is no manual `mount` step. Substitute the
label returned by `--list` for `OMP-UD4TB43` below.

### Before Backup
1. Connect the external USB disk to the server.
2. See what is attached and which drive is due:
   ```bash
   ./scripts/tt-ext-bak/backup-to-external-v3.sh --list
   ./scripts/tt-ext-bak/backup-to-external-v3.sh --recommend
   ```
3. Predict the delta and check it fits (writes nothing to the drive):
   ```bash
   ./scripts/tt-ext-bak/backup-to-external-v3.sh --dry-run --label=OMP-UD4TB43
   ```

### Run Backup
```bash
./scripts/tt-ext-bak/backup-to-external-v3.sh --label=OMP-UD4TB43
```
With exactly one drive attached, `--label` may be omitted. Two or more attached drive
labels require `--label` (exit 3 otherwise). The script escalates to root itself.

### After Backup
1. Check the last history line:
   `tail -n 1 /mnt/ai_storage/metadata/logs/backup-to-external.history.log`
2. Check the run detail log:
   `/mnt/ai_storage/metadata/logs/backup-to-external-v3.<timestamp>.log`
3. Verify snapshots: `ls -lh /mnt/OMP-UD4TB43/backups/`
4. The script unmounts a drive it mounted; a drive that was already mounted is left
   mounted. Disconnect the disk and store it securely once the script reports it is safe.

## Restore Procedure

Each v3 snapshot is `/mnt/<LABEL>/backups/snapshot-<timestamp>/` with two trees inside,
`ai_storage/` and `monolith_root/`, plus `MANIFEST.json`. `latest/ai_storage` and
`latest/monolith_root` are symlinks to the most recent complete snapshot. Mount the drive
by label first (the script does this itself only during a run).

### Full System Restore
```bash
LBL=OMP-UD4TB43
sudo mkdir -p "/mnt/${LBL}"
sudo mount "LABEL=${LBL}" "/mnt/${LBL}"

# Choose snapshot to restore (latest/ never points at an incomplete snapshot)
ls "/mnt/${LBL}/backups/"
ls "/mnt/${LBL}/backups/latest/"

# Restore one tree at a time; payload lives under the snapshot's tree name
sudo rsync -aAXHv "/mnt/${LBL}/backups/latest/ai_storage/"    /mnt/ai_storage/
# For monolith_root, read scripts/tt-ext-bak/backup-exclude-monolith.txt first:
# a bare restore to / would resurrect excluded runtime paths.
sudo rsync -aAXHv "/mnt/${LBL}/backups/latest/monolith_root/" /

sudo umount "/mnt/${LBL}"
```

### Selective File Restore
```bash
LBL=OMP-UD4TB43
sudo mount "LABEL=${LBL}" "/mnt/${LBL}"
cp -a "/mnt/${LBL}/backups/latest/ai_storage/path/to/file" /mnt/ai_storage/path/to/file
sudo umount "/mnt/${LBL}"
```

## Testing & Validation

### Monthly Test Restore
- Restore a random file from the latest snapshot
- Verify file integrity and timestamps
- Document test results in `/var/log/backups/restore-tests.log`

### Quarterly Full Validation
- Mount all external disks
- Verify all snapshots are readable
- Check disk health with `smartctl`
- Test full directory restore to temporary location

## Disk Health Monitoring

### SMART Monitoring
```bash
# Install smartmontools
sudo apt install smartmontools

# Check disk health
sudo smartctl -H /dev/sda
sudo smartctl -a /dev/sda
```

### Disk Replacement Criteria
Replace external disk if:
- SMART health status is "FAILING"
- Reallocated sector count > 5
- Pending sector count > 0
- CRC errors increasing
- Disk age > 5 years

## Cost & Hardware

### Recommended Hardware
- **Disk Type:** Seagate Backup Plus 8TB USB 3.0
- **Quantity:** 3-4 disks
- **Estimated Cost:** $150-180 per disk (CAD)
- **Total Investment:** $450-720 CAD

### External Disk Enclosure (Alternative)
- Purchase bare 8TB HDDs: ~$120 each
- USB 3.0 SATA enclosure: ~$30-40
- Total per disk: ~$150-160

## Security Considerations

### Encryption (Optional)
For sensitive data, consider LUKS encryption:
```bash
# One-time setup per disk
sudo cryptsetup luksFormat /dev/sda1
sudo cryptsetup luksOpen /dev/sda1 backup-encrypted
sudo mkfs.ext4 -L "OMP-UD8TB61-ENC" /dev/mapper/backup-encrypted
```

**Note:** Adds complexity to automation; only use if data sensitivity requires it.

### Physical Security
- Store offsite disks at trusted location (family member, safety deposit box)
- Never leave all backup disks in same location as primary server
- Label disks with rotation number only (no sensitive information)

## Disaster Recovery Scenarios

### Scenario 1: Single File Corruption
- **Recovery Time:** < 5 minutes
- **Action:** Mount latest snapshot, copy file

### Scenario 2: Service Data Loss (e.g., database corruption)
- **Recovery Time:** < 30 minutes
- **Action:** Restore service directory from latest snapshot

### Scenario 3: Full NVMe Disk Failure
- **Recovery Time:** 4-8 hours (restore time)
- **Action:** Replace disk, restore from most recent backup

### Scenario 4: Complete Server Loss (fire, theft)
- **Recovery Time:** 1-2 days (new hardware + restore)
- **Action:** Provision new server, restore from offsite backup disk

## Monitoring & Alerts

### Backup Success Monitoring
Create systemd service to check backup age:
```bash
#!/bin/bash
# /usr/local/bin/check-backup-age.sh
LATEST_BACKUP=$(ls -dt /mnt/OMP-UD8TB61/backups/snapshot-* 2>/dev/null | head -1)
if [ -z "$LATEST_BACKUP" ]; then
    echo "CRITICAL: No backups found"
    exit 2
fi

BACKUP_AGE=$(( ($(date +%s) - $(stat -c %Y "$LATEST_BACKUP")) / 86400 ))
if [ "$BACKUP_AGE" -gt 10 ]; then
    echo "WARNING: Backup is $BACKUP_AGE days old"
    exit 1
fi

echo "OK: Backup is $BACKUP_AGE days old"
exit 0
```

### Integration with Monitoring
- Add check to existing monitoring system
- Send alert if backup > 10 days old
- Weekly reminder to rotate external disks

## Maintenance Schedule

### Weekly
- Connect next disk in rotation sequence
- Run backup (automatic or manual)
- Verify backup completion
- Safely eject disk
- Store previous disk offsite

### Monthly
- Review backup logs
- Test restore of random files
- Check disk SMART status

### Quarterly
- Full validation of all backup disks
- Test full directory restore
- Review and update exclude patterns
- Verify offsite storage security

### Annually
- Review backup strategy effectiveness
- Consider disk upgrades if capacity issues
- Replace any disks showing age/wear

## Future Enhancements

### Potential Improvements
1. **Cloud Backup Integration:** Add cloud storage as tertiary backup (encrypted)
2. **Backup Verification:** Automated checksum verification of restored files
3. **Deduplication:** Consider using `borg backup` or `restic` for better space efficiency
4. **Monitoring Dashboard:** Integrate backup status into existing monitoring (Grafana)
5. **Automated Disk Rotation:** NFC/RFID tags to track which disk is which

## References

- rsync documentation: https://rsync.samba.org/
- Backup best practices: https://www.backblaze.com/blog/the-3-2-1-backup-strategy/
- SMART monitoring: https://www.smartmontools.org/

---

## backup-to-external-v3.sh: drive selection and the space dry run

`scripts/tt-ext-bak/backup-to-external-v3.sh` is the only external-disk backup script.
v1 (`backup-to-external.sh`) and v2 (`backup-to-external-v2.sh`) were removed from the
repo on 2026-12-14, together with the `/usr/local/bin/backup-to-external.sh` symlink.
The history log (`/mnt/ai_storage/metadata/logs/backup-to-external.history.log`) is
unchanged and remains append-only; v3 uses its own lock file
(`/run/lock/tt-ext-bak-v3.lock`).

Design rationale and the review of v2 are in
[`plans/backup-drive-selection-and-dryrun.md`](../plans/backup-drive-selection-and-dryrun.md)
and [`plans/backup-script-review.md`](../plans/backup-script-review.md).

### Commands

| Command | Does | Writes to the drive |
|---|---|---|
| `--list` | table of attached backup drives: device, fs, size, free space, last successful backup, age, snapshot count | no |
| `--recommend` | prints only the label of the drive whose last success is oldest | no |
| `--dry-run [--label=X]` | predicts changed files and the bytes the copy will need, then PASS or FAIL against free space | no |
| `--label=X` | run the backup on that drive | yes |
| (no arguments, one drive attached) | run the backup on it | yes |

Exactly one attached drive is used automatically, so a timer keeps working unattended.
Two or more require `--label`, because guessing writes a snapshot onto the wrong rotation
slot.

### Privileges

Everything except `--help`, `--list` and `--recommend` needs root: the script mounts the
drive and writes the history log under a root-only path, so an unprivileged run cannot even
create its own log. It escalates itself in this order:

1. `sudo -A` with `SUDO_ASKPASS`, defaulting to `~/.local/bin/askpass` (the sudoplz helper)
2. `sudo -n`, for a passwordless rule
3. interactive `sudo`, if a terminal is available

If none is possible it exits 7 and prints all three remedies. The gate sits *after* drive
selection deliberately: "no drive attached" and "which drive is due" still answer without
sudo, and a run that is going to abort does not prompt for a password first.

Configuration environment variables are carried across the `sudo` boundary explicitly, so
`BACKUP_LABEL_REGEX`, `SLACK_PCT`, `HISTORY_LOG` and friends survive — `sudo -E` is not
used because the default sudoers policy usually refuses it.

### Scheduling (systemd)

Units live in [`infra/systemd/`](../infra/systemd/README.md):

- [`tt-backup-external.service`](../infra/systemd/tt-backup-external.service) — `Type=oneshot`,
  runs `/srv/dev1/scripts/tt-ext-bak/backup-to-external-v3.sh` as root.
- [`tt-backup-external.timer`](../infra/systemd/tt-backup-external.timer) — Sundays 02:00,
  `Persistent=true`.

The legacy `external-backup.service` / `external-backup.timer` names are not used and must
not be created. Install with the symlink commands in [Automation Setup](#automation-setup).

### Applying a new exclusion to existing snapshots

```bash
backup-to-external-v3.sh --label=OMP-UD4TB43 --prune-path=models/huggingface/xet   # dry run
backup-to-external-v3.sh --label=OMP-UD4TB43 --prune-path=models/huggingface/xet --apply
```

`--prune-path=REL` is repeatable and relative to each tree root. Without `--apply` it only
lists what matches and reports the space, which is the recommended first run.

Deleting a path from one snapshot frees nothing: every other snapshot holds a hardlink to
the same inode, so space returns only when the last link is gone. That is why the operation
touches every snapshot and why the figure it prints is inode-deduplicated rather than a sum
of per-snapshot sizes.

**Snapshots stop being point-in-time once this runs.** Prefer deleting whole old snapshots
when the goal is capacity rather than a policy change: all-or-nothing is easier to audit.

### Exit codes

| Code | Meaning |
|---|---|
| 0 | success / list / recommend / passing dry run |
| 1 | no backup drive attached |
| 2 | insufficient space for the predicted copy |
| 3 | `--label` missing, unknown, or ambiguous |
| 4 | mount or unmount failure |
| 5 | rsync failed at a fatal exit code, or verification left the snapshot partial |
| 6 | another v3 run holds the lock |
| 7 | pre-flight refused (mount source mismatch, SMART health, missing exclude file) |

Every exit path writes one summary line to
`/mnt/ai_storage/metadata/logs/backup-to-external.history.log`. That is the contract that
makes the backup monitorable: `status:[ABORTED] reason:[NO_DEVICE]` is as visible as
`status:[SUCCESS]`.

### How the dry run predicts space

The dry run's destination is the **previous snapshot**, not a new directory. During the real
run, rsync asks "is this file already in `--link-dest` with the same size and mtime?"; with
the previous snapshot as the dry-run destination it asks exactly the same question, so the
itemised output is precisely the set that would be copied, and nothing is written anywhere.

Byte accounting uses rsync's own hardlink reporting: with `-H`, a hardlinked sibling is
itemised as `hf`, not `>f`, so summing `%l` over `>f` entries gives the inode-deduped figure
without probing the filesystem. That is the quantity that fills the disk — a file whose
content barely changed still occupies its full length as a new inode.

The verdict is `bytes + SLACK_PCT%` against `free − RESERVE_BYTES`. The reserve (200 GiB by
default) is not pessimism: the estimate is taken before a multi-hour copy and the machine
keeps writing while it runs.

### Target filesystem matters

v3 drops `-A` and `-X` when the target cannot store ACLs or xattrs (`ntfs`, `fuseblk`,
`exfat`, `vfat`). Passing them anyway produced a partial transfer for every file and made any
verification permanently non-empty.

An NTFS backup target also cannot store ownership, permissions or ACLs, and it rejects
filenames containing `:` `*` `?` `<` `>` `|` `"`. A drive like that is a **data archive, not
a faithful system image**; a restore reproduces file contents, not uid/gid. v3 records
`posix_metadata: false` in each snapshot's `MANIFEST.json` and `metadata:[degraded]` in the
summary line so this cannot be forgotten at restore time.

### Retention and the peak

`--prune-first` applies retention before the copy. Without it, peak usage is
`MAX_SNAPSHOTS + 1` snapshots, which is how a run that passes a free-space check still dies
of `ENOSPC` hours later. A snapshot is marked `.incomplete` while being written; an
incomplete snapshot is pruned first, is never used as `--link-dest`, and `latest` is never
pointed at it.

### Recommended sequence before switching the timer

1. `--list` — confirms discovery and which drive is due.
2. `--dry-run --label=<drive>` — the answer to "will it fit".
3. If it reports FAIL: `--prune-first` and re-run the dry run, or use another drive.
4. One real run, and check that its summary line carries `cost:` and no `metadata:[degraded]`
   surprise.
5. Only then point the systemd timer at v3.

### Tests

`tests/tt-ext-bak/test_backup_plan.sh` covers the history parser (both record shapes, a
`FAILED` line newer than the last success, the `OMP-UD4TB43` / `OMP-UD4TB430` near-miss), the
recommendation ordering, the byte formatter, the exit-before-mount CLI paths, and live
`lsblk` discovery when a drive is attached. It mounts nothing and writes only to a temp
sandbox.

---

**Document Version:** 1.2
**Last Updated:** 2026-12-14
**Author:** mpegg-adm
**Review Schedule:** Quarterly
