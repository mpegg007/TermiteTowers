<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: plans/immich-backup-permissions.md % -->
<!-- %ccm_git_object_id: plans/immich-backup-permissions.md@237 % -->
<!-- %ccm_git_commit_date: 2026-11-29 12:31:45 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: nov doc update % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
<!-- Corrected 2026-11-08: option B is officially supported, see §3. -->
# Immich backup permissions — options for making `jottad` access durable

> **Correction.** An earlier draft of this document claimed Immich does not officially
> support running as a non-root UID. **That was wrong.** Immich's own FAQ has a
> dedicated entry, *"How can I run Immich as a non-root user?"*, and the TrueNAS
> install guide states Immich "can be run as any user and group". Root is the image
> **default**, not a requirement. §3 option B is therefore a supported end state, and
> §4 now separates the cheap step from the correct one.

**Status:** decision needed before Project 1 step 2.
**Context:** [`docs/investigations/nextcloud-and-gallery-state.md`](../docs/investigations/nextcloud-and-gallery-state.md:1) §2.

---

## 1. What is true today

```
drwxrwxrwx mpegg-adm:mpegg-adm   /gallery/immich/pics          <- 777, owned by the human
drwxr-xr-x root:root             /gallery/immich/pics/upload   <- and every sibling
-rw-r--r-- root:root             .../upload/<uuid>/ce/7a/....jpg
```

`jottad` runs as `mpegg-adm` (user unit) and can read all of it. It can do so **only
because the files are world-readable** — `0644`/`0755`. That is an accident of the
Immich container running as **root** with a default umask of `022`, not a designed
grant. The `tt-ai-storage` group that every other backup folder in this house relies on
is not involved.

The failure mode is silent by design: if Immich ever writes `0640` or `0700` — after an
upgrade, an image change, or someone following Immich's own hardening advice —
`jotta-cli status` still lists the folder as present, uploads quietly stop, and nothing
in `~/.jottad/jottabackup.log` says why. That is the exact class of failure
[`infra/backups/README.md`](../infra/backups/README.md:245) already documents once for
`tthealth`.

## 2. The constraint that eliminates the house-standard fix

The pool mount options are:

```
gallery on /gallery type zfs (rw,noatime,xattr,noacl,casesensitive)
```

**`noacl`.** POSIX ACLs are disabled on `/gallery`. The pattern used everywhere else —
`setfacl -d -m g:tt-ai-storage:rX` default ACLs, as described in
[`wiki/paths-and-symlinks.md`](../wiki/paths-and-symlinks.md:31) — **cannot be applied
here today.** Any option that depends on ACL inheritance is out unless the dataset is
reconfigured first (option C).

This matters because default ACLs are the only mechanism that solves both halves of the
problem at once: group access *and* automatically for files created in the future.

---

## 3. Options

### Option A — setgid directories + `tt-ai-storage` group  ⭐ recommended

Change the group to `tt-ai-storage` and set the **setgid bit** on every directory.

```bash
sudo chgrp -R tt-ai-storage /gallery/immich/pics
sudo find /gallery/immich/pics -type d -exec chmod 2755 {} +
sudo find /gallery/immich/pics -type f -exec chmod 0644 {} +
```

Why it works without touching the container: **the setgid bit on a directory forces the
group of every file and subdirectory created inside it**, regardless of the creating
process's umask. Immich runs as root and creates `root:root 0644` today; under a
setgid directory it creates `root:tt-ai-storage 0644` instead. The group propagates
recursively, so Immich's deeply nested `upload/<uuid>/ce/7a/` paths all inherit it.
`jottad` then reads via group membership — the house contract — and stops depending on
world-readability.

- **Pro** no container change, no Immich upgrade risk, no ownership churn beyond group.
- **Pro** survives Immich upgrades and image changes.
- **Pro** `jottad`'s access becomes the same mechanism as every other backup folder.
- **Con** world bits stay permissive (`0644`) unless step 4 is also done.
- **Con** owner stays `root`, so files are not `storage-svc` owned like `/mnt/ai_storage`
  — cosmetic only; group is what grants access.

**Optional tightening, after checking nothing else needs world-read:**

```bash
sudo find /gallery/immich/pics -type d -exec chmod 2750 {} +
sudo find /gallery/immich/pics -type f -exec chmod 0640 {} +
```

⚠️ **Before doing this, identify the user behind the Image Tag API** (ports 3410-3412).
If it runs as a non-root, non-`tt-ai-storage` account reading `/gallery`, tightening
world bits breaks image tagging without breaking Immich. Check first, then tighten.

**Rollback:** `chgrp -R` back and drop the second bit from `2755` → `0755`. Non-destructive.

---

### Option B — run the Immich container as `2001:1006`  (officially supported)

```yaml
services:
  immich-server:
    user: "2001:1006"
  immich-machine-learning:
    user: "2001:1006"
```

Immich documents this directly. The requirements from the official FAQ:

- set `user:` **for each service** that writes to a mount;
- the non-root user/group needs read/write on every volume mount, including
  `UPLOAD_LOCATION` **and `/cache` for machine-learning**;
- **top-level `volumes:` do not support non-root access** — those must become bind
  mounts. This matters here: the compose currently declares a named volume
  `model-cache:`, which must be converted to a host path (ideally
  `/mnt/ai_storage/models/immich`, matching the house cache convention).

- **Pro** files are correct from birth: `2001:1006`, the exact house convention in
  [`wiki/paths-and-symlinks.md`](../wiki/paths-and-symlinks.md:31). No setgid trick,
  and world-readability can be dropped entirely.
- **Pro** the container stops being root — a genuine hardening win, not just a
  permission fix. Pairs with the `no-new-privileges` and `cap_drop: NET_RAW` blocks
  Immich also recommends.
- **Pro** setgid becomes unnecessary: the process's effective GID *is* 1006, so new
  files carry that group directly.
- **Con** requires a recursive `chown` of ~69 G first, plus converting the
  `model-cache` named volume to a bind mount.
- **Con** it touches the running photo service: restart required, and a bug lands on
  the thing that holds the only copy of your photos.
- **Verdict** the correct end state, and officially blessed. The only reason not to do
  it first is that it is a bigger change than getting a backup running today.

---

### Option C — enable POSIX ACLs, then use default ACLs (house-consistent)

Pay the dataset reconfiguration so the standard house pattern becomes available:

```bash
sudo zfs get acltype,aclmode gallery/immich
sudo zfs set acltype=posixacl gallery/immich
sudo zfs set aclmode=restricted gallery/immich
# remount for it to take effect, then apply the standard pattern
setfacl -R  -m g:tt-ai-storage:rX /gallery/immich/pics
setfacl -R -d -m g:tt-ai-storage:rX /gallery/immich/pics
```

- **Pro** identical to how `/mnt/ai_storage` is managed; default ACLs handle future files.
- **Pro** can grant exactly `rX` without making anything group-writable.
- **Con** changes a **dataset property on a live pool**, affects every dataset that
  inherits it unless scoped, and needs a remount — more blast radius than the problem.
- **Con** ACLs on ZFS can be lost by tools that copy files without `-p`/`--acls`.
- **Verdict** reasonable if you want ACLs on `/gallery` anyway, for its own sake. Too
  much machinery for one backup grant.

---

### Option D — accept world-readable, add detection instead

Change nothing structural; add a canary check to the monitoring so the silent failure
becomes a loud one.

- **Pro** zero risk, zero churn.
- **Con** leaves the entire photo library world-readable on the host indefinitely.
- **Con** detects breakage rather than preventing it.
- **Verdict** the right *complement* to A, not a substitute for it.

---

### Option E — back up from a properly-owned staging copy

Rejected. Copying 69 G (or 480 G) to a second tree that `jottad` owns doubles storage
and creates a second thing to keep in sync. Trades a permission problem for a
consistency problem.

### Option F — run `jottad` as root
Rejected, and explicitly against the house design: root has no Jotta session, and
[`infra/backups/README.md`](../infra/backups/README.md:84) deliberately keeps Jotta
credentials in `mpegg-adm`'s user session so a compromised backup job cannot delete what
it protects.

---

## 4. Recommendation

Two steps, deliberately separated. They answer different questions.

### Step 1 — unblock the backup today: option A

```bash
sudo chgrp -R tt-ai-storage /gallery/immich/pics
sudo find /gallery/immich/pics -type d -exec chmod 2755 {} +
```

Two minutes, no container restart, no risk to the running photo service. `jottad`'s
access stops being an accident of world-readability and becomes a group grant that
survives Immich upgrades. This is the minimum needed to start Project 1 safely.

### Step 2 — fix it properly, next: option B

The container is root only because nobody set `user:`. Since upstream supports
non-root, the durable fix is to run it as `2001:1006`, convert the `model-cache` named
volume to `/mnt/ai_storage/models/immich`, and `chown -R 2001:1006` the upload tree.
After that the files are correct by construction, setgid can be dropped, and
world-readability can go to `0640`/`2750` because nothing will depend on it.

Do **not** bundle step 2 with step 1. Step 2 restarts the service that holds the only
copy of your photos; it deserves its own change window and a tested revert, not a
hitchhike on a backup job.

### Always — option D, detection

Independently of A or B, add the canary assertion so a future permission change fails
loudly instead of silently: write a probe file through the container, confirm
`mpegg-adm` can read it, remove it. Same "assert, don't trust the log" pattern as
[`install-tt-keys.sh --check`](../infra/backups/scripts/install-tt-keys.sh:210).

Skip C (ACLs) unless you want ACLs on `/gallery` for their own sake.

## 5. Verification, in order

```bash
# 1. group and setgid applied?
stat -c '%A %U:%G %n' /gallery/immich/pics /gallery/immich/pics/upload

# 2. what Immich creates NOW inherits the group?
docker exec immich_server-dev1 sh -c 'echo probe > /data/upload/.perm-canary'
stat -c '%A %U:%G %n' /gallery/immich/pics/upload/.perm-canary     # expect root:tt-ai-storage

# 3. can the uploader actually read it, as its real identity?
sudo -u mpegg-adm test -r /gallery/immich/pics/upload/.perm-canary && echo CANARY-READ-OK

# 4. clean up
docker exec immich_server-dev1 rm /data/upload/.perm-canary
```

If step 2 shows `root:root`, the setgid bit did not take on that directory — fix the
directory mode before adding the folder to Jotta, not after.

## 6. Sequence constraint

The group fix must land **before** `jotta-cli add /gallery/immich/pics`. Adding the
folder first and fixing permissions afterwards means the initial scan partially fails
and you inherit a backlog that is hard to distinguish from "not uploaded yet".

Also order matters *inside* the Jotta step: `add` can trigger a scan, which would begin
uploading the 49 G of `thumbs/` and `encoded-video/` before the ignores exist. The safe
sequence is `add` → `pause` → `ignores add` → `resume` → `scan`.

---

## 7. Implementation: one privileged script, one password prompt

**Owner constraint:** root is restricted, so all privileged work must happen in a
**single** sudo invocation. Writes the script, not a runbook of sequential `sudo`
commands.

This matches the existing house pattern — both
[`scripts/www-relocate-to-srv.sh`](../scripts/www-relocate-to-srv.sh:128) and
[`scripts/deploy-analacres-hosts.sh`](../scripts/deploy-analacres-hosts.sh:101) validate
arguments *first*, then `exec sudo -- "$0" "$@"` exactly once, so a typo never triggers
a password prompt. The new script copies that contract.

### `scripts/immich-backup-perm-fix.sh`

| Flag | Behaviour |
| --- | --- |
| *(none)* | dry-run — prints every intended change, never escalates, never writes |
| `--apply` | performs the change, escalating once |
| `--check` | read-only assertions only, no escalation, exits non-zero on failure |

Escalation: `if [[ $APPLY -eq 1 && $EUID -ne 0 ]]; then exec sudo -- bash "$0" "$@"; fi`

### Everything privileged, inside that one invocation

1. Preflight — confirm `/gallery/immich/pics` exists, `/gallery` is the `gallery` ZFS
   dataset, `tt-ai-storage` exists, the `immich_server-dev1` container is running.
   Abort before changing anything if not.
2. Snapshot the "before" state (`stat` on the root plus each subtree) so the run is
   auditable and reversible.
3. `chgrp -R tt-ai-storage /gallery/immich/pics`
4. `find … -type d -exec chmod 2755 {} +` — batched with `+`, not `{} \;`. This is the
   load-bearing step: setgid makes Immich's future files inherit the group.
5. `find … -type f -exec chmod 0644 {} +`
6. Canary through the container:
   `docker exec immich_server-dev1 sh -c 'echo probe > /data/upload/.perm-canary'`
7. Assert the canary is `root:tt-ai-storage` — proves setgid is actually taking effect.
8. Assert `sudo -u mpegg-adm test -r` succeeds — proves the *uploader identity*, not
   root, can read it. Already root here, so no second prompt.
9. Remove the canary.
10. Print before/after and exit non-zero if any assertion failed.

Note the script must **not** attempt `setfacl`: `/gallery` is mounted `noacl`, so it
would fail. Option A deliberately uses setgid instead, and the script should say why in
its header so nobody "fixes" it later.

### Then, unprivileged — no sudo at all

```bash
jotta-cli add /gallery/immich/pics
jotta-cli pause pics                       # stop the auto-scan before ignores exist
jotta-cli ignores test --pattern thumbs        --path thumbs/ab/cd/x.jpg
jotta-cli ignores test --pattern encoded-video --path encoded-video/ab/cd/x.mp4
jotta-cli ignores add --pattern thumbs        --backup pics
jotta-cli ignores add --pattern encoded-video --backup pics
jotta-cli resume pics && jotta-cli scan pics
jotta-cli status
```

### Decision made for the first cut: include `backups/`

This revises §3's earlier suggestion to ignore it. For the *first* cut, include
`backups/`: it holds Immich's own 137 MB daily DB dump, which is the index that makes
the 19 G of opaque UUID files restorable at all. Assets without the database are hard
to do anything meaningful with. It is 1.9 G on an Unlimited plan.

Once `backup-immich.sh` exists and produces an encrypted `pg_dump` into the standard
backup tree, drop `backups/` from the Jotta set and let the encrypted path own metadata.
That is a later swap, not a blocker.

Net upload for the first cut: **≈21 G** (`upload/` 19 G + `backups/` 1.9 G), with
**49 G** of `thumbs/` and `encoded-video/` excluded.

### Rollback

`chgrp -R root` and `find … -type d -exec chmod 0755 {} +`. Non-destructive, no data
moved. Document it in the script header.
