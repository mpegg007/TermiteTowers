<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: plans/photo-archive-jotta-coverage.md % -->
<!-- %ccm_git_object_id: plans/photo-archive-jotta-coverage.md@237 % -->
<!-- %ccm_git_commit_date: 2026-11-29 12:31:45 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: nov doc update % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
# Photo archive → Jotta coverage, without buying the duplicates twice

**Status:** design proposal. Project 2, after Immich originals (project 1).
**Question driving it:** should the archive use content hashes as filenames to avoid
duplicating ~400 G into Jotta?

**Short answer: no — and the measurements say the premise is mostly wrong anyway.**
The duplication you expect is not inside the archive. It is between two Jotta upload
*mechanisms*, and the fix is retiring one of them, not renaming files.

---

## 1. What the measurements actually say

| Fact | Value | Source |
| --- | --- | --- |
| `/gallery/shares/mpegg` | **480 G** | `zfs list` |
| `/gallery/shares/dsone` | **71.2 G** | `zfs list` |
| Files tracked in `ttphoto_dev1.images` | **18,835** | live query |
| Bytes tracked | **127 GB** | live query |
| Average tracked file | 7,048 kB | live query |
| Distinct content hashes | 18,825 of 18,835 | live query |
| **Duplicate hash groups** | **5** | live query |
| `file_backups` success rows | **603**, all between 2026-05-24 and 2026-06-14 | live query |
| Jotta device sync | **`Sync is not enabled`** | `jotta-cli status` |

### The archive is already almost duplicate-free

All five duplicate groups are test artefacts in `003_Owen\backup` — `exiftool-test1.tif`,
`exiftool-post-mod2-tif`, an HDRi test, and one genuine copy pair
(`Dianne_...ScanOut_30 (2).jpg`). That is it. **127 GB of tracked archive content with
five duplicate groups is not a duplication problem.**

So the "likely duplicate 400 G" is not the archive duplicating itself. Something else
accounts for 480 G − 127 G ≈ **353 G of tracked-nothing content** under `shares/mpegg`,
which is the real thing to measure.

### The Jotta coverage is far thinner than assumed

`file_backups` records **603 successful uploads**, all within a three-week window in
May–June 2026, and nothing since. That is 603 of 18,835 files — about 3%. And
`jotta-cli status` reports `Sync is not enabled` for the device.

That does not necessarily mean only 603 files are in Jotta: the account shows
**11.38 TiB used**, which is far more than this host has uploaded, so there is almost
certainly historical content in the **Archive** area from the Windows machine that
`file_backups` never recorded. But it means **the assumption "the old files are already
in Jotta" is unproven**, and the size of the real overlap is unknown until `archive/`
is enumerated.

This is the single most important correction: you cannot plan an exclusion strategy for
duplicates you cannot count.

---

## 2. Three different duplications, which must not be conflated

| # | Where | Example | Fix |
| --- | --- | --- | --- |
| **D-1** | Inside the archive, same bytes at two paths | `Dianne_..._30 (2).jpg` vs `..._30.jpg` | hash-scan and collapse locally. Small: 5 groups measured |
| **D-2** | Between the pool and Jotta **Archive** (old `jotta-cli archive` uploads from the Windows device) | `PhotoArchive/001_Matthew/RAW_HDRi/x.tif` uploaded via Archive, now also under continuous backup | **retire the Archive copies** after verifying the new coverage |
| **D-3** | Inside Jotta **Backup** (same file re-uploaded after an EXIF rewrite) | a TIFF touched in 2025 → new version object, old retained | accept; it is version history, not waste. Bound Jotta's version retention if it grows |

Renaming files to hashes addresses **none** of these.

---

## 3. Why hashes as filenames is the wrong lever

1. **It does not deduplicate in Jotta.** Jotta does not collapse two different paths
   holding identical bytes into one object. Renaming changes local paths; the cloud
   already holds the old paths under the old names. You would pay for both.
2. **It breaks the archive's identity contract.** Canonical naming
   (`Owner_YYYYMMDDHHmmss_<scan>.tif`) is load-bearing in at least six places:
   `images.path`, `images.file_name`, `images.sidecar_path`, every `.md` sidecar
   (which embeds FileName, Name History and Derived Files), `Rename-ScanFiles.ps1`,
   and the canonical-name filter that `load_archive_db.py`, `build_stacks_db.py` and
   `backup_hdri_jotta.py` all depend on. It would also orphan the 603 recorded
   `remote_path` values already in Jotta.
3. **Hashes are not an index, they are an identity.** A hash filename tells a person
   nothing. Ten years from now, restoring from Jotta through a web UI,
   `Matthew_20110904_AncasterFair.tif` is recoverable and `9f2c...e81.tif` is not —
   you would need the database to interpret it, and the database is the thing most
   likely to be the casualty.
4. **The measured duplication does not justify it.** Five groups out of 18,835 files.

Hash-based naming is the right design when filenames carry no meaning and there is no
metadata store — a content-addressed blob store. This archive has the opposite
property: meaningful names *and* a metadata database with a hash column already
populated.

---

## 4. What hashes are for here: a join key, not a name

`images.image_hash` already exists on 18,835 rows with zero nulls, and `file_backups`
carries its own `image_hash` alongside `remote_path` and `status`. That is the
reconciliation oracle, and it is the answer to "avoid dups again":

- **Local dedupe (D-1):** scan by size then hash, report groups. ZFS makes the hash pass
  cheap; do it before any upload so the cloud never receives the second copy.
- **Coverage proof:** for every `images` row, assert a matching uploaded object with
  equal hash and size. This is exactly the pattern
  [`install-tt-keys.sh --check`](../../infra/backups/scripts/install-tt-keys.sh:210)
  uses for the keyring — assert coverage rather than trust a quiet log.
- **Safe retirement (D-2):** only once coverage is proven does it become safe to delete
  the old Archive copies.

---

## 5. Recommended sequence — consolidate, index, upload once, verify, retire

**Step 1 — Measure what is actually there.** Nothing else can be designed first.

```bash
# what the pool really holds, per directory, beyond the 127 GB the DB knows
du -sh /gallery/shares/mpegg/* ; du -sh /gallery/shares/dsone/*
# what Jotta actually holds, per area and device
jotta-cli ls --json archive/
jotta-cli ls --json archive/<windows-device>/PhotoArchive/
# overlap estimate: count + bytes already present remotely
```

**Step 2 — Local consolidation (D-1).** Hash-scan, review duplicate groups, collapse
them (hardlinks within a dataset, not ZFS `dedup=` — block dedup has a memory cost this
pool has not budgeted). Reclaiming pool space before uploading is strictly better than
uploading duplicates and discovering them later.

**Step 3 — Bring the untracked 353 G into the index.** The 353 G under `shares/mpegg`
that the DB does not know about is the real gap. Until it is indexed, no coverage claim
is possible and "avoid dups again" is a hope. Extend `load_archive_db.py` to the
untracked trees rather than writing a second tool.

**Step 4 — Upload once, deliberately.** Add `/gallery/shares` to continuous backup a
single time, with `jotta-cli ignores` for thumbnail caches and other regenerable trees
(the same mechanism used for Immich). Files whose mtime is newer than their recorded
backup will upload automatically — that is the desired behaviour for "ones I touched in
the past year", and needs no special handling.

**Step 5 — Verify coverage from the database, then retire (D-2).** Prove every indexed
file has an uploaded object of equal hash and size, *then* delete the superseded Archive
copies. That is the step that actually removes the duplication permanently — instead of
maintaining two parallel mechanisms forever because neither side knows what the other
holds.

**Step 6 — Keep D-3 bounded.** EXIF rewrites create new versions. Watch Jotta's version
retention; if an image is re-tagged routinely, versions accumulate. Metadata-only tag
edits ideally should not rewrite the pixel data — `tag_history` exists precisely so
tags can change without touching the file, and leaning on that more is cheaper than
backing up re-encoded copies.

---

## 6. Open measurements that gate the design

| Question | Why it decides |
| --- | --- |
| What is the 353 G under `shares/mpegg` outside the DB? | If it is un-renamed scans, they need the canonical rename before indexing; if it is unrelated data, it may not belong in this project at all |
| How much is already in Jotta `archive/`, and under which device? | Determines whether D-2 is 400 G or 40 G — and whether retirement or re-upload is cheaper |
| Is `/gallery/shares/dsone` a separate dataset mounted into the archive tree? | It is a distinct ZFS dataset (71.2 G) mounted at `.../PhotoArchive/002_Dianne`; per-dataset quotas and snapshots need to account for a tree assembled from several datasets |
| What is the Jotta version-retention setting? | Bounds D-3 growth |
| Do the `.md` sidecars double the file count for upload? | 18,835 images each with a sidecar is ~37,670 objects to track |

---

## 7. Non-goals

- Renaming archive files to hashes. Rejected in §3.
- ZFS `dedup=on`. It trades RAM for space and this pool has not been budgeted for it.
- Reconciling with Jotta per-file by hand. The database is the reconciler; manual
  comparison at 18,835 files is not a strategy.
- Deleting anything from Jotta Archive before coverage is proven in Step 5. The
  existing Archive copies are, today, the *only* verified offsite copy of those bytes.
