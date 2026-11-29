<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: docs/investigations/front-door-lock-trust.md % -->
<!-- %ccm_git_object_id: docs/investigations/front-door-lock-trust.md@237 % -->
<!-- %ccm_git_commit_date: 2026-11-29 12:31:45 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: nov doc update % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
# Front door lock trust — root cause, evidence, and what was built

Investigation date: **2026-11-29**. Instance `hal-mcp` / Home Assistant "HAL".
Subject: `lock.termite_towers` (U-Tec U-Bolt-Pro-WiFi, SmartThings cloud).

> **Why this exists.** On the morning of 2026-11-28 the front door was found unlocked.
> Home Assistant had reported `locked` throughout and raised nothing. The owner's
> requirement is explicit: **notification when the deadbolt is not provably locked**, not
> merely when the door is closed. This file records what actually failed, what the
> hardware can and cannot prove, and the software controls now standing in for the proof
> that the hardware cannot give.
>
> Procedure lives in [`../runbooks/front-door-lock-assurance.md`](../runbooks/front-door-lock-assurance.md).
> Live status and next steps live in [`../status/active-context.md`](../status/active-context.md).

---

## 1. The incident

Recorder history for `lock.termite_towers`, significant changes only, five-day window:

| From | To | Gap | What HA recorded |
|---|---|---|---|
| 2026-11-27 17:55:07 | 2026-11-28 11:16:52 | **17 h 21 m** | **nothing at all** |

There is **no `unlocked` state anywhere in five days of history**. The door was opened and
the lock state never moved.

The cause was a **silently dead SmartThings device subscription**. The SSE stream stayed
open and emitted a `welcome` heartbeat roughly every 60 s, so nothing errored and nothing
went unavailable — it simply delivered no device events. A config-entry reload restored
delivery, replacing subscription `c65f24ed…` with `336d8753…`.

This is the failure mode that matters: **a state that has stopped updating is
indistinguishable from a state that is fine.** Every control that existed at the time
depended on `lock.termite_towers` transitioning to `unlocked`, so all of them were blind
at once.

A second, independent gap: **no automation, script or scene had ever called `lock.lock`.**
The front door was only ever locked by hand.

---

## 2. What the hardware can report

| Entity | Meaning |
|---|---|
| `lock.termite_towers` | `locked` / `unlocked` / `unavailable` — the cloud's belief |
| `sensor.termite_towers_battery` | lock battery percentage |

Measured 2026-11-29 via `ha_get_device(entity_id="lock.termite_towers")`:

- device `129712ec6dd2c06bcb936a4fb1ab51f3`, manufacturer **U-Tec**, model
  **U-Bolt-Pro-WiFi**, firmware `01.44.0023`, area `entry`
- integration `smartthings`, config entry `01JSAR4Q5YTB1WK17CJZGPH35F` (title `Home`)
- **exactly two entities**. `supported_features: 0`

There is **no** tamper entity, **no** door-position entity, **no** jam/jam-state entity
and no `lockCodes` entity. The lock is reached **only through the SmartThings cloud** —
there is no local radio path.

Consequence: the entire question "is the deadbolt engaged?" is answered by one bit that
the same cloud produced, and that cloud already returned `locked` for 17 hours while the
door was open. **No amount of YAML makes that bit trustworthy.** Software can make it
fresher, cross-checked, and make its absence loud. It cannot make it a measurement.

---

## 3. Empirical finding — the entity is push-only

The design assumption worth testing was "we can poll it". Tested directly:

```
lock=locked | epoch=1795963785.272584 | now_epoch=1795970914 | age_s=7129
  → homeassistant.update_entity on lock.termite_towers → "Successfully executed"
lock=locked | epoch=1795963785.272584 | now_epoch=...        | age_s=7291
```

`last_updated` **did not advance**. Only the elapsed-time arithmetic grew, by exactly the
wall-clock interval.

A full `homeassistant.reload_config_entry` **does** force a fresh read: `sensor.front_door_last_sync`
dropped to `0` immediately afterwards.

Three consequences, and they determine the whole architecture:

1. **`last_updated` is not a "the device reported" signal.** It is a "HA last successfully
   talked to the cloud" signal — and only because something forced it.
2. **The existing 6-hourly resubscribe is the poll.** `automation.smartthings_subscription_self_heal`
   is not merely a subscription refresh; it is the only guaranteed fresh read of the lock.
3. **A reload cannot be scoped to one entity.** `homeassistant.reload_config_entry`
   targeted at `lock.termite_towers` reloads the whole SmartThings `Home` entry, so every
   SmartThings device blips. That cadence cost is why the interval is 6 hours and not
   minutes.

---

## 4. Why the 12-hour staleness check was dead code

`binary_sensor.front_door_lock_feed_stale` was created 2026-11-28 with:

```
{{ (now() - states.lock.termite_towers.last_updated).total_seconds() > 43200 }}
```

Every config-entry reload writes `unavailable` then `locked`, and **every write refreshes
`last_updated`**. With a reload every 6 hours, the age of `last_updated` is capped at
~6 h, so a 43,200 s threshold is mathematically unreachable. The sensor could never turn
`on`; `automation.lock_feed_stale_alert` had `last_triggered: null` since creation,
confirming it empirically.

**A green lamp wired to nothing** — the same failure shape as the original incident, in
the control built to catch it.

Changed to **7 hours (25,200 s)**, where the transition means exactly one actionable
thing: *the 6-hourly resubscribe did not run, so nothing is forcing a fresh read.*
Evidence from history that reloads do land on schedule: `unavailable → locked` pairs at
local 00:00:01 and 06:00:01 on 2026-11-29.

It would additionally have **false-alarmed** on quiet days before the self-heal existed —
pre-heal gaps of 13 h, 24 h and 17 h appear in history whenever nothing happened.

---

## 5. What was built

Assurance grades, so "locked" stops being a single undifferentiated claim:

| Grade | Definition | Silent allowed? |
|---|---|---|
| **A1 verified engaged** | physical witness confirms the bolt is thrown, cloud agrees | yes |
| **A2 cloud-locked** | cloud says `locked`, synced within 7 h, no physical witness | whisper only |
| **A3 contradiction** | cloud says `locked`, physical witness says not thrown (a jam) | **loud** |
| **A4 cannot confirm** | unavailable, stale, command unverified | **loud** |

**Today the best achievable is A2.** A1 and A3 are unreachable without a second sensor,
so the system is built to be loud about that gap rather than to imply it is closed.

### Truth and freshness

| Entity / automation | Role |
|---|---|
| `sensor.front_door_last_sync` | minutes since last successful cloud sync |
| `sensor.front_door_trust` | grade: `locked_cloud_only` / `unlocked` / `unavailable` / `stale` |
| `binary_sensor.front_door_lock_feed_stale` | `on` after 7 h with no cloud contact |
| `automation.smartthings_subscription_self_heal` | reloads the entry every 6 h — unchanged, and now known to be the poll |

### Verification

| Entity | Role |
|---|---|
| `script.front_door_verify` | single answer to "is it locked now?". Optional forced reload, locks if unlocked, and on a confirmation timeout **reloads to separate a silent feed from a bolt that never moved**, then raises the ladder |
| `automation.front_door_auto_lock` | 23:00 / 01:00 / 20-min left-unlocked. `lock.lock` is **unconditional**, so a frozen state cannot suppress the command; then verify |
| `automation.front_door_night_verify` | reload-backed authoritative sweeps 23:15 and 01:15; cheap re-check 02:00 |

The unconditional command is the load-bearing part: on 2026-11-27 a stale `locked` would
still have locked the door, because the decision never consulted the state.

### Alerting

| Entity | Role |
|---|---|
| `script.front_door_alarm` | loud push on the **default** channel *and* the **alarm** channel, optional Echo announcement, then repeats every 10 min × 6 across phone, tablet, second phone and Echo until acknowledged |
| `automation.front_door_alert_ack` | consumes the `FRONTDOOR_ACK` action → `input_boolean.front_door_alert_ack` + `input_datetime.front_door_ack_at` |
| `automation.door_unlocked_too_long` | 2-min unlocked alert with a matching all-clear |
| `automation.front_door_health_watchdog` | 01:10 asserts the auto-lock ran; every 6 h asserts the resubscribe ran; alerts if any front door automation is switched off |
| `automation.front_door_weekly_test` | Sunday 10:00 exercise of every channel plus the ack action |

Two deliberate choices worth keeping:

- **Two notification channels for the first push.** The default channel always exists, so
  a mistyped or missing Android channel cannot silently swallow the alert; the alarm
  channel rides alongside it to defeat Do Not Disturb.
- **Repeats stop only on human acknowledgement**, never on a timer. Acknowledging proves
  the alert reached a person; it never proves the door is locked.

---

## 6. Verification evidence, 2026-11-29

| Check | Result |
|---|---|
| `homeassistant.update_entity` | `last_updated` unchanged → push-only confirmed |
| `homeassistant.reload_config_entry` | `sensor.front_door_last_sync` → `0` → reload forces a real read |
| `script.front_door_verify` with `force_reload: true` | `stopped/finished` in **26.3 s**, no alarm — reload, 25 s settle, fresh read, pass |
| `automation.front_door_weekly_test` run manually | all four channels accepted at `16:58:45Z`: `notify.sm_s911w`, `notify.pixel_8`, `notify.sm_x510`, `notify.iphone`; Echo announce path invoked |
| `FRONTDOOR_ACK` event | ack boolean `on`, `input_datetime.front_door_ack_at` = `11:58:57`, active flag cleared; flag then reset to `off` so a real alarm is not pre-acknowledged |
| Sensors | `front_door_trust` = `locked_cloud_only`, `front_door_last_sync` live, `front_door_lock_feed_stale` = `off` |
| Automations | all eight `on`: auto-lock, night-verify, alert-ack, health-watchdog, weekly-test, unlocked-too-long, feed-stale-alert, subscription-self-heal |

**Unverified:** that a banner actually appeared on each of the four devices. `notify.send_message`
accepted by HA and handed to the app integration is not the same as a visible notification,
and an OS that suppresses the alarm channel is indistinguishable from a door that never
opened. The Sunday test exists to close that gap; it has not yet run on schedule.

---

## 7. What this still cannot do

1. **No proof of an engaged bolt.** Best case is A2. A cloud `locked` with an unthrown bolt
   is invisible here.
2. **Blind window up to 6 h** between resubscribes. The night auto-lock still commands the
   lock unconditionally through it, so the door gets locked while HA is blind — the
   *knowledge* of it arrives at the next reload.
3. **The command path is fire-and-forget at the cloud level.** An API that accepts
   `lock.lock` while the device is offline or the bolt binds returns no confirmation. The
   verify script converts that into a timeout and an alert — an inference, not a
   measurement.
4. **Whole-entry reloads blur everything.** No targeted reload exists.
5. **HA is a single point of failure.** If HA is down at 02:00, nothing fires.
6. **Corroboration is deliberately unimplemented.** The labels
   `corroborate_target_frontdoor` and `corroborate_source_frontdoor` exist and no automation
   consumes them. The rule they describe needs a **door-use** signal; raw Ring motion is
   not one, because a passer-by triggers it while the lock legitimately stays silent, which
   would produce constant false "feed is dead" alarms. This is why it waits for hardware.

---

## 8. Open work

1. **Hardware witness — the only route to A1 and A3.** A door-position contact sensor plus
   a deadbolt witness (recessed jamb sensor at the bolt line, or a magnet on the interior
   thumb-turn), both on the existing Zigbee2MQTT mesh. Note the sibling doc
   [`../../hams/docs/zigbee-door-sensor-rollout.md`](../../hams/docs/zigbee-door-sensor-rollout.md):
   all four SONOFF contacts are already spent and the front door has never had one.
   Once fitted: label both `witness`, label the door sensor `corroborate_source_frontdoor`,
   implement the corroboration rule, and extend `sensor.front_door_trust` with `verified`
   and `jam`.
2. **Probe the SmartThings device profile** for `tamper`, `doorState` or `lockCodes` before
   buying anything. A profile change on the U-Tec side would be free; if the profile lacks
   them this is a dead end.
3. **Vendor-path redundancy (manual, owner action):** SmartThings app push on *unlocked*,
   the lock's own native auto-lock timer, and phone permission for the alarm channel.
   A second software path that survives HA being down.
4. **External dead-man.** Nothing inside HA can report its own death. An outside pinger
   (healthchecks.io, uptime-kuma on other hardware, a cron on another machine) hitting a
   webhook and alerting on silence is the minimum.
5. **The weekly test has not yet run on schedule.** Sunday 2026-11-29 10:00 predates its
   creation, so the first scheduled run is 2026-12-06.
