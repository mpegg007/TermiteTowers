<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: plans/deploy-backup-by-rsync-diff.md % -->
<!-- %ccm_git_object_id: plans/deploy-backup-by-rsync-diff.md@237 % -->
<!-- %ccm_git_commit_date: 2026-11-29 12:31:45 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: nov doc update % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
# Deploy backup by rsync diff

**Status:** proposal, and the mechanism it replaces is now parked.

**Update 2026-11-13:** both deploy workflows were reverted to the plain
`actions/checkout@v4` + `rsync -a --delete` they used before this machinery existed. The
archive and record steps are gone from the deploy path because the record step failed
every dev1 push: its state directory defaulted to the parent of the run area, which the
deploy user does not own (`/srv/dev1` is `mpegg-adm:tt-docker 0755`, `/srv/prd` is
`root:root 0755`, both jobs run as `tt-deploy`). A push therefore died with
`/srv/dev1 is not writable; the deploy cannot record what is live`.

`tt-deploy-archive.sh`, `tt-deploy-record.sh`, `tt-deploy-restore.sh` and
`lib-deploy-state.sh` remain in the tree, corrected to require `--state-dir` with no
default, but nothing invokes them. `tests/deploy/test_deploy_state.sh` covers them and
passes; it is deliberately **not** wired into CI while they are parked. §3's "the
permission failure disappears by deletion" remains the argument for resuming along the
lines below rather than by choosing a different state directory.

**Supersedes** [`plans/agent-namespace-deploy-state.md`](agent-namespace-deploy-state.md),
which analysed the wrong problem at four times the length. The rule is one sentence:

> Before the copy, ask `rsync` what it will delete or overwrite. Back up exactly those
> paths. Only then copy. If the backup fails, do not copy.

---

## 1. Why the reference is the filesystem, not git

The thing being protected is the bytes about to be destroyed **on this host**. Git has no
opinion on those bytes:

- they may never have been in git at all — a hotfix, an edited `.env`, a dropped-in build;
- git records what *should* be on the filesystem; the backup is about what *is* on it.

So the correct reference set is the deploy target's own disk, compared against the
incoming tree. That comparison is what `rsync` already does, before it does it for real.

**Two hosts behind by different amounts produce different backups for the same push.**
That is the requirement, not a defect. Each host describes its own disk; a host that
missed the last update has more to lose, so it backs up more. A shared baseline would
destroy exactly that information — which is the trap the current manifest design falls
into, because it diffs every host against one recorded state rather than against the
tree that is about to arrive.

**Where it runs:** in the deploy job on the deploy host. Not in the promote step — the
promote step touches no filesystem on any deploy target. Promote says "put these commits
on that branch"; the branch push triggers each host's deploy job, and *that* job does its
own backup of *its* own disk.

```mermaid
flowchart LR
    M[manifest promote] -->|writes branch| B[repo branch]
    B -->|push triggers| D1[deploy job on host A]
    B -->|same push triggers| D2[deploy job on host B]
    D1 --> S1[rsync dry run of host A disk, zip, then copy]
    D2 --> S2[rsync dry run of host B disk, zip, then copy]
    S1 -.->|possibly different contents| Z1[host A backup]
    S2 -.->|possibly different contents| Z2[host B backup]
```

---

## 2. The mechanism

One extra command before the existing rsync, on the deploy host:

```bash
rsync -a --delete --dry-run --itemize-changes --out-format=$'%i\t%n' \
    --exclude=.env --exclude=.venv --exclude=.git \
    "$GITHUB_WORKSPACE/" /srv/<tier>/tt/ > /tmp/deploy-diff.txt
```

Reading the first field:

| `%i` | Meaning | Back up? |
| --- | --- | --- |
| `*deleting` | on disk, absent from the incoming tree — will be removed | **yes** |
| `>f` and **not** `+++++++++` | path exists on both, content will be replaced | **yes** |
| `>f+++++++++` | new file — nothing on disk to preserve | no |
| `.d`, `.L`, anything with no leading `>`/`*` | metadata-only or unchanged | no |

Then zip exactly that path list, read from `/srv/<tier>/tt/`, preserving link-ness:

```
zip -q "^deleting\tpath" "^>f\tpath" ...
```

`%i\t%n` is tab-separated on purpose, so paths with spaces survive. A NUL-safe variant is
worth having if any filename can contain a newline; the existing scripts already refuse
tab- and newline-bearing paths outright, which is a reasonable alternative.

Name the archive by host, time and commit — `/…/<host>-<UTC timestamp>-<sha8>.zip` — so
two hosts' backups for the same push are visibly different files rather than one shared,
overwritten record. Write a short `contents.txt` inside it listing `deleted` / `overwritten`
per path; that is the manifest, and it costs nothing because it is derived from the same
diff.

**Ordering is already right.** Both workflows archive before `rsync` and treat failure as
fatal ([`deploy-dev1.yml:100`](../.github/workflows/deploy-dev1.yml:100),
[`deploy-prd.yml:56`](../.github/workflows/deploy-prd.yml:56)). Only the contents of that
step change, plus the guard above it.

---

## 3. What this deletes from the current design

The whole of the state apparatus goes, because nothing in it is a reference any more:

| Removed | Currently at |
| --- | --- |
| `.deployed-manifest` — the hash baseline | [`promotion-model.md:446`](../docs/design/promotion-model.md:446) |
| `.deployed-commit` — informational, not needed by the mechanism | [`promotion-model.md:448`](../docs/design/promotion-model.md:448) |
| `--state-dir`, and the `dirname -- "$RUN_AREA"` default that put it beside the run area | [`tt-deploy-archive.sh:108`](../scripts/deploy/tt-deploy-archive.sh:108) |
| The `-w /srv/dev1` / `-w /srv/prd` guards — **this is the failing step** | [`deploy-dev1.yml:90`](../.github/workflows/deploy-dev1.yml:90) |
| `TT_ARCHIVE_BOOTSTRAP`, and the refusal it exists to bypass | [`tt-deploy-archive.sh:156`](../scripts/deploy/tt-deploy-archive.sh:156) |
| The `ADDED` / `MODIFIED` / `MISSING` drift classes | [`promotion-model.md:467`](../docs/design/promotion-model.md:467) |
| `tt-deploy-record.sh` in its current form | [`tt-deploy-record.sh`](../scripts/deploy/tt-deploy-record.sh:1) |
| `--list` / `--archive <id>` lookup in the restore path | [`tt-deploy-restore.sh`](../scripts/deploy/tt-deploy-restore.sh:28) |

Consequences worth stating once:

- **The permission failure disappears by deletion.** No baseline means no state directory,
  so nothing outside `/srv/<tier>/tt` ever needs to be written.
- **The `tag-viewer` hole closes.** [`promotion-model.md:476`](../docs/design/promotion-model.md:476)
  claims the manifest classes equal the destroyed set. They do not: two files on this host
  ([`tag-viewer.html`](../infra/nginx/www/tag-viewer/README.md:1), `inject.js`) are deployed,
  unchanged since the last deploy, and about to be deleted by the next one — classified as
  nothing by the manifest, reported as `*deleting` by rsync.
- **Restore becomes unzip.** No archive ids, no per-host lookup, no state to be pointing at
  the wrong host.
- **Bootstrap stops being a thing.** There is no first run to seed, so no repo variable to
  set and forget.

---

## 4. The two sharp edges

**4.1 `.env` is out of scope — because it is not in either tree.** Answered: secrets do not
live in the source tree, so they do not reach the deploy tree, so they never appear in the
rsync diff. The backup covers the deployed tree; the deployed tree holds no secrets. That
makes the zip safe to keep, ship or publish without special handling.

The intent is already written down in
[`scripts/secrets-migrate-to-etc.sh`](../scripts/secrets-migrate-to-etc.sh:27): files move
to `/etc/tt-secrets/env/<name>.env` (`root:mpegg-adm 0640`, directory `0750`), with the
compose file referencing them by absolute path. Four consumers are migrated:
[`nextcloud-dev1.yml:60`](../infra/docker/nextcloud-dev1.yml:60),
[`ha-mcp-dev1.yml:36`](../infra/docker/ha-mcp-dev1.yml:36), and the four powerdns env files
at [`powerdns-dev1.yml:41`](../infra/docker/powerdns-dev1.yml:41). `infra/docker/env/` no
longer exists in this tree.

So the answer to "is `.env` in scope" is **no, and it must stay that way** — the day an
`.env` reappears in the deploy tree, the rule is broken and the zip starts carrying
credentials.

**4.2 The zip is the only copy, and it lives on the deploy host.** A backup that protects
against "a deploy ate my hotfix" is satisfied by a local zip. A backup that protects
against "the host died" is not. Those are different requirements and the note does not
assume either. Because of §4.1 the zip carries no secrets, so shipping it somewhere is not
a credential problem — only a decision.

**4.3 The secrets migration is only half done, and that is the `uat1` blocker.** Three
shapes coexist in `infra/docker/`:

| Consumer | How it finds its env file | Migrated |
| --- | --- | --- |
| `nextcloud`, `ha-mcp`, `powerdns` (4 files) | absolute `/etc/tt-secrets/env/<name>.env` | **yes** |
| `snipeit`, `watchyourlan`, `tensorflow`, `calendars` | relative `./env/<svc>.env` beside the compose file | **no** |
| `immich` | relative `.env` in the compose project directory | **no** |

The unmigrated four expect a secrets file *in or beside the deploy tree*, which is exactly
what the rule forbids. On a fresh `uat1` tree they would start with no env file.

[`promotion-model.md:668`](../docs/design/promotion-model.md:668) still describes the
blocker as "no checkout has secrets". That is stale and too soft: the services that were
migrated are fine, and the ones that were not will fail on `uat1` regardless of secrets
policy.

There is also a collision the migration has not addressed. `dev1` and `prd` are two tiers
**on the same host**, so an absolute `/etc/tt-secrets/env/<name>.env` cannot distinguish
them — both would read the same file. Per-tier values (a database URL pointing at a
different database, a debug flag that must be off in `prd`) cannot be expressed.

**Decided: a per-tier root, `/etc/tt-secrets/<tier>/env/`.** The migration is planned
separately in [`plans/per-tier-secrets.md`](per-tier-secrets.md), because it is a bigger
piece of work than the backup rule and it gates `uat1`.

This sits upstream of the backup question and is not resolved by it — except in the one
way that matters here: while secrets live outside every tree, the backup rule stays clean.

---

## 5. Decisions left

1. **Where the zip is written** — some path the deploy user owns, outside the tree being
   replaced. Not chosen here.
2. **Retention** — how many deploys back to keep, and what prunes them.
3. **Offsite or not** — local only, or shipped somewhere (artifact, Jotta). No credential
   exposure now that §4.1 holds.

Settled: `.env` is out of scope, because it is not in the tree (§4.1).

Separately, and upstream of this note: **finish the secrets migration** (§4.3) — four
compose files still read `./env/*.env` from beside the deploy tree, and the shared-host
`dev1`/`prd` collision has no answer yet. [`promotion-model.md:668`](../docs/design/promotion-model.md:668)
should be corrected either way.

---

## 6. Change list, once the above is settled

- [ ] Replace the archive step in both workflows with the `--dry-run --itemize-changes` pass + zip.
- [ ] Keep it fatal-on-failure and before the copy, as it is now.
- [ ] Reduce [`tt-deploy-archive.sh`](../scripts/deploy/tt-deploy-archive.sh:1) to the diff-and-zip tool, or replace it.
- [ ] Retire `tt-deploy-record.sh` and the `TT_ARCHIVE_BOOTSTRAP` variable.
- [ ] Simplify [`tt-deploy-restore.sh`](../scripts/deploy/tt-deploy-restore.sh:28) to "unzip this file over that tree".
- [ ] Correct [`promotion-model.md`](../docs/design/promotion-model.md:439) §6.1–§6.2: no state markers, and the diff is the destroyed set.
- [ ] Update the deploy-record paragraph in [`host-deploy-runbook.md`](../docs/runbooks/host-deploy-runbook.md:35).
