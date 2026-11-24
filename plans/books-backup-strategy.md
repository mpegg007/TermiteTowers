<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: plans/books-backup-strategy.md % -->
<!-- %ccm_git_object_id: plans/books-backup-strategy.md:227 % -->
<!-- %ccm_git_commit_date: 2026-11-23 20:31:37 -0500 % -->
<!-- %ccm_git_commit_author: Matthew Pegg % -->
<!-- %ccm_git_commit_message: feat(backups): plan books backup and add Jottacloud prototype % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
# Books Library Backup Strategy — Audiobookshelf to Jottacloud

## Status / findings

- Library root: `C:\media.tt.omp\VG\books2025` (junction to
  `C:\media.tt.omp\StorageDisks\OMP-UD14TD2\media.tt.omp\VG\books2025`).
- Layout is `<root>\<Author>\<Book>\<files>` with EPUB/MOBI/PDF, `cover.jpg`,
  `metadata.json`, and chapter MP3s for converted audiobooks.
- Audiobookshelf state:
  - `C:\media.tt.omp\metadata\audiobookshelf\config\absdatabase.sqlite`
  - `C:\media.tt.omp\metadata\audiobookshelf\metadata\items\**\metadata.json`
  - `C:\media.tt.omp\metadata\audiobookshelf\metadata\authors\*`
  - `C:\media.tt.omp\metadata\audiobookshelf\metadata\backups\*.audiobookshelf`
- The updated checkout contains the age keyring under `infra/backups/age/`.
  Books use the `general` tier (`general.recipient`,
  `age1wk3rrru5ahpuf8f77rmk6ft84eef0zwtyke0ttcflu45kutzryts8rpf4x`). The
  remembered `age14gfyv...` key is the `mail` tier and is not used for books.
- Encryption contract: **age public-key encryption** with the tier's
  `generation` recorded per chunk. The public recipient is safe to commit. The
  `AGE-SECRET-KEY-1...` identity stays in the master-wrapped keyring on the
  monolith and is never copied to this workstation or the repo.
- `age 1.3.2` and `zstd 1.5.7` are installed on this workstation. The script
  resolves the WinGet package paths when PATH is stale.
- `jotta-cli.exe` exists at
  `C:\Program Files\Jottacloud\Update\Data\Current\jotta-cli.exe`.
- The updated checkout contains the age keyring and the health/PII/general
  backup scripts under `infra/backups/`. The Windows-local prototype dry-run is
  clean; the production profile is monolith over read-only CIFS.

## Goals

1. Back up the books library and Audiobookshelf state to Jottacloud.
2. Encrypt before upload with the same age public recipient used by the
   monolith backup scripts.
3. Minimize churn: adding or converting one book must not re-upload unrelated
   books.
4. Keep restore granularity at one book or one author bundle.
5. Make the same core reusable for a separate music-library backup later.

## Non-goals

- Music library backup. Separate script, separate state, separate remote root.
- Replacing the external USB snapshot strategy in `wiki/backup-strategy.md`.
- Storing the age private identity anywhere in the repo or on the workstation.

## Host placement

Production runs on **monolith**, not on the Windows workstation.

- Windows exports `C:\media.tt.omp` as the SMB share
  `//192.168.4.63/media.tt.omp`.
- Monolith mounts it read-only at `/mnt/media`.
- The Windows-local profile remains only as a dry-run comparison and fallback.
- ABS state comes from Audiobookshelf's own daily `.audiobookshelf` backup, not
  from the live SQLite database over CIFS.

See [`plans/books-backup-host-decision.md`](books-backup-host-decision.md) for
the decision matrix and CIFS mount contract.

## Chunking policy

Chunking is by **book folder**, not by author, except for small ebook-only
authors.

Current measured library: 7,660 files, 4.27 GB plaintext (1.29 GB audio),
444 authors, 680 book chunks, 423 author bundles, 2 loose/root chunks, and 2 ABS
chunks. The largest chunk is 355 MB, so the 2 GiB split path is not exercised
yet.

| Case | Chunk key | Rationale |
|---|---|---|
| Author total <= 128 MiB and <= 25 books | `AUTHOR:<author>` | Fewer Jottacloud objects; re-upload cost is small |
| Author total > 128 MiB or > 25 books | `BOOK:<author>/<book>` | One audiobook conversion changes only that book |
| Loose files directly under author | `LOOSE:<author>` | Keeps stray files covered |
| Loose files at library root | `ROOT` | Small, low-churn metadata |
| ABS native backup | `ABS:state` | Daily `.audiobookshelf` file; consistent state without reading live SQLite over CIFS |
| ABS item/author metadata | `ABS:metadata` | Only if the native backup does not already contain metadata |

Rules:

- Never bundle across authors.
- If an author bundle later gains an audiobook, split that book out as its own
  `BOOK:` chunk and remove it from the bundle.
- Maximum uncompressed chunk: 2 GiB.
- A single file larger than the chunk limit is allowed as a one-file chunk with
  a warning. If the encrypted archive exceeds 2 GiB, split it into
  `.part-001.age`, `.part-002.age`, etc.; restore concatenates parts before
  decrypting.
- Archive names include a 12-character fingerprint so changed content produces
  a new object and unchanged content reuses the same object.

## Change detection

Production state is stored locally on monolith:

`/mnt/ai_storage/backups/books/state.sqlite`

The Windows prototype uses
`C:\media.tt.omp\metadata\backup\books\state.sqlite` as a fallback.

Tables:

- `chunks(chunk_key, kind, fingerprint, archive_relpath, archive_sha256,
  plaintext_bytes, encrypted_bytes, file_count, created_utc, uploaded_utc,
  status, generation)`
- `files(chunk_key, relpath, size, mtime_ns, sha256)`
- `parts(chunk_key, part_no, remote_path, sha256, bytes)`
- `runs(run_id, started_utc, finished_utc, scanned, changed, uploaded, failed,
  bytes_uploaded, status, error)`
- `tombstones(chunk_key, deleted_utc, purge_after_utc)`

Fingerprint:

- Canonical JSON of sorted `[relpath, size, hash-or-mtime]` entries, hashed
  with SHA-256.
- For files up to 8 MiB, cache content SHA-256 in SQLite keyed by
  `relpath, size, mtime_ns`. Reuse it when size and mtime are unchanged; hash
  only new or changed files. This keeps daily CIFS reads small.
- Over CIFS, use second-resolution mtime for large audio to avoid SMB
  nanosecond jitter causing churn.
- If only mtime changed but the cached content hash matches, update state
  without re-uploading.
- Audio files larger than 8 MiB use size + mtime only; `--rehash` forces full
  content hashing.

Skip logic:

1. Compute current chunk set and fingerprints.
2. If fingerprint matches state and the remote object still exists at the
   recorded size, skip.
3. Otherwise build a new archive, upload it, verify remote size, then update
   state.
4. Mark missing chunks as tombstones; do not delete remote data until the
   tombstone grace period expires.

## Encryption

Pipeline, with no plaintext archive written to disk:

```text
tar stream -> optional compression -> age --encrypt --recipient <age14gf...> -> staging file -> jotta-cli archive
```

- Use the public recipient from the updated repo, not the partial prefix.
- Validate the recipient with a startup test: encrypt a 1-byte test stream and
  require exit code 0.
- Use `age --encrypt --recipient <recipient> --output <staging>.age` reading
  from stdin.
- Do not use `--armor` for media archives; binary is smaller.
- Compression:
  - `zstd -3 -T0` when available; otherwise `gzip -1`.
  - Skip compression for chunks dominated by already-compressed audio if
    `--no-compress` is set or the chunk is above 512 MiB.
- Record SHA-256 of the encrypted archive and each split part.
- Local staging directory is ACL-restricted to the running user.
- Never log the recipient's private identity; only log the public recipient
  fingerprint/label.

## Jottacloud upload

- Remote root: `Books2025` under the Archive area, configurable.
- Upload with:

  ```text
  jotta-cli.exe archive <staging-file> --remote=<remote-relative-path> --nogui
  ```

- `jotta-cli archive` queues work with `jottad`; do not trust exit code alone.
  Poll `jotta-cli list uploads --json` until the upload leaves the queue.
- Confirm the remote object with `jotta-cli ls --json <remote-dir>` and compare
  size.
- On failure, leave the staging file for retry and do not mark the chunk as
  uploaded.
- Single-instance lock file prevents overlapping runs.

Remote layout:

```text
Books2025/
  books/<Author>/<Book>/<Book>__<fingerprint12>.tar.gz.age
  authors/<Author>/_bundle__<fingerprint12>.tar.gz.age
  loose/<Author>/_loose__<fingerprint12>.tar.gz.age
  root/_root__<fingerprint12>.tar.gz.age
  abs/db/<YYYYMMDD>.sqlite.age
  abs/metadata/_metadata__<fingerprint12>.tar.gz.age
  manifests/latest.json.age
  manifests/manifest-<YYYYMMDD>.json.age
```

Retention:

- Keep 2 generations per normal chunk.
- Tombstoned books: retain 30 days before remote deletion.
- ABS database snapshots: retain 14 daily copies, then prune.
- Manifest snapshots: retain 8 weekly copies.

## Manifest

The manifest is the disaster-recovery map. It is encrypted with the same age
recipient and uploaded as `manifests/latest.json.age`.

Contents:

```json
{
  "format": "tt-books-backup/v1",
  "generated_utc": "2026-11-22T00:00:00Z",
  "library_root": "C:/media.tt.omp/VG/books2025",
  "age_recipient": "age14gf...",
  "chunks": [
    {
      "key": "BOOK:John Scalzi/Starter Villain",
      "kind": "book",
      "fingerprint": "…",
      "archive": "Books2025/books/John Scalzi/Starter Villain/Starter Villain__abc123def456.tar.gz.age",
      "archive_sha256": "…",
      "plaintext_bytes": 0,
      "encrypted_bytes": 0,
      "parts": [],
      "files": [
        {
          "path": "John Scalzi/Starter Villain/Starter Villain.epub",
          "size": 0,
          "mtime_ns": 0,
          "sha256": "…"
        }
      ]
    }
  ]
}
```

Keep the plaintext state only in the local SQLite DB. The repo must never
contain a real manifest with file lists.

## Restore and verification

Commands:

- `list` — show chunks, sizes, last upload, tombstone status.
- `restore --book "Author/Book"` — download the chunk, decrypt, extract to a
  staging folder, verify hashes, then copy into the library.
- `restore --author "Author"` — restore all chunks for one author.
- `restore --all` — full library restore.
- `restore --abs` — restore Audiobookshelf DB and metadata.
- `verify --sample N` — download N random chunks, decrypt with the identity on
  the monolith, run `tar -tzf`, and compare file hashes.

Restore procedure for one book:

1. Read state/manifest and resolve the chunk key.
2. Download the archive parts with `jotta-cli download`.
3. Concatenate parts if needed.
4. Verify encrypted SHA-256.
5. Decrypt with `age --decrypt --identity <identity-file>`.
6. Verify tar listing and per-file hashes from the manifest.
7. Extract to `…\restore-staging\<chunk>`; do not overwrite the live library
   until verification passes.
8. Copy into the library and preserve timestamps.

ABS restore:

1. Stop the Audiobookshelf tray/server process.
2. Back up the current `absdatabase.sqlite` to a timestamped local file.
3. Restore `absdatabase.sqlite`, `metadata/items`, and `metadata/authors`.
4. Run `PRAGMA integrity_check` against the restored SQLite DB.
5. Restart Audiobookshelf and confirm the library scans cleanly.

Weekly verification runs where the private identity is available, i.e. on the
monolith or with a temporarily mounted identity. The workstation can still
verify remote sizes and encrypted SHA-256 values.

## Configuration

Committed config file: `infra/backups/books-backup.toml`

```toml
[paths]
profile = "monolith-cifs"
library = "/mnt/media/VG/books2025"
abs_backup_dir = "/mnt/media/metadata/audiobookshelf/metadata/backups"
abs_metadata = "/mnt/media/metadata/audiobookshelf/metadata"
state_dir = "/mnt/ai_storage/backups/books"
staging_dir = "/mnt/ai_storage/backups/books-staging"
log_dir = "/mnt/ai_storage/metadata/logs/books-backup"
sentinel = "/mnt/media/allVG.txt"

[abs]
mode = "native_backup"
max_age_hours = 48

[age]
tier = "general"
recipient_file = "infra/backups/age/general.recipient"
registry = "infra/backups/age/registry.json"
age_exe = "auto"
zstd_exe = "auto"

[jotta]
cli = "jotta-cli"
remote_root = "Books2025"
poll_seconds = 30
upload_timeout_seconds = 21600

[chunking]
max_chunk_bytes = 2147483648
max_upload_part_bytes = 2147483648
small_author_bundle_max_bytes = 134217728
small_author_bundle_max_books = 25
content_hash_max_bytes = 8388608

[retention]
keep_generations = 2
tombstone_days = 30
abs_state_days = 14
manifest_weeks = 8
```

Secrets:

- No private key, passphrase, or Jottacloud credential in the repo.
- Add `AGE-SECRET-KEY-1` to `git-automation/v2/secrets-patterns.conf` so the
  secret scanner blocks accidental commits.
- The public recipient is committed in the config and in the runbook.

## Implementation layout

```text
infra/backups/
  books-backup.toml
  scripts/
    backup-books-jotta.py          # CLI entrypoint
    books_backup/
      __init__.py
      config.py
      inventory.py                 # scan and group into chunks
      chunker.py                   # tar/compress/split
      crypto.py                    # age wrapper and recipient validation
      jotta.py                     # archive, poll, list, download
      state.py                     # SQLite schema and queries
      manifest.py                  # build/encrypt/upload manifest
      restore.py                   # restore, verify, ABS restore
      logging_setup.py
infra/systemd/user/
  tt-backup-books.service
  tt-backup-books.timer
```

The code is Python 3.11+ and standard library only, except optional
`pywin32` if Windows service control is needed for ABS. `tomllib` is in the
standard library.

## Scheduling

User-level systemd units on monolith, because `jotta-cli` needs `mpegg-adm`'s
`jottad` socket and the `general` tier keyring:

| Unit | Schedule | Command |
|---|---|---|
| `tt-backup-books.timer` | Daily 04:30 + 10m jitter | `backup-books-jotta.py run` |
| `tt-books-verify.timer` | Sunday 05:30 | `backup-books-jotta.py verify --sample 3` |

`Persistent=true`, `Nice=10`, `IOSchedulingClass=idle`, and
`TimeoutStartSec=6h` for the initial backfill. The first run is manual; enable
the timer only after a sample restore passes.

Use the dual-log pattern from `wiki/script-standards.md`: a detail log per run
and a one-line summary history log. Add a books heartbeat to the existing
Prometheus `BackupStale` rules or a Kuma push monitor, because one-shot Archive
uploads do not appear in `jotta-cli status`.

## Acceptance tests

1. Monolith `inventory` produces the same chunk keys and counts as the Windows
   dry-run.
2. Missing or stale CIFS mount fails preflight without touching state.
3. `--dry-run` lists chunks and archive sizes without uploading.
4. First full run uploads every chunk; second run uploads zero.
5. Touching an EPUB mtime without changing content does not re-upload.
6. Editing one EPUB re-uploads only that book or its author bundle.
7. Adding `Starter Villain/*.mp3` re-uploads only the Starter Villain chunk.
8. Deleting a book creates a tombstone and does not delete remote data
   immediately.
9. A forced Jottacloud failure leaves the chunk unmarked and retries next run.
10. Restoring one book reproduces byte-identical files.
11. The newest `.audiobookshelf` archive restores through Audiobookshelf or
    unpacks to a valid SQLite DB plus metadata.
12. The encrypted archive cannot be read without the age identity.

## Repo hygiene

The updated checkout already contains the age keyring and the health/PII/general
backup scripts under `infra/backups/`. Do not recover or duplicate them.

- Commit only public recipients and generation metadata.
- Never commit the keyring, master identity, or any `AGE-SECRET-KEY-1` value.
- Update `wiki/backup-strategy.md` with a “Cloud encrypted backups” section and
  link `wiki/runbook-books-backup.md`.

## Music follow-on (separate script)

Reuse the same core modules, not the same state DB or schedule:

- Root over CIFS: `/mnt/media/VG/music` or `/mnt/media/VG.Music` (confirm the
  actual library root).
- Chunk by album; bundle small albums per artist up to 128 MiB.
- Remote root: `Music2025`.
- Separate `state.sqlite`, separate retention, separate systemd user timer.
- Back up the Navidrome `musiclibrary.db` as a small metadata chunk.

## Open items

- Confirm the `.audiobookshelf` archive layout: whether it already contains
  `absdatabase.sqlite` and `metadata/`.
- Confirm the first upload window; the implementation deletes the local
  encrypted staging file after a successful upload.
- Implement restore/verify and rehearse one book restore plus one ABS restore
  before enabling the timer.

## Flow

```mermaid
flowchart TD
    A[Scan library] --> B[Group into book or author chunks]
    B --> C[Fingerprint file metadata and hashes]
    C --> D{Unchanged and remote present}
    D -- yes --> E[Skip chunk]
    D -- no --> F[Stream tar]
    F --> G[Compress]
    G --> H[Encrypt with age public recipient]
    H --> I[Upload with jotta-cli archive]
    I --> J[Poll jottad and verify remote size]
    J --> K[Update SQLite state and manifest]
    K --> L[Retire old generation after retention]
```

```mermaid
flowchart TD
    A[Restore request] --> B[Resolve chunk from state or manifest]
    B --> C[Download archive parts]
    C --> D[Verify encrypted SHA-256]
    D --> E[Decrypt with age identity on monolith]
    E --> F[Verify tar and file hashes]
    F --> G[Extract to staging]
    G --> H[Copy into library or ABS config]
```
