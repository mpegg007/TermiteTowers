<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: plans/health-ingest-freshness.md % -->
<!-- %ccm_git_object_id: plans/health-ingest-freshness.md@237 % -->
<!-- %ccm_git_commit_date: 2026-11-29 12:31:45 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: nov doc update % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
# Plan: is the health database still being fed?

Status: **implemented and verified on dev1, 2026-11-18** (two blockers for the
user remain — see *What this found*)
Scope: dev1, `tt-health` dashboard on port 3721, `tt-prometheus-metrics-health` user timer
Answers one question: *are health readings still landing in `tthealth_dev1`, and is the result safely off the host?*

## The question, and why the answer is not free today

`tt-health` answers *how full, how stale (backups), how broken*. It cannot answer
*is the data still arriving*. The dashboard's only staleness number is backup file
mtimes, which prove a dump exists — not that the dump contains recent readings. A
perfectly healthy backup chain around a dead ingester looks green, forever.

The database already holds the answer; nothing exports it. Measured 2026-11-18:

| Fact | Value |
|---|---|
| `health.reading` newest glucose row | `2026-11-18T17:07Z`, ingested 14 s later |
| Continuous source | `libre` only (368 007 rows); phones and labs are dormant since 2026-09-26 |
| Normal CGM cadence | p99 inter-reading gap **6 min**, mean 3.7 min |
| Benign gaps (sensor swap, phone away) | 16–53 min, a few days per month |
| **Real outages inside the last 30 days** | **2026-11-14: 2 d 1 h**, 2026-10-29: 1 d 1 h 51 |
| 2026-11-13 | **zero rows for the whole day** |

The Nov 13–14 hole was invisible. That is the failure this plan exists to catch,
two days earlier and without opening psql.

## Decision record

| Decision | Choice | Why |
|---|---|---|
| Placement | **Panels on `tt-health`**, not a fifth dashboard | [`tests/monitoring/test_grafana_config.sh:58`](../tests/monitoring/test_grafana_config.sh:58) asserts exactly four dashboards; the question belongs on the page that already means "is anything wrong". |
| What "current" means | **Age of the newest observation** for a source, compared to a declared budget per source | Rows, not process exit codes — same reasoning as [`scripts/emit-backup-metrics.sh:28`](../scripts/emit-backup-metrics.sh:28). |
| Alerting | CGM only: warning 30 min, critical 3 h | 30 min is 5× the p99 gap and inside the benign-gap band; 3 h clears every benign gap seen, so a page means a real hole. |
| Dormant sources | Visible in a table, **never alerted** | `lifelabs` last wrote 55 d ago by design. Alerting on it trains you to ignore the page. |
| Jotta | On the page, as the third link of the chain: in DB → on disk → off host | "Backed up" and "uploaded" are different questions; [`wiki/runbook-jotta-uploads-monitor.md`](../wiki/runbook-jotta-uploads-monitor.md) exists precisely because the first can be true while the second is not. |
| Transport | Textfile collector, like backups | node-exporter already mounts the textfile dir read-only and Prometheus already scrapes it. No new exporter, no new port, no new credential store. |
| Emitter unit type | **User unit** (`systemctl --user`) | `psql` peer auth as `mpegg-adm` needs the real session, and `jotta-cli` talks to `jottad` over that user's socket — the same reason [`tt-jotta-watch.service:27`](../infra/systemd/user/tt-jotta-watch.service:27) is a user unit. `mpegg-adm` has `Linger=yes`. |

## Precondition that will otherwise make this dark

`tt-prometheus-metrics.service` currently **fails on every run**:
`/mnt/ai_storage/prometheus/textfile` is `storage-svc:tt-ai-storage 0755`, so
`mpegg-adm` is a read-only group member. A new emitter writing to the same
directory fails identically while the page shows nothing at all.

Fix (root, once): `sudo chmod 2775 /mnt/ai_storage/prometheus/textfile`.

Verify first — do not build on an assumed failure:

```bash
stat -c '%A %U:%G' /mnt/ai_storage/prometheus/textfile
systemctl --user status tt-prometheus-metrics.service   # or the system unit, per how it was installed
ls -l /mnt/ai_storage/prometheus/textfile/
```

## Metrics contract

Namespace `tt_health_*`, emitted to `${OUT_DIR}/tt_health.prom`.

| Metric | Labels | Semantics |
|---|---|---|
| `tt_health_last_observed_timestamp_seconds` | `source`, `kind` | newest `reading.observed_at` per source, unix seconds |
| `tt_health_last_ingested_timestamp_seconds` | `source`, `kind` | newest `reading.ingested_at` per source |
| `tt_health_readings_total` | `source` | `count(*)` per source. Monotonic, so `increase(...[1h])` gives arrival rate |
| `tt_health_source_continuous` | `source` | `1` = expected to be live and therefore alertable, `0` = dormant/by hand |
| `tt_health_source_budget_seconds` | `source` | declared maximum acceptable age for that source |
| `tt_health_emit_timestamp_seconds` | — | emitter heartbeat |
| `tt_health_emit_error` | `stage` | `1` when a stage failed (`psql`, `jotta`), so a broken emitter is a value, not a silence |
| `tt_jotta_root_files` | `root` | files Jottacloud reports already stored for that root |
| `tt_jotta_root_uploading_files` | `root` | backlog still owed to Jottacloud for that root |

Two deliberate choices:

* **Observed vs ingested age is the diagnostic.** Both stale → the ingester died.
  `ingested` recent but `observed` old → the ingester is healthy and LibreView
  stopped serving. Different fix, so different column.
* **Dormant sources are emitted, not omitted.** An omitted series is
  indistinguishable from a source that was never configured; the table has to be
  able to show "lifelabs, 55 days, expected dormant".

## Emitter

`scripts/emit-health-metrics.sh` — one `psql` round trip, one optional
`jotta-cli status --json`, one atomic rename. Structure copies
[`scripts/emit-backup-metrics.sh`](../scripts/emit-backup-metrics.sh): temp file in
the same directory, `chmod 0644`, `mv -f`, heartbeat last.

```sql
SELECT s.slug, s.kind,
       extract(epoch FROM max(r.observed_at))::bigint,
       extract(epoch FROM max(r.ingested_at))::bigint,
       count(r.reading_id)
  FROM health.source s LEFT JOIN health.reading r USING (source_id)
 GROUP BY s.slug, s.kind
 ORDER BY s.slug;
```

`LEFT JOIN` matters: a source with zero readings must still emit, with `0`
timestamps, so `HealthIngestStale` can fire on it instead of going absent.

Per-source budgets and continuity live in an associative array inside the script,
not in the database: they are a monitoring policy, and the health schema belongs
to another repo. `libre` = budget 1800 s, continuous 1. Every other slug =
budget 0, continuous 0.

Jotta part, best-effort and last: `jotta-cli status --json`, keep the root whose
path ends `/backups/tthealth`, emit `tt_jotta_root_files` and
`tt_jotta_root_uploading_files`. If `jotta-cli` is missing, slow or its shape
changed, emit `tt_health_emit_error{stage="jotta"} 1` and continue — the CGM
signal must not be lost because Jottacloud is sulking. The exact JSON shape is
**verified before the parser is written**, the same discipline the cAdvisor
metrics got in [`plans/grafana-dashboards.md`](grafana-dashboards.md).

Timer: every **5 minutes**. 15 would put up to 35 min of blind time under a 30 min
warning; 5 keeps detection inside one budget.

## Alert rules — `infra/docker/prometheus/rules/health.yml`

| Alert | Expression | `for` | Severity |
|---|---|---|---|
| `HealthMetricsMissing` | `absent(tt_health_last_observed_timestamp_seconds)` | 1h | warning |
| `HealthEmitterStale` | `time() - tt_health_emit_timestamp_seconds > 1200` | 0m | warning |
| `HealthIngestStale` | `tt_health_source_continuous == 1 and time() - tt_health_last_observed_timestamp_seconds{source="libre"} > 1800` | 10m | warning |
| `HealthIngestStalled` | same series `> 10800` | 0m | critical |
| `HealthIngesterUnitDown` | `node_systemd_unit_state{name=~"jah-librelink.*",state="active"} == 0` | 15m | warning |
| `HealthUploadLagging` | `tt_jotta_root_uploading_files{root="tthealth"} > 0 and on() (time() - tt_backup_last_success_timestamp_seconds{backup_job="tthealth"} > 3600)` | 2h | warning |

`HealthIngesterUnitDown` is **conditional**: the series is only written after
confirming node-exporter actually reports `jah-librelink.service`. If it does not,
it is added to `--collector.systemd.unit-include` or the rule is dropped — a rule
on a series that never exists is exactly the silent-death pattern
[`plans/grafana-dashboards.md:64`](grafana-dashboards.md) already recorded.

`HealthUploadLagging` uses the dump's own age as the gate so a live upload of a
two-minute-old file is not an alert.

## Dashboard — `tt-health`

New height 10 at the top, existing panels keep their content and shift down.

| id | Type | Title | Position | Query / source |
|---|---|---|---|---|
| 10 | stat | CGM last reading | `x0 y0 w6 h4` | `(time() - tt_health_last_observed_timestamp_seconds{source="libre"}) / 60`, unit `min`; green <30, orange 30, red 180 |
| 11 | stat | Readings, last 24 h | `x6 y0 w6 h4` | `sum(increase(tt_health_readings_total{source="libre"}[24h]))`; expected band 480–600 |
| 12 | stat | Health dump age | `x12 y0 w6 h4` | `(time() - tt_backup_last_success_timestamp_seconds{backup_job="tthealth"}) / 3600`, unit `h`; same 20/26 thresholds as the backups row |
| 13 | stat | Awaiting upload | `x18 y0 w6 h4` | `tt_jotta_root_uploading_files{root="tthealth"}`; 0 green, >0 orange, `noValue` "Jotta unreadable" |
| 14 | table | Collector freshness by source | `x0 y4 w12 h6` | `tt_health_last_observed_timestamp_seconds` with budget and continuity joined; columns *source, kind, last reading, age, budget, lag, watched* |
| 15 | timeseries | Readings per hour, 24 h | `x12 y4 w12 h6` | `sum(increase(tt_health_readings_total{source="libre"}[1h]))`, interval 1h, `spanNulls: false` so a hole renders as a hole |

Panel 15 is the one that would have made 2026-11-14 self-evident: a two-day
zero-width gap in an otherwise flat band.

Panel 12 reuses `tt_backup_last_success_timestamp_seconds`, so the row reads left
to right as the chain: *reading arrived → dump written → dump stored in
Jottacloud*.

Cosmetic changes, confined to this question: dashboard `description` gains the
ingest sentence; the `Alerts firing` annotation keeps its scope; a `Health`
row title is added above the new stat row. No other panel is restyled.

## Files

New:

| File | Purpose |
|---|---|
| [`scripts/emit-health-metrics.sh`](../scripts/emit-health-metrics.sh) | The emitter described above |
| `infra/systemd/user/tt-prometheus-metrics-health.service` | `Type=oneshot`, `Environment=TT_HEALTH_DB=tthealth_dev1`, no secrets |
| `infra/systemd/user/tt-prometheus-metrics-health.timer` | `OnBootSec=4min`, `OnUnitActiveSec=5min`, `Persistent=true` |
| `infra/docker/prometheus/rules/health.yml` | The six rules |
| `tests/monitoring/test_health_metrics.sh` | Offline test: emitter against a fixture psql/jotta stubs, correct textfile, `0` for empty sources, error stage on a broken stage, budget array covers every source |

Modified:

| File | Change |
|---|---|
| [`infra/docker/grafana/dashboards/tt-health.json`](../infra/docker/grafana/dashboards/tt-health.json) | Panels 10–15, `gridPos` shift for 7, 8, 9; description |
| [`tests/monitoring/test_grafana_config.sh`](../tests/monitoring/test_grafana_config.sh) | Keep the four-dashboard assertion; add: every `tt_health_*` metric named in the dashboard exists in the emitter or a rule, and no panel uses `localhost` |
| [`wiki/runbook-prometheus.md`](../wiki/runbook-prometheus.md) | The new series, the timer, the budget array, how to change a threshold |
| [`wiki/runbook-grafana.md`](../wiki/runbook-grafana.md) | What the new row means, how to read observed-vs-ingested lag |
| [`wiki/backup-strategy.md`](../wiki/backup-strategy.md) | The three-link chain, and that a healthy dump proves nothing about ingest |

## Verification

1. `bash tests/monitoring/test_health_metrics.sh` and `bash tests/monitoring/test_grafana_config.sh` — green.
2. `systemctl --user start tt-prometheus-metrics-health.service`, then read the file:
   `cat /mnt/ai_storage/prometheus/textfile/tt_health.prom` — nine series families, `libre` timestamps within minutes of now, dormant sources present with old timestamps.
3. `curl -s 'http://127.0.0.1:3720/api/v1/query?query=tt_health_last_observed_timestamp_seconds'` — non-empty after one scrape interval.
4. `promtool check rules infra/docker/prometheus/rules/health.yml`, then `scripts/deploy-prometheus.sh`; confirm the rules load with zero errors.
5. Prove the alert actually fires: temporarily set the 1800 s in `HealthIngestStale` to `60`, reload, and stop `tt-prometheus-alerts.timer --now` first so the test does not mail you. Expect `ALERTS{alertname="HealthIngestStale"}` at `alertstate="firing"`. Revert, reload, re-enable the timer. *A rule that has never fired is a rule nobody has tested.*
6. `scripts/deploy-grafana.sh verify` — six panels on the new row all return data; panel 13 may legitimately read "Jotta unreadable" until the emitter's jotta stage is confirmed.

## Non-goals

* No `postgres_exporter`. Two queries do not need a new service, a new port and a
  credential for every database.
* No changes in the `JustAnotherHuman` repo. The ingester is observed, not edited.
* No Grafana alerting. Rules stay in Prometheus, delivery stays on `ttmail`.
* No alerting on lab or phone sources, however stale.
* No new dashboard, so `allowUiUpdates: false` and the four-dashboard contract hold.

## Target data flow

```mermaid
flowchart LR
    DB[tthealth_dev1 health schema] -->|psql local socket peer auth| EM[emit-health-metrics.sh]
    JOT[jotta-cli status json] -->|best effort| EM
    EM -->|tt_health.prom| TF[mnt ai_storage prometheus textfile]
    TF --> NE[node-exporter textfile collector]
    NE --> P[prometheus-dev1]
    P -->|health dot yml rules| AL[ALERTS]
    AL --> TM[tt-prometheus-alerts.sh to ttmail]
    P --> G[grafana tt-health]
```

## Outcome, 2026-11-18

Implemented and verified end to end on dev1.

| Item | State |
|---|---|
| `scripts/emit-health-metrics.sh` | runs as user unit every 5 min; 22 sources, 4 watched units, jotta backlog |
| `infra/systemd/user/tt-prometheus-metrics-health.{service,timer}` | installed and enabled; `Linger=yes` so it fires without a session |
| `infra/docker/prometheus/rules/health.yml` | 8 rules; total 25 rules in 7 groups load clean |
| `tt-health` | new top row (4 stats) plus watched/dormant tables and an hourly bar chart; 16 panels |
| `tests/monitoring/test_grafana_config.sh` | 45/45 |
| `tests/monitoring/test_health_metrics.sh` | 31/31, offline with stubs |
| `tests/monitoring/health_rules_test.yml` | `promtool test rules` SUCCESS |
| Firing proof | `HealthIngestStale` observed `firing` on `source="libre"` at 201 s with the threshold temporarily lowered, then reverted and confirmed inactive |

### What this found on the way

Three pre-existing defects, none of which the original scope anticipated:

1. **The `systemd` collector has never worked here.** `--collector.systemd` is
   enabled and the dbus socket is mounted, but the container has no `/var/run`
   (the godbus default) and, once that was fixed, **AppArmor denies the dbus
   `Hello` message**. `node_scrape_collector_success{collector="systemd"}` was
   `0`, so `node_systemd_unit_state` did not exist and `SystemdUnitFailed` could
   never fire. Unit state is now published from the host instead.
2. **`tt-health` displayed a confident `0` for failed units.** `sum(...) or
   vector(0)` on a family that does not exist renders green. Four units were in
   fact failed, including `tt-prometheus-alerts.service`. Both the panel and the
   rule now read `tt_unit_failed`.
3. **Alert delivery has been dead since 2026-11-14 15:33.**
   `EnvironmentFile=/etc/tt-secrets/dev1/env/prometheus-alerts.env` does not
   exist, so `tt-prometheus-alerts.service` fails on every timer tick and **no
   Prometheus alert has been mailed for four days**. This is not fixable from
   here: the file is root-owned and holds a recipient address.

### Blockers for the user (root)

```bash
# 1. Alert delivery. Until this exists, every new rule is silent.
sudo install -m 0640 -o root -g mpegg-adm /dev/null /etc/tt-secrets/dev1/env/prometheus-alerts.env
sudo tee /etc/tt-secrets/dev1/env/prometheus-alerts.env >/dev/null <<'EOF'
ALERT_TO=mpegg@hotmail.com
EOF
sudo systemctl start tt-prometheus-alerts.service   # expect one mail

# 2. Optional: let node-exporter read unit state directly.
#    Requires an AppArmor policy that permits dbus from the container.
#    The textfile emitter already covers this, so this is a tidy-up, not a gap.
```

Also cleared while investigating: the four `SystemdUnitFailed` alerts now firing
are real and previously invisible — `mnt-media-VG.mount`, `mnt-pmedia-VG.mount`,
`snap.certbot.renew.service` and `tt-prometheus-alerts.service`.
