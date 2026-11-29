<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: plans/prometheus-useful.md % -->
<!-- %ccm_git_object_id: plans/prometheus-useful.md@237 % -->
<!-- %ccm_git_commit_date: 2026-11-29 12:31:45 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: nov doc update % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
# Plan: Make Prometheus Earn Its Keep

Status: proposed
Scope: dev1, `monitor-apps-net-dev1`
Supersedes the monitoring half of [`infra/docker/PROMETHEUS-TENSORFLOW-SETUP.md`](../infra/docker/PROMETHEUS-TENSORFLOW-SETUP.md)

## Problem statement

Prometheus runs and stores 30 days of data at [`infra/docker/prometheus-dev1.yml:42`](../infra/docker/prometheus-dev1.yml:42),
but has no exporters that work, no alert rules, no Alertmanager, no dashboards, and no consumer.
Its only live series describe itself. It also serves an unauthenticated UI and API to the internet
with `--web.enable-lifecycle` enabled ([`prometheus-dev1.yml:62`](../infra/docker/prometheus-dev1.yml:62)),
and its config exists only on the host, not in the repo.

Goal: turn it into a metrics layer that answers questions Uptime Kuma cannot — capacity trending,
crash-looping containers, and backup freshness — then close the exposure.

## Design decisions

| Decision | Choice | Why |
|---|---|---|
| Alertmanager | **Do not deploy** | Prometheus has no native email sender. The gap is a delivery agent, not a coordinator. You already have [`ttmail`](../ttmail/README.md:107) with an allowlist, rate caps and loop detection — everything Alertmanager would be configured to do, one layer down. |
| Alert evaluation | **Rules stay in Prometheus** | Alert state still lives where it belongs and is visible in the UI and `ALERTS`. Only delivery comes from a timer that reads `ALERTS{alertstate="firing"}`. |
| Container metrics | **Docker daemon metrics**, not cAdvisor | Zero extra container, zero extra RAM, and it repairs the already-present `docker` job at `172.17.0.1:9323`. `changes(container_start_time_seconds[1h])` gives restart counts; `container_oom_events_total` gives OOM kills. cAdvisor deferred until per-container filesystem/network detail is actually wanted. |
| Host metrics | node-exporter, `pid: host`, rootfs mounted read-only | Filesystem and capacity metrics are the entire justification, and they require the host rootfs. |
| Backup freshness | Derived from file mtimes via textfile collector | Measures what is actually on disk rather than trusting exit codes, and needs no change to [`backup-tthealth.sh`](../infra/backups/scripts/backup-tthealth.sh:51). |
| Config location | **Repo becomes source of truth** | Today the authoritative config is a heredoc in a script that also writes the host file — re-running it silently overwrites hand-fixes. |
| Grafana | **Deferred** | Optional presentation, not the value. Port 3721 stays reserved. Added only after the same query is needed repeatedly. |
| Retention | 30d time plus 5 GB size cap | Time-only retention on a shared pool has no upper bound. |

## Target architecture

```mermaid
flowchart TB
    subgraph host["monolith host"]
        NE["node-exporter-dev1<br/>9100 on monitor net<br/>rootfs ro + dbus ro"]
        DOCK["dockerd metrics<br/>172.17.0.1:9323"]
        TXT["textfile dir<br/>mnt/ai_storage/prometheus/textfile"]
        BM["tt-backup units<br/>write real files"]
    end
    subgraph mon["monitor-apps-net-dev1"]
        P["prometheus-dev1<br/>127.0.0.1:3720 to 9090"]
        A["tt-prometheus-alerts timer<br/>5 min"]
    end
    NE --> P
    DOCK --> P
    TXT --> NE
    BM --> TXT
    P -->|ALERTS firing| A
    A -->|ttmail| INBOX["hal mailbox"]
    P --> NG["nginx vhost<br/>auth_basic plus gate-ready"]
```

## Phases

Ordered so the delivery path exists before any rule depends on it.

### Phase 0 — Close the exposure (independent, do first)

Files: [`infra/nginx/sites-available/prometheus.conf`](../infra/nginx/sites-available/prometheus.conf:32), [`infra/docker/prometheus-dev1.yml`](../infra/docker/prometheus-dev1.yml:46)

1. Change the port binding from `"0.0.0.0:3720:9090"` to `"127.0.0.1:3720:9090"` so the LAN cannot bypass nginx.
2. In the vhost, add the house gate-ready pattern — `include /etc/nginx/snippets/tt-gate-location.conf;` in the server block and `include /etc/nginx/snippets/tt-gate.conf;` in `location /` — matching [`nextcloud.conf:174`](../infra/nginx/sites-available/nextcloud.conf:174).
3. Because the gate is inert until Authelia lands, also add immediate protection:
   `auth_basic "prometheus";` and `auth_basic_user_file /etc/nginx/htpasswd-prometheus;`.
   The htpasswd file is created on the host through the per-tier secrets tooling — never committed.
4. Keep `--web.enable-lifecycle` (the deploy path uses `/-/reload`) — it is now reachable from localhost only.
5. Add `--storage.tsdb.retention.size=5GB`.

Acceptance: an unauthenticated request from outside returns 401, and `curl 127.0.0.1:3720/-/healthy` still works.

### Phase 1 — Config as code

New: `infra/docker/prometheus/prometheus.yml`, `infra/docker/prometheus/rules/*.yml`, `infra/docker/prometheus/README.md`

1. Move the scrape config out of [`deploy-prometheus-tensorflow.sh:152`](../scripts/deploy-prometheus-tensorflow.sh:152) into the repo, with the dead `localhost:9100` job replaced:

```yaml
global:
  scrape_interval: 15s
  evaluation_interval: 15s
  external_labels:
    cluster: termitetowers
    environment: dev1

rule_files:
  - /etc/prometheus/rules/*.yml

scrape_configs:
  - job_name: prometheus
    static_configs:
      - targets: ["localhost:9090"]

  - job_name: node
    static_configs:
      - targets: ["node-exporter:9100"]
        labels:
          instance: monolith

  - job_name: docker
    static_configs:
      - targets: ["172.17.0.1:9323"]
```

2. Mount it read-only into the container:
   `- /home/mpegg-adm/source/TermiteTowers/infra/docker/prometheus:/etc/prometheus:ro`
   and keep `/mnt/ai_storage/prometheus/data` as the TSDB path.
3. Add a reviewed allowlist entry in [`tier-path-allowlist.conf`](../infra/docker/tier-path-allowlist.conf:24) for the repo config dir as `must-ro`: it is tier-neutral by design (identical config for every tier) and read-only, which is exactly what the allowlist is for.
4. Replace the config heredoc in `deploy-prometheus-tensorflow.sh` with a pointer to the new deploy script so it cannot clobber repo-managed config. Leave the TensorFlow decommission banner intact.

### Phase 2 — Alert delivery

New: `scripts/tt-prometheus-alerts.sh`, `infra/systemd/tt-prometheus-alerts.service`, `infra/systemd/tt-prometheus-alerts.timer`

1. Script queries `http://127.0.0.1:3720/api/v1/query` for `ALERTS{alertstate="firing"}`.
2. Keep state in `/var/lib/tt-prometheus/alerts.state` keyed by `alertname` plus `instance`:
   notify once on transition to firing, notify once on resolve. No repeat spam, no duplicate on restart.
3. Send through the documented unattended path: `ttmail --env-file /etc/tt-secrets/dev1/env/ttmail.env send "$ALERT_TO"`.
4. Unit takes `EnvironmentFile=/etc/tt-secrets/dev1/env/prometheus-alerts.env` (holds `ALERT_TO`), `StateDirectory=tt-prometheus`, `User=` the mail-capable account used by the other notifiers.
5. Timer every 5 minutes with `OnBootSec`.
6. Prove it end to end with a deliberately firing synthetic rule before adding real ones.

### Phase 3 — node-exporter

New: `infra/docker/node-exporter-dev1.yml`

```yaml
name: node-exporter-dev1
services:
  node-exporter:
    image: quay.io/prometheus/node-exporter:v1.8.2
    container_name: node-exporter-dev1
    restart: unless-stopped
    pid: host
    volumes:
      - /:/host:ro,rslave
      - /run/dbus/system_bus_socket:/run/dbus/system_bus_socket:ro
      - /mnt/ai_storage/prometheus/textfile:/var/lib/node_exporter/textfile:ro
    command:
      - --path.rootfs=/host
      - --collector.textfile.directory=/var/lib/node_exporter/textfile
      - --collector.systemd
      - --collector.filesystem.mount-points-exclude=^/(sys|proc|dev|etc|var/lib/docker/.+)($|/)
    networks:
      - monitor-apps-net-dev1
```

1. No host port: it is reachable only as `node-exporter:9100` on the monitor network.
2. Allowlist additions, both `must-ro` with reasons: the host rootfs and the dbus socket. Nothing else.
3. Textfile directory added to [`tier-path-baseline.txt`](../infra/docker/tier-path-baseline.txt:44) alongside the existing Prometheus paths, or migrated in Phase 7.
4. The systemd collector gives failed-unit visibility, which is how a broken `tt-backup-tthealth.service` surfaces.

### Phase 4 — Docker daemon metrics

Host change: `/etc/docker/daemon.json` gains `"metrics-addr": "172.17.0.1:9323"`.

1. Bound to the `docker0` gateway, not `0.0.0.0` — the endpoint has no authentication and must not reach the LAN.
2. Requires a Docker restart; schedule it, it briefly stops every container on the host.
3. Keep the `172.17.0.1:9323` target rather than `host.docker.internal`, which resolves to the bridge gateway `10.10.64.1` and would not reach a docker0-bound listener.

### Phase 5 — Alert rules

New: `infra/docker/prometheus/rules/`

| Alert | Expression | For |
|---|---|---|
| `HostDown` | `up{job="node"} == 0` | 5m |
| `DiskLow` | `node_filesystem_avail_bytes{...} / node_filesystem_size_bytes{...} < 0.15` | 15m |
| `DiskFillingFast` | `predict_linear(node_filesystem_avail_bytes{...}[6h], 4*86400) < 0` | 15m |
| `MemoryPressure` | `node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes < 0.10` | 15m |
| `ContainerRestartingLoop` | `changes(container_start_time_seconds[1h]) > 3` | 0m |
| `ContainerOOMKilled` | `increase(container_oom_events_total[15m]) > 0` | 0m |
| `SystemdUnitFailed` | `node_systemd_unit_state{state="failed"} == 1` | 10m |
| `BackupStale` | `time() - tt_backup_last_success_timestamp_seconds > 93600` | 0m |
| `TargetDown` | `up == 0` | 15m |

Every rule carries `severity` and `summary`/`description` annotations. `DiskFillingFast` is the one that
resolves the standing concern in [`plans/nextcloud-storage-and-jotta.md:281`](nextcloud-storage-and-jotta.md:281),
which currently asserts that an alert exists.

Confirm the real `mountpoint` label values from `/api/v1/label/mountpoint/values` before finalising the
filesystem selectors — do not assume they are unprefixed.

### Phase 6 — Backup freshness metrics

New: `scripts/emit-backup-metrics.sh`, `infra/systemd/tt-prometheus-metrics.timer`

1. Reads the newest file mtime in each backup directory (`tthealth`, `mealie`, `thunderbird`) and writes
   `tt_backup_last_success_timestamp_seconds{job="..."}` plus `tt_backup_file_count` to the textfile directory.
2. Reads only; needs nothing beyond the `tt-ai-storage` group.
3. Runs every 15 minutes. Measures reality on disk, so a silently skipped timer still alerts.

### Phase 7 — Docs and CI

1. New `wiki/runbook-prometheus.md`, following the shape of [`runbook-dozzle.md`](runbook-dozzle.md:28) —
   this was recommended at [`PROMETHEUS-TENSORFLOW-SETUP.md:150`](../infra/docker/PROMETHEUS-TENSORFLOW-SETUP.md:150) and never written.
2. Update [`wiki/ports.md`](ports.md:121) with node-exporter as internal-only, [`wiki/critical-infrastructure.md`](critical-infrastructure.md:70)
   with the real monitoring roles, and the compose inventory in [`infra/docker/README.md`](../infra/docker/README.md).
3. CI in [`.github/workflows/ci.yml`](../.github/workflows/ci.yml:55): add
   `docker run --rm -v "$PWD/infra/docker/prometheus:/c" --entrypoint promtool prom/prometheus check config /c/prometheus.yml`
   and `check rules /c/rules`.
4. New `tests/prometheus/` asserting: no `localhost:9100` target, `rule_files` present, every alert has
   `severity` and a description annotation, and the deploy script no longer writes config.
5. Re-run `scripts/check-tier-paths.py` — new mounts must be allowlisted, not baselined.

### Phase 8 — Deferred

Grafana on 3721; blackbox_exporter (largely duplicates Uptime Kuma, plus certificate expiry);
postgres_exporter for `tthealth` and PowerDNS; migration of all paths to `/mnt/ai_storage/dev1/prometheus/...`.

## Acceptance criteria

- `up{job="node"} == 1` and `up{job="docker"} == 1`
- `node_filesystem_avail_bytes` returns series for `/mnt/ai_storage`
- `ALERTS{alertstate="firing"}` is empty in steady state
- A deliberately lowered threshold delivers exactly one mail, and one more on resolve
- Unauthenticated external access returns 401
- `promtool check config` and `check rules` pass in CI
- `scripts/check-tier-paths.py` exits 0

## Rollback

Every phase is independently revertible. Phase 0 is a two-line nginx and one-line compose change.
Phases 3 and 4 are additive containers/config. Phase 5 is delete-the-rules. `prometheus.yml` is in git,
so restoring the previous scrape set is a checkout. No step touches the TSDB contents.

## Decisions (settled)

1. **Grafana: deferred.** Port 3721 stays reserved. Added only once the same query
   is being pasted repeatedly; the PromQL in `rules/` answers these questions
   without a dashboard layer.
2. **Host paths: baseline debt left in place.** `/mnt/ai_storage/prometheus/...`
   stays and remains recorded in
   [`tier-path-baseline.txt`](../infra/docker/tier-path-baseline.txt); the new
   textfile path is added there too. Migration would move a live TSDB for no
   functional gain, so it is a separate change.
3. **Alert timer runs as `mpegg-adm`**, the identity the other notifiers use,
   with `StateDirectory=` for its own state. No new account.

## Deployment status, 2026-11-14

Phases 0-7 were in the tree but **not deployed**. `scripts/deploy-prometheus.sh`
was referenced by eight files and did not exist, so `prometheus-install.sh`
stopped at step 8 and the running container kept the heredoc-era config:
`/mnt/ai_storage/prometheus/config` mounted read-write, `job_name: node-exporter`
pointing at `localhost:9100`, and no `rule_files` at all. The result was 0 of 17
rules loaded, one target up (Prometheus itself), and no host or container metric
ever collected. That, not the UI, is why the stack looked useless.

Done and verified on dev1:

| Item | State |
|---|---|
| `scripts/deploy-prometheus.sh` | written; validates, detects mount drift, reloads or recreates, then reports |
| prometheus-dev1 | recreated against the repo config read-only; **17 rules in 6 groups loaded** |
| node-exporter-dev1 | created (the image had never been pulled); `up{job="node"} == 1` |
| textfile dir | created at `/mnt/ai_storage/prometheus/textfile` |
| backup metrics | 5 jobs publishing under `backup_job` |
| alert pipeline | one send on fire, none on repeat, one resolved — proven with a stub mailer |
| `tests/prometheus/test_prometheus_config.sh` | 18/18 |

Two defects found only by running it, fixed here:

1. **Backup label collision.** The emitter wrote `job="<backup>"`, but
   node-exporter's target job is `node` and an exported `job` cannot override it.
   All five jobs collapsed onto `job="node"`, and `BackupStale` would have
   advised `systemctl status tt-backup-node.timer`, which does not exist.
   Renamed to `backup_job`.
2. **`DiskFillingFast` had no warm-up guard.** Two samples a minute apart
   projected a healthy ext4 volume to "0.0 days". It is now gated on
   node-exporter having been up for the whole 6h lookback, so it answers "not
   enough history" instead of inventing a deadline.

Still needs root, so not done:

| Item | Why it matters | Command |
|---|---|---|
| 4 systemd units are `not-found` | nothing is mailed and backup metrics never refresh, so `BackupEmitterStale` fires correctly and forever | `sudo scripts/prometheus-install.sh` |
| `ALERT_TO` recipient | delivery has nowhere to go | create `/etc/tt-secrets/dev1/env/prometheus-alerts.env` |
| `docker` target down | every container rule is blind | `sudo scripts/prometheus-install.sh --restart-docker` |

## Grafana: still deferred, now on evidence

The deferral criterion was "added once the same query is being pasted
repeatedly". Running the three demo queries against live data did not meet it:
each is one line, answers in about a second, and the **Graph** tab already draws
the 30-day trend without a second service. For a one-man shop the deciding cost
is attention, not RAM — a page you do not act on teaches you to ignore the page.

If the criterion is later met, the justification is one page with three panels
and nothing else:

| Panel | Query |
|---|---|
| days until full, per real volume | the `DiskFillingFast` projection |
| hours since each backup landed | `time() - tt_backup_last_success_timestamp_seconds` |
| restarts in 24h, ranked | `topk(10, changes(container_start_time_seconds[24h]))` |

Port 3721 stays reserved. Provision any dashboard from the repo rather than by
hand, or it will drift exactly as this stack's config did.

## Grafana: deferral lifted, 2026-11-15

The criterion above ("added once the same query is needed repeatedly") was
superseded by intent: the stack demonstrably worked and nobody could see it
without typing PromQL. Grafana is now deployed as
[`infra/docker/grafana-dev1.yml`](../infra/docker/grafana-dev1.yml), on port 3721
as reserved, with four dashboards provisioned from
[`infra/docker/grafana/`](../infra/docker/grafana/). See
[`plans/grafana-dashboards.md`](grafana-dashboards.md) and
[`wiki/runbook-grafana.md`](../wiki/runbook-grafana.md).

Two decisions recorded here were overturned by measurement, and the reasoning is
worth keeping because both were plausible when written:

1. **"Container metrics: Docker daemon metrics, not cAdvisor."** Correct for the
   Docker version this was written against, void on Docker 29.1.5: the engine
   exports no `container_*` series at all, so `container_start_time_seconds` and
   `container_oom_events_total` did not exist and `ContainerRestartingLoop` /
   `ContainerOOMKilled` could never fire. cAdvisor was added, and the rules'
   expressions were left untouched because it publishes the same metric names.
2. **"The Graph tab already draws the 30-day trend."** True and beside the
   point: the graph cannot answer "which of 30 containers restarted" or "which
   backup job is stale" without the expression being written first.

The retention note at the top of this file still stands: the dashboard layer
reads the TSDB and writes nothing to it, so the 5 GB cap is unchanged.
