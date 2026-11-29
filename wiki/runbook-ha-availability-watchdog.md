<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: wiki/runbook-ha-availability-watchdog.md % -->
<!-- %ccm_git_object_id: wiki/runbook-ha-availability-watchdog.md@237 % -->
<!-- %ccm_git_commit_date: 2026-11-29 12:31:45 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: nov doc update % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
# Runbook: Home Assistant Availability Watchdog

Reports which Home Assistant devices are **not responding**, by mail, within
minutes rather than at the next daily digest. Design and rationale:
[`plans/ha-availability-watchdog.md`](../plans/ha-availability-watchdog.md).

## Why it exists

On 2026-11-15 a power event took the house offline at `11:30:00`–`11:30:09`.
Two bulbs and a Roku TV never came back, and the existing watchdog reported
`All 14 witnesses healthy` throughout, because:

- it watched a **hand-maintained label** of 14 presence/lock/battery entities —
  no lights, no media players, no Tuya devices — so the failed devices had no
  way to appear in the message; and
- it tested **`state == unavailable`**, while `tuya_local` keeps serving
  last-known state for an unreachable device. 13 lights were stale beyond two
  hours and still not marked unavailable.

The replacement derives its expected inventory from the integrations, measures
**`last_reported` age**, and reports what is silent or missing.

## Source

- `scripts/tt-ha-watchdog.sh`
- `infra/systemd/tt-ha-watchdog.service`, `.timer`
- tests: `tests/monitoring/test_ha_watchdog.sh`

## Install

```bash
REPO=/home/mpegg-adm/source/TermiteTowers
sudo install -m 0644 "$REPO/infra/systemd/tt-ha-watchdog.service" /etc/systemd/system/
sudo install -m 0644 "$REPO/infra/systemd/tt-ha-watchdog.timer"   /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now tt-ha-watchdog.timer
```

Create the secrets file (never committed):

```bash
sudo install -m 0640 -g mpegg-adm /dev/null /etc/tt-secrets/dev1/env/ha-watchdog.env
```

Required keys:

```
HA_URL=http://192.168.4.85:8123
HA_TOKEN=<long-lived access token>
ALERT_TO=you@example.com
```

Optional: `HA_INTEGRATIONS`, `OUTAGE_MIN_COUNT`, `OUTAGE_FRACTION`,
`GRACE_MINUTES`, `TTMAIL_BIN`, `TTMAIL_ENV_FILE`.

Create the baseline, as the service user, and re-run it whenever devices are
added or removed (monthly is plenty):

```bash
sudo -u mpegg-adm env HA_TOKEN_FILE=/etc/tt-secrets/dev1/env/ha-watchdog.env \
  "$REPO/scripts/tt-ha-watchdog.sh" --snapshot
```

## Start / Stop

```bash
sudo systemctl status tt-ha-watchdog.timer
sudo systemctl start tt-ha-watchdog.service        # run once now
sudo systemctl stop tt-ha-watchdog.timer
sudo systemctl enable --now tt-ha-watchdog.timer
```

## Usage

```bash
scripts/tt-ha-watchdog.sh --diff                    # read-only report
scripts/tt-ha-watchdog.sh --json                    # machine-readable
scripts/tt-ha-watchdog.sh --snapshot                # rebuild the baseline
scripts/tt-ha-watchdog.sh --notify --dry-run        # show what would be mailed
```

Exit codes: `0` clean, `3` findings present, `2` configuration problem,
`1` Home Assistant unreachable.

## Classes

| Class | Meaning | Pages |
|---|---|---|
| **OK** | reporting within its threshold | no |
| **SILENT** | state looks fine, reporting has stopped | **yes** |
| **UNAVAILABLE** | state is `unavailable` | **yes** |
| **UNKNOWN** | state is `unknown` | advisory only |
| **MISSING** | in baseline, absent from inventory | **yes** |
| **DEVICE OFFLINE** | every entity on a cloud device is down — one row per device | **yes** |
| **REPORT-ONLY** | labelled `health_report`; shows value and last-seen | only past `REPORT_ONLY_MAX_AGE_HOURS` |
| **OUT OF SYNC** | an independent source saw activity the target missed | **yes** |

## Cloud devices are judged per device, not per entity

Cloud integrations stay healthy while individual appliances go offline in the
vendor cloud. One `lg_thinq` entry served a reporting dishwasher and a
refrigerator that had been unavailable since the outage. Entities are therefore
grouped by `device_id`, and a device whose entities are **all** offline becomes
one row:

```
DEVICES OFFLINE — every entity on the device is down (one row per device)
  Refrigerator    lg_thinq    entities=10    last report 2026-11-15T16:29:59
```

A partial failure is left per-entity, so a single broken sensor on a working
device is never hidden by a device-level summary.

## "Last seen" is not `last_reported`

For a device that has been dead for days, `last_reported` records when Home
Assistant last wrote a **row** — which for an unavailable entity is usually an HA
restart, not the appliance. The refrigerator read as "offline 33 h" because the
2026-11-15 outage wrote its unavailable row, while the appliance had actually
failed on 2026-11-02.

Offline duration is therefore taken from the **recorder**: the last state that was
neither `unavailable` nor `unknown`. When the recorder cannot reach back far
enough, the report says so instead of inventing a duration:

```
Refrigerator   lg_thinq   entities=10   no healthy report in 240h (longer than recorder shows)
```

Tune the window with `HISTORY_HOURS` (default 240).

## Silence is validated before it pages

A per-integration timeout cannot know that one lamp reports every 30 s and another
only on change. Before a `SILENT` finding is raised, the recorder is asked how that
entity actually behaved over the window; a gap no larger than its own observed
worst gap is normal, and the entity is quietly counted OK. Recorder history is
fetched **only for that small candidate set**, never for the whole inventory.

Silence is also gated to **domains that actively report while active** — `light`,
`switch`, `fan`, `cover`, `climate`, `media_player` in an on/playing state. A TV
that is off, an event entity with nothing to report, or a config select nobody has
touched is legitimately quiet; without that gate the live run raised 8 SILENT
findings that were all just dormant devices. Sensors are excluded entirely: their
values legitimately freeze, so a dead sensor shows as `UNAVAILABLE`,
`DEVICE OFFLINE`, or through a `health_report` label.

Cloud integrations are staleness-checked too (`smartthings`, `ring`, `lg_thinq`
poll like local ones), which is what makes a dead cloud link to a lock detectable
even with no corroborating source.

## Corroboration: is the front door lock out of sync?

A lock is silent by design while it stays locked, so silence alone proves nothing.
A **source** that independently observed door activity is what turns silence into
evidence. Rules pair a target with sources by name, and the members are HA labels,
so there is no file to maintain:

| Label | Applied to |
|---|---|
| `corroborate_target_frontdoor` | `lock.termite_towers` |
| `corroborate_source_frontdoor` | `sensor.front_door_last_activity` (Ring) |

Evaluated over `CORROBORATE_LOOKBACK_HOURS` (default 48) with
`CORROBORATE_WINDOW_MINUTES` (default 15): if a source fired more than the window
*after* the target last reported, the target is **OUT OF SYNC**.

Ring and SmartThings are **separate clouds**, so Ring seeing front-door activity
while SmartThings has stopped polling the lock is real evidence, not a tautology.

Learned the hard way: `last_reported` is a **polling heartbeat**, not "last time
something happened". The lock showed `last_changed` 08:52Z but `last_reported`
minutes ago — SmartThings was polling normally and the lock was **in sync**. An
earlier reading that called it "15 hours stale" came from a tool that derives
`last_reported` from `last_changed`, and was simply wrong.

To add another rule, name it in `CORROBORATE_RULES` and create the label pair:

```bash
# corroborate_target_garage -> cover.garage_door
# corroborate_source_garage -> binary_sensor.driveway_motion
CORROBORATE_RULES="frontdoor garage"
```

## REPORT-ONLY devices: label them `health_report`

Some devices are supposed to be quiet. Label the entity or the device
`health_report` in Home Assistant and it is reported with its value and how long
since it last reported, instead of being judged on silence:

```
REPORT-ONLY — value plus how long since it last reported
  Dishwasher   state=night_dry, last seen 6h ago (2026-11-16T12:19:49+00:00)
```

It pages only once it has been gone longer than `REPORT_ONLY_MAX_AGE_HOURS`
(default 168, one week). If the recorder has no data at all, it reports
`history unavailable` and does **not** page — an absence of evidence is not
evidence of a fault.

## Retiring a device: disable it in Home Assistant

There is **no dead-list file**. To stop monitoring something, disable the entity
(or its device) in Home Assistant. A disabled entity has no state, so it cannot
be a finding — and the next `--snapshot` drops it from the baseline.

Until then it shows once under `MISSING`, which is the correct signal: something
the baseline expected has stopped existing. That is also why disabling is better
than deleting, which is indistinguishable from a device that fell over.

An external list was tried and removed: it is a second place to keep truth, and
its first entry (`media_player.bathroom_speaker`) was already wrong when written,
because it came from a stale doc note while the speaker was reporting normally.

`SILENT` is evaluated **only for polling integrations** (`tuya_local`, `roku`),
because those refresh `last_reported` every cycle. ESPHome and MQTT publish on
change only, so a lamp that has been off for a day reports nothing and is
healthy; judging them by staleness produced 243 false positives on the first
live run.

## Outage handling

If more than `OUTAGE_MIN_COUNT` (default 8) or `OUTAGE_FRACTION` (default 15%)
of the inventory crosses into a bad class at once, the per-entity view is
suppressed and an outage opens. After `GRACE_MINUTES` (default 10) one report is
sent listing what has **not** come back:

```
[ha-watchdog] outage: 3 still down
Outage detected 2026-11-15T11:30:09+00:00.
11 recovered since the last check; 3 STILL DOWN.
  light.tl_bedroom_rgbcw_lightbulb2   UNAVAILABLE  state=unavailable  age=3s
  ...
```

A closing mail is sent when everything reports again.

## New devices (no registration needed)

Discovery is automatic, because the expected set is **derived from the
integrations on every run** (`integration_entities()`), not from a hand-written
list. A device added to Home Assistant is classified immediately:

| Situation | Result |
|---|---|
| New device appears and is healthy | classified **OK**, listed under `NEW since baseline` |
| New device appears and is dead | flagged **UNAVAILABLE** or **SILENT** on its first run |
| Device renamed to a new `entity_id` | old id reported **MISSING** |

A new device is deliberately **never** reported as `MISSING`, because nothing in
the baseline expects it yet — otherwise every added device would page as missing.
Until the next `--snapshot` it also uses the per-integration default threshold
rather than a learned one, which is why the `NEW since baseline` section exists:
it tells you the baseline has drifted so you can refresh it.

A rename therefore shows as one `MISSING` on the old id. That is intentional —
something you were expecting did vanish — but if you rename devices often, re-run
`--snapshot` right after to adopt the new name.

## Logs

```bash
journalctl -u tt-ha-watchdog.service -n 50 --no-pager
```

## State

| Path | Purpose |
|---|---|
| `/var/lib/tt-ha-watchdog/baseline.json` | expected inventory and thresholds |
| `/var/lib/tt-ha-watchdog/state.json` | last observed classes, outage state |

Both are disposable. Losing them costs one duplicate mail; losing the baseline
also disables `MISSING` detection until `--snapshot` is re-run.

## Troubleshooting

**"NO BASELINE"** — run `--snapshot` as the service user.

**Everything is SILENT** — the thresholds are too tight for the hardware, or a
polling integration has stopped updating. Check with
`ha_get_state` whether `last_reported` is advancing at all.

**A device keeps showing as MISSING but I only disabled it** — that is expected
for one cycle. Re-run `--snapshot` to drop it from the baseline and it stops
appearing. If you want it monitored again, re-enable the entity in Home
Assistant, then re-run `--snapshot`.

**Exit 1 / "cannot query"** — Home Assistant unreachable from dev1. Confirm
`curl -s "$HA_URL/api/" -H "Authorization: Bearer $HA_TOKEN"` works. Note HA
runs on `192.168.4.85`, a different subnet from the Tuya fleet on
`192.168.1.0/24`.

**Mail not arriving** — check `ttmail` directly; the unit fails rather than
advancing state, so the next run retries.

## Known limits

- `state == unknown` never pages. Some genuinely missing devices can sit in
  `unknown` rather than `unavailable`; they surface via `MISSING` only if they
  were in the baseline.
- The watchdog reports; it never remediates.
- Fixed-IP Tuya entries remain the underlying fragility. See
  [`IP_ALLOCATION_STRATEGY.md`](IP_ALLOCATION_STRATEGY.md).
