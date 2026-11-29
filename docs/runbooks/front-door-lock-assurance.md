<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: docs/runbooks/front-door-lock-assurance.md % -->
<!-- %ccm_git_object_id: docs/runbooks/front-door-lock-assurance.md@237 % -->
<!-- %ccm_git_commit_date: 2026-11-29 12:31:45 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: nov doc update % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
# Runbook — front door lock assurance

Scope: proving the front door deadbolt is locked, and acting on the alerts when it is not.
Root cause, evidence and design rationale: [`../investigations/front-door-lock-trust.md`](../investigations/front-door-lock-trust.md).

**The one thing to understand before changing any of this:** `lock.termite_towers` is
**push-only**. `homeassistant.update_entity` does nothing to it; a config-entry reload is
the only way to force a fresh read. "Locked" means "the SmartThings cloud last said
`locked` and HA talked to that cloud within the last 7 hours" — nothing more.

---

## 1. The controls

| Entity | What it is |
|---|---|
| `sensor.front_door_trust` | grade: `locked_cloud_only` / `unlocked` / `unavailable` / `stale` |
| `sensor.front_door_last_sync` | minutes since HA last successfully synced with the lock cloud |
| `binary_sensor.front_door_lock_feed_stale` | `on` after **7 h** with no cloud contact |
| `script.front_door_verify` | the single "is it locked now?" check |
| `script.front_door_alarm` | the escalation ladder |
| `automation.front_door_auto_lock` | 23:00 / 01:00 / 20-min left-unlocked, unconditional lock then verify |
| `automation.front_door_night_verify` | 23:15 and 01:15 reload-backed sweeps, 02:00 re-check |
| `automation.door_unlocked_too_long` | 2-min unlocked alert + all-clear |
| `automation.lock_feed_stale_alert` | 7 h no-contact alert + recovery |
| `automation.front_door_health_watchdog` | 01:10 auto-lock audit, 6-hourly resubscribe audit, switched-off audit |
| `automation.front_door_alert_ack` | handles the Acknowledge button |
| `automation.front_door_weekly_test` | Sunday 10:00 channel + ack test |

Read-only state: `input_boolean.front_door_alert_active`, `input_boolean.front_door_alert_ack`,
`input_datetime.front_door_ack_at`.

---

## 2. Alert → action

### "The front door has been UNLOCKED for more than 2 minutes"

1. **Look at the door.** A physical check beats every sensor in this runbook.
2. If it is locked already, it was a transient; the all-clear clears itself when the lock
   next reports `locked`.
3. If it is unlocked, lock it by hand, then confirm `lock.termite_towers` reads `locked`.

### "The door still reports UNLOCKED after a lock command and a fresh cloud resubscribe"

The serious one. The command reached the cloud and the bolt did not report engaged.

1. Inspect for a **jam** — bolt hitting the strike plate, door swollen, deadbolt obstructed.
2. Check `sensor.termite_towers_battery`. A weak battery is the usual non-malicious cause of
   a bolt that will not throw.
3. Lock it by hand, then reload the SmartThings integration (below) and re-read
   `sensor.front_door_trust`.

### "Home Assistant has had no contact with the front door lock cloud for over 7 hours"

The 6-hourly resubscribe did not run.

1. Check `automation.smartthings_subscription_self_heal` is `on` and read its last trace.
2. Force a resubscribe by hand (below).
3. Confirm `sensor.front_door_last_sync` returns to single digits.

### "Front door lock feed was silent" — informational, not an alarm

The lock only confirmed after a resubscribe. Delivery had stopped; it is now repaired and
the door is locked. Nothing to do, but treat it as the early warning that the vendor feed
is flaky and note the date.

### "One of the front door automations is switched off"

Something was turned off — by a person or a restore. Re-enable it and check *why* it was
off before leaving it on. The watchdog deliberately names which one.

### "The 01:00 auto-lock has not fired in the last 90 minutes"

Either the automation is disabled, or the lock cloud was unreachable at 01:00. The 01:15
night verify runs the same work independently, so a door still locked at 01:15 with this
alert means the *automation* is the fault, not the door.

### "Front door alert acknowledged"

Escalation stopped. It confirms the alert reached a person. **It does not confirm the door
is locked** — check the door, then `sensor.front_door_trust`.

### "FRONT DOOR — STILL UNACKNOWLEDGED"

The ladder ran for a full hour with no acknowledgement. Treat as: the notifications are not
reaching anyone. Verify channels with the weekly-test procedure below before trusting
night alerts again.

---

## 3. Procedures

### Force a resubscribe (fresh authoritative read)

```
Home Assistant → Settings → Devices & Services → SmartThings "Home" → ⋯ → Reload
```

Or programmatically, `homeassistant.reload_config_entry` targeted at
`lock.termite_towers`. **This reloads the entire SmartThings `Home` entry**, so every
SmartThings device blips for a second or two. That is expected.

Confirm it worked: `sensor.front_door_last_sync` should drop to `0`–`1`.

**`homeassistant.update_entity` does not work here.** It returns success and changes
nothing. Do not use it as a probe.

### Manual verification

```
script.front_door_verify   force_reload: true   relock: true
reason: "manual check <who/why>"
```

Runtime is about 26 s (reload + 25 s settle + read + evaluate). Failure raises the ladder
automatically, so a manual run that ends silently is a pass.

Use `force_reload: false` when a 6-hourly reload already happened recently and only a state
and freshness check is needed.

### Interpret `sensor.front_door_trust`

| State | Meaning | Act? |
|---|---|---|
| `locked_cloud_only` | cloud says locked, synced within 7 h | no |
| `unlocked` | cloud says unlocked | **yes** |
| `unavailable` | lock entity is gone | **yes** |
| `stale` | cloud says locked but older than 7 h | **yes** — resubscribe |

There is no `verified` state yet. When the hardware witness lands, `verified` and `jam`
are added and only `verified` should be silent.

### Reset the acknowledgement flag

Normally self-clearing: `script.front_door_alarm` turns it off at the start of every new
episode. Reset by hand only after testing:

```
input_boolean.turn_off → input_boolean.front_door_alert_ack
```

### Weekly channel test

Runs Sunday 10:00. If it does not visibly arrive on the phone:

1. Re-register the HA mobile app integration on that device.
2. Confirm the phone allows the **alarm stream** channel for the app and that battery
   optimisation is off for it.
3. Re-run `automation.front_door_weekly_test` (Run actions) and tap **Acknowledge** to
   prove the ack path too.

An alert nobody receives is indistinguishable from no alert at all.

---

## 4. Vendor-path steps (owner action, cannot be automated)

These create a second software path that still works if Home Assistant is dead:

1. **SmartThings app** → lock device → notifications: enable *unlocked* events.
2. **SmartThings / U-Tec app** → lock settings → enable the lock's **own native auto-lock**
   timer (30–60 s). Re-engages the deadbolt with zero HA involvement.
3. **Phone** → HA app → allow the alarm channel, disable battery optimisation.

---

## 5. Tuning the two numbers

- **6 h resubscribe interval** — the only forced read. Shortening it means more whole-entry
  reloads and more SmartThings blips; lengthening it widens the blind window. 6 h is the
  current compromise.
- **7 h stale threshold** — deliberately just above the reload interval. Change one only
  with the other, and never set the threshold above twice the interval: that is how the
  original 12 h check became unreachable and useless.

---

## 6. What is still not proven

- Whether the deadbolt is **engaged**. Grade A2 at best until a physical witness exists.
- Whether a notification **reached a device** — only that HA accepted and dispatched it.
- Anything at all while Home Assistant itself is down. No external dead-man exists yet.

Hardware phase and open items: [`../investigations/front-door-lock-trust.md`](../investigations/front-door-lock-trust.md) §8.
