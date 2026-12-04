<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: plans/ha-home-history-archive.md % -->
<!-- %ccm_git_object_id: plans/ha-home-history-archive.md@238 % -->
<!-- %ccm_git_commit_date: 2026-12-03 19:55:29 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: feat(home): archive Home Assistant binary sensor history into ttdb_dev1 % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
# Home Assistant history archive - TermiteTowers implementation

Status: destination decided, capture job shipped and running. Gauge backfill, night derivation,
scheduling and the health join are still to do.

Companion document: the investigation that posed the question lives in the `jah` workspace at
`JustAnotherHuman/plans/ha-home-history-archive-plan.md`. Read that for the reasoning about the
owner's problem and the health warehouse; read this for what was built and what was learned.

## Decision

Home Assistant house history is archived into schema **`home` in `ttdb_dev1`**, beside `monitoring`
and `water_meter`, owned by `mpegg-adm`.

Chosen over a dedicated database because `monitoring` and `water_meter` are exactly the same class
of object - a TermiteTowers-owned rolling archive of an external source with a run log - and
because `monitoring.archive_run` is a pattern worth copying rather than reinventing.

House data stays out of `tthealth_dev1` as the owner required. The health side will join to this
schema across databases instead.

## Three facts in the source plan were wrong

| source plan said | actually true |
|---|---|
| Option A is good because "TermiteTowers already owns that DB" | `ttdb_dev1` is owned by the **`postgres` superuser**. There is no `ttdb_dev1_owner` role. TT owns *schemas* in it, not the database. |
| Option B is the awkward one - a new cluster object to provision | `tthealth_dev1`, `ttphoto_dev1` and `test_dev1` all use a clean `<db>_owner` / `<db>_app` pair. A new database is the **conventional** path, not the exception. |
| `postgres_fdw` is "available but unused" | Available but **not installed** in either `ttdb_dev1` or `tthealth_dev1`. It is untrusted in PG 16, so `CREATE EXTENSION` needs **superuser** in the health database. |
| binary history floor is `oldest_recorder_run` 2026-11-20 | The recorder-run marker is **3 days optimistic**. The actual first retained transition was **2026-11-23 05:00**. |

## What exists now

| artefact | purpose |
|---|---|
| [`infra/sql/home/schema.sql`](../infra/sql/home/schema.sql) | schema `home`: `sensor_allowlist`, `state_event`, `statistic`, `night_event`, `night_boundary`, `archive_run` |
| [`infra/sql/home/seed-allowlist.sql`](../infra/sql/home/seed-allowlist.sql) | seeds the five binary wake signals |
| [`scripts/archive-home-history.sh`](../scripts/archive-home-history.sh) | pulls binary history from the recorder into `home.state_event`, logs a heartbeat to `home.archive_run` |

Applied and run on 2026-12-04. Second consecutive run wrote **0 rows and recognised all 2348**,
so the upsert is idempotent in practice, not just in intent.

### Archive contents after the first load

5 entities, **2348 transitions**, 2026-11-23 04:26 to 2026-12-03 18:13 local (10.6 days - everything
the recorder still held).

| entity | rows | note |
|---|---|---|
| `binary_sensor.mwave_bedroom_presence` | 1588 | mmWave flicker, by far the noisiest |
| `binary_sensor.mwave_1stbath_presence` | 400 | 197 `on` edges |
| `binary_sensor.mwave_1stbath_presence_confirmed` | 154 | debounced sibling, 76 `on` edges |
| `binary_sensor.bedroom_door` | 117 | |
| `binary_sensor.bedroom_asleep` | 89 | 43 in-bed periods over 10.6 days ~ 4.0 per night |

`unknown` and `unavailable` transitions are present (2 each on several entities). That is deliberate:
a derivation that cannot distinguish "the bathroom was empty" from "the sensor stopped talking"
will invent wakes out of dropouts.

## The trap that cost two live runs - `end_time` is mandatory

`/api/history/period/<start>` does **not** default its end to now. Omit `end_time` and Home
Assistant quietly returns about **one day** from `<start>`.

Measured on `binary_sensor.bedroom_asleep`, asking for 12 days:

| request | result |
|---|---|
| start `2026-11-22T11:00Z`, no `end_time` | **2 rows**, all inside 24 hours |
| start `2026-11-20T00:00Z`, `end_time=now` | **89 rows**, 2026-11-23 to 2026-12-03 |

The first version of the script omitted it and archived a tenth of the available history while
reporting success. The symptom is easy to misread as retention, because a start older than the
buffer returns **zero** rows - the implied one-day window falls entirely before the oldest retained
state. A bisection for a "retention floor" was written, then removed once the real cause was found:
the floor never existed.

`end_time` is now passed explicitly, with a comment at the call site.

## Derivation: window first, then bridge

The source plan treated collapsing presence into episodes as trivial. Measured from the captured
data, restricted to the night window 22:00-10:00 local over 11 nights:

| signal | raw `on` edges | gap > 2 min | gap > 5 min | gap > 15 min |
|---|---|---|---|---|
| `mwave_1stbath_presence` | 113 (10.3/night) | 37 | 33 | 28 |
| `mwave_1stbath_presence_confirmed` | 45 (4.1/night) | 30 | 22 | 20 |

Two conclusions:

1. **Restrict to the night window before counting anything.** An unrestricted count gave 197 `on`
   edges over 10.6 days, which reads as ~18 per day and is dominated by daytime bathroom visits. It
   is not evidence of 18 wakes a night; my own first reading of it was wrong.
2. **Use `presence_confirmed`, and bridge gaps of about 5 minutes.** That yields roughly 2 episodes
   per night, against 4.0 in-bed periods and the owner's account of about three wakes. The raw
   signal at 5 minutes gives about 3. Both are plausible; the derived count needs to be checked
   against a night the owner remembers before it is trusted.

So ordering matters: night window, then episode bridging, then qualify a wake against
`bedroom_asleep` going `on -> off`.

## Scheduling - installed 2026-12-04

A **systemd user timer**, matching the Thunderbird mail archive rather than a system unit. The job
needs nothing privileged: `psql` connects over the local unix socket as `mpegg-adm`, which already
owns the schema because it created it, and the Home Assistant token is read from the per-tier
secrets file that user already owns. No service account, no sudo, no grant to arrange.

| artefact | purpose |
|---|---|
| [`infra/systemd/user/tt-home-archive.service`](../infra/systemd/user/tt-home-archive.service) | oneshot wrapper around the capture script |
| [`infra/systemd/user/tt-home-archive.timer`](../infra/systemd/user/tt-home-archive.timer) | `02,08,14,20:20`, `Persistent=true` |
| [`scripts/install-tt-home-archive-user.sh`](../scripts/install-tt-home-archive-user.sh) | installer and redeploy path |

Installed with the installer, and the service was **started under systemd** to prove the unit works
rather than only the interactive shell - a unit that has never run is unverified, since the two
inherit different environments. First systemd run: `2348 fetched, 0 written, 2348 already known`.

Two deliberate choices:

- **Six-hourly, not nightly.** A ten-day buffer already tolerates ten missed nights, but a
  transient outage is then retried the next day rather than the next six hours. Each run costs a
  few thousand rows and about 200ms.
- **`Persistent=true`.** A machine that was off fires once on boot, which is what the buffer needs.

`linger` is already enabled for this account, so the timer runs without an interactive login -
verified, not assumed.

## Future scope - explicitly not built yet

The owner is certain about two extensions and undecided about the rest.

1. **Other mmWave and PIR devices.** The mechanism is a row in `home.sensor_allowlist` with
   `kind = 'binary'` - a data change, not a code change. Nothing is matched by name pattern, on
   purpose: every mmWave device also exposes `number.*_calibration`, `select.*_unit` and
   `switch.*_indicator`, which would be archived as measurements by a pattern match.
2. **Granularity may differ by location and time of day.** Undecided, and not blocked: the
   allowlist is per-entity, so per-room and per-window rules can be added without a schema change.
   The night window itself is already data in `home.night_boundary`, not a literal in a query.
3. **Grafana panels.** Nothing is visualised. The panel worth having is nightly wake count against
   bedroom temperature and humidity, which is the whole point of the exercise. Recorded as a
   follow-up in [`docs/status/active-context.md`](../docs/status/active-context.md).

## Still to do

1. **Gauge allowlist and statistics backfill.** Add temperature and humidity entities as
   `kind = 'gauge'`; backfill from long-term statistics into `home.statistic`, which exists but is
   **empty**. Verified available: 254 daily buckets for `sensor.mwave_bedroom_temperature` back to
   ~2026-03-25, `mean`/`min`/`max` in degrees C, `has_mean: true`, `has_sum: false`. Statistic
   buckets are permanent, so there is no urgency here - unlike the binary signals.
2. **Night-event derivation** into `home.night_event`, using `home.night_boundary` as data. Order
   matters: night window first, then episode bridging, then qualify against `bedroom_asleep`.
3. **Per-entity freshness guard.** The run log catches a dead *timer*; it does not catch a dead
   *sensor*. `sensor.mwave_bedroom_battery` already reads **30 %**, so an entity whose newest row
   stops advancing while others continue needs to raise, and a battery sensor should be catalogued
   for that purpose.
4. **Health join.** `jah` reads this schema through a read-only login role over a second
   connection, not `postgres_fdw`, until there is a reason to pay the superuser cost.

## Open risks

- **The read-only role cannot be created by a normal admin.** `mpegg-adm` has `CREATEROLE = false`.
  `home.sensor_allowlist` grants and the `home_ro` role in the comment block at the foot of
  [`infra/sql/home/schema.sql`](../infra/sql/home/schema.sql) need a superuser, once, when the health
  join is actually built.
- **Retention is still rolling.** The archive holds from 2026-11-23. Every day the timer is not
  scheduled is a day that will be lost, since only ~10 days survive in the recorder.
- **`home.night_event` is unbuilt**, so the outcome variable - the thing the whole exercise exists to
  measure - still does not exist as data.
- **The allowlist is bedroom-and-bath centric.** Other rooms' ambient sensors are not catalogued yet;
  no other room is in scope until the gauge pass.
