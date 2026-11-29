<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: plans/ha-availability-watchdog.md % -->
<!-- %ccm_git_object_id: plans/ha-availability-watchdog.md@237 % -->
<!-- %ccm_git_commit_date: 2026-11-29 12:31:45 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: nov doc update % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
# Plan: Home Assistant Availability Watchdog

Status: approved for implementation
Scope: dev1 watchdog process + HA at `192.168.4.85`
Supersedes: the entity coverage of [`automation.witness_watchdog_alert`](automation.witness_watchdog_alert)

## Problem statement

On **2026-11-15** a power event took the whole house off at `11:30:00`–`11:30:09`.
Most devices self-healed within seconds. Three did not, and monitoring reported
nothing:

| Device | Reality after the event | What monitoring said |
|---|---|---|
| `media_player.55_sharp_roku_tv` | Alive at `192.168.4.123`, wrong address in HA | healthy |
| `light.tl_bedroom_rgbcw_lightbulb2` | Answers at `.120` but rejects its local key | healthy |
| `light.tl_office_rgbcw_lightbulb6` | Off the network for over a day | healthy |

The user discovered these by hand, and had to physically unscrew and unplug
devices to trigger recovery. The daily notification stated **`All 14 witnesses
healthy`** throughout.

The goal is not automatic repair. It is a **fast, trustworthy list of what is not
responding, relative to a pre-outage baseline**, delivered while the incident is
still fresh.

## Why the current watchdog cannot see an outage

Measured live through `hal-mcp`, not inferred.

### Fault 1 — it watches a hand-picked list, not the house

The instance has exactly one label, `witness`, holding **14 entities**:

```
binary_sensor.mwave_office_presence      binary_sensor.mwave_bedroom_presence
binary_sensor.pir_basement_occupancy     binary_sensor.mwave_entry_presence
binary_sensor.mwave_kitchen_presence     binary_sensor.mwave_living_tv_presence
binary_sensor.mwave_masterbath_sink_presence
binary_sensor.mwave_1stbath_presence     binary_sensor.mwave_basement_presence
binary_sensor.pir_dabrig_occupancy       lock.termite_towers
sensor.front_door_battery                sensor.termite_towers_battery
sensor.front_door_last_activity
```

Zero lights, zero media players, zero Tuya devices. The Roku and the bedroom bulb
had **no mechanism** by which they could ever appear in that message. `All 14
witnesses healthy` was literally true and told the user nothing.

### Fault 2 — it tests `state == unavailable`, but Tuya serves stale state

`tuya_local` keeps serving last-known state for an unreachable device. Measured
at the time of investigation: **13 lights were stale beyond 2 hours while NOT
marked unavailable**, including `light.tl_usb_4way_powerstrip_outlet_2` frozen
since the outage itself:

```
light.tl_usb_4way_powerstrip_outlet_1        light.tl_bsmt_globe3_frontbenchlights
light.tl_usb_4way_powerstrip_outlet_2        light.tl_bsmt_globe1_woodtablelights
light.tl_usb_4way_powerstrip_outlet_3        light.tl_office_emon_plug4
light.tl_usb_4way_powerstrip_outlet_2_2      light.tl_energy_monitoring_smartplug_2
light.plug_basement_lights                   light.plug_green_tablelight
light.smart_light_23061297829567590a0148e1e9ca187f_dnd
light.bulb_masterbath_ceiling_light          light.bulb_secondfloor_stair_hallway
```

A device can be dead for a day and still read `off`, which satisfies
`selectattr('state','eq','unavailable')`. **This is the exact failure that hid the
outage.**

### Fault 3 — the reporting latency is up to a day

The automation requires `for: 30 minutes` and its digest fires at **08:00 daily**.
An `11:30` event is reported at best ~24 hours later.

### Fault 4 — absence is invisible

With no baseline, an entity that is renamed, removed, or whose config entry
becomes `disabled` simply vanishes from `label_entities()`. Absence is counted as
healthy. During the investigation, config entries sat in `setup_retry` while
their entities still showed a stale `on`.

### The enabling capability

`last_reported` **is** reachable from HA templates — verified rendering for Tuya,
Roku and Cast entities. `integration_entities()` also works:

```
tuya_local -> 87    roku -> 8    esphome -> 19    zha -> 0    mqtt -> 373
```

`last_reported` is the honest liveness signal. `state` is not.

## Design decisions

| Decision | Choice | Why |
|---|---|---|
| Where it runs | **dev1 systemd timer**, not an HA automation | The baseline must survive HA being down. An HA-side watcher goes silent at exactly the moment the house does. |
| Liveness signal | `last_reported` age vs learned cadence | `state` is provably unreliable for local-polling integrations (Fault 2). |
| Expected inventory | **Derived** from `integration_entities()` over a local-IoT integration allowlist, requiring a state to exist | Removes the hand-maintained list that caused Fault 1. Entities with no state are excluded, so deliberately disabled devices do not raise false MISSING alerts. |
| Registry access | **None for v1** | `integration_entities()`, `last_reported` and `tojson` cover the full classifier through one supported REST call. |
| Query mechanism | `POST /api/template` | All registry and liveness logic stays in HA's own engine instead of being reimplemented and drifting. |
| Delivery | **ttmail**, reusing the existing allowlist, rate caps and loop detection | Same proven path as [`scripts/tt-prometheus-alerts.sh`](../scripts/tt-prometheus-alerts.sh). No new mail plumbing. |
| Dedupe | State file keyed per entity, notify on transition only | Mirrors the existing `alerts.state` approach: notify on fire, notify on resolve, never repeat. |
| Known-dead devices | Explicit **accepted-dead** file, reported separately | Removes alert fatigue without silently hiding them. They appear as `known-dead (accepted)`, not as healthy. |
| Metrics | Prometheus textfile collector | Feeds the existing `tt-prometheus-alerts` timer and Grafana without a second alerting path. |

## Target architecture

```mermaid
flowchart LR
    HA[Home Assistant at 192.168.4.85] -->|POST api template| W[tt-ha-watchdog on dev1]
    REC[Recorder history 14d] --> LEARN[cadence learner one shot]
    LEARN --> BASE[baseline.json expected set and thresholds]
    BASE --> W
    W --> CLASS[classifier OK SILENT UNAVAILABLE MISSING]
    CLASS --> OUTAGE[outage detector mass transition]
    OUTAGE --> CONV[convergence report what did not return]
    CONV --> DEDUPE[state.json transition dedupe]
    DEDUPE --> MAIL[ttmail] --> INBOX[hal mailbox]
    W --> TXT[textfile metrics] --> PROM[Prometheus] --> GRAF[Grafana]
```

## Classification model

Each baseline entity lands in exactly one class per run:

| Class | Test | Alert |
|---|---|---|
| **OK** | `last_reported` age within threshold | no |
| **SILENT** | state not in `unavailable`/`unknown` **and** age beyond threshold | **yes** — catches stale Tuya state |
| **UNAVAILABLE** | state in `unavailable`/`unknown` | **yes** |
| **MISSING** | in baseline, absent from current inventory | **yes** — catches renames, removals, failed setup |
| **ACCEPTED-DEAD** | listed in accepted-dead file | reported separately, never as healthy |

### Cadence learning

Per entity, from 14 days of recorder history, take the distribution of
`last_reported` deltas and record `p50` and `p95`. Threshold:

```
threshold = max(4 * p95, floor_seconds)
```

Entities with too few samples fall back to a per-integration default. The learned
table is regenerated on demand, not every cycle. This is what makes the check
meaningful: a mmWave sensor reporting every 2 s and a lamp reporting on change
have wildly different normal cadences, and a single global timeout would either
miss outages or cry wolf.

## Outage detection and convergence

1. **Detect**: more than `outage_fraction` (default 15%) of the baseline, or more
   than `outage_min_count` (default 8) entities, transition into SILENT or
   UNAVAILABLE within one cycle.
2. **Announce** once: `OUTAGE detected — N devices went silent at HH:MM`.
3. **Grace**: wait `grace_minutes` (default 10) for self-healing, which is what
   most of the fleet does.
4. **Converge**: send one report listing what is **still down**, plus counts of
   what recovered:

```
OUTAGE 2026-11-15 11:30 — 11 recovered, 3 STILL DOWN
  light.tl_bedroom_rgbcw_lightbulb2
  light.tl_office_rgbcw_lightbulb6
  media_player.55_sharp_roku_tv
```

5. **Resolve**: when the remaining set empties, one closing mail.

This is the message that was missing at `11:35` on 2026-11-15.

## Accepted-dead exceptions

`/etc/tt-ha-watchdog/accepted-dead.txt`, one `entity_id  # reason` per line.
Initial entries, all verified during this investigation:

```
media_player.bathroom_speaker         # Cast, unreachable since 2026-10-14 11:11
media_player.laundry_laundry_echo_input
notify.laundry_echo_input_announce
notify.laundry_echo_input_speak
media_player.plex_*                   # Plex client transients, not devices
binary_sensor.refrigerator_*          # cloud-backed LG Thinq
```

## Metrics

Written to the node-exporter textfile directory:

```
ha_watchdog_entities_total
ha_watchdog_ok_total
ha_watchdog_silent_total
ha_watchdog_unavailable_total
ha_watchdog_missing_total
ha_watchdog_outage_active          0|1
ha_watchdog_entity_last_report_age_seconds{entity="..."}
```

## Phases

Ordered so the read-only diff exists and is trustworthy before anything is sent.

### Phase 0 — Read-only inventory diff

`scripts/tt-ha-watchdog.sh --diff`

1. `POST /api/template` with a template returning JSON rows of
   `entity_id`, `name`, `state`, `last_reported`, `age_s`, `integration`.
2. Derive the set via `integration_entities()` over the allowlist.
3. Print OK / SILENT / UNAVAILABLE / MISSING against a baseline file.
4. No mail, no state writes.

Acceptance: running it during the 2026-11-15 conditions would have listed the
three dead devices. Verified by replaying the classifier against those three
entities while they were still failing.

### Phase 1 — Cadence learner

`scripts/tt-ha-watchdog-learn.sh` writes `baseline.json` from recorder history.
Acceptance: every entity in the file has a threshold and a sample count, and
entities with insufficient samples are marked as using the fallback.

### Phase 2 — Delivery

Wire ttmail with the transition-dedupe state file, mirroring
[`tt-prometheus-alerts.sh`](../scripts/tt-prometheus-alerts.sh): notify on entry
to a bad class, notify on return to OK, never repeat, and only advance state
after a successful send.

Acceptance: a synthetic forced-failure entity produces exactly one mail, and a
restore produces exactly one resolved mail.

### Phase 3 — Outage mode

Mass-transition detection, grace window, convergence report.

Acceptance: simulate a restart of several devices; exactly one outage mail and
exactly one convergence mail naming the survivors that did not return.

### Phase 4 — Scheduler and metrics

`infra/systemd/tt-ha-watchdog.service` plus `.timer` at 5 minutes with
`OnBootSec`, `StateDirectory=tt-ha-watchdog`, and a token read from the per-tier
secrets path rather than a committed file.

Acceptance: `systemctl list-timers` shows it armed; textfile metrics appear in
Prometheus.

### Phase 5 — Tests

`tests/monitoring/test_ha_watchdog.sh` covering the classifier against fixtures:
stale-but-on, unavailable, missing, accepted-dead, and mass transition.

Acceptance: passes with no live HA dependency.

### Phase 6 — Retire the old watchdog

Point [`automation.witness_watchdog_alert`](automation.witness_watchdog_alert) at
the new source, or delete it. Keep the `witness` label as a **critical tier** that
pages immediately, while the new watchdog provides full coverage.

## Non-goals

- Automatic remediation. The watchdog reports; it does not power-cycle, reconfigure, or reload.
- Replacing Uptime Kuma, which remains the authority on service-level HTTP availability.
- Network-layer discovery. That is a separate concern, and the DHCP reservation work in [`wiki/IP_ALLOCATION_STRATEGY.md`](../wiki/IP_ALLOCATION_STRATEGY.md) is the real fix for address drift.

## Risks

| Risk | Mitigation |
|---|---|
| Alert fatigue from ~500 entities | Accepted-dead file, transition-only dedupe, and outage mode collapsing many failures into one message. |
| Learned cadence poisoned by the outage | Learn only from windows with no outage, and re-learn on demand. |
| HA token on disk | Read from the per-tier secrets env, never committed; scope to the minimum. |
| `mqtt` exposes 373 entities, many trivial | Allowlist is explicit per integration and can be narrowed by entity domain. |
| Baseline drifts as devices are added | MISSING and NEW are reported as a reviewable delta rather than silently absorbed. |

## Open questions

1. Should `media_player` integrations appearing and disappearing by design (Plex clients, Cast groups) be excluded wholesale rather than accepted-dead individually?
2. Should the convergence report also page on the phone, or stay mail-only like the other dev1 alerts?
3. Retention: keep `baseline.json` history under git, or state-dir only?

---

# V2: Device health with policy

Status: proposed
Supersedes: the `accepted-dead.txt` mechanism, and the flat entity-level model

## What changed in the requirement

The V1 watchdog answers "which entities stopped reporting". That is too flat:

- a **dead file outside HAL** is a second place to maintain truth, and it drifted
  within hours of being written (see the `bathroom_speaker` incident);
- **cloud devices** fail per device, not per integration;
- a **dishwasher** is legitimately silent all day and should report "last run";
- a **lock** is silent by design while it stays locked, so silence alone is not a
  fault - it is only a fault when something else observed door activity.

## Evidence gathered 2026-11-16

| Observation | Consequence |
|---|---|
| One `lg_thinq` entry, 23 entities. Dishwasher `night_dry` and healthy; fridge `unavailable` since **2026-11-15T11:29:59**. | Cloud failure is **per device**. Entity-level reporting would emit ~4 fridge rows and say nothing about the fridge. |
| `sensor.front_door_last_activity` (Ring, cloud) reported **19:13:03Z**; `lock.termite_towers` (SmartThings, cloud) last reported **03:52:25**. Different clouds, so the comparison is meaningful. | Corroboration is possible and currently firing. |
| `sensor.0xa4c138c2bb54ae30_linkquality` has `disabled_by: integration`, `enabled: false`. | Disabled entities are real and must be classified, not ignored. |
| `integration_entities()` returns **only entities that have state**: `no_state=0` for every tracked integration. | **Disabled entities are invisible to `/api/template`.** Reporting them requires the entity registry over WebSocket. |

## Answer: can a disabled device be polled and reported as disabled-but-available?

Partly, and the limit is worth stating plainly.

- **HA will not poll a disabled entity.** Disabling is a registry act; the
  platform stops creating updates entirely. There is nothing to poll through HA.
- **A local device can still be probed directly.** `tuya_local` and `roku`
  entries carry a `host`, so TCP 6668 / ECP 8060 answers prove the hardware is
  alive while HA deliberately ignores it. That is a true
  "**DISABLED but reachable**" verdict.
- **A cloud device cannot.** SmartThings, Ring and LG ThinQ expose no address;
  the only liveness signal is the cloud poll. For those the honest verdict is
  "**DISABLED, cloud-managed, not verifiable**" - never "available".
- **Reading the registry requires WebSocket.** `config/entity_registry/list`
  gives `disabled_by` per entity. This is a stdlib-only client (handshake plus
  JSON frames), not a new dependency, but it is a real addition.

So disabling in HAL cleanly replaces `accepted-dead.txt`: a disabled entity has no
state, so it is already excluded from findings. What is lost is the *positive*
report that it is disabled - that needs the registry read.

## Four behavioural models

The flat classifier becomes a policy layer. Each device gets exactly one model.

| Model | Signal | Reports | Alerts |
|---|---|---|---|
| **LIVENESS** | `last_reported` age vs learned cadence | silent entities | silence beyond threshold |
| **CLOUD-DEVICE** | all entities of a device unavailable/unknown | one device row, offline since | device offline |
| **REPORT-ONLY** | last value plus its age | "last run 14:20, 6 h ago" | only if offline beyond a long threshold |
| **CORROBORATE** | trigger source fired, target silent | "activity at 19:13, lock silent 15 h" | mismatch within a window |

### CLOUD-DEVICE is the fix for the fridge

Roll entities up by `device_id` before classifying. A cloud device is **OFFLINE**
when every entity on it is `unavailable`/`unknown`, and that becomes single row:

```
LG Refrigerator        OFFLINE since 2026-11-15 11:29:59 (33 h)   4 entities
LG Dishwasher          ok — last cycle night_dry 07:19
```

Device-level rollup also removes the current noise where one dead plug emits four
separate `UNAVAILABLE` rows.

### REPORT-ONLY is the fix for the dishwasher and the lock

Some devices are *supposed* to be quiet. Neither "silent" nor "unavailable" is the
right test; the report should carry the value and its age, and only alert on a
long absence:

```
Dishwasher   REPORT-ONLY  status=night_dry   last cycle 2026-11-16 07:19 (13 h)
Front Lock   REPORT-ONLY  state=locked       last reported 2026-11-16 03:52 (15 h)
```

### CORROBORATE is the fix for "other front door entries triggered but not that one"

A rule pairs a **trigger** with a **target** and a window:

```
trigger:  event.front_door_motion | event.front_door_ding | sensor.front_door_last_activity
target:   lock.termite_towers
window:   15 min
means:    the door was used, so the lock should have reported; if it did not,
          the lock is suspect even though its own state still reads "locked"
```

V1 cannot express this. Done naively it would page constantly, because a lock that
is simply still locked legitimately reports nothing - the trigger is what converts
silence into evidence.

## Where the policy lives

Deliberate constraint: **no new file outside HAL**. Two candidate mechanisms.

| Mechanism | How it works | Trade |
|---|---|---|
| **HA labels** (preferred) | Tag devices/entities in the UI: `health_cloud`, `health_report`, `health_corroborate`, with corroboration pairs named in the label, e.g. `corroborate:front_door`. Read via `label_entities()`. | Policy visible and editable in HAL, next to the thing it describes. Labels cannot carry a window or a pair, so the pairing table still needs somewhere. |
| **Derived by integration** | Hard-code: `lg_thinq`/`smartthings`/`ring` to CLOUD-DEVICE, `tuya_local`/`esphome` to LIVENESS. | Zero configuration, but a new cloud integration is unclassified until the script is edited. |

Recommended: **derived defaults plus label overrides.** Every tracked integration
gets a default model, so nothing is ever unmonitored; labels exist only to opt a
device into REPORT-ONLY or CORROBORATE, or to force a model.

## Phases

1. **Retire `accepted-dead.txt`.** Disabled entities are already excluded. Delete
   the file, the parser and the class. Confirms the user's requirement first.
2. **Device rollup (CLOUD-DEVICE).** Group by `device_id`; emit one row per
   offline cloud device. Fixes the fridge and cuts row noise.
3. **REPORT-ONLY.** Report value plus age; long-threshold alert only. Covers
   dishwasher and lock.
4. **Registry read over WebSocket.** `disabled_by` and `enabled` per entity, so
   **DISABLED** becomes a first-class, reportable class - "reachable" for local
   devices, "not verifiable" for cloud.
5. **CORROBORATE.** Trigger/target/window rules, driven by labels plus a small
   pairing table.
6. **Cadence learning (V1 Phase 1)** - still outstanding and still needed; the
   LIVENESS threshold is currently a per-integration default.

## Non-goals

- No remediation. Still report-only.
- No attempt to poll a disabled entity through HA; local probing is network-level
  evidence, not an HA poll.
- No change to Uptime Kuma's role for service-level HTTP availability.

## Risks

| Risk | Mitigation |
|---|---|
| Device rollup could hide a single failing entity on an otherwise healthy device | Emit the rollup row **and** keep per-entity findings when the device is not wholly offline |
| Corroboration rules become a source of false pages | Require an explicit window, default report-only first, and run them in advisory mode before they can alert |
| WebSocket client complexity | stdlib only, narrow scope (`auth`, then one registry command), covered by tests |
| Label drift as the new hand-maintained list | Defaults are derived by integration, so a missing label degrades to a sensible model rather than silence |

## Open questions

1. Policy mechanism: HA labels with derived defaults, or fully derived by integration?
2. Corroboration window: is 15 minutes right for the front door, and should a Ring *ding* differ from *motion*?
3. Should REPORT-ONLY devices ever page, or only appear in the daily digest?
