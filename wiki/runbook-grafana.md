<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: wiki/runbook-grafana.md % -->
<!-- %ccm_git_object_id: wiki/runbook-grafana.md@237 % -->
<!-- %ccm_git_commit_date: 2026-11-29 12:31:45 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: nov doc update % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
# Runbook: Grafana dashboards (dev1)

The readable face of the metrics layer. Prometheus still holds the truth; this
is the page you look at instead of typing PromQL.

Four dashboards, each answering one question:

| Dashboard | URL | Answers |
|---|---|---|
| Health at a glance | `/d/tt-health` | is anything wrong right now |
| Capacity and disk trends | `/d/tt-capacity` | how full, and how fast |
| Containers | `/d/tt-containers` | what keeps restarting |
| Backups | `/d/tt-backups` | is the last backup actually on disk |

Open https://grafana.termitetowers.ca and log in. **Grafana has its own login —
there is no basic-auth prompt on this vhost**, unlike Prometheus.

## Where the login comes from

```bash
sudo grep ADMIN_PASSWORD /home/mpegg-adm/source/TermiteTowers/infra/docker/env/grafana.env
```

That file is gitignored. `scripts/grafana-install.sh` creates it with a
generated 64-hex password on first run and never touches it again. If it is
lost, the only reset is inside the container:

```bash
docker exec -it grafana-dev1 grafana cli admin reset-admin-password '<new>'
```

## Dashboards are code, not UI state

This is the one rule that matters. The provider in
[`infra/docker/grafana/provisioning/dashboards/dashboards.yml`](../infra/docker/grafana/provisioning/dashboards/dashboards.yml)
sets `allowUiUpdates: false` and `disableDeletion: true`, so:

- an edit made in the browser is **discarded** on the next reload;
- a provisioned dashboard cannot be deleted from the UI.

That is deliberate. The one failure this stack already had was a config living
outside git that a script silently overwrote — see
[`runbook-prometheus.md`](runbook-prometheus.md). To change a dashboard, edit
`infra/docker/grafana/dashboards/*.json` and run the deploy script.

```bash
scripts/deploy-grafana.sh          # validate, deploy, report
scripts/deploy-grafana.sh check    # validate only, change nothing
scripts/deploy-grafana.sh verify   # report only; exit 5 on a problem
```

No sudo needed. Dashboards are mounted read-only and the provider polls them
every 30s, so a JSON edit needs no container restart. A compose or env change is
applied by `compose up -d`, which recreates the container itself.

## Start / stop

```bash
docker compose -f /home/mpegg-adm/source/TermiteTowers/infra/docker/grafana-dev1.yml up -d
docker compose -f /home/mpegg-adm/source/TermiteTowers/infra/docker/cadvisor-dev1.yml up -d
docker logs --tail 100 grafana-dev1
curl -s http://127.0.0.1:3721/api/health
```

First-time install, which also does the root-only steps (data dir ownership,
password file, nginx vhost):

```bash
sudo scripts/grafana-install.sh
sudo scripts/grafana-install.sh --check    # report only
```

## The two ways these pages can lie

Both are real, both have been observed on this host, and both are visible in
panel text so that an empty page is attributed rather than believed.

### 1. cAdvisor down → the Containers page is empty, not calm

Docker 29 **does not export per-container metrics**. Verified 2026-11-15:
`/metrics` on `172.17.0.1:9323` serves 652 lines that are all `engine_daemon_*`,
`builder_*` and `go_*`, with zero `container_*` names. That is also why
`ContainerRestartingLoop` and `ContainerOOMKilled` in
[`rules/containers.yml`](../infra/docker/prometheus/rules/containers.yml) could
never fire before cAdvisor was added — an empty vector does not fire and does not
report no-data.

So per-container metrics come from
[`cadvisor-dev1`](../infra/docker/cadvisor-dev1.yml), scraped at 60s:

```bash
docker compose -f /home/mpegg-adm/source/TermiteTowers/infra/docker/cadvisor-dev1.yml up -d
curl -s 'http://127.0.0.1:3720/api/v1/query?query=count(container_last_seen{job="cadvisor",name!=""})'
```

cAdvisor runs **without** `privileged: true` on this host (cgroup v2, systemd
driver, read-only mounts) — verified, not assumed. Do not add privileged back
without re-testing. Series count is kept down by `--docker_only`,
`--store_container_labels=false` and the collector trims in the compose file;
together they take 4,790 series to about 1,737.

### 2. Backup emitter frozen → the Backups page reports stale numbers as if they were live

`tt_backup_last_success_timestamp_seconds` only moves when
`tt-prometheus-metrics.timer` runs **and succeeds**. A timer that fires and fails
is the dangerous case: the unit looks scheduled, nothing updates, and the page
keeps showing a slowly growing number that looks like real data.

That is the state on dev1 as measured 2026-11-15:

```
tt-prometheus-metrics.service: failed (status=2)
emit-backup-metrics.sh: error: /mnt/ai_storage/prometheus/textfile is not writable by mpegg-adm
```

The directory is `storage-svc:tt-ai-storage 0755`, so the group can read but not
write. The emitter runs as `mpegg-adm`, who is in `tt-ai-storage`, so the fix is
one mode change:

```bash
sudo chmod 2775 /mnt/ai_storage/prometheus/textfile   # setgid keeps new files in the group
sudo systemctl start tt-prometheus-metrics.service    # expect exit 0, then verify below
```

Verify it is genuinely live, not merely scheduled:

```bash
systemctl status tt-prometheus-metrics.service --no-pager | head -5
curl -s --get 'http://127.0.0.1:3720/api/v1/query' \
  --data-urlencode 'query=time() - tt_backup_emit_timestamp_seconds'
# expect a few hundred seconds, not tens of thousands
```

Until then, the Backups page faithfully reports `BackupEmitterStale` and five
`BackupStale` alerts — the alerts are right, and the fix is the directory mode,
not the rules. This is the dashboard doing its job on a defect that predates it.

### A third, quieter one: the 6h warm-up

**Days until full** stays empty for the first 6 hours after a `node-exporter`
restart. That is not a defect — the panel shows
`not enough history yet` rather than inventing a deadline from two samples a
minute apart, mirroring the same guard in `DiskFillingFast` (see
[`runbook-prometheus.md`](runbook-prometheus.md)).

## Reading each dashboard

### Health at a glance

The top row answers *is the health database still being fed?*, and reads left to
right as one chain: **a reading arrived → a dump was written → the dump is off
the host.**

| Panel | Reads | Trouble looks like |
|---|---|---|
| CGM last reading | minutes since the newest Libre reading | over 30 min: ingester or upstream; over 3 h: outage |
| Readings, last 24 h | volume, not recency | a feed that just resumed still looks thin here for a day |
| Health dump age | hours since the newest tthealth dump | 20h/26h, same as the backup row |
| Awaiting upload | files Jottacloud still owes for `tthealth` | anything above 0 for long: written but not off the host |

Below that, `Watched sources` shows only the sources marked continuous — the ones
that can page you — and `Dormant sources, shown never alerted` shows the labs and
phone exports in grey. `Readings per hour, 24 h` is a bar chart on purpose:
`spanNulls: false` means an outage renders as a gap, which is how the 2026-11-14
two-day hole should have looked instead of being invisible.

**Read the two ages together.** If `ingested_at` is recent while `observed_at` is
stale, the ingester is working and LibreView has stopped serving — a completely
different fix from a dead ingester. That is why both are published.

Then the older row: scrape targets up, alerts firing, worst filesystem free,
oldest backup, memory available, failed systemd units. Followed by two tables —
free space per mount and hours since each backup — and a container-restart trend.

`Alerts firing` and `Failed systemd units` use `or vector(0)` so steady state
renders **0** rather than "No data". An empty answer is not a good answer —
provided the series behind it can exist at all. `Failed systemd units` used to
read `node_systemd_unit_state`, which this host cannot produce (AppArmor blocks
the collector's dbus call), so it displayed a confident `0` while four units were
failed. It now reads `tt_units_failed_total` from the health emitter.

### Capacity and disk trends

30-day range, which is exactly the TSDB retention, so the page can never claim
more history than exists. Percent free, days-until-full, growth per day, inodes,
and raw available bytes.

**ZFS is not measured.** `gallery` has `quota=none`, so statvfs reports
`avail == size` and the percentage reads 100% free while `zfs list` shows ~620G
used. The dashboard says so in a text panel. Do not read the 100% as headroom.

### Containers

Source is cAdvisor, never `job="docker"`. CPU and memory per container, restarts
ranked over 24h, OOM kills, container count, plus the one aggregate fact the
engine still reports (`engine_daemon_container_states_containers`).

The `name!=""` filter in every query is load-bearing: cAdvisor emits a hierarchy
of series per container (per-cgroup paths, filesystem, network) and the
empty-name parents double-count every `sum by (name)`.

### Backups

The sawtooth is the point: it climbs until the job runs and drops to zero. A line
that only climbs means that job stopped producing files. Annotated with the
backup alerts, so the alert window is visible on the graph.

The label is `backup_job`, **never** `job` — an exported `job` label collapses
onto node-exporter's own target and every row merges into one.

## Verify it is actually measuring something

`deploy-grafana.sh verify` runs every panel query against Prometheus and prints a
series count for each. That is the difference between "Grafana is up" and "the
page you are looking at has data".

```bash
scripts/deploy-grafana.sh verify
```

Expected shape, as recorded on 2026-11-15:

| Dashboard | Panels with data |
|---|---|
| Health | all 9 |
| Capacity | 4 of 5 (days-until-full waits for 6h uptime) |
| Containers | all 7 |
| Backups | all 5 |

## Troubleshooting

**Every panel says "No data".** Check the datasource first — this is the failure
that a browser test cannot see:

```bash
scripts/deploy-grafana.sh verify     # datasource health is queried from inside the container
```

`http://prometheus:9090` is the compose alias on `monitor-apps-net-dev1`. The
loopback publish on 3720 is **not** what Grafana uses, and `localhost` inside the
container is Grafana itself.

**Dashboards missing after a rebuild.** Every dashboard references the datasource
by the fixed UID `prometheus-dev1`. If the datasource were created in the UI
instead of provisioned, it would get a random UID and all four pages would go
blank with no error anywhere. The convention test pins this.

**Login page loops back to login.** `GF_SERVER_ROOT_URL` must match the vhost
exactly (trailing slash included) and `GF_SECURITY_COOKIE_SECURE=true` requires
HTTPS — logging in over plain HTTP on 3721 will not hold a session.

**Charts load once and stop updating.** Missing websocket upgrade headers in
[`grafana.conf`](../infra/nginx/sites-available/grafana.conf)
(`proxy_http_version 1.1` plus the `Upgrade`/`Connection` pair).

**A dashboard edit did nothing.** Expected: `allowUiUpdates: false`. Edit the
JSON in the repo and run `scripts/deploy-grafana.sh`.

## Alerting is not here

There are no Grafana alert rules and no contact points, by design. Rules stay in
Prometheus and delivery stays on `ttmail` via
[`scripts/tt-prometheus-alerts.sh`](../scripts/tt-prometheus-alerts.sh), which
already has an allowlist, rate caps, loop detection and dedup state. A second
alerting engine would compete with that state rather than extend it.

## Files

```
infra/docker/grafana-dev1.yml                              compose
infra/docker/cadvisor-dev1.yml                             per-container source
infra/docker/env/grafana.env.example                       committed template
infra/docker/grafana/provisioning/datasources/             fixed-uid datasource
infra/docker/grafana/provisioning/dashboards/              provider (no UI edits)
infra/docker/grafana/dashboards/tt-*.json                  the four pages
infra/nginx/sites-available/grafana.conf                   vhost, websocket, gate-ready
scripts/grafana-install.sh                                 root one-time steps
scripts/deploy-grafana.sh                                  validate, deploy, report
tests/monitoring/test_grafana_config.sh                    conventions test
```

`grafana.db` (in `/mnt/ai_storage/grafana`) is **not** backed up. Dashboards and
the datasource are in git, so it holds only users and annotations — losing it
costs a login, not a dashboard.
