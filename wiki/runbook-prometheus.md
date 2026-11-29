<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: wiki/runbook-prometheus.md % -->
<!-- %ccm_git_object_id: wiki/runbook-prometheus.md@237 % -->
<!-- %ccm_git_commit_date: 2026-11-29 12:31:45 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: nov doc update % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
<!-- %git_commit_history: 2026-11-15 mpegg sunday commits -->
<!-- %git_commit_history: 2026-11-13 mpegg changes 261113 -->
# Runbook: Prometheus & node-exporter (dev1)

Answers questions Uptime Kuma cannot: *how fast is this filling, what keeps
restarting, and is the last backup actually on disk.* Uptime Kuma remains the
authority on "is it up right now".

## Ask it a question (start here)

The UI is a **query console, not a dashboard**. You type PromQL, it answers with
a number or a graph. That is the entire interaction, and it is worth learning
because these questions have no other answer in this stack: Uptime Kuma says *is
it up right now*, and cannot say *how fast* or *how stale*.

Open https://prometheus.termitetowers.ca (auth_basic), paste an expression, press
**Execute**. For a trend, switch to the **Graph** tab — it draws up to 30 days,
which is the same picture a dashboard would show for that query. Nothing else
here needs a second product.

Throughout, `FS` stands for the filesystem filter that drops pseudo-filesystems
and per-container overlay mounts:

```promql
{fstype!~"tmpfs|overlay|squashfs|ramfs|iso9660"}
```

### 1. How much room is left, and when does it run out?

Percent free right now:

```promql
(node_filesystem_avail_bytes{fstype!~"tmpfs|overlay|squashfs|ramfs|iso9660"}
  / node_filesystem_size_bytes{fstype!~"tmpfs|overlay|squashfs|ramfs|iso9660"}) * 100
```

Days until each mount hits zero at the current rate:

```promql
(node_filesystem_avail_bytes{fstype!~"tmpfs|overlay|squashfs|ramfs|iso9660"}
  / (node_filesystem_avail_bytes{fstype!~"tmpfs|overlay|squashfs|ramfs|iso9660"}
     - predict_linear(node_filesystem_avail_bytes{fstype!~"tmpfs|overlay|squashfs|ramfs|iso9660"}[6h], 86400)))
  / 86400
```

`+Inf` means the slope is flat, i.e. not filling. The first number is the one
that changes a decision; the second is the one that gives you warning.

**Trend needs history.** For the first 6 hours after node-exporter starts, the
`[6h]` window holds only a handful of samples and the projection is noise — a
couple of minutes of data once projected a healthy ext4 volume to "0.0 days".
`DiskFillingFast` guards against this with
`time() - process_start_time_seconds{job="node"} > 6 * 3600`, so it answers "not
enough history" instead of inventing a deadline.

**ZFS datasets are not measured by this.** Observed 2026-11-14: `gallery` and
its children have `quota=none`, so statvfs reports `avail == size` and the
percentage is meaningless (`/gallery` reads 100% free while `zfs list` shows
620G used). `DiskLow` and `DiskFillingFast` therefore cover `/` and
`/mnt/ai_storage`, the real ext4 volumes, and are blind to pool growth on
`gallery`. To cover the pool, either set dataset quotas or add ZFS dataset
metrics; do not read the 100% as headroom.

### 2. What has been crash-looping?

```promql
topk(10, changes(container_start_time_seconds[24h]))
```

Every service in this repo is `restart: always`, so a container that dies every
40 seconds produces **zero downtime**. Uptime Kuma stays green and the service is
broken. This ranked list is the only place that failure is visible.

This query needs the `docker` target, which requires `metrics-addr` in
`/etc/docker/daemon.json` — see *Docker engine metrics* below. While that target
is down the answer is empty, not healthy.

### 3. When did each backup last actually land?

```promql
(time() - tt_backup_last_success_timestamp_seconds{backup_job!=""}) / 3600
```

Hours since a file last appeared in each backup directory, keyed by
`backup_job`. This reads file mtimes on disk, not a job's exit code, so a
"successful" run that wrote nothing still reads as stale. `BackupStale` fires at
26 hours.

The label is `backup_job`, not `job`: the emitting target's `job` label is
`node`, and an exported `job` label cannot override it.

### Observed values, 2026-11-14

Recorded on first successful collection, as a sanity reference:

| Question | Result |
|---|---|
| `/` free | 55.7% |
| `/mnt/ai_storage` free | 69.8% (510G of 915G / 1.2T of 1.7T per `df`) |
| `gallery` pool | reported 100% free, actually 620G used — see ZFS note |
| backups | thunderbird 7.2h, ttphoto 7.6h, ttdb 7.9h, tthealth 8.1h, mealie 11.8h |
| container restarts | unavailable — `docker` target down |

## Components

| Piece | What it is | Where |
|---|---|---|
| `prometheus-dev1` | TSDB + rule evaluation | `127.0.0.1:3720` → container `9090` |
| `node-exporter-dev1` | Host metrics | `node-exporter:9100` on `monitor-apps-net-dev1`, no published port |
| `dockerd` metrics | Container metrics | `172.17.0.1:9323` (docker0 only, not LAN) |
| `tt-prometheus-alerts.timer` | Alert delivery via ttmail | every 5 min |
| `tt-prometheus-metrics.timer` | Backup freshness metrics | every 15 min |
| nginx vhost | Human access, authenticated | https://prometheus.termitetowers.ca |

Config is repo-managed: [`infra/docker/prometheus/`](../infra/docker/prometheus/README.md).

## Start / stop

```bash
docker compose -f /home/mpegg-adm/source/TermiteTowers/infra/docker/prometheus-dev1.yml up -d
docker compose -f /home/mpegg-adm/source/TermiteTowers/infra/docker/node-exporter-dev1.yml up -d
docker logs --tail 100 prometheus-dev1
docker logs --tail 100 node-exporter-dev1
```

## Deploy a config change

[`scripts/deploy-prometheus.sh`](../scripts/deploy-prometheus.sh) is the only
supported way to apply a change under `infra/docker/prometheus/`. It validates
with promtool (which walks `rule_files`, so the rules are covered by the same
check), then chooses between reloading and recreating:

- **mount is correct** → `POST /-/reload`, which keeps the TSDB intact
- **mount is wrong** → recreate through compose, because a reload would only
  re-read the wrong file

Then it reports every target, the loaded rule count, and the specific documented
fix for each target that is down.

```bash
scripts/deploy-prometheus.sh          # validate, deploy, report
scripts/deploy-prometheus.sh check    # validate only, change nothing
scripts/deploy-prometheus.sh verify   # report only; exit 5 if a target is down
```

No sudo needed — membership of the `docker` group is enough.

**Why the mount check exists.** On 2026-11-14 the running container was still
mounting `/mnt/ai_storage/prometheus/config` from the heredoc era, read-write,
instead of the repo directory. The config it had loaded declared
`job_name: node-exporter` pointing at `localhost:9100` — which resolves to
Prometheus itself inside the container — and had no `rule_files` at all. So 0 of
the repo's 17 rules were loaded and no host or container metric had ever been
collected: the stack had only ever monitored itself. A reload could not have
fixed that; recreating the container did.

## URL, and why it needs a password

Prometheus has **no authentication of its own**. Its API exposes scrape targets
(which is internal topology), the live config, and the full metric history, so
the vhost is behind `auth_basic`. The container also publishes on loopback only,
so the LAN cannot bypass nginx.

Create the password file once, from the per-tier secrets location — never commit
it:

```bash
# as root; htpasswd comes from apache2-utils
sudo htpasswd -c /etc/nginx/htpasswd-prometheus prometheus
sudo chown root:www-data /etc/nginx/htpasswd-prometheus
sudo chmod 0640 /etc/nginx/htpasswd-prometheus
sudo nginx -t && sudo systemctl reload nginx
```

The vhost is also **gate-ready**: `Location /` includes
`snippets/tt-gate.conf`, inert until Authelia lands (see
[`runbook-authelia.md`](runbook-authelia.md)). Because that gate does nothing
yet, `auth_basic` is the actual protection — do not remove it on the assumption
the gate is covering for it.

Verify from outside the LAN:

```bash
curl -sk -o /dev/null -w '%{http_code}\n' https://prometheus.termitetowers.ca/api/v1/targets
# 401 = correct. 200 = the vhost is open; fix before anything else.
curl -s http://127.0.0.1:3720/-/healthy     # should still work on the host
```

## Alert delivery

`tt-prometheus-alerts.timer` runs
[`scripts/tt-prometheus-alerts.sh`](../scripts/tt-prometheus-alerts.sh), which
reads firing alerts from the API and mails changes through `ttmail`. One mail on
fire, one on resolve, nothing while unchanged. Alertmanager is deliberately not
deployed.

Recipient config lives outside the repo:

```bash
sudo install -m 0640 -o root -g mpegg-adm /dev/null /etc/tt-secrets/dev1/env/prometheus-alerts.env
# contents:
#   ALERT_TO=you@example.com
#   # optional: TTMAIL_BIN=/path/to/ttmail
```

Test without sending anything:

```bash
scripts/tt-prometheus-alerts.sh --dry-run
```

Prove the whole path end to end, including delivery:

```bash
# 1. Add a rule that fires immediately, to infra/docker/prometheus/rules/tmp-test.yml:
#      groups:
#        - name: tmp-test
#          rules:
#            - alert: TTPipelineTest
#              expr: vector(1)
#              for: 0m
#              labels: {severity: warning}
#              annotations:
#                summary: "synthetic test alert"
#                description: "Delete tmp-test.yml"
# 2. scripts/deploy-prometheus.sh
# 3. sudo systemctl start tt-prometheus-alerts.service   # expect exactly one mail
# 4. sudo systemctl start tt-prometheus-alerts.service   # expect no second mail
# 5. rm rules/tmp-test.yml && scripts/deploy-prometheus.sh
# 6. sudo systemctl start tt-prometheus-alerts.service   # expect one resolved mail
```

If step 4 mails again, dedup state is not persisting: check
`/var/lib/tt-prometheus/alerts.state`.

## Backup freshness

[`scripts/emit-backup-metrics.sh`](../scripts/emit-backup-metrics.sh) reads the
newest file mtime in each backup directory and writes `tt_backup.prom` into
`/mnt/ai_storage/prometheus/textfile`, which node-exporter republishes. It
measures what is on disk, not what a job claimed.

```bash
sudo -u mpegg-adm scripts/emit-backup-metrics.sh
cat /mnt/ai_storage/prometheus/textfile/tt_backup.prom
```

Install the timers:

```bash
sudo install -m 0644 infra/systemd/tt-prometheus-alerts.{service,timer} /etc/systemd/system/
sudo install -m 0644 infra/systemd/tt-prometheus-metrics.{service,timer} /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now tt-prometheus-alerts.timer tt-prometheus-metrics.timer
systemctl list-timers 'tt-prometheus-*'
```

## Health ingest freshness

Answers a different question from backup freshness: *is `tthealth_dev1` still being
fed?* A fresh dump of a dead database reads as perfectly healthy on every
mtime-based metric, which is what
[`plans/health-ingest-freshness.md`](../plans/health-ingest-freshness.md) was
written for after a two-day gap went unnoticed on 2026-11-14.

[`scripts/emit-health-metrics.sh`](../scripts/emit-health-metrics.sh) runs as a
**user** unit every 5 minutes, and publishes:

| Series | Meaning |
|---|---|
| `tt_health_last_observed_timestamp_seconds{source,kind}` | newest reading the source produced |
| `tt_health_last_ingested_timestamp_seconds{source,kind}` | newest row written to the database |
| `tt_health_readings_total{source}` | row count, monotonic, for `increase()` |
| `tt_health_source_continuous{source}` | `1` = expected live and alertable |
| `tt_health_source_budget_seconds{source}` | declared max acceptable age |
| `tt_unit_active{unit,scope}` / `tt_unit_failed{unit,scope}` / `tt_units_failed_total{scope}` | unit state, from the host |
| `tt_jotta_root_files{root}` / `tt_jotta_root_uploading_files{root}` | what Jottacloud holds, and what it still owes |
| `tt_health_emit_error{stage}` / `tt_health_emit_timestamp_seconds` | emitter health |

```bash
systemctl --user status tt-prometheus-metrics-health.timer
systemctl --user start tt-prometheus-metrics-health.service
cat /mnt/ai_storage/prometheus/textfile/tt_health.prom
```

**Changing a threshold.** The per-source policy is the `POLICY` array inside the
emitter (`slug:budget_seconds:continuous`). Change it there, rerun the service,
and `HealthIngestStale` follows within one evaluation because the rule compares
against `tt_health_source_budget_seconds` rather than a literal:

```bash
# libre: a 30 minute budget, expected to be live
POLICY=( "libre:1800:1" )
```

`HealthIngestStalled` is the only literal (10800 s / 3 h) because "this is no
longer a gap, this is an outage" is a judgement, not a per-source policy.

**Prove the rules still fire** without touching the live config:

```bash
docker run --rm \
  -v "$PWD/infra/docker/prometheus:/cfg:ro" \
  -v "$PWD/tests/monitoring:/tests:ro" \
  --entrypoint promtool prom/prometheus:latest \
  test rules /tests/health_rules_test.yml
```

That is the same invocation CI uses, so a threshold change that breaks the rule
fails the build rather than the page.

**Why unit state comes from the host, not node-exporter.** `--collector.systemd`
is enabled and the dbus socket is mounted, but AppArmor denies the dbus `Hello`
message from inside the container, so `node_systemd_unit_state` has never
existed here. Until 2026-11-18 the `SystemdUnitFailed` rule read that family and
therefore could never fire, while the dashboard showed a green `0` from
`or vector(0)`. Both now read `tt_unit_failed`, which the host can produce
without privilege — including **user** units like `jottad.service`.

Fixing the collector properly would need an AppArmor policy change for the
node-exporter container; the textfile emitter avoids that fight and covers more.

## Notifications at a glance

| Alert | Means | First check |
|---|---|---|
| `DiskFillingFast` | filesystem reaches zero within 4 days at current rate | what is growing: `du -xh --max-depth=1 /mnt/ai_storage` |
| `DiskLow` | under 15% free | as above, sooner |
| `InodeLow` | out of inodes, not bytes | `df -i` |
| `MemoryPressure` | under 10% available 15m | leaking container; check OOM alerts |
| `ContainerRestartingLoop` | >3 restarts in 1h | `docker logs --tail 100 <name>`, `docker inspect` exit code |
| `ContainerOOMKilled` | kernel killed a process for memory | raise limit deliberately or fix the leak |
| `SystemdUnitFailed` | a unit is failed (system **or** user scope) | `systemctl status <unit>`; `tt-prometheus-alerts.service` failed means mail delivery itself is dead |
| `HealthIngestStale` | no CGM reading for longer than its 30 min budget | `systemctl status jah-librelink.service`; then compare observed vs ingested age |
| `HealthIngestStalled` | no CGM reading for over 3 h | as above, then the sensor and the LibreView session |
| `HealthIngesterUnitDown` | `jah-librelink.service` is not active | `journalctl -u jah-librelink.service -n 50` |
| `JottaDaemonDown` | `jottad.service` (user unit) is not running | `systemctl --user status jottad.service` |
| `HealthUploadLagging` | a tthealth dump was written but is still owed to Jottacloud | `jotta-cli status`, `jotta-cli list uploads` |
| `HealthMetricsMissing` | health emitter gone; every ingest alert is blind | `systemctl --user status tt-prometheus-metrics-health.timer` |
| `HealthEmitterStale` | emitter has not run for 20 min; its numbers are frozen | as above, then read `tt_health.prom` by hand |
| `HealthMetricStageFailed` | one emitter stage (psql, jotta, systemd) is failing | `scripts/emit-health-metrics.sh` and read stderr |
| `BackupStale` | no new backup file in 26h | `systemctl status tt-backup-<job>.timer` |
| `BackupMetricsMissing` | emitter gone; backup alerts are blind | `tt-prometheus-metrics.timer` |
| `TargetDown` | Prometheus cannot scrape | node down ⇒ all disk alerts blind |
| `ContainerDown` | engine metrics unreachable | `enable-docker-metrics.sh --check` |

## Troubleshooting

**Targets down.** `scripts/deploy-prometheus.sh verify` lists each job. `node`
down means node-exporter is not running or not on the network. `docker` down
means `metrics-addr` is absent from `/etc/docker/daemon.json`:

```bash
scripts/system/enable-docker-metrics.sh --check
```

**Mountpoint labels look wrong.** Confirm what node-exporter actually reports
before trusting a filesystem rule:

```bash
curl -s http://127.0.0.1:3720/api/v1/label/mountpoint/values
```

If paths appear as `/host/mnt/ai_storage`, the rootfs prefix is not being
stripped: rules in `rules/host.yml` match the unprefixed form. Confirmed
2026-11-14: `--path.rootfs=/host` is stripping correctly, and the reported
values are unprefixed (`/`, `/mnt/ai_storage`, `/gallery`, `/gallery/immich`).

**Alerts never mail.** In order: is the rule firing
(`/api/v1/alerts` through the vhost, or `curl 127.0.0.1:3720/api/v1/alerts`), is
the timer active, does `--dry-run` list it, does `ttmail` resolve (see
`TTMAIL_BIN`), and is `ALERT_TO` set in the EnvironmentFile.

**Reload returns 403.** `--web.enable-lifecycle` is missing from the compose
command.

**Config edit does nothing.** Run `scripts/deploy-prometheus.sh`: it compares the
container's mount against the repo directory and recreates the container when
they differ. To inspect the mount yourself, look at the container, not the host
copy:

```bash
docker inspect prometheus-dev1 --format '{{range .Mounts}}{{.Source}} -> {{.Destination}} ({{.RW}}){{"\n"}}{{end}}'
```

Expected: `.../infra/docker/prometheus -> /etc/prometheus (RW=false)`. A source
under `/mnt/ai_storage/prometheus/config` with `RW=true` is the pre-2026-11
state, which means the container has never loaded the repo config.
