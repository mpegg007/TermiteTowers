<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: plans/grafana-dashboards.md % -->
<!-- %ccm_git_object_id: plans/grafana-dashboards.md@237 % -->
<!-- %ccm_git_commit_date: 2026-11-29 12:31:45 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: nov doc update % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
# Plan: Grafana dashboards for the Prometheus stats

Status: **implemented and verified on dev1, 2026-11-15** (root steps outstanding — see Deployment status)
Scope: dev1, `monitor-apps-net-dev1`, port 3721
Lifts the deferral recorded at [`plans/prometheus-useful.md:282`](../plans/prometheus-useful.md:282)

## Deployment status, 2026-11-15

Built, deployed and verified end to end. What that means concretely:

| Item | State |
|---|---|
| `infra/docker/cadvisor-dev1.yml` | running; 31 named containers; verified **unprivileged** on cgroup v2 |
| `infra/docker/grafana-dev1.yml` | running, healthy, `13.3.1` pinned |
| Datasource | health check returns OK **from inside the container** |
| Four dashboards | provisioned into the `Towers` folder, no manual import |
| Panel queries | 24 of 25 return data; the 25th is the days-until-full warm-up guard behaving correctly |
| `ContainerRestartingLoop`, `ContainerOOMKilled` | now able to fire for the first time — they were silently dead before cAdvisor |
| `tests/monitoring/test_grafana_config.sh` | 33/33, wired into CI |
| `scripts/check-tier-paths.py` | exits 0; cAdvisor host mounts added to the allowlist as `must-ro` |

**A defect the Backups dashboard found within minutes.** The four
`tt-prometheus-*` units *are* installed and `tt-prometheus-metrics.timer` fires
every 15 minutes, but the service **fails every time**:

```
error: /mnt/ai_storage/prometheus/textfile is not writable by mpegg-adm
```

`/mnt/ai_storage/prometheus/textfile` is `storage-svc:tt-ai-storage 0755`, so
group members can read but not write. Consequence: the emitter heartbeat is 29
hours stale, every backup reads 36-41 hours, and six alerts are correctly firing
(`BackupEmitterStale` plus five `BackupStale`). The rules are right; the
directory mode is wrong. This predates this work — the earlier "5 jobs
publishing" verification was a manual run, never a timer-driven one.

Still needs root, so not done by the agent:

| Item | Why it matters | Command |
|---|---|---|
| emitter cannot write its textfile | Backups page is frozen and 6 alerts stay firing; the one-line fix | `sudo chmod 2775 /mnt/ai_storage/prometheus/textfile` |
| data dir ownership | currently group-writable rather than owned `2001:1006` | `sudo scripts/grafana-install.sh` |
| nginx vhost not enabled | `https://grafana.termitetowers.ca` does not resolve yet | `sudo scripts/grafana-install.sh` |
| `grafana` DNS CNAME | the vhost has nothing to answer for | add CNAME to `imono.termitetowers.ca` |

## Problem statement

Prometheus collects real data — node-exporter is up, 17 alert rules are loaded in
6 groups, backup freshness is published under `backup_job`, and `ALERTS` carries
liveness — but the only consumer is a query console. Every question requires
typing PromQL. There is no page to look at, and the stack's value is invisible
to anyone who is not already holding the expressions.

[`plans/prometheus-useful.md:282`](../plans/prometheus-useful.md:282) deferred
Grafana on a criterion — *added once the same query is needed repeatedly* — and
pre-wrote the shape of the return: **one page, three panels, provisioned from the
repo rather than by hand**. That criterion is now met by intent rather than by
repetition, so the deferral ends. The constraint that replaces it: the dashboard
layer must not become a second source of truth that drifts, and it must not
become a page that lies.

Two things make a page *lie* here, and both are already present on dev1:

1. `docker` target down → every container panel renders empty, which reads as
   "nothing is wrong" instead of "this is blind".
2. `tt-prometheus-metrics.timer` not installed → `tt_backup_last_success_timestamp_seconds`
   is frozen at the 2026-11-14 manual emission, so "hours since backup" grows
   forever and is not measuring anything.

Both are root steps that were listed as outstanding in
[`plans/prometheus-useful.md:274`](../plans/prometheus-useful.md:274). They are
**prerequisites**, not part of this work, and the dashboards must say so rather
than render a confident empty panel.

## Design decisions

| Decision | Choice | Why |
|---|---|---|
| Deployment model | **Repo-provisioned**, `allowUiUpdates: false`, `disableDeletion: true` | The one failure this stack already had was a config living outside git that got clobbered. A dashboard edited in the UI would reintroduce it, silently. |
| Datasource | Provisioned with a **fixed UID** (`prometheus-dev1`) | Dashboard JSON referencing a UID is stable across rebuilds. Referencing `Prometheus` by name is not. |
| Scrape URL | `http://prometheus:9090` on `monitor-apps-net-dev1` | Compose service alias, cross-project. The loopback publish on 3720 stays untouched — Grafana never needs the host port. |
| Listener | `127.0.0.1:3721` → `3000`, nginx is the only client | Same hardening as `prometheus-dev1.yml:50`. The LAN cannot bypass the vhost. |
| Auth | **Grafana's own login**; no `auth_basic` | Unlike Prometheus, Grafana authenticates natively. A second basic-auth prompt breaks the login POST, datasource health checks and any future Authelia handoff. Anonymous access and sign-up are both disabled explicitly. |
| Subdomain | `grafana.termitetowers.ca`, gate-ready includes | Existing `termitetowers.ca-0001` certificate already covers it — no new cert. |
| Alerting in Grafana | **None configured** | No contact points, no Grafana alert rules. Rules stay in Prometheus and delivery stays on `ttmail` via `tt-prometheus-alerts.sh`. A second alerting engine would compete with the existing dedup state. |
| Dashboard count | **4**, each answering one question | Health at a glance (the page that replaces the console), Capacity and disk trends, Containers, Backups |
| Container metrics source | **cAdvisor**, not Docker engine metrics | Docker 29.1.5 publishes zero `container_*` series — verified 2026-11-15, see Phase 3. cAdvisor is now the only source of per-container CPU, memory, restarts and OOM, and it restores two dead alert rules without editing their expressions. |
| Container user | `2001:1006`, host dir mounted at `/var/lib/grafana` | Matches every other app here. Mounting the data dir at the default `GF_PATHS_DATA` puts `plugins/` and `grafana.db` in one writable place, so no image-ownership override is needed. |
| Dashboards path | `/etc/grafana/dashboards`, **not** `/var/lib/grafana/dashboards` | Avoids a bind mount nested inside the data mount. One less thing to explain when it misbehaves. |
| Query source | Panels that duplicate a rule **copy the rule's expression verbatim** | If the dashboard and `rules/*.yml` disagree, one of the two is wrong and nobody notices. |
| `grafana.db` | Not backed up | Dashboards are in git. The DB holds users and annotations only. Recorded, not fixed. |
| Retention/state | No Prometheus changes at all | Grafana reads; it writes nothing to the TSDB. |

## Target architecture

```mermaid
flowchart LR
    subgraph host[monolith host]
        NG[nginx vhost<br/>grafana.termitetowers.ca<br/>on loopback port 3721]
        ENVF[grafana dot env file<br/>admin password, gitignored]
        DATA[mnt ai_storage grafana<br/>owned by 2001 and 1006]
    end
    subgraph mon[monitor apps net dev1]
        G[grafana-dev1<br/>provisioning ro + dashboards ro]
        P[prometheus-dev1]
        NE[node-exporter-dev1]
    end
    NG --> G
    ENVF --> G
    DATA --> G
    G -->|queries prometheus on 9090| P
    P -->|scrapes host metrics| NE
```

## Dashboards

Every panel below is built only from series that exist on dev1 today, or is
explicitly marked blind. Metric names for the container dashboard are **verified
before authoring**, not assumed — see Phase 3.

### 1. Health at a glance — `tt-health`

The page that replaces the console. One screen, default range now-6h, refresh 30s,
shared crosshair, `$instance` variable.

| Panel | Query | Notes |
|---|---|---|
| Targets up | `sum(up)` | Thresholds red below target count |
| Firing alerts | `sum(ALERTS{alertstate="firing"}) or vector(0)` | Zero must render 0, not No data |
| Disk per mount | ratio of `node_filesystem_avail_bytes` to `size_bytes`, `fstype!~"tmpfs\|overlay\|squashfs\|ramfs\|iso9660"` | Table: mountpoint, % free, days until full |
| Backups | `(time() - tt_backup_last_success_timestamp_seconds{backup_job!=""}) / 3600` | Table, amber 20h, red 26h |
| Restarts 24h | `topk(10, changes(container_start_time_seconds[24h]))` | Blind until `docker` target is up |
| Memory available | `node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes * 100` | |
| Failed units | `sum(node_systemd_unit_state{state="failed"})` | |
| Firing annotation | `ALERTS{alertstate="firing"}` | Shows alert windows on every time series |

### 2. Capacity and disk trends — `tt-capacity`

Range now-30d, which is exactly the TSDB retention, so the panel can never claim
more history than exists.

| Panel | Query |
|---|---|
| Free percent per mount | `100 * avail / size` over 30d |
| Days until full | the `DiskFillingFast` projection, copied verbatim, including its `process_start_time_seconds` warm-up guard |
| Inodes free percent | `node_filesystem_files_free / node_filesystem_files` |
| Growth per mount | `deriv` of used bytes, to show which volume is the one moving |

The ZFS caveat from [`wiki/runbook-prometheus.md:64`](../wiki/runbook-prometheus.md:64)
gets a text panel on this dashboard: `gallery` reports `avail == size` because
`quota=none`, so its 100% free is not headroom.

### 3. Containers — `tt-containers`

Range now-24h. Source is **cAdvisor** (`job="cadvisor"`), never `job="docker"` —
see the Phase 3 finding. A text panel sits at the top naming the prerequisite, so
an empty graph is attributed rather than believed.

| Panel | Query |
|---|---|
| CPU per container | `sum by (name) (rate(container_cpu_usage_seconds_total{job="cadvisor",name!=""}[5m]))` |
| Memory per container | `sum by (name) (container_memory_working_set_bytes{job="cadvisor",name!=""})` |
| Restarts ranked | `topk(15, changes(container_start_time_seconds{job="cadvisor",name!=""}[24h]))` |
| OOM kills | `increase(container_oom_events_total{job="cadvisor"}[24h])` |
| Containers seen | `count(container_last_seen{job="cadvisor",name!=""})` |
| Engine state counts | `engine_daemon_container_states_containers{job="docker"}` — running, stopped and paused, the only per-container fact the engine still reports |

`name!=""` is deliberate: cAdvisor emits a hierarchy of series per container
(per-cgroup paths, filesystem, network) and the empty-name parents double-count
every `sum by (name)`. Filtering them out is the difference between a correct
number and one that is 30 percent too high.

### 4. Backups — `tt-backups`

Range now-30d. The sawtooth is the point: a flat line means the emitter or the
timer died, a rising line means jobs stopped landing.

| Panel | Query |
|---|---|
| Hours since last file | `(time() - tt_backup_last_success_timestamp_seconds{backup_job!=""}) / 3600` |
| Trend per job | same series over 30d, one line per `backup_job` |
| Files per job | `tt_backup_file_count` |
| Emitter heartbeat | the `BackupMetricsMissing` expression, copied from `rules/backup.yml` |

Label is `backup_job`, never `job` — an exported `job` collapses onto node-exporter's
own target, which is the defect recorded at
[`plans/prometheus-useful.md:264`](../plans/prometheus-useful.md:264).

## Files

### New

| File | Purpose |
|---|---|
| [`infra/docker/grafana-dev1.yml`](../infra/docker/grafana-dev1.yml) | Compose: pinned image, loopback 3721, ro provisioning and dashboards, host data dir, healthcheck, log caps |
| `infra/docker/env/grafana.env.example` | Committed template for `GF_SECURITY_ADMIN_PASSWORD` |
| `infra/docker/grafana/README.md` | What is source of truth, how to change a dashboard |
| `infra/docker/grafana/provisioning/datasources/prometheus.yml` | Datasource with fixed UID `prometheus-dev1`, `timeInterval: 15s` |
| `infra/docker/grafana/provisioning/dashboards/dashboards.yml` | Provider: path `/etc/grafana/dashboards`, `allowUiUpdates: false`, `disableDeletion: true` |
| `infra/docker/grafana/dashboards/tt-health.json` | Dashboard 1 |
| `infra/docker/grafana/dashboards/tt-capacity.json` | Dashboard 2 |
| `infra/docker/grafana/dashboards/tt-containers.json` | Dashboard 3 |
| `infra/docker/grafana/dashboards/tt-backups.json` | Dashboard 4 |
| [`infra/nginx/sites-available/grafana.conf`](../infra/nginx/sites-available/grafana.conf) | Vhost: SSL, websocket upgrade, gate-ready includes, proxy to 127.0.0.1:3721 |
| [`scripts/grafana-install.sh`](../scripts/grafana-install.sh) | Root, idempotent one-time steps: data dir `2001:1006`, env file with a generated password, nginx symlink, then hand off to deploy |
| [`scripts/deploy-grafana.sh`](../scripts/deploy-grafana.sh) | Sudo-free: validate, deploy or reload, verify |
| [`tests/monitoring/test_grafana_config.sh`](../tests/monitoring/test_grafana_config.sh) | Conventions test |
| [`wiki/runbook-grafana.md`](../wiki/runbook-grafana.md) | Runbook in the shape of [`runbook-prometheus.md`](../wiki/runbook-prometheus.md) |

### Modified

| File | Change |
|---|---|
| [`wiki/ports.md`](../wiki/ports.md:127) | Grafana row: 3721, container 3000, status loopback plus own login |
| [`infra/docker/README.md`](../infra/docker/README.md) | Compose inventory entry |
| [`infra/docker/tier-path-baseline.txt`](../infra/docker/tier-path-baseline.txt) | Generated: `/mnt/ai_storage/grafana` and `./env/grafana.env` |
| [`infra/nginx/www/chat/index.html`](../infra/nginx/www/chat/index.html) | Chat tile |
| [`.github/workflows/ci.yml`](../.github/workflows/ci.yml) | Run the new test |
| [`plans/prometheus-useful.md`](../plans/prometheus-useful.md:282) | Record that the deferral was lifted and why, so the two pages cannot disagree |
| [`wiki/critical-infrastructure.md`](../wiki/critical-infrastructure.md) | Monitoring roles |

## Phases

### Phase 0 — Prerequisites (root, user-run, not agent-run)

Can be done before or after the dashboards exist, but must be done before the
dashboards are trusted.

1. `sudo scripts/prometheus-install.sh` — installs the 4 `tt-prometheus-*` units.
   **Without this the Backups dashboard is a frozen lie.**
2. `sudo scripts/prometheus-install.sh --restart-docker` — bounces every container
   once, enables `metrics-addr`. **Without this the Containers dashboard is empty.**
3. Create `/etc/tt-secrets/dev1/env/prometheus-alerts.env` with `ALERT_TO`.

Acceptance: `scripts/deploy-prometheus.sh verify` exits 0 with both `node` and
`docker` up, and `tt_backup_last_success_timestamp_seconds` advances on its own.

### Phase 1 — Compose and provisioning skeleton

1. `infra/docker/grafana-dev1.yml`: pinned image (verify current stable minor at
   implementation time, do not use `:latest`), `container_name: grafana-dev1`,
   `restart: always`, `ports: "127.0.0.1:3721:3000"`, `user: "2001:1006"`,
   log caps matching the other files, external network `monitor-apps-net-dev1`.
2. Volumes: `/mnt/ai_storage/grafana:/var/lib/grafana`,
   `infra/docker/grafana/provisioning:/etc/grafana/provisioning:ro`,
   `infra/docker/grafana/dashboards:/etc/grafana/dashboards:ro`.
3. Environment, all explicitly set rather than left to defaults:
   `GF_SERVER_ROOT_URL`, `GF_SERVER_DOMAIN`, `GF_SECURITY_COOKIE_SECURE=true`,
   `GF_AUTH_ANONYMOUS_ENABLED=false`, `GF_USERS_ALLOW_SIGN_UP=false`,
   `GF_ANALYTICS_REPORTING_ENABLED=false`, `GF_ANALYTICS_CHECK_FOR_UPDATES=false`,
   `GF_SECURITY_DISABLE_GRAVATAR=true`, `GF_NEWS_NEWS_FEED_ENABLED=false`.
4. `env_file: ./env/grafana.env`, with `GF_SECURITY_ADMIN_PASSWORD` inside. The
   live file is gitignored by [` .gitignore:63`](../.gitignore:63); only the
   `.example` is committed.
5. Healthcheck against `/api/health`, using whichever of `curl` or `wget` the
   pinned image actually ships — verify, do not assume.

Acceptance: `docker compose config` is valid and the container reports healthy
with an empty dashboards directory.

### Phase 2 — Datasource and provider

1. Datasource: `uid: prometheus-dev1`, `url: http://prometheus:9090`,
   `isDefault: true`, `editable: false`, `jsonData.timeInterval: 15s` to match
   `scrape_interval`.
2. Provider: `path: /etc/grafana/dashboards`, `foldersFromFilesStructure: false`,
   single folder `Towers`, `allowUiUpdates: false`, `disableDeletion: true`.

Acceptance: the Grafana datasource health endpoint reports Prometheus reachable
from **inside** the container — this is the check that catches a network
misconfiguration, which a browser test cannot.

### Phase 3 — Discover the container metrics before writing panels — DONE 2026-11-15

Run against the live stack:

```bash
curl -s http://172.17.0.1:9323/metrics | grep -cE '^container_'
# 0
```

**Finding: Docker 29.1.5 publishes no per-container metrics at all.** The
`docker` target is up and healthy, `/metrics` serves 652 lines, and every series
is `engine_daemon_*`, `builder_*`, `go_*` or `process_*`. All that remains for
containers is an aggregate:

```
engine_daemon_container_states_containers{state="running"} 30
engine_daemon_container_states_containers{state="stopped"} 6
engine_daemon_container_states_containers{state="paused"}  0
```

No per-container identity, no CPU, no memory, no restart counter.

Consequences, both already present before this work:

1. `container_start_time_seconds` and `container_oom_events_total` **do not
   exist**, so [`ContainerRestartingLoop`](../infra/docker/prometheus/rules/containers.yml:43)
   and [`ContainerOOMKilled`](../infra/docker/prometheus/rules/containers.yml:60)
   can never fire. An empty vector does not fire and does not report no-data;
   it is silent. `ContainerDown` on `up{job="docker"}` still works, so the
   *engine* being unreachable is still covered — the *containers inside it*
   are not.
2. The rationale at [`plans/prometheus-useful.md:24`](../plans/prometheus-useful.md:24)
   — Docker daemon metrics instead of cAdvisor, for zero extra container — was
   correct for the Docker version it was written against and is now void.
   Modern Docker removed libcontainerd's per-container metrics from the engine.

**Decision (approved 2026-11-15): add cAdvisor.** It is the only source of
per-container CPU, memory, restart count and OOM events on this host, and it
publishes the *same metric names the existing rules already reference*, so
`ContainerRestartingLoop` and `ContainerOOMKilled` start working with their
expressions untouched. The fix is a new scrape source, not a rule rewrite.

Phase 3 therefore adds work that was not in the original plan:

| Item | Change |
|---|---|
| `infra/docker/cadvisor-dev1.yml` | New container, `monitor-apps-net-dev1`, no published port, read-only host mounts |
| `infra/docker/prometheus/prometheus.yml` | New `cadvisor` job targeting `cadvisor:8080` |
| `infra/docker/tier-path-allowlist.conf` | `must-ro` entries for the cAdvisor host mounts, with reasons |
| `rules/containers.yml` | Expressions unchanged; comments now name cAdvisor as the source instead of "Docker engine metrics" |

The container panels use `job="cadvisor"`, never `job="docker"`.

### Phase 4 — Author the four dashboards

1. JSON per dashboard, `uid` fixed (`tt-health`, `tt-capacity`, `tt-containers`,
   `tt-backups`), `schemaVersion` from a dashboard exported from the pinned
   Grafana version so the schema matches the server.
2. Every datasource reference is `{"type":"prometheus","uid":"prometheus-dev1"}`.
3. Every `stat` panel uses explicit thresholds; every panel that can be legitimately
   zero uses `or vector(0)` so it renders 0 rather than No data.
4. Cross-dashboard links between the four, so the health page is a hub.
5. Any panel duplicating a rule copies that rule's expression verbatim from
   `infra/docker/prometheus/rules/`.

Acceptance: all four appear under the `Towers` folder with data in every panel
that is not explicitly marked blind.

### Phase 5 — Data dir, env file and nginx

1. `scripts/grafana-install.sh`: `install -d -o 2001 -g 1006 -m 0755
   /mnt/ai_storage/grafana`; create `infra/docker/env/grafana.env` if absent with
   a password from [`scripts/gen-secret-hex.sh`](../scripts/gen-secret-hex.sh),
   `chmod 0640`; symlink the vhost; `nginx -t` and reload; then call the deploy
   script. Idempotent, `--check` mode like
   [`scripts/prometheus-install.sh:52`](../scripts/prometheus-install.sh:52).
2. `infra/nginx/sites-available/grafana.conf`: modelled on
   [`prometheus.conf`](../infra/nginx/sites-available/prometheus.conf), keeping
   `tt-gate-location.conf` and `tt-gate.conf` includes, **dropping** `auth_basic`,
   and adding `proxy_set_header Upgrade $http_upgrade` plus
   `Connection $connection_upgrade` so live features work.
3. DNS: CNAME `grafana` → `imono.termitetowers.ca`.

Acceptance: `https://grafana.termitetowers.ca` serves the login page, an
unauthenticated `/api/dashboards` returns 401, and direct `:3721` is unreachable
from the LAN.

### Phase 6 — Deploy and verify tooling

`scripts/deploy-grafana.sh`, modelled on
[`deploy-prometheus.sh`](../scripts/deploy-prometheus.sh) including its exit codes:

| Mode | Does |
|---|---|
| `check` | Parse provisioning YAML and every dashboard JSON; assert each dashboard's datasource UID matches the provisioned one; assert no plaintext password in the repo |
| `deploy` | `compose up -d`, wait for `/api/health`, then report |
| `verify` | Report-only: health, datasource health, provisioned dashboard count and folder |

Report must state, per dashboard, whether it has data — and print the
`--restart-docker` hint when the `docker` job is down, so the empty Containers
page is attributed to the missing prerequisite rather than to Grafana.

### Phase 7 — Test and CI

`tests/monitoring/test_grafana_config.sh`, in the style of
[`test_prometheus_config.sh`](../tests/prometheus/test_prometheus_config.sh):

| Assertion | Catches |
|---|---|
| Every dashboard JSON parses | hand-edit syntax error |
| Each dashboard `uid` is unique and matches its filename | provisioning collision |
| Every `datasource.uid` equals the provisioned UID | the classic broken-after-rebuild dashboard |
| Every metric name used in any panel query appears in a known-metric allowlist derived from `rules/*.yml` and `prometheus.yml` | typos, and panels silently targeting series nothing emits |
| `allowUiUpdates` is false and `disableDeletion` is true | the drift regression |
| `prometheus-dev1` appears as the datasource URL host, never `localhost` | the container-resolves-to-itself defect, once more |
| No `password` value committed under `infra/docker/grafana` or `env/*.env` other than in `.example` | secret leak |
| Grafana port is published to `127.0.0.1` only | exposure regression |
| Provisioning and dashboards mounts are `:ro` | repo mutated by the container |

Then in [`.github/workflows/ci.yml`](../.github/workflows/ci.yml) run
`bash tests/monitoring/test_grafana_config.sh`, and re-run
`scripts/check-tier-paths.py --baseline-write` and review the two new lines.

### Phase 8 — Documentation

1. `wiki/runbook-grafana.md`: URL and why it needs its own login, start/stop,
   deploy a change, add or edit a dashboard **in the repo** with the UI-edit
   warning, dashboard-by-dashboard panel meaning, the two blind-panel
   prerequisites, and troubleshooting.
2. `wiki/ports.md:127` row and the reserved-port note at line 266.
3. `infra/docker/README.md` inventory, `wiki/critical-infrastructure.md` roles.
4. `plans/prometheus-useful.md`: record the lift, so the deferred-Grafana section
   does not keep asserting the opposite.
5. Chat tile plus `scripts/deploy-www.sh`.

## Acceptance criteria

- `up{job="node"} == 1` and `up{job="docker"} == 1`
- All four dashboards load from the `Towers` folder with no manual import
- The datasource health endpoint reports OK from inside the container
- Containers dashboard either has data or shows its explanatory panel, never a
  bare empty graph
- Backups timeseries advances without a manual emitter run
- `bash tests/monitoring/test_grafana_config.sh` exits 0, and CI gates on it
- `scripts/check-tier-paths.py` exits 0 with the two new baseline lines reviewed
- `https://grafana.termitetowers.ca` requires login; `127.0.0.1:3721` is the only
  published listener
- Nothing under `infra/docker/grafana/` can be changed from the UI

## Rollback

`docker compose -f infra/docker/grafana-dev1.yml down`, then remove the nginx
symlink and reload. Prometheus is untouched — no phase writes to it, its config,
or its TSDB. `/mnt/ai_storage/grafana` can be deleted with no loss beyond users
and annotations. Phases 4 through 8 are additive files.

## Open questions

1. Pin which Grafana minor — to be read from the current stable release at
   implementation time; the repo's `:latest` habit is what left other images
   silently ancient.
2. Whether the `stat`-heavy health page should also carry a CPU and network panel,
   which are cheap but make the page busier than the three-panel deferral
   envisioned.
3. Whether `grafana.db` should join the backup set once annotations start
   mattering.
