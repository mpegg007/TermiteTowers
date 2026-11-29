<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: wiki/runbook-smartd.md % -->
<!-- %ccm_git_object_id: wiki/runbook-smartd.md@237 % -->
<!-- %ccm_git_commit_date: 2026-11-29 12:31:45 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: nov doc update % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
# Runbook: smartd alerting (dev1)

Answers one question the rest of the monitoring stack cannot: **is a disk
dying?** Prometheus and Grafana watch free space, not disk health — see
[§The gap](#the-gap). smartd is the only thing reading SMART, and until
2026-11-28 it had no way to tell anyone.

## The gap this closes

There is no MTA on this host: `/usr/bin/mail`, `/usr/bin/mailx` and
`/usr/sbin/sendmail` are all absent, and no mail-transport package is installed.
That is deliberate — every other reporting path (`tt-prometheus-alerts`,
`tt-ha-watchdog`, `tt-jotta-watch`) sends through **ttmail**.

smartd was the one exception. It hands its message to
`/usr/share/smartmontools/smartd-runner`, which run-parts-es
`/etc/smartmontools/run.d/`. The only script there was `10mail`:

```bash
if ! [ -x /usr/bin/mail ]; then
	echo "Your system does not have /usr/bin/mail.  Install the mailx or mailutils package"
	exit 1
fi
```

So every SMART warning was discarded from build time. The symptom that exposed
it (2026-11-28) was 167 pending sectors on the `gallery` pool's spare, reported
every 30 minutes into a void:

```
smartd[2641]: Device: /dev/sdc [SAT], 167 Currently unreadable (pending) sectors
smartd[2641]: Warning via /usr/share/smartmontools/smartd-runner to root: failed (256/1)
```

## Fix: `run.d/50-ttmail`

[`scripts/tt-smartd-mail.sh`](../scripts/tt-smartd-mail.sh) is installed as
`/etc/smartmontools/run.d/50-ttmail` (a symlink, so the repo stays the source of
truth). `run-parts` does execute symlinked entries — verified, not assumed.

Two contracts the script respects:

- **Nothing on stdout/stderr.** smartd.conf(5): "The executable is not expected
  to write to STDOUT or STDERR. If it does, then this is interpreted as
  indicating that the script failed." All diagnostics go to syslog via
  `logger -t tt-smartd-mail`.
- **It must not hang.** "smartd will block until the executable PATH returns."
  The `ttmail` call is wrapped in `timeout 30`.

`run-parts` calls run.d scripts as `$1=<tempfile> $2..=<smartd's mail args>`,
typically `-s <subject> root`. The `root` is not a deliverable address, so the
real recipient comes from `SMARTD_ALERT_TO` in the secrets root.

### Install (one time)

```bash
sudo install -m 0640 -g mpegg-adm \
     infra/smartmontools/smartd-mail.env.example \
     /etc/tt-secrets/dev1/env/smartd-mail.env

sudo ln -sf /home/mpegg-adm/source/TermiteTowers/scripts/tt-smartd-mail.sh \
            /etc/smartmontools/run.d/50-ttmail

# 10mail can never succeed on this host. run-parts ignores names that are not
# LSB-clean, so the ".disabled" suffix retires it and is trivially reversible.
sudo mv /etc/smartmontools/run.d/10mail /etc/smartmontools/run.d/10mail.disabled

sudo systemctl restart smartmontools
```

Note: the symlink points at the checkout path, not `/srv/dev1/...`, because
`/srv/dev1` is a real directory holding per-service symlinks and has no
`scripts/` entry. `run.d` scripts run as root, so the `0750` home directory is
not a traversal problem.

### Verify

Do not wait for a disk to fail. Two independent checks:

```bash
# 1. the script directly, with a synthetic message
m=$(mktemp); printf 'Device: /dev/sdc [SAT], TEST pending sectors\n' > "$m"
scripts/tt-smartd-mail.sh "$m" -s "manual test" root ; echo "exit=$?"
# exit 0 = accepted by the relay. exit 2 = refused by AWMAIL_ALLOW.

# 2. the path smartd actually uses
sudo systemctl restart smartmontools
journalctl -t tt-smartd-mail --since "-5 min" --no-pager
```

`logger -t tt-smartd-mail` lines are the script's own diagnostics; smartd's
"Warning via ... to root" line should now read `succeeded` rather than
`failed (256/1)`.

Exit codes are awmail's, read from [`ttmail/README.md`](../ttmail/README.md):
`0` accepted, `1` not accepted **or `unknown`** (may have been delivered — never
retry, that can duplicate), `2` refused by the allow-list or a rate cap.

## What smartd watches

`/etc/smartmontools/smartd.conf` has no active directives, so smartd uses
implicit `DEVICESCAN` and auto-detects every drive, including the NVMe pair.
That is why the pending-sector warning appeared without anyone configuring it.

## Plotting it: `tt-disk-metrics`

Mail is one reader. `node-exporter-dev1` already runs a textfile collector over
`/mnt/ai_storage/prometheus/textfile` (serving `tt_backup.prom` and
`tt_health.prom`), so the same mechanism carries SMART:

| Piece | Path |
|---|---|
| Collector | [`scripts/emit-disk-metrics.sh`](../scripts/emit-disk-metrics.sh) — root, because reading SMART requires it |
| Units | [`infra/systemd/tt-disk-metrics.service`](../infra/systemd/tt-disk-metrics.service) + `.timer`, every 15 min |
| Output | `/mnt/ai_storage/prometheus/textfile/tt_disk.prom` |
| Rules | `disk-health` group in [`infra/docker/prometheus/rules/host.yml`](../infra/docker/prometheus/rules/host.yml) |
| Dashboard | `tt-disks` — [`infra/docker/grafana/dashboards/tt-disks.json`](../infra/docker/grafana/dashboards/tt-disks.json) |
| Test | [`tests/disk/test_emit_disk_metrics.sh`](../tests/disk/test_emit_disk_metrics.sh) (stubs `smartctl`; runnable without root) |

### Install the collector

```bash
# /srv/dev1 is a run-area directory, NOT a symlink to the checkout. It had a
# systemd entry and no scripts entry, so ExecStart failed with 203/EXEC on the
# first install. This symlink is a host step, not a repo file.
sudo ln -sfn /home/mpegg-adm/source/TermiteTowers/scripts /srv/dev1/scripts

sudo ln -sf /srv/dev1/systemd/tt-disk-metrics.service /etc/systemd/system/
sudo ln -sf /srv/dev1/systemd/tt-disk-metrics.timer   /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl start tt-disk-metrics.service
sudo systemctl enable --now tt-disk-metrics.timer
```

A first run must leave a file behind:

```bash
ls -l /mnt/ai_storage/prometheus/textfile/tt_disk.prom
grep tt_disk_pending_sectors /mnt/ai_storage/prometheus/textfile/tt_disk.prom
```

The rules directory is bind-mounted, but Prometheus still needs the reload
signal to read it:

```bash
curl -fsS -X POST http://127.0.0.1:3720/-/reload && echo reloaded
curl -s http://127.0.0.1:3720/api/v1/rules | jq -r '.data.groups[].name' | grep disk-health
```

### Why the staleness rule has an `absent()` arm

A textfile collector fails by going silent, not by erroring. If the timer stops,
`tt_disk_metrics_timestamp_seconds` simply stops advancing and a bare
`time() - max(...)` comparison keeps returning the last value forever — a dead
collector then looks exactly like a healthy disk. `DiskMetricsStale` therefore
also fires on `absent()`.

## Rollback

```bash
sudo rm /etc/smartmontools/run.d/50-ttmail
sudo mv /etc/smartmontools/run.d/10mail.disabled /etc/smartmontools/run.d/10mail
sudo systemctl restart smartmontools
```

That returns to silent loss of SMART warnings — the pre-2026-11-28 state.
