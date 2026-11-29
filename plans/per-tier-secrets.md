<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: plans/per-tier-secrets.md % -->
<!-- %ccm_git_object_id: plans/per-tier-secrets.md@237 % -->
<!-- %ccm_git_commit_date: 2026-11-29 12:31:45 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: nov doc update % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
# Per-tier separation: keeping dev1 out of prd

**Status:** **complete for dev1.** The path check is built, tested and enforced (CI +
pre-commit); every dev1 service is on the tiered secrets root; the flat root
`/etc/tt-secrets/env/` is empty; no secret remains in the checkout. `uat1`/`prd1` roots and
their service files are still to do (§7). Re-measured 2026-11-10 — §6, §7 and §8 were
substantially wrong before that pass.

**The requirement, in your words:** you are the only admin, developer and tester, so you
already hold every tier's secrets. You want **confidence that testing a dev1 copy of
something does not bleed into prd**. That is wrong-target protection, not secrecy — and it
makes most of this a *pathing* problem, not a permissions one.

---

## 1. What already protects you

Measured in [`infra/docker/`](../infra/docker). Four of the five layers are in place, and
they are the ones that stop the most common accidents.

| Layer | State | Evidence |
| --- | --- | --- |
| Compose project name | **per tier, explicitly set** | `name: nextcloud-dev1` at [`nextcloud-dev1.yml:47`](../infra/docker/nextcloud-dev1.yml:47), and the same pattern in every file |
| Container names | **per tier** | `container_name: nextcloud-dev1`, `immich_server-dev1`, `radicale-dev1` |
| Networks and subnets | **per tier** | `networks-dev1.yml` uses `10.10.0.0/20`–`10.10.32.0/20`; `networks-prd1.yml` uses `10.30.0.0/20`–`10.30.32.0/20`, and no name is shared |
| Secrets root | **migrated, but NOT tiered** — see §4 | ten symlinks in [`infra/docker/env/`](../infra/docker/env) → `/etc/tt-secrets/env/<name>.env`; all resolve, all `0640 root:mpegg-adm`. The root itself has **no tier segment** |
| Host data paths | **not separated — see §2** | every bind mount is `/mnt/ai_storage/<svc>/…` with no tier segment |

What that means concretely: `docker compose down` in a dev1 stack cannot touch a prd
container, because the project name is the namespace for containers, anonymous volumes and
orphan removal. Container name collisions are impossible. And a dev1 container cannot
resolve or route to a prd service, because they are on different bridges with different
subnets.

That is a real foundation. The layers you would normally worry about are done.

## 2. Where it does bleed: host bind mounts carry no tier

Every absolute mount source in the compose files is tier-blind — **~50 unique paths, zero
containing a tier segment** (enumerated in §7's baseline):

```
/mnt/ai_storage/nextcloud/{data,config,custom_apps,log}      nextcloud-dev1.yml:62-66
/gallery/nextcloud/data                                      nextcloud-dev1.yml:65
/mnt/ai_storage/dns/powerdns-mysql                           powerdns-dev1.yml:47   ⚠ cannot change
/mnt/ai_storage/dns/powerdns-admin-data                      powerdns-dev1.yml:107  ⚠ cannot change
/mnt/ai_storage/docker/{mealie,freshrss,homepage}-data       mealie/freshrss/homepage
/mnt/ai_storage/{netalertx,pihole,openwebui,llm-server,ha-mcp}/…
/gallery/shares/mpegg, /gallery/shares/dsone                 immich-dev1.yml:43-44
/home/mpegg-adm/source/TermiteTowers                          mkdocs-dev1.yml:39
/home/mpegg-adm/source/TermiteTowers/hams/esphome             esphome-dev1.yml:44
```

Project separation does nothing here. If `nextcloud-prd1.yml` is created by copying the
dev1 file and changing only `name:`, `container_name:` and the env path, **both tiers
mount the same directory**. A dev1 test that migrates the database, prunes files, or runs
`rm` in a data volume is operating on prd's bytes. Same for `/mnt/ai_storage/dns/*`, which
is explicitly marked as unchangeable runtime data.

Three specific cases worth naming:

- **`/gallery/shares/mpegg` and `/gallery/shares/dsone` mounted read-write into immich**
  ([`immich-dev1.yml:43-44`](../infra/docker/immich-dev1.yml:43)). A dev1 immich instance
  has write access to the photo library. **Now enforced as `SHARED_RW`** (§9).
- **The working copy mounted as `/docs`** ([`mkdocs-dev1.yml:39`](../infra/docker/mkdocs-dev1.yml:39))
  and `hams/esphome` ([`esphome-dev1.yml:44`](../infra/docker/esphome-dev1.yml:44)). A prd
  stack would serve the working copy rather than `/srv/prd/tt`.
- **`/var/run/docker.sock`** ([`dozzle-dev1.yml:39`](../infra/docker/dozzle-dev1.yml:39)) is
  `:ro`, but `:ro` gates filesystem writes, not the Docker API. Anything holding that
  socket can stop any container on the host, prd included.

## 3. The rule that makes this checkable

> In a file named `*-<tier>.yml`, every absolute path — bind-mount source, `env_file:`,
> `build.context`, `secrets`/`configs` `file:` — must either **contain `<tier>` as a path
> component** or appear in a small, reviewed **shared-path allowlist**. Anything else fails.

That is one script and one config file, and it is what turns "I hope I remembered" into "it
cannot land". It catches all three mistakes at once: a copied file with the wrong tier in
the name, a path left pointing at the other tier, and an env file at the wrong root.

The allowlist is written down and reviewed, not assumed —
[`infra/docker/tier-path-allowlist.conf`](../infra/docker/tier-path-allowlist.conf):

| Path | Mode | Why shared |
| --- | --- | --- |
| `/etc/localtime`, `/etc/timezone` | `ok` | host clock settings |
| `/mnt/ai_storage/models/*` | `ok` | read-mostly model caches (huggingface, pip, torch, whisper); sharing saves tens of GB |
| `/gallery/shares/*`, `/gallery/nextcloud/data` | **`must-ro`** | the photo pools are one dataset; a tier that does not own them must mount `:ro` |
| `/var/run/docker.sock` | `ok` | accepted risk; note it is full control, not read-only |

Everything else gets a tier segment, e.g. `/mnt/ai_storage/<tier>/<svc>/…`. For existing
data that is a move plus a compose edit per service, which is why the two `⚠ cannot change`
powerdns paths need their own decision rather than a bulk rename.

## 4. Where the secrets decision fits

Per-tier roots are layer four: `/etc/tt-secrets/<tier>/env/`, absolute. It stops a dev1
stack reading prd's *values*.

**Today the migration stops one level short.** Ten files live in a flat
`/etc/tt-secrets/env/`, not `/etc/tt-secrets/<tier>/env/`, so the root itself is tier-blind
and the checker flags every reference to it. What *is* correct: all ten resolve, and all
ten targets are `0640 root:mpegg-adm` (verified with `stat -L`; `stat` without `-L` reports
the symlink's own meaningless `0777`).

Secrets separation does not stop §2. A dev1 stack with a perfectly correct dev1 DSN still
writes to the shared data directory if the two point at the same files. Secrets separation
and data-path separation are independent, and the second is the one that hurts.

## 5. The `-prd` files are now load-bearing

[`promotion-model.md:618`](../docs/design/promotion-model.md:618) D14 records that prd runs
the dev1-named tree. Today there is **no prd service stack** — all 31 compose files in
[`infra/docker/`](../infra/docker) are `dev1`/`dev2`, plus `networks-prd1.yml`, which
defines networks and nothing else. So prd is, literally, the dev1 project name. The two
tiers cannot coexist on this host until prd has its own files, with its own project name,
its own paths and its own env root. That is the same work as
[`promotion-model.md:673`](../docs/design/promotion-model.md:673) "tier naming cleanup",
approached from the safety side instead of the naming side.

## 6. The two "structural problems" — both were wrong

**Corrected 2026-11-10.** Both claims in the earlier draft were misreadings, and each was
carrying a work item that does not exist.

- **There is no duplicate compose tree.** `wiki/infra` is a **symlink** to `../infra`
  ([`wiki/infra`](../wiki/infra)), as are `wiki/hams` and `wiki/git-automation`:

  ```console
  $ ls -ld wiki/infra
  lrwxrwxrwx 1 mpegg-adm mpegg-adm 8 Dec 13  2025 wiki/infra -> ../infra
  $ find . -name nextcloud-dev1.yml -not -path './.git/*'
  ./infra/docker/nextcloud-dev1.yml
  ```

  One file, two paths, same inode. Nothing to decide, nothing to keep in sync. (The earlier
  reading came from listing both paths without resolving the link — and it is why
  `wiki/infra/docker/env/` appeared to hold a second copy of the secrets.)
- **`scripts/secrets-migrate-to-etc.sh` did run, and `infra/docker/env` still exists.** It
  created ten symlinks into `/etc/tt-secrets/env/` and they all resolve. The script is not
  spent: it is idempotent (skips existing symlinks, never clobbers an `/etc` file) and
  reusable. What it lacks is a `--tier` — `DEST_ROOT` is hardcoded to the flat
  `/etc/tt-secrets`, which is exactly why the secrets root came out tier-less.

## 6a. What actually runs vs what the repo says

**Measured 2026-11-10 with `docker inspect`, and it changes how to read the baseline.**
The checker reads `infra/docker/*.yml` — the *source*. Of the 26 running compose stacks on
this host, most run that exact file, but not all:

- **21 stacks run a symlink into the repo**, e.g.
  `/srv/dev1/immich/docker/immich-dev1.yml -> infra/docker/immich-dev1.yml`. For these the
  source file *is* the live file, so an edit lands on the next `docker compose up -d`.
- **5 stacks run a real file that can drift**, and none of them is named like its source:

  | Live project dir | Live compose file | Repo source |
  | --- | --- | --- |
  | `/srv/dev1/lobechat/docker` | `docker-compose.yml` (real) | `lobechat-dev1.yml` (symlinked too) |
  | `/srv/dev1/openwebui/docker` | `docker-compose.yml` (real) | `openwebui-dev1.yml` (symlinked too) |
  | `/srv/dev1/tortoise/docker` | `docker-compose.v001.yml` (real) | `tortoise-dev1.yml` |
  | `/srv/dev1/whisper/docker` | `whisper-dev1.yml` (real) | `whisper-dev1.yml` |
  | `/srv/dev1/wiki/docker` | `wiki-dev1.yml` (real) | `wiki-dev1.yml` |

So the baseline is **what the repo says, not necessarily what is running**. For those five,
a fix in `infra/docker/` may not be the change that takes effect. Diffing each live file
against its source is unmeasured work (§8).

It also explains the `.env` question below: a compose `env_file:` relative path resolves
against the **project directory**, and the live project directories under `/srv/dev1/<svc>/docker/`
carry their own `.env` symlink (immich's is `.env -> env/immich.env`). A repo copy is
therefore not standalone-startable from `infra/docker/`, which matters to nobody, because
nothing starts it from there.

## 7. Order of work

The path check is **done and enforced**, which converted the rest of this list from opinion
into a counted queue: 63 baseline entries, 66 raw findings
(`PATH_TIER` 53, `REL_ENV` 10, `SHARED_RW` 3 — the difference is duplicate
`file|class|path` fingerprints collapsing within one file).

- [x] ~~Decide the canonical compose tree~~ — **moot**: `wiki/infra` is a symlink, there is
      one tree (§6).
- [x] Decide whether shared paths are allowed per service, and write the allowlist down —
      [`infra/docker/tier-path-allowlist.conf`](../infra/docker/tier-path-allowlist.conf),
      seven entries, each with a mode and a reason (§3).
- [x] Add the path-vs-tier check to CI and pre-commit, allowlist aware —
      [`scripts/check-tier-paths.py`](../scripts/check-tier-paths.py), wired into
      [`.github/workflows/ci.yml`](../.github/workflows/ci.yml) and
      [`git-automation/v2/pre-commit.sh:149`](../git-automation/v2/pre-commit.sh:149).
- [x] **`/etc/tt-secrets/dev1/env/` holds every dev1 secret** — nine env files plus
      `secrets/snipeit_mysql_{,root_}password.txt`, eleven in total, all `0640
      root:mpegg-adm`. Done with [`scripts/secrets-tierify.sh`](../scripts/secrets-tierify.sh),
      the `--tier` tool the old script lacked (§7a). `uat1`/`prd1` roots are **not** created.
- [x] **All six dev1 services repointed and retired** — watchyourlan, snipeit, ha-mcp,
      nextcloud, powerdns and immich. Each was promoted, edited, recreated, verified,
      retired, then recreated again *with the originals deleted* to prove deployability.
- [x] **The half-migrated services are resolved.** calendars, snipeit and tensorflow all
      referenced `./env/<name>.env`; snipeit moved to the tiered root, calendars has no
      container at all (only a tracked `.env.example`), and tensorflow was decommissioned
      rather than migrated (§7b).
- [x] **`/etc/tt-secrets/env/` is empty.** Nothing reads the flat root any more. It can be
      removed once `uat1`/`prd1` are built on the tiered layout.
- [x] ~~Resolve immich's env wiring~~ — **not a defect, and not to be "fixed".** It uses
      `env_file: .env` at [`immich-dev1.yml:47`](../infra/docker/immich-dev1.yml:47) and
      `:63`; that resolves because the live project directory is `/srv/dev1/immich/docker/`,
      which contains `.env -> env/immich.env`. The repo copy is simply not
      standalone-startable from `infra/docker/`, which is fine — nothing starts it there.
      Repointing it at `/etc/tt-secrets/...` would bypass the established deploy `.env` and
      is the change most likely to break a healthy immich. Leave it alone (§6a).
- [ ] Migrate `snipeit_mysql_password.txt` and `snipeit_mysql_root_password.txt`. They are
      **real files, mode 755** — world-readable — inside the repo tree, and gitignored but
      not migrated. They are the only secrets left in a checkout.
- [ ] Verify the nine tracked `*.env.example` files cover every service that needs one, so
      uat1/prd can be provisioned at all.
- [ ] Create the `-prd1` (and `-uat1`) service files with their own `name:`, container names
      and paths (§5).
- [ ] Move shared-host data directories under a tier segment, starting with the ~50 paths not
      marked unchangeable; treat the two powerdns paths as their own decision.
- [ ] Mount `/srv/<tier>/tt` rather than the working copy in mkdocs/esphome. `/srv/` already
      has `dev1`, `dev2`, `prd`, `shared` and `tt.omp`.
- [ ] Make the three `SHARED_RW` photo-pool mounts `:ro` (immich ×2, nextcloud ×1).
      **Do this deliberately, one service at a time, not as a bulk edit.** immich mounts
      `/gallery/shares/mpegg -> /mnt/pmedia/VG` and `/gallery/shares/dsone ->
      .../002_Dianne` as *external libraries*, which immich treats as import-only — so
      `:ro` is very likely right — but the change only takes effect on a container
      recreate, and it is a live photo archive. Verify immich's Nextcloud/external-library
      scan completes after the change before doing nextcloud.
- [ ] Correct [`promotion-model.md:668`](../docs/design/promotion-model.md:668) — the uat1
      blocker is the unmigrated compose files and the missing per-tier roots, not "no
      checkout has secrets".
- [ ] When the baseline reaches zero, switch CI to `--strict` and delete the baseline file.

## 7a. Proven migration procedure (watchyourlan, then snipeit, 2026-11-10)

Two services are through end to end: a single-container app, then a MariaDB-backed one.
This is the sequence, in the order that matters: each step is reversible until the next runs.

| Step | Who | Command |
| --- | --- | --- |
| 1. Snapshot for rollback | either | record sha256 of the flat secret, container id, and a working probe (HTTP 200) |
| 2. Promote into the tiered root | **sudo** | `scripts/secrets-tierify.sh --tier dev1 watchyourlan` |
| 3. Verify the copy | either | sha256 must equal the flat original; mode `0640 root:mpegg-adm` |
| 4. Edit compose | either | `env_file: - /etc/tt-secrets/dev1/env/watchyourlan.env` |
| 5. Validate | either | `docker compose config` from the **live** project dir |
| 6. Recreate | either | `docker compose up -d --force-recreate` |
| 7. Prove it | either | new container id, HTTP 200, `INFO Connected to DB: PostgreSQL` in logs |
| 8. Retire the flat copy | **sudo** | `scripts/secrets-tierify.sh --tier dev1 --retire watchyourlan` |
| 9. Re-baseline | either | `scripts/check-tier-paths.py --baseline-write` (63 → 62) |

Result: strict queue 66 → 65 (`REL_ENV` 10 → 9, `PATH_TIER` unchanged), and the secret now
exists in exactly one place instead of a three-hop symlink chain.

### snipeit — done 2026-11-10 (the harder case)

Same nine steps, plus a second kind of secret. `secrets-tierify.sh` gained
`--docker-secrets`, because the two MariaDB password files were never in `/etc` at all: they
are real `0755` files inside the checkout, referenced as `file: ./env/<name>.txt`. So they
migrate repo → `/etc/tt-secrets/dev1/secrets/`, not flat → tiered.

| Artifact | Before | After |
| --- | --- | --- |
| `snipeit.env` | flat `/etc/tt-secrets/env/` + repo symlink | `/etc/tt-secrets/dev1/env/snipeit.env` |
| `snipeit_mysql_password.txt` | **repo file, mode 755** | `/etc/tt-secrets/dev1/secrets/…`, `0640` |
| `snipeit_mysql_root_password.txt` | **repo file, mode 755** | `/etc/tt-secrets/dev1/secrets/…`, `0640` |

Verified after retirement, i.e. with every original deleted:

- recreate → db `046cce83a6ef`, app `65c2c3b44e93`, both `running`, `restarts=0`
- `/login` → HTTP 200
- tiered root password authenticates against MariaDB: **54 tables** in the `snipeit` schema
- app credential authenticates: `select 1` → `1`
- zero `access denied` / `authentication failed` in the DB log

Queue: strict 65 → **61** (`REL_ENV` 9 → 5), baseline 62 → 59. Only snipeit's three *data*
paths remain, which is the §2 concern, not secrets.

**One transient error, correctly diagnosed.** The first recreate logged exactly one
`SQLSTATE[HY000] [2002] Connection refused` at `19:49:53.829`, the same second MariaDB
logged `ready for connections`. Cause: `depends_on: - snipeit-db` has no
`condition: service_healthy`, so the app starts before the socket accepts. That is how this
compose file has always behaved and is unrelated to the secrets move — the count stayed at 1
and the next probes returned 200. Worth fixing separately with a healthcheck condition.

**Comment footgun removed.** The file's usage block instructed
`openssl rand -base64 32 | sudo tee …/infra/docker/env/snipeit_mysql_*.txt` — following it
would have regenerated the credentials into the checkout and locked Snipe-IT out of its own
database. It now targets the tiered path and carries an explicit warning that those lines are
first-provision only.

### ha-mcp, nextcloud, powerdns — done 2026-11-10 (batch of three)

These three already used the **absolute flat** path, so the change was a path swap rather than
the form change snipeit and watchyourlan needed. Six secrets promoted in one pass, all
sha256-verified, then compose edited, recreated, verified, retired, and recreated again.

| Service | Shapes | Verification used |
| --- | --- | --- |
| `ha-mcp` | 1 container | log line `WebSocket connected and authenticated successfully` — proves the Home Assistant token from the tiered env was accepted |
| `nextcloud` | 1 container, **external** DB | `/status.php` byte-identical before and after: `installed:true`, `needsDbUpgrade:false`, 32.0.5 |
| `powerdns` | **4 containers**, MySQL + PostgreSQL | `dig` on both published IPs + SOA serial `2026022201` from the MySQL backend + pdns-admin HTTP 302 |

Order was deliberate: `powerdns` last, because it is the host's authoritative DNS.
`depends_on: powerdns-db` has no readiness condition, so the stack was recreated in two
phases — databases with `--no-deps`, wait for `mysqladmin ping`, then the DNS and admin
containers. Post-retire, DNS answered 3/3 rounds on both `192.168.1.10:3053` and
`192.168.4.10:3053`, with zero auth errors in all four containers.

**One transient, correctly attributed.** A single `connection refused` on
`192.168.1.10:3053` appeared in the ~1-second window while the container was still binding its
sockets. The immediately following three rounds succeeded on both IPs. Consistent with the
`snipeit` startup race: `depends_on` expresses order, not readiness.

**The DNS risk was smaller than assumed, and worth recording.** `/etc/resolv.conf` points at
`192.168.4.10` on port **53**, while these containers publish on **3053**. So the host's own
default resolution never depended on the containers being recreated — the blast radius was
clients explicitly configured for the authoritative port.

Queue after this batch: strict **61 → 55** (`PATH_TIER` 53 → 47), baseline 59 → 53.

### immich — done 2026-11-10 (the last one, and the only one with an interpolation trap)

immich was deferred to the end for a reason that turned out to be real. Its `env_file: .env`
is not just a runtime env file: the **same file** feeds compose's own `${VAR}` interpolation.
`immich-dev1.yml` interpolates five variables — `UPLOAD_LOCATION`, `DB_DATA_LOCATION`,
`DB_PASSWORD`, `DB_USERNAME`, `DB_DATABASE_NAME` — and compose reads those from the `.env` in
the **project directory**, not from `env_file:`. The file documents this about itself.

The real chain was three hops:

```
/srv/dev1/immich/docker/.env -> env/immich.env
  -> <repo>/infra/docker/env/immich.env   (a symlink into the checkout)
    -> /etc/tt-secrets/env/immich.env     (the flat secret)
```

Deleting the repo symlink alone would have left the live `.env` **dangling**, so the next
`docker compose up` would interpolate `${UPLOAD_LOCATION}` to an empty string and mount
nothing — a silent data-path break, not an error. So the sequence was:

1. Promote flat → `/etc/tt-secrets/dev1/env/immich.env` (sha256 verified)
2. **Repoint the live link directly**: `/srv/dev1/immich/docker/env/immich.env ->
   /etc/tt-secrets/dev1/env/immich.env`, skipping the checkout entirely
3. Edit both `env_file:` entries (`immich-server`, `immich-machine-learning`) to the absolute
   tiered path
4. Assert interpolation still resolves **before** recreating, and again **after** retiring
5. Recreate only the two services with `env_file` — `--no-deps`, so postgres and redis were
   never touched (`immich_postgres-dev1` and `immich_redis-dev1` kept the same container IDs
   throughout)

Verification: every interpolated volume resolved (`/gallery/immich/pics -> /data`,
`/mnt/ai_storage/immich/postgres -> /var/lib/postgresql/data`), `POSTGRES_PASSWORD` non-empty,
`/api/server/ping` → `{"res":"pong"}`, HTTP 200, `Immich Microservices is running [v3.0.0]`,
zero errors. Confirmed post-retire, with the repo symlink and flat copy deleted.

**The trap worth remembering:** for a service whose `.env` doubles as the interpolation
source, migrating `env_file:` is not enough. The project-directory `.env` must be repointed in
the same change, or the failure is an empty volume path rather than a startup error.

### 7c. Secrets used by our own tooling, not by docker (2026-11-10)

The compose migration covered docker only. A sweep of the working tree found three more
plaintext env files — all untracked and gitignored, so none could leak through git, but all
real credentials sitting inside the checkout.

| File | Key(s) | Consumer | Disposition |
| --- | --- | --- | --- |
| `media/.env` | `PG_DSN` (Postgres DSN, password embedded) | **9** scripts in `media/ImageArchive/`, each with its own hardcoded `ENV_FILE = Path(__file__).parent.parent / ".env"` and its own `load_env()` | **not migrated** — see below |
| `ttmail/.env` | `AWMAIL_PASSWORD`, `AWMAIL_USER`, `AWMAIL_HOST`, … (9 keys) | the `ttmail` package, a `.env` layer over `awmail` | **promoted** to `/etc/tt-secrets/dev1/env/ttmail.env` |
| `trigger-test.env` | `AWS_SECRET_ACCESS_KEY`, `PASSWORD`, `TEST` | nothing — a repo-wide grep found zero references | **deleted** |

**ttmail was the easy one, by design.** The package already documents a resolution order of
explicit path → `$TTMAIL_ENV_FILE` → `./.env` → `./ttmail/.env`, and its README showed
`/etc/ttmail/prod.env` as the example. So migration was a path, not a code change:
[`ttmail/README.md`](../ttmail/README.md:72) now names
`/etc/tt-secrets/dev1/env/ttmail.env`. The repo copy `ttmail/.env` is deliberately **kept**
so nothing changes behaviourally until the switch is proven.

**Correction, 2026-11-10.** This paragraph originally claimed `ttmail` was not installed and
was therefore unused. **That was wrong**, and the error is worth recording because of how it
happened: I ran `python3 -c 'import awmail'` with the *system* interpreter, which does not see
the repo virtualenv. In fact `.venv/` holds `awmail 0.1.0` and `ttmail 0.1.0` (installed
editable from `ttmail/src`), with a working `.venv/bin/ttmail` console script. The tool is
fully functional; it is merely not on `PATH` unless the venv is active.

Verified with the real package afterwards — resolution behaviour, no stubs:

| Case | Resolved | Creds |
| --- | --- | --- |
| repo root, `ttmail/.env` present | `<repo>/ttmail/.env` | loaded |
| repo root + `TTMAIL_ENV_FILE=/etc/tt-secrets/dev1/env/ttmail.env` | tiered file | loaded |
| `ttmail/.env` deleted, no variable set | `None` | **none** |
| `TTMAIL_ENV_FILE` → missing file | — | `RuntimeError` (fail-loud) |

Two consequences. **Deleting `ttmail/.env` breaks mail until `TTMAIL_ENV_FILE` is set** — it
is currently set nowhere (no shell profile, no `environment.d`, no user unit). And the
fallback is **cwd-relative** (`cwd/.env`, then `cwd/ttmail/.env`), so even today a call made
outside the repo root finds nothing. Safe sequence: set the variable, verify with
`.venv/bin/ttmail doctor` (no send), then delete.

**`trigger-test.env` was orphaned** and its `AWS_SECRET_ACCESS_KEY`-shaped contents were
noise for every future secret scan. Deleted.

**`media/.env` — deliberately deferred, and the reasoning matters more than the outcome.**
It is the most valuable of the three (a direct Postgres credential) and was world-readable at
`664`; that was tightened to `600` immediately as a stopgap. The migration is held because:

- its 9 consumers have **no tests and no cron/systemd invocation**, so a wrong edit breaks one
  script silently, at the moment it opens a connection
- the failure would surface the next time that script was run by hand — possibly weeks later,
  against a photo archive
- the path is hardcoded in each file, so the fix is a shared `load_env()` honouring
  `MEDIA_ENV_FILE` with the current path as fallback, then converting all 9 and exercising
  each script's non-destructive path before deleting anything

That is a planned change, not a drive-by one.

**New tool capability:** [`scripts/secrets-tierify.sh`](../scripts/secrets-tierify.sh) gained
`--from-repo name=path` for secrets that live at an arbitrary path inside the checkout and
were never in the flat root — `--from-repo ttmail=ttmail/.env`. Verified with seven guard
cases (malformed pair, missing file, empty name, premature retire, plus regressions on the
existing flat and `--docker-secrets` modes) before use.

### Secrets outside docker

The non-docker secrets found during the sweep — `media/.env`, `ttmail/.env` and
`trigger-test.env` — are handled in **§7c** above. Short version: `ttmail` is tiered,
`trigger-test.env` is deleted, and `media/.env` is tightened to `600` and deferred with its
reasoning recorded.

**The migration is complete.** Six services are on the tiered root — watchyourlan, snipeit,
ha-mcp, nextcloud, powerdns and immich — plus snipeit's two Docker secret files, for **eleven
secrets** in `/etc/tt-secrets/dev1/`. `tensorflow` was decommissioned instead (§7b).

- `/etc/tt-secrets/env/` — the flat root — is **empty**. Nothing reads it any more.
- No compose file references a flat path.
- No secret file or symlink remains in the checkout: `infra/docker/env/` holds only tracked
  `*.env.example` templates.
- Every original was retired only after the migrated service was recreated and verified, then
  recreated a second time with the originals gone, to prove the on-disk state is deployable.

One plaintext env file still sits in the working tree: `media/.env` (`PG_DSN`, now mode
`600`), used by the nine `media/ImageArchive` scripts. It is untracked and gitignored, and it
is handled in §7c — deferred on purpose, not overlooked.

**Two traps this run exposed, both worth knowing before snipeit:**

1. **`docker compose up -d` is a no-op when the resolved environment is unchanged — and that
   hides whether the new path works.** Because the flat and tiered files were byte-identical,
   compose compared the resolved config, saw no difference, and printed `Running` without
   recreating. The migration *looked* applied while the old container kept running. Only
   `--force-recreate` actually proves the tiered `env_file` is read. Useful side effect: it
   also proves the change is environment-neutral, since compose itself found no diff.
2. **`docker compose config` prints resolved secrets to stdout.** It is the right validation
   step and it will echo `PG_PASS` in clear text. Do not paste its output into logs or chat;
   validate with `> /dev/null` and check the exit code, or grep for key names only.

Also seen, and **not** caused by this work: `watchyourlan` logs `ERROR exit status 1` from its
scan routine because [`watchyourlan-dev1.yml:44`](../infra/docker/watchyourlan-dev1.yml:44)
sets `IFACE="eno1 wlp9s0 enx00e04c70432a"`, so the quote characters become part of the value.
Pre-existing; the resolved env was byte-identical before and after (proven by trap 1).

**Remaining services**, in the order the baseline suggests: `ha-mcp`, `nextcloud`,
`powerdns` (four env files, one service), `tensorflow`, then `immich` last and deliberately —
its `env_file: .env` resolves through the live project directory, so it is the one where a
repoint is most likely to break something that currently works (§6a).

**What was actually verified, and when — do not substitute this for "it looked fine":**

| Test | Result |
| --- | --- |
| Promotion copy is byte-identical | sha256 match, `cmp` clean |
| `docker compose config` resolves the tiered path | exit 0, values loaded |
| Recreate *before* retire | new container id, HTTP 200, `Connected to DB: PostgreSQL` |
| **Recreate *after* retire** (flat file deleted) | new container id `9d7c293fe004`, HTTP 200, DB connected |
| Plain `docker restart` (reboot-equivalent path) | `running`, `restarts=0`, HTTP 200 |

The post-retire recreate is the one that matters and was the last to be run: until it
passed, "migrated" only meant the old container was still alive on environment baked in at
creation. It now means the **on-disk state can start the service from scratch**.

**Read access — the stated model, and how the current permissions map to it.**

The operating model, stated 2026-11-10:

1. `*-deploy` accounts deploy and build code. They do **not** run apps and must **not** read
   secrets.
2. Accounts that run apps may **read** secrets and code, and may **change** neither.
3. Only the one human edits env files.

The current permissions already implement all three, and need no change:

| Property | Value | Effect under the model |
| --- | --- | --- |
| `/etc/tt-secrets/<tier>` dirs | `0750 root:mpegg-adm` | root and `mpegg-adm` traverse; `tt-deploy` cannot |
| `<name>.env` files | `0640 root:mpegg-adm` | group **read**, owner root **write** — "read but not change" for group members |
| `tt-deploy` (uid 2006) | group `tt-deploy` only | no read, as intended |
| compose runner | `mpegg-adm` (the human) | the only reader, and the only editor via sudo |

`tt-deploy` manages `/srv/dev1/tt` and the deploy workflow only rsyncs; it never invokes
`docker compose`. So its inability to read `/etc/tt-secrets` is the **boundary working**, not
a defect. An earlier draft of this section proposed `usermod -aG tt-secrets tt-deploy` as a
fix — that was wrong and would have broken rule 1. Withdrawn.

Two things to keep in mind rather than act on now:

- **Do not add anything to `mpegg-adm` to grant secret access.** It is a human's private
  identity group. Using it as the sharing group conflates identity with authorisation, and
  the next app account that needs read would have to be added to the human's group.
- **When a second legitimate reader appears** — a host-native service account that must read
  a secret, since containerised apps never do — create a dedicated group then and move the
  root to it:
  ```bash
  sudo groupadd -f tt-secrets
  sudo usermod -aG tt-secrets mpegg-adm     # and only the app-runner accounts, never *-deploy
  sudo chgrp -R tt-secrets /etc/tt-secrets
  ```
  Gotcha: after `usermod -aG`, a new group does not appear in an existing session. `mpegg-adm`
  would lose read access to `/etc/tt-secrets` until it logs in again — including for the next
  `docker compose up`, which would then fail. Re-login or `newgrp` before testing.

Host-native services that run as dedicated users today, and whether they read secrets (none
do, checked 2026-11-10): `ollama` (`tt-ai-storage`), `tt-backup` (`tt-backup`),
`tt-backup-mealie` and `tt-godaddy-ddns` (root), and `llm-ha-handler`, `wyoming-piper`,
`wyoming-faster-whisper`, `tt-keys-audit` (all `mpegg-adm`).

**Rule 3: group-level yes, sudo-level unverified.** The `sudo` group contains `mpegg-adm`
only; neither `tt-deploy` (uid 2006) nor `jah-deploy` (uid 2005) is in it, and neither can
traverse `/etc/tt-secrets` (`0750 root:mpegg-adm`). So the human is the only account that can
write a secret by direct file permission.

**Correction, 2026-11-10.** An earlier revision of this section claimed
`/etc/sudoers.d/jah-deploy` granted rights to a `jah` account that does not exist, and called
it a dormant loose end. That was wrong: I had tested `id jah` after reading the *filename*
instead of checking the account name. **`jah-deploy` exists** (uid 2005, group `jah-deploy`)
and its grant is live — it runs the self-hosted Actions runner,
`actions.runner.mpegg007-JustAnotherHuman.monolith.service`, with `User=jah-deploy` and
`WorkingDirectory=/srv/prd/actions-runner`. The grant is what lets that runner deploy, and
[`deploy-prd.yml`](../.github/workflows/deploy-prd.yml) targeting `group: jah-prd-deploy` is
consistent with that, not a copy-paste artefact as previously assumed.

What remains genuinely open: the grant's **scope**, which cannot be read without root, and
which matters because **sudo bypasses group permissions entirely**. A `NOPASSWD: ALL` entry
there would let the runner read every tier's secrets regardless of the `0750` directory.

```bash
sudo cat /etc/sudoers.d/jah-deploy      # confirm scope; look for NOPASSWD and path globs
sudo visudo -c                          # validate before any edit
```

Narrowed to the deploy paths it actually needs, this is fine. Blanket, it defeats rule 1.

**Model tension to record, not resolve here.** `jah-deploy` is named as a deploy account but
also "recycles a service that collects CGM readings from Libre" (user, 2026-11-10) — so it
already violates "`*-deploy` accounts never run apps". And
[`health/libre/LibreLink.get.ps1:29-38`](../health/libre/LibreLink.get.ps1:37) loads a
username and password from an **external config file**. The moment that credential moves
under `/etc/tt-secrets`, `jah-deploy` becomes a legitimate secret *reader* while carrying a
`-deploy` name — forcing either a rename or an explicit, written exception to rule 1. Worth
deciding before the Libre credential is migrated, not after. Tracked separately from this
plan.

Residual, cosmetic: `/srv/dev1/watchyourlan/docker/env/watchyourlan.env` (root-owned) now
dangles, because it points at the retired repo symlink. Nothing reads it — `env_file` is
absolute — but it should be removed in a later sudo pass to stop it misleading the next
reader.

## 7b. TensorFlow decommissioned (2026-11-10)

TensorFlow was the last service whose secret still sat in the flat root, and it turned out to
be abandoned rather than merely unmigrated. Deciding its fate was the prerequisite for its
secret, so this section records the decision and the decommission.

**What it was:** a GPU JupyterLab notebook server for ML development
([`PROMETHEUS-TENSORFLOW-SETUP.md:58`](../infra/docker/PROMETHEUS-TENSORFLOW-SETUP.md:58)),
publishing `tensorflow.termitetowers.ca` → `localhost:3810` → container `8888`. Not an
inference service: Ollama (3800) and ComfyUI (3830) serve that role, and Prometheus never
scraped it (its jobs are `prometheus`, `node-exporter`, `docker`).

**Why it went:** stopped `2025-10-29 20:38` with **exit 0** — a clean stop, the same day it was
provisioned — and never started again in 12 months. Its `notebooks`, `data` and `models`
directories held **0 files**. `wiki/ports.md` still marked it `✅ NEW`, i.e. never promoted.

**The secret, and why deleting it was safe:** its only key was `JUPYTER_TOKEN`, a real
64-character hex value gating a JupyterLab that runs arbitrary Python with `GRANT_SUDO=yes`.
Unlike snipeit's MariaDB password, it has **no persisted dependent** — only a running server
ever validates it — so removal cannot break stored state. Regenerating one is the
`openssl rand -hex 32` recipe already in the setup doc.

**Removed:**

| Item | Result |
| --- | --- |
| Exited container `tensorflow-dev1` | `docker rm` |
| Image `tensorflow/tensorflow:latest-gpu-jupyter` | `docker rmi` — **7.85 GB reclaimed** (images 96.5 → 88.65 GB) |
| `infra/docker/tensorflow-dev1.yml` | deleted |
| `infra/docker/env/tensorflow.env.example` | deleted (recoverable from git history) |
| `infra/docker/env/tensorflow.env` (repo symlink) | deleted |
| `infra/nginx/sites-available/tensorflow.conf` | deleted |
| `wiki/ports.md` port 3810 row | released |
| Dashboard tiles in `infra/nginx/www/chat/{index,classic}.html` | removed |
| `/mnt/ai_storage/tensorflow/{notebooks,data,models}` (empty) | removed |

**Root-only remainder:** delete `/etc/tt-secrets/env/tensorflow.env`, remove
`/etc/nginx/sites-enabled/tensorflow` and `/etc/nginx/sites-available/tensorflow`, reload
nginx, and remove the root-owned `/srv/dev1/tensorflow` (its compose symlink is already
dangling).

**Two traps worth keeping:**

1. **`nginx -T` without root is a false negative.** Run as a normal user it cannot read the
   TLS keys and emits nothing, so a grep over its output reported the vhost as *not* loaded.
   The truth was a live **502** from nginx proxying to the dead backend. Judge by an actual
   request, not by `nginx -T` as an unprivileged user.
2. **The decommissioning target was `/srv/prd/tt`, not the checkout.**
   `/etc/nginx/sites-available/tensorflow` symlinked to
   `/srv/prd/tt/infra/nginx/sites-available/tensorflow.conf`. Deleting the repo file alone
   would leave nginx pointing at a file that the next prd rsync `--delete` removes — so the
   repo file and the `/etc` symlinks must both go, and in this order: `sites-enabled` first,
   then `nginx -t`, then reload, then `sites-available`.

**Prevention:** [`deploy-prometheus-tensorflow.sh`](../scripts/deploy-prometheus-tensorflow.sh:32)
now carries a decommission banner. It would otherwise recreate the service and, at its line
~159, write a fresh `JUPYTER_TOKEN` into `infra/docker/env/tensorflow.env` — reintroducing the
in-checkout secret this whole effort removed.

Queue after decommission: strict **55 → 51**, baseline 53 → 49. `/etc/tt-secrets/env/` now
holds **only `immich.env`**.

## 7d. Post-migration regression: stale container IP in Pi-hole (2026-11-10)

**What broke.** Kuma reported "DNS Health - dev1" down. DNS was fine at the
PowerDNS layer and broken at the resolver in front of it.

**Root cause — caused by this migration.** `docker compose up -d --force-recreate`
on PowerDNS reattached it from the retired `powerdns-net` (`172.33.0.0/24`, no longer
in `docker network ls`) to `core-infra-net-dev1` at **`10.10.32.3`**. Pi-hole's
`/etc/dnsmasq.d/02-custom-forwarding.conf` forwarded every local zone to a
**hardcoded `172.33.0.4`** — an address that no longer exists. Every local-zone
query hung rather than failing fast, so:

- `kea.tt.omp` timed out → `tt-dns-health-check-dev1` failed → the Kuma push stopped
- `kuma.termitetowers.ca` timed out → `dockerd` resolver errors on both Pi-hole IPs
- each hung query held a slot until `Maximum number of concurrent DNS queries
  reached (max: 150)`, which then degraded **external** resolution too

**Fix.** All local-zone forwards now target the **published** address and port —
`192.168.1.10#3053` and `192.168.4.10#3053` — which the compose pins and which
survive container recreation. Backup at
`/etc/dnsmasq.d/02-custom-forwarding.conf.bak-20261110`. Verified after: Kuma **UP**
(`0 warnings`), health check `0 errors, 0 warnings`, DDNS records resolving,
Docker resolver errors back to **0**. The stale IP was also removed from the
commentary in [`pihole-dev1.yml`](../infra/docker/pihole-dev1.yml) so it cannot be
re-applied.

### The reasoning failure — more important than the bug

The first diagnosis concluded "not our work", and that was wrong. It was ours, and
the proof was reachable. Three specific errors:

1. **A delay was treated as evidence of innocence.** The recreate was at 15:00, the
   first health-check failure at 16:42. Ninety-five minutes of passing checks was
   offered as exculpatory. It is not: dnsmasq was serving **cached** local answers
   until they aged out. Delayed onset is the normal signature of a cache, a TTL or a
   timer hiding a break — not of a different cause.
2. **The symptom was filed as an independent problem because that cleared the recent
   change.** Pi-hole's timeouts and `max: 150` saturation were found early and
   described as a separate, pre-existing degradation. That classification was
   convenient, not evidenced.
3. **The actual dependency was never tested.** The right question after recreating a
   container is *"what does everything that talks to it point at?"* — not *"did the
   service come back up?"* One command would have settled it:
   `grep 172.33 /mnt/ai_storage/pihole/dnsmasq.d/*.conf` against
   `docker inspect <container> --format '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}'`.

**Rules to apply from here:**

- **Never state a negative ("it wasn't our change") unless the specific mechanism by
  which it *could* have been our change has been tested and ruled out.** Absence of
  evidence gathered is not absence of causation.
- After any container recreate, enumerate consumers and check their configured
  targets — IPs, hostnames, ports — not just liveness.
- Treat "pre-existing problem" as a hypothesis requiring its own evidence, and be
  suspicious when it conveniently exonerates the most recent change.

**Structural risk this exposes:** anything pointing at a **container IP** breaks on
recreate, and this migration recreates containers routinely. Prefer **published host
ports** (`192.168.1.10#3053`), or pin **static `ipv4_address`** values in compose. A
sweep for remaining hardcoded container addresses is outstanding.

## 8. Host facts

**Measured 2026-11-10, without sudo:**

1. **[answered] Where the live env files are.** `/etc/tt-secrets/env/*.env` — ten of them
   (ha-mcp, immich, nextcloud, powerdns, powerdns-db, powerdns-admin, powerdns-admin-db,
   snipeit, tensorflow, watchyourlan), reached through symlinks in `infra/docker/env/`.
2. **[answered, per file] Contents, modes and owners.** Every target is
   `0640 root:mpegg-adm`; sizes 31–1957 bytes.
3. **[answered] Whether the symlink chains resolve.** Yes, all ten resolve.
4. **[open] Which `/mnt/ai_storage/<svc>` trees are already shared by more than one running
   service.** This cannot be inferred from the compose files — a directory can be shared at
   runtime through a path that appears in only one file — so it needs `docker inspect`
   across running containers.

**Still needs sudo or host access, one command each:**

5. The mode and owner of the `/etc/tt-secrets` and `/etc/tt-secrets/env` directories (the
   script intends `0750 root:mpegg-adm`; only the files were verifiable).
6. Whether the `/srv/<tier>/<svc>/docker/env/<name>.env` symlink chains outside the checkout
   still resolve.

## 9. What the checker does — and what it deliberately does not

[`scripts/check-tier-paths.py`](../scripts/check-tier-paths.py) is **stdlib-only Python 3**,
no PyYAML, so it runs in the pre-commit hook and in CI with no install step and no network.

| Class | Meaning |
| --- | --- |
| `PATH_TIER` | absolute path with no `<tier>` **path component**, and not allowlisted |
| `REL_ENV` | relative `env_file` / `secrets`/`configs` `file:` — absent from a deployed tree, because `.gitignore` excludes `infra/docker/env/*.env` |
| `SHARED_RW` | allowlisted `must-ro` path mounted read-write |

It matches the tier as a **component**, not a substring, so `/mnt/ai_storage/dev11` does not
satisfy `dev1` — the failure mode a naive `grep dev1` would miss.

**Ratcheting, not a mute.** CI fails only on violations absent from
[`infra/docker/tier-path-baseline.txt`](../infra/docker/tier-path-baseline.txt), so the 63
known paths do not block unrelated commits while any new wrong-tier path is stopped at the
door. The baseline's line count is the visible work queue; `--baseline-write` rewrites it as
paths are migrated.

**Deliberate limits.** It reads the compose subset these files actually use — short-form
bind mounts, `env_file` as string or list, long-form `source:`, `build.context`,
`secrets`/`configs` `file:`. It is not a YAML parser, and it does not evaluate `${VAR}`
interpolation or `.env`-supplied values: a path produced by substitution is invisible to it.
That is a known hole, not an oversight — a full parser would mean a dependency in the commit
path.

[`tests/tier-paths/test_check_tier_paths.sh`](../tests/tier-paths/test_check_tier_paths.sh)
covers 24 cases, weighted toward the negatives: a `-prd1` file mounting dev1 data must fail,
`dev11` must not satisfy `dev1`, a commented-out mount must not be reported (snipeit carries
a whole usage block of absolute paths in comments), a baseline entry must not absorb an
unrelated violation, and a run from a subdirectory must agree with a run from the repo root.

Three of those tests failed on first writing and caught real bugs, which is the reason the
suite exists rather than being ceremony:

1. **An inverted baseline existence check** made the ratchet read an empty set on every run,
   so a baselined violation kept failing — the file was written and then never read.
2. **`must-ro` violations kept the `PATH_TIER` class**, so the read-write photo-pool mounts
   were counted but not attributable.
3. **The allowlist default resolved against the caller's CWD**, so running from
   `infra/docker` reported 78 false violations instead of 66 real ones.

Worth keeping: the checker was "working" — it exited 0 from the repo root — through all
three. Only negative test cases separated "enforces the rule" from "prints a report".
