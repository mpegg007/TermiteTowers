<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: wiki/runbook-jotta-uploads-monitor.md % -->
<!-- %ccm_git_object_id: wiki/runbook-jotta-uploads-monitor.md@223 % -->
<!-- %ccm_git_commit_date: 2026-11-14 10:58:30 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: kuma monitor for jotta % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
# Runbook: Jotta upload watchdog (dev1)

Answers one question Uptime Kuma's HTTP monitors cannot: **is anything actually
reaching Jottacloud right now?** The monitor is a Kuma **Push** monitor, fed every
10 minutes by [`scripts/check-jotta-uploads.py`](../scripts/check-jotta-uploads.py).

## Why this exists

Every other backup signal proves a file was *written*, not that it *left the host*.

| Signal | What it proves | What it misses |
| --- | --- | --- |
| `BackupStale` ([`infra/docker/prometheus/rules/backup.yml`](../infra/docker/prometheus/rules/backup.yml)) | a new file appeared in the backup directory | the file may never be uploaded at all |
| `tt-backup-*.service` exit 0 | the job ran | it may have written into a directory `jottad` cannot read |
| This monitor | the backlog is draining, or it is not | whether a *specific* file is missing |

The documented failure is exactly the second row's miss: a backup file that sits in
`have not been backed up` forever with **no error in `~/.jottad/jottabackup.log`**,
because the transfer is never *started* — the scan can `stat` the file but cannot
read it. See [`infra/backups/README.md`](../infra/backups/README.md) §"Failure mode
to recognise".

## What it reads, and why not the obvious thing

`jotta-cli status` prints:

```
Files     : 8 (100.85MiB)
Status    : Up to date - 2026-11-14 09:31:36
```

**That timestamp is not a heartbeat.** The healthy example in
[`infra/backups/README.md`](../infra/backups/README.md) shows
`Up to date - 2026-10-04` inside a document written 2026-11-08 — a month of "healthy".
So staleness cannot be derived from it.

`jotta-cli status --json` is used instead. Measured on this host 2026-11-14:

| Field | Meaning | Evidence |
| --- | --- | --- |
| `Backups[].Count` | files already **backed up to Jottacloud** | equals the per-root totals of `jotta-cli dump` exactly, for all 7 roots (pics 4168 / 21678543604, …), and `dump` contains only files that reached the server |
| `Backups[].Uploading` | `{Files, Bytes}` still owed to Jottacloud, `{}` when nothing | the same `{Files, Bytes}` shape the text mode prints as `N file(s) (X) have not been backed up` |
| `Backups[].Errors`, `ErrorFilesCount` | per-root transfer failures | non-empty = red |
| `list uploads --json` → `Remaining.Bytes` | live counter for a transfer in flight | the only thing that proves movement inside one huge file |

> **Evidence level.** `Count` == dump is measured. `Uploading` being the backlog is
> inferred from the shape and from `{}` appearing whenever the text mode omits the
> `have not been backed up` line. Confirm it once on a real backlog with
> [Confirming the signal](#confirming-the-signal) before trusting a green bar after a
> long quiet period.

## Verdict rules

Red when **any** of these hold:

| Condition | Message starts with |
| --- | --- |
| `jottad` is not running | `jottad is not running` |
| a root's backlog did not shrink for `STALL_MINUTES` (30) while non-zero | `<root> STALLED 42m at 1.0GiB pending` |
| any root reports transfer errors | `<root> reports upload errors` |
| a root still on disk left the backup set | `<root> dropped out of the backup set` |
| `jotta-cli status --json` fails, or its shape changed | `monitor cannot read Jotta state` |

Green otherwise, including **slow but progressing** uploads. That is deliberate: the
first cut of `/gallery/immich/pics` is 20 GiB, and a monitor that sits red for hours
during legitimate work is a monitor people stop reading.

Two subtle cases the rules are built around:

* **First sighting is a grace sample.** A new backlog with no previous measurement
  cannot have "stopped shrinking", so it is green once.
* **A single huge file may not move `Uploading` at all** if that field counts the
  queued set rather than bytes remaining. The live `Remaining.Bytes` counter covers
  this, so a 5 GiB file still transferring is green.

Exit codes mirror the verdict and are visible locally as well as in Kuma:

| Exit | Meaning |
| --- | --- |
| 0 | UP, pushed |
| 1 | DOWN, pushed (the unit also shows `failed`) |
| 2 | could not push — missing token or Kuma unreachable |
| 3 | signal unavailable or shape changed; pushed DOWN, never a false OK |

## Components

| Piece | Path |
| --- | --- |
| Checker | [`scripts/check-jotta-uploads.py`](../scripts/check-jotta-uploads.py) |
| Unit / timer | [`infra/systemd/user/tt-jotta-watch.service`](../infra/systemd/user/tt-jotta-watch.service), [`.timer`](../infra/systemd/user/tt-jotta-watch.timer) — **user** unit, because `jotta-cli` needs `mpegg-adm`'s `jottad` socket |
| State | `~/.local/state/tt-jotta/state.json` — per-root `work`, `stall_since`, `last_progress_ts` |
| Token | `/etc/tt-secrets/dev1/env/kuma-push.env`, key `KUMA_JOTTA_PUSH_TOKEN` |
| Tests | [`tests/monitoring/test_jotta_watch.sh`](../tests/monitoring/test_jotta_watch.sh) — 21 assertions, no Jotta account needed |

## Install

1. **Create the Kuma monitor** in the UI: type **Push**, name `Jotta uploads`,
   interval `10` minutes, retries `1`, heartbeat off, and **uncheck** auto-pause on
   failure — a paused monitor cannot tell you the uploader died. Copy the push token.

2. **Store the token** in the **per-tier** secrets root. The flat
   `/etc/tt-secrets/env/` is empty and nothing reads it any more
   ([`plans/per-tier-secrets.md`](../plans/per-tier-secrets.md) §4); the tier root is
   `/etc/tt-secrets/dev1/env/`, `0750 root:mpegg-adm`.

   ```bash
   sudo install -d -m 0750 -o root -g mpegg-adm /etc/tt-secrets/dev1/env
   printf 'KUMA_JOTTA_PUSH_TOKEN=%s\n' '<token-from-kuma>' \
     | sudo tee /etc/tt-secrets/dev1/env/kuma-push.env >/dev/null
   sudo chown root:mpegg-adm /etc/tt-secrets/dev1/env/kuma-push.env
   sudo chmod 0640 /etc/tt-secrets/dev1/env/kuma-push.env
   ```

   `0640 root:mpegg-adm` is the house pattern: group **read**, owner root **write**,
   so the checker can read it and only the human can change it. The script does
   **not** use an `EnvironmentFile`, so the token never appears in
   `systemctl --user show`.

   `kuma-push.env` is deliberately **one file for every Kuma push token**, one key
   per monitor — append rather than creating siblings:

   | Key | Monitor |
   | --- | --- |
   | `KUMA_JOTTA_PUSH_TOKEN` | `Jotta uploads` (this one) |
   | `KUMA_DHCP_PUSH_TOKEN` | Kea/DHCP, monitor 11 — rotated 2026-11-14, read from here |
   | `KUMA_DNS_PUSH_TOKEN` | DNS, monitor 12 — rotated 2026-11-14, read from here |

   All three readers honour these names and none carries an inline fallback:
   [`tt-dns-health-check-dev1.sh`](../infra/dns/scripts/monitoring/tt-dns-health-check-dev1.sh:278),
   [`tt-kea-health-check-dev1.sh`](../infra/dhcp/scripts/monitoring/tt-kea-health-check-dev1.sh:68)
   and this checker.

   **Store the bare token — not the push URL, and not the example URL.** The Kuma UI
   and its docs hand you something like
   `https://kuma…/api/push/<token>?status=up&msg=OK&ping=`. Three separate things break
   if that whole string goes in the value:

   | Stored as | What happens |
   | --- | --- |
   | bare `<token>` | correct |
   | full URL, no query | readers drop the origin and use the last path segment; works |
   | full URL **with** `?status=up&msg=OK&ping=` | readers strip the query; works — but `curl` built naively from it yields `…?status=up&msg=OK&ping=?status=down`, which Kuma silently ignores |

   The URL is not secret and is identical for all three monitors, so duplicating it
   into three secrets only means a host or port change is a three-file edit. Rotating
   a token should therefore be a one-segment edit:

   ```bash
   # the only thing that belongs in the value
   KUMA_JOTTA_PUSH_TOKEN=<token>
   ```

   Confirm what the file actually yields **without printing it**:

   ```bash
   python3 -c '
   import importlib.util, re
   s = importlib.util.spec_from_file_location("cj", "scripts/check-jotta-uploads.py")
   m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
   t = m.load_push_target()
   print("resolved:", re.sub(r"/[A-Za-z0-9_-]{8,}$", "/<TOKEN>", t) if t else "NONE")'
   ```

   > Do **not** keep the file in the checkout. A repo-local `tt-secrets/` directory is
   > **not** in [`.gitignore`](../.gitignore), so a token placed there gets committed;
   > `tt-secrets.skip` markers are exactly how monitors 11 and 12 leaked in the first
   > place.

3. **Install and start the timer** (no root):

   ```bash
   REPO_DIR=/home/mpegg-adm/source/TermiteTowers
   install -d ~/.config/systemd/user
   sed "s|@REPO_DIR@|$REPO_DIR|g" infra/systemd/user/tt-jotta-watch.service \
     > ~/.config/systemd/user/tt-jotta-watch.service
   sed "s|@REPO_DIR@|$REPO_DIR|g" infra/systemd/user/tt-jotta-watch.timer \
     > ~/.config/systemd/user/tt-jotta-watch.timer
   systemctl --user daemon-reload
   systemctl --user enable --now tt-jotta-watch.timer
   systemctl --user start tt-jotta-watch.service   # first verdict now
   systemctl --user status tt-jotta-watch.service  # exit 0 = green
   ```

   `mpegg-adm` already has `Linger=yes`, so the timer fires without a live session.

## Day-to-day

```bash
# what does it think?
systemctl --user status tt-jotta-watch.service
journalctl --user -u tt-jotta-watch.service -n 30 --no-pager

# the verdict without pushing anything
DRY_RUN=1 python3 scripts/check-jotta-uploads.py

# the underlying truth
jotta-cli status
jotta-cli status -v            # per-file errors
jotta-cli observe --uploads    # live progress, if something is transferring
```

## When it goes red

### `jottad is not running`

```bash
systemctl --user status jottad
systemctl --user restart jottad
jotta-cli status               # expect "Up to date" per root
```

`jottad` also needs the Jotta session; `jotta-cli login` is required after a logout.

### `<root> STALLED …` with no error anywhere

This is the permissions failure, the one with no log line. `jottad` can traverse the
directory but not read the files, so the upload never starts.

```bash
# 1. is the directory, and are the files, group-readable by the uploader?
stat -c '%A %U:%G %n' /mnt/ai_storage/backups/<root> /mnt/ai_storage/backups/<root>/*

# 2. repair: 2750 dir (setgid is load-bearing), 0640 files
sudo chmod 2750  /mnt/ai_storage/backups/<root>
sudo chgrp tt-ai-storage /mnt/ai_storage/backups/<root>/*
sudo chmod 0640  /mnt/ai_storage/backups/<root>/*

# 3. force a rescan rather than waiting for the hourly one
jotta-cli scan <root>
jotta-cli status
```

Why the setgid bit matters: without it a new file inherits the *writer's* primary
group (`tt-backup`), so `mpegg-adm` cannot read it and the upload silently never
starts. `backup-tthealth.sh` already `chgrp`s finished files, so a lost setgid bit
shows up as a group mismatch in the backup log too.

### `<root> reports upload errors`

```bash
jotta-cli status -v --json | python3 -c 'import json,sys; [print(b["Name"], b.get("Errors")) for b in json.load(sys.stdin)["Backups"]]'
jotta-cli list uploaderrors
```

### `dropped out of the backup set`

The directory still exists but `jottad` no longer watches it — the file will never be
uploaded and nothing else would notice. Either re-add it or retire the data:

```bash
jotta-cli status                       # is the root listed?
jotta-cli add /mnt/ai_storage/backups/<root>
jotta-cli scan <root>
```

If the root was retired on purpose and the directory was removed, the state entry is
pruned automatically on the next run.

### `monitor cannot read Jotta state`

The JSON no longer has the shape the parser asserts. This is exit 3 on purpose: a
changed CLI must fail loudly rather than report a false green. Check the CLI version
first (the host runs `0.17.148769`, and the CLI nags that `0.17.176206` exists):

```bash
jotta-cli status --json | head -40
jotta-cli status --help | grep json
```

Then update the assertions in `read_status()` to match.

## Proving it works (do this once after install)

**Force red** without touching any data — the monitor believes a dead daemon:

```bash
JOTTAD_ACTIVE=inactive DRY_RUN=0 python3 scripts/check-jotta-uploads.py; echo "exit=$?"
# expect: exit=1, and the Kuma monitor turns red within one heartbeat
```

**Force red for a stall**, by backdating the state file instead of faking a backlog:

```bash
python3 - <<'PY'
import json, os, time
p = os.path.expanduser("~/.local/state/tt-jotta/state.json")
s = json.load(open(p)); now = int(time.time())
for r in s["roots"].values():
    if r.get("work", 0) == 0:
        r["work"] = 5 * 1024**2      # pretend 5 MiB is owed
        r["stall_since"] = now - 3600
json.dump(s, open(p, "w"))
PY
# then temporarily set a backlog in a fixture and run with STATUS_JSON/DRY_RUN=1,
# or simply wait for a real backlog and watch the message text change
```

**Force green**: `systemctl --user start tt-jotta-watch.service` and confirm exit 0
and the Kuma bar returns to green.

## Confirming the signal

`Uploading` is only populated while something is genuinely pending. The nightly
database dumps run at 03:50 (`ttdb`) and 04:10 (`ttphoto`), so that window always
produces a real backlog:

```bash
# during/after the 03:50 window
watch -n 20 'DRY_RUN=1 python3 scripts/check-jotta-uploads.py'
# expect a line like: pics uploading 512.0MiB   ... then "nothing pending"
```

If a real backlog appears and the message still says `nothing pending`, `Uploading`
is not the field to read — fall back to comparing `Count` against a local file count.
The cross-check is `jotta-cli dump`:

```bash
jotta-cli dump | python3 -c '
import json,sys
for line in sys.stdin:
    o=json.loads(line)
    print(o["backuproot"], len(o.get("files") or []))'
```

## Tuning

`STALL_MINUTES` (default `30`) is set in the unit's `Environment=`. Lower it and the
monitor reacts sooner but starts crying wolf during slow large transfers; raise it and
a genuinely stuck upload sits unnoticed longer. 30 minutes is ~3 samples of the
10-minute timer.

The timer interval is `OnUnitActiveSec=10min`. Keep it at or below Kuma's monitor
interval (10m) so a dead timer trips Kuma's own "no push" failure within ~20 minutes
— that is what makes this a watchdog for the watchdog.

State can be reset safely at any time; the cost is one grace sample:

```bash
rm -rf ~/.local/state/tt-jotta
```

## Limits

* **Scan cadence.** `jottad` rescans each root roughly hourly (`NextBackupMS` is
  +3600s in the status JSON). A file written just after a scan is not visible as
  backlog until the next one, so the monitor cannot report it earlier than `jottad`
  knows about it.
* **Ignore patterns.** `Uploading` is computed by `jottad`, so ignored paths
  (`thumbs`, `encoded-video`) are already excluded. A local-file-count fallback would
  have to reproduce those patterns — another reason to prefer `Uploading`.
* **Not a per-file guarantee.** A green bar means the *backlog is empty or draining*,
  not that a specific irreplaceable file is offsite. Reconciliation of counts and
  bytes is a separate job.

## Related

* [`wiki/backup-strategy.md`](backup-strategy.md) — what is backed up and where
* [`infra/backups/README.md`](../infra/backups/README.md) — the backup jobs, the
  permission contract, and the silent-stall failure mode
* [`wiki/runbook-prometheus.md`](runbook-prometheus.md) — backup *freshness* alerting
* [`wiki/runbook-uptime-kuma.md`](runbook-uptime-kuma.md) — the Kuma instance itself
