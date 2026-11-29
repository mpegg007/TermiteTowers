<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: plans/hal-diagnosis-2026-11-09.md % -->
<!-- %ccm_git_object_id: plans/hal-diagnosis-2026-11-09.md@237 % -->
<!-- %ccm_git_commit_date: 2026-11-29 12:31:45 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: nov doc update % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
# HAL + device diagnosis — 2026-11-09

**Status:** diagnosis only. Nothing has been changed, restarted, reconfigured or repaired.
**Default first action for every finding below is: wait.** Fixes are listed at the end, gated
behind explicit approval, and are deliberately *not* the recommended next step.
**Captured:** 2026-11-09 22:00 UTC / 17:00 EST, against `core-2026.11.0` on HAOS 18.4.

---

## 1. Verdict in one paragraph

The insulin automations are not flaky because of IP drift. They are broken because the
downstairs fridge — which is the **single person-identifying signal** for the whole morning
chain — has been `unavailable` since **2026-11-07 13:19**, and the older of the two fridge
triggers is the *only* trigger on the automation that actually switches the house to daylight.
Layered on top of that, the arm time for the identity latch drifted to **07:19** this morning,
which is **after** the morning macro's `05:00–07:00` window closed, so the macro was silently
skipped. IP drift is real, but it is a **separate, second-order problem** hitting a different
set of devices — the Red Lady bulb, the L40 vacuum and Plex — none of which are on the critical
path for insulin. There is also a genuine, unexplained DNS-resolution failure pattern affecting
several cloud integrations, and the DHCP reservation table in the Kea database disagrees with
what is actually on the wire.

---

## 1a. Confirmed — Kea's scope boundary

**Your statement is correct: Kea serves `192.168.1.0/24` and does not assign addresses on the
`.4` network.** Four independent lines of evidence:

1. **Configuration.** Both Dhcp4 configs define exactly one `subnet4` — `id: 1`,
   `subnet: "192.168.1.0/24"`, pool `192.168.1.200 - 192.168.1.249`, `routers: 192.168.1.1`,
   `broadcast-address: 192.168.1.255`
   (see [`tt-kea-dhcp4-dev1.conf`](../wiki/infra/dhcp/configs/kea/tt-kea-dhcp4-dev1.conf:112)
   and [`tt-kea-dhcp4-dev1-nodb.conf`](../wiki/infra/dhcp/configs/kea/tt-kea-dhcp4-dev1-nodb.conf:74)).
   The listener is bound to `interfaces: ["eno1"]` only.
2. **No `.4` anywhere in the server config set.** A search of `wiki/infra/dhcp` for `192.168.4`
   returns hits **only** in [`simple-network-scan.py`](../wiki/infra/dhcp/scripts/management/simple-network-scan.py:48)
   and [`network-discovery.py`](../wiki/infra/dhcp/scripts/management/network-discovery.py:48) —
   two *scanner* scripts that probe both networks by design. Scanners report; they do not serve.
3. **Live lease history.** `dhcp_history.lease_events` for the current Kea server `monolith`:
   **2,029,930 events** between 2025-09-26 and 2026-11-09 22:39 — **zero** on `192.168.4.x`, and
   all 2,029,930 on `192.168.1.x`. Last event is 7 minutes old, so this is the live stream.
4. **The one apparent exception is noise.** The decommissioned `ttdi3-u24-s2501` (last event
   2025-10-22) shows **2** events out of 467,837 claimed `.4` — 0.0004 %, consistent with log
   parse artefacts, not allocations.

Structurally Kea *cannot* answer a `.4` client: it is bound to `eno1` with a single
`192.168.1.0/24` subnet, so a request from that network gets no offer at all.

`dhcp_history.active_devices` agrees: 35 devices, **0** on `.4`, 35 on `.1`.

### What this means for my earlier finding

**I had this wrong in the first draft, and the correction matters.** I wrote that the Kea DB was
"internally inconsistent" because `dhcp4_subnet`, `dhcp4_pool` and `lease4` were empty while 62
reservations existed. That was my misreading, not a defect:

| Table | Why it is empty / full |
|---|---|
| `kea.dhcp4_subnet`, `kea.dhcp4_pool` | subnet and pool come from the **JSON config**, not Postgres |
| `kea.lease4` | `lease-database: memfile` → leases live in `/var/lib/kea/kea-leases4.csv` |
| `kea.hosts` — 62 rows | this is the **only** thing Postgres is used for: `hosts-database: postgresql` |

So the 62 reservations are complete and authoritative, and nothing is being ignored. **F3 below
is corrected accordingly.**

### The consequence that does matter

Kea hands out `domain-name-servers: 192.168.1.10, 192.168.1.1`, but HAL reports
`192.168.4.10` — a DNS server Kea never serves. Combined with HAL's default route being on
`192.168.4.0/22`, this means **HAL is not Kea-managed at all**. It is configured outside Kea's
authority, on a network Kea does not serve.

And the documented never-change pin, `192.168.1.85`, **has no reservation in `kea.hosts`** —
the `.84` and `.100` rows are adjacent, `.85` is simply absent.

## 1b. Entity reality — no, the devices are not all online

**Owner clarifications recorded:** `.4` is the eero and is not managed by Kea; `.1` is Kea-managed;
devices legitimately exist on both; HAL is hardcoded on both MACs and works fine across both; and
reservations are not always made for new `.1` devices by choice. All of that is accepted, and it
collapses most of the addressing theory: **IP drift is not the mechanism behind your flaky
automations.**

### Direct answer

No. **299 entities are `unavailable` right now**, out of 2,330 in the registry — 12.8 %. What I
claimed is narrower and different: *the network layer is not the reason*. Those are two separate
statements and I should not have let them blur.

### The 299, by cluster

Counts are derived by attributing each `unavailable` entity to its integration based on entity
naming and platform; the four largest clusters are exact, the tail is approximate.

| Cluster | Entities | On the LAN? | Actual failure |
|---|---|---|---|
| **Alexa / Echo** (`alexa_devices`) | ~129 | n/a — cloud | `Too Many Requests`, 29 occurrences + 19 malformed pushes |
| **Dreame vacuums** (`dreame_vacuum`) | ~114 | **YES** — L40 scanned every 2 min, last 2026-11-09 18:55 | cloud API read timeouts, `code 80001` |
| **Plex** (`plex`) | 15 | **not measurable** | DNS resolve of `*.plex.direct` fails |
| **LG ThinQ fridge** | 10 | no — cloud-only, device has no MAC in the registry | offline since 2026-11-07 13:08 |
| **uptime_kuma** (WAP1) | 10 | monitor no longer exists | `stale_restored` |
| **tuya_local** | 9 | mix — see below | protocol handshake, not addressing |
| **other** (updates 4, three_gang 3, music_assistant 2, samsung_tv 1, energy 1, LG webOS 1) | ~12 | mixed | `stale_restored` / entity removed |

For auditing, the same 299 by domain: `sensor` 56, `select` 92, `switch` 38, `media_player` 26,
`button` 21, `notify` 19, `binary_sensor` 13, `number` 15, `event` 5, `time` 4, `update` 4,
`todo` 3, `light` 2, `lock` 1.

### The decisive test: is the device on the network?

| Device | LAN last-seen (`watchyourlan.now`) | Integration says | Conclusion |
|---|---|---|---|
| Dreame L40 | **2026-11-09 18:55**, polled every ~2 min | ~114 entities unavailable | physically present, **cloud/API is the fault** |
| Panel light `.107` | 2026-11-09 08:31 | Tuya `901 Unable to Connect` | present, **protocol/local-key is the fault** |
| tl.Mister.P `.191` | 2026-11-09 16:53 | Tuya `905 Device Unreachable` | present, **protocol is the fault** |
| Red Lady `.202` | 2026-11-09 16:59 single MAC | Tuya `905` | present, **protocol is the fault** |
| Front bench `.101` | **2026-11-04 22:56** — 5 days stale | `setup_retry` | **genuinely absent** |
| Refrigerator | no MAC at all | all 10 entities down | **cloud-only device, offline** |

So of the whole estate, exactly **one** device cluster (front bench, and the fridge) is actually
missing from the network. Everything else that is red is on the network and failing at a higher
layer — cloud API, rate limit, or protocol handshake.

### Corrections this forces

- **F3 is downgraded.** "IP drift" is largely a non-issue: unreserved-in-pool is your normal
  practice and `.202` is currently held by one MAC, last-seen today. The only residual hazard is
  specific — `tuya_local` stores a **raw IP** in its config, so it cannot follow a device that
  moves, whereas everything else here recovers on its own.
- **F4 is downgraded to non-finding.** Dual-homing across `.4` and `.1` is deliberate and works.
- **F5 is weakened.** `.4`-side DNS is intentional. The `Errno -3` errors are still real in the log
  and still worth watching, but "wrong nameserver" is not an explanation.
- **Measurement caveat I must state:** `watchyourlan` only scans `192.168.1.0/24`. Its `.4` rows
  are frozen at ~June, so a stale `.4` timestamp is **absence of measurement, not evidence of a
  dead host**. My earlier "Plex points at a stale address" claim rests on that gap and is
  unproven. Also, `watchyourlan.history` appears to write a snapshot row per scan (all seven MACs
  I sampled show an identical 1,418 sightings), so only `watchyourlan.now` is usable as
  last-seen.

### Revised bottom line

Your network is fine and your addressing instinct was right to question but not the cause. **The
insulin chain fails for the reason in sections 2–4 — one dead signal with no fallback and a window
mismatch — and the rest of the red is cloud integrations, not devices.**

---

## 2. The morning chain, as configured

```mermaid
flowchart TD
    FD[Fridge door binary_sensor] --> A1[matt-insulin-trip-arm]
    KP[Kitchen presence 60 s] --> A1
    A1 --> IB[input_boolean matt_insulin_trip]
    IB --> M1[matt-morning-macro-auto]
    IB --> SH[matt-shower-detected]
    MB[sink presence] --> M1
    HUM[sink humidity above 65] --> SH
    M1 --> OUT[M bathroom macro greeting and LBC]
    SH --> SD[matt_shower_done and matt_shower_today]
    SD --> R1[matt-daylight-on-insulin-return]
    FD --> R1
    R1 --> SC[scene.daytime]
    SD --> R2[matt-office-daytime-after-shower fallback]
    R2 --> SC
    RESET[midnight reset] --> IB
```

Read the diagram and the failure is structural, not incidental:

| Automation | Triggers | Gates | Effect |
|---|---|---|---|
| [`matt-insulin-trip-arm`](automation.matt_insulin_trip_arm) | fridge door `to: on` **or** kitchen presence 60 s | time `04:30–09:00` | sets `input_boolean.matt_insulin_trip` |
| [`matt-morning-macro-auto`](automation.matt_morning_macro_auto) | sink presence | `05:00–07:00`, insulin trip on | greeting + LBC |
| [`matt-shower-detected`](automation.matt_shower_detected) | sink humidity `> 65` | `05:00–09:00`, insulin trip on | sets shower done + shower today |
| [`matt-daylight-on-insulin-return`](automation.matt_daylight_on_insulin_return) | **fridge door only** | insulin trip on, shower today on, `05:00–11:00` | applies `scene.daytime` |
| [`matt-office-daytime-after-shower`](automation.matt_office_daytime_after_shower) | office presence 5 s | shower done on, `08:00–12:00` | applies `scene.daytime` |

Two structural weaknesses, independent of the broken fridge:

1. **One signal, no fallback.** `matt-daylight-on-insulin-return` has exactly one trigger and
   no alternative. `matt-insulin-trip-arm` *does* have a documented fallback trigger; the
   return automation does not. When the fridge is gone, daylight has no primary path.
2. **A fixed window against a drifting arm time.** `matt-insulin-trip-arm` can arm any time
   between 04:30 and 09:00, but `matt-morning-macro-auto` only accepts `05:00–07:00`. Any
   morning where the latch lands after 07:00 is a silent no-op. There is no notification for
   that, by design — `mode: single` plus a time condition means "did not run" and "was not
   supposed to run" look identical.

---

## 3. What actually happened today and yesterday

Observed state at 17:00 EST:

| Entity | State | Last changed | Reading |
|---|---|---|---|
| `binary_sensor.refrigerator_door` | `unavailable` | 2026-11-07 13:19:31 | dead for 2.16 days |
| `input_boolean.matt_insulin_trip` | `on` | 2026-11-09 **07:19:54** | armed, but 19 min past the macro window |
| `input_boolean.matt_shower_today` | `off` | 2026-11-07 13:19:16 | untouched by this system since the restart |
| `input_boolean.matt_shower_done` | `off` | 2026-11-07 13:19:16 | same |
| `input_boolean.matt_morning_macro_fired` | `off` | 2026-11-08 00:00 | macro has not fired on Nov 8 or Nov 9 |
| `sensor.mwave_masterbath_sink_humidity` | `55` | 2026-11-09 15:50 | 74 changes in 48 h, reached 72 % — sensor is healthy |

The fridge-door history is unambiguous and worth stating plainly:

- 113 state changes over the 14-day window, **56 discrete door-open events**, 729 s total open time
- last genuine state change: **2026-11-07 13:08:30**
- unavailable for the following 186,673 s (2.16 days) and still unavailable

So the sensor was working *well* until roughly 11 minutes before HAL restarted at
2026-11-07 13:19. **The appliance has been broken for about a week, but the integration link
only died on 2026-11-07.** Those are two different events and they matter separately — the
automations survived most of the week on the fridge sensor, and only lost it two days ago.

The kitchen-presence fallback is what armed the latch this morning at 07:19:54. That is
exactly the fallback the automation's own description says was added for this scenario, and it
worked. It simply fired too late for the macro window. Note the consequence: because the
latch armed *after* the macro window, and because a 60 s kitchen dwell now happens when you
walk past rather than when you open the fridge, **the arm time is no longer correlated with
your routine** — it is correlated with the first sustained kitchen occupancy of the morning.

---

## 4. Findings, ranked

### F1 — Fridge device offline; primary trigger dead on both automations · severity high · confidence high

`lg_thinq` config entry `01JNY53J6F2G9SE3MH9SXFHNF1` reports `loaded`, but all 10 entities of
device `ea1a45e4b98eeaa11d993d05c434f1af` (Refrigerator, LGE `2REF11EIIDAS2`, area kitchen) are
`unavailable`. `binary_sensor.refrigerator_door` gates `matt-daylight-on-insulin-return`
absolutely and arms `matt-insulin-trip-arm` primarily.

There are **zero active repairs**, so this is not a pending re-auth prompt sitting unanswered.
The integration is loaded; the device is not reachable through it.

### F2 — The noon-to-midnight consequence: shower detection has not fired for two mornings · severity high · confidence high

`matt_shower_today` and `matt_shower_done` have not changed since the 2026-11-07 13:19 restart.
Both are written only by `matt-shower-detected`, which needs humidity `> 65` **while**
`matt_insulin_trip` is `on` between `05:00–09:00`. Humidity comfortably exceeded 65 several
times in 48 h (values 66, 67, 68, 69, 70, 71 and 72 all appear in the 48-hour summary), so the
sensor is fine and the gate is what failed. Without `matt_shower_today`, the fridge-return
automation can never satisfy its conditions even if the fridge came back tonight.

This is the finding that best matches your "flakey" description: the chain fails in a
*different place* on different mornings, so it looks random while being deterministic.

### F3 — IP drift is real, but on different devices · severity medium · confidence high

> **Superseded in part by section 1b.** Owner confirms unreserved-in-pool is normal practice, so
> this is a hygiene note, not a fault. The only place it can bite is `tuya_local`, which stores a
> raw IP and cannot follow a device. Read 1b first.

**Corrected — see section 1a.** Kea's Postgres usage is `hosts-database` only, so `kea.hosts`
(all 62 rows) is the complete and authoritative reservation set. Nothing is being ignored.

Cross-referencing `kea.hosts` against the live `watchyourlan.now` scan (105 hosts, newest
2026-11-09 16:59:40) and the hardcoded `tuya_local` `host` options produces one genuine drift
case and two stale-configuration cases:

| Device | Configured / reserved | Actually seen | Verdict |
|---|---|---|---|
| Red Lady RGBCW bulb (`tuya_local`) | `192.168.1.202`, **no reservation**, inside the documented DHCP pool | two different MACs claimed it: `d2:08:34:a9:79:3e` on 2026-05-23 and `f8:17:2d:29:fa:48` on 2026-11-09 | **genuinely drifting** |
| L40 vacuum (`dreame_vacuum`, MAC `70:c9:32:d2:0c:6e`) | **no reservation exists** — `.187` belongs to a *different* MAC `24:18:c6:16:08:3a` (hostname `dreame_vacuum_p2029`); the L40's MAC appears nowhere in `kea.hosts` | leased `192.168.1.203` from the pool on 2026-11-09 | **unreserved and in-pool — drift risk**, not a broken reservation |
| Bosgame / Plex server | reserved as `Bosgame` at `192.168.1.128`, MAC `38:d5:7a:26:28:13` | `plex.direct` resolves to `192.168.4.63` — a network Kea does not serve — unseen since 2026-06-09 | **Plex points at a stale cross-subnet address** |
| tl.bsmt.globe3.frontBenchLights | `192.168.1.101`, reserved | last seen 2026-11-04 22:56 | offline, not drifting |
| Panel light | `192.168.1.107`, reserved | seen 2026-11-09 08:31 | **present but unreachable — not an IP problem** |
| tl.Mister.P bulb | `192.168.1.191`, reserved | seen 2026-11-09 16:53 | present but unreachable — not an IP problem |

Two important negatives that save you work: the Panel light and the Mister.P bulb are both
*on the network at the right address* and still fail with Tuya `901 Unable to Connect` /
`905 Device Unreachable`. Chasing their IPs would be wasted effort. Conversely the Red Lady
bulb is the one device where drift is demonstrated, and it is written to every evening by
`matt-leaves-bathroom` — which is why that automation looks unreliable too.

Also note `192.168.1.202` sits inside the documented dynamic pool `192.168.1.200–.240`
per [`wiki/IP_ALLOCATION_STRATEGY.md`](../wiki/IP_ALLOCATION_STRATEGY.md:42). A device with a
hardcoded address from that range is drifting by construction.

### F4 — HAL is dual-homed across two subnets, one of them legacy · severity medium · confidence medium

```
enp0s3  192.168.4.85/22   enabled, default route
enp0s8  192.168.1.198/24  listed as disabled in the network UI, yet holds an address
nameservers: 192.168.4.10, fd95:6697:e544:1::1, 1.1.1.1
```

[`wiki/IP_ALLOCATION_STRATEGY.md`](../wiki/IP_ALLOCATION_STRATEGY.md:38) pins HAL at
`192.168.1.85` and says **NEVER CHANGE**. Reality is `192.168.4.85` as the default route and
`192.168.1.198` as the secondary. The doc no longer describes the running system.

`watchyourlan` only scans `192.168.1.0/24` — every `192.168.4.x` row is from around June,
including the `eero` at `192.168.4.1`. So the `192.168.4.0/22` side of the house is effectively
unmonitored, and that is the side carrying HAL's default route.

### F5 — DNS resolution failures across multiple unrelated integrations · severity medium · confidence medium

This is the pattern that would justify your IP-drift instinct, but it points at resolution
rather than addressing:

| Integration | Error | Count |
|---|---|---|
| `plex.server` | `Failed to resolve '192-168-4-63....plex.direct'` `[Errno -3] Try again` | 1 |
| `pylitterbot` | `Timeout while contacting DNS servers` for `lr4.iothings.site` | 6 |
| `libreview` | `OSError(101, 'Network unreachable')` | 1 |
| `hass_nabucasa.remote` | `Can't connect to SniTun server ... [Errno -3] Try again` | 5 |

`Errno -3` is `EAI_AGAIN` — a *temporary DNS failure*, not a wrong address. It recurs across
four unrelated services. The first nameserver, `192.168.4.10`, is only reachable via the
`192.168.4.0/22` interface, so any flap on that path degrades name resolution house-wide.
I have not proven the causal link; treat this as a hypothesis worth watching, not a diagnosis.

### F6 — Noise that is not your fault and not IP-related · severity low · confidence high

Grouped because they inflate the error log and make real faults harder to see:

| Source | Symptom | Count |
|---|---|---|
| `alexa_devices` | `CannotRetrieveData('Request failed: Too Many Requests')`, plus 19 malformed push payloads | 29 |
| `honeywell` | `Update of climate.thermostat is taking over 10 seconds` / update-interval overruns / one `401 Key expired?` | 1404 / 811 / 1 |
| `tuya_local` | `901 Unable to Connect`, `905 Device Unreachable` | 499 |
| `dreame_vacuum` | read timeouts, connection closed, `code 80001` device may be offline | 36 |
| `neakasa` | `gateway.hsf.invoke.timeout` | 5 |
| `marketplace` | `There is no manifest.json at custom_components/None/manifest.json` | 2 |

Approximately **90 of the 299 unavailable entities are Alexa/Echo** and about **60 are
Dreame** — those two clusters alone account for half the red in the UI. Neither is related to
the fridge. Alexa is a cloud rate-limit; Dreame is an offline robot.

Two duplicate/ghost integrations also showed up:

- `libreview` has **two** entries — `01KK2AADY2H4V75BGAQJMNQH36` disabled (`region: Standard`)
  and `01M3SQHRX2HCENXZM5T9D22SKW` loaded (`region: CA`). Only `update.libreview_update` exists
  as an entity.
- The log reports `Unable to get manifest for integration librelink: Integration 'librelink'
  not found` — a different, missing integration from the PowerShell monitors in
  [`health/libre/`](../health/libre/MonitorLibreLink.ps1:1).

Given the insulin context, I want to flag those two explicitly but **not act on them**: the
`region: CA` LibreView entry is loaded, and whether it is currently returning readings is
unverified.

### F7 — Specific automation defects, visible in the log · severity low · confidence high

| Automation | Error | Cause |
|---|---|---|
| [`matt-lights-bathroom`](automation.matt_lights_bathroom) | `The radio station is no longer available` | dead `radio_browser` id `6efe216d-bf7e-11e9-8502-52543be04c81` |
| [`matt-leaves-bathroom`](automation.matt_leaves_bathroom) | `Already running` | `mode: single` on a rapid on/off transition, plus it writes `light.red_lady_rgbcw_lightbulb` — the drifting bulb from F3 |
| [`sleep_temp`](automation.sleep_temp) | `TimeoutError` on `climate.set_hvac_mode` | Honeywell 401 / slow-update, per F6 |

Both bathroom automations trigger on a **`device_id`** (`f5232c8a835c43e9cdea4d35b7d633b0`)
rather than an `entity_id`. Device triggers are opaque, break silently on re-pairing, and are
unreadable when auditing — worth noting for later, not today.

---

## 5. What I am *not* claiming

Stated explicitly so this document is not over-read:

- **I cannot reach the network from here.** Everything about IPs comes from the Kea tables,
  `watchyourlan.now`, HAL's own adapter list and the `tuya_local` host options. I have not
  pinged, scanned or connected to any device.
- **Withdrawn:** an earlier draft said the Kea database might not be authoritative. It is —
  `kea.hosts` is the live `hosts-database` for `monolith`. The empty subnet, pool and lease
  tables are expected behaviour, per section 1a.
- **I have not identified what serves `192.168.4.0/22`.** Kea does not (confirmed). The eero at
  `192.168.4.1` is the likely candidate, but that is inference.
- **F4's causal link to F5 is a hypothesis.** Dual-homing plus a legacy-subnet resolver is
  suggestive, not proven.
- **The 2026-11-07 13:19 restart is not explained.** It coincides exactly with the fridge going
  unavailable and Core reporting `2026.11.0`, so a Core update is the obvious candidate, but I
  have not verified that from the log.
- **I have not verified LibreView is actually delivering glucose readings.**
- **`0` active repairs does not mean nothing is wrong** — it means nothing has been promoted to
  a repair issue. Four repair issues exist and are dismissed, three of them stale SmartThings
  deprecations from 2025.

---

## 6. Recommended first action: wait

This is the default and it is a real recommendation, not a formality. Three reasons:

1. **The insulin path is already human-covered.** You have moved to a pen in the bathroom, which
   removes the dependency on the fridge entirely. The automation is now redundant rather than
   broken-critical, so there is no time pressure to touch it.
2. **The fridge outage is 2.16 days old, not a week.** The automations worked for most of the
   week you were without the fridge. Fixing the automations to match a *temporarily* broken
   fridge risks encoding the workaround permanently. Waiting until the fridge is repaired or
   replaced tells you which failure was real.
3. **Several findings are self-clearing.** Alexa's `Too Many Requests` is a rate-limit backoff.
   Dreame's `80001` is an offline robot. DNS `EAI_AGAIN` may settle. Re-running this diagnosis
   in a few days separates the transient from the structural for free.

### Observation plan — read-only, no changes

| # | Watch | Why | How |
|---|---|---|---|
| O1 | Does `binary_sensor.refrigerator_door` return on its own | distinguishes device-offline from integration-broken | check state + `lg_thinq` entry, no reload |
| O2 | Does `input_boolean.matt_insulin_trip` arm before or after 07:00 each morning | quantifies F2's window mismatch | daily state read at ~07:30 |
| O3 | Do `matt_shower_today` / `matt_shower_done` ever change again | proves whether shower detection is gated out or dead | daily state read |
| O4 | Does the `Errno -3` pattern persist | separates transient DNS from structural | `ha_get_logs` source `system`, search `Try again` |
| O5 | Do Alexa / Dreame clusters self-recover | confirms rate-limit and offline-robot reads | unavailable-state count by domain |
| O6 | Does `192.168.1.202` change MAC again | confirms F3 drift with a second data point | `watchyourlan.now` query on that IP |

A single useful aggregate to re-run later:

```sql
-- devices whose current IP has been held by more than one MAC
SELECT "IP", COUNT(DISTINCT "MAC") AS macs
FROM watchyourlan.history GROUP BY "IP" HAVING COUNT(DISTINCT "MAC") > 1
ORDER BY macs DESC;
```

---

## 7. Fixes, if and when you want them

**None of these is recommended today.** Ordered by "structural truth" rather than urgency, and
each is separately approvable.

<details>
<summary><b>Tier A — make the automation honest about the fridge being optional</b></summary>

- Give `matt-daylight-on-insulin-return` a second trigger or an OR-condition on a
  person-specific signal, mirroring the fallback that `matt-insulin-trip-arm` already has.
- Widen or parameterise `matt-morning-macro-auto`'s `05:00–07:00` window, or replace the fixed
  window with "within N minutes of the latch arming" — the real intent is *first morning
  bathroom visit after the identity signal*, not *before 07:00*.
- Decide the long-term design: either the insulin chain keys off a bathroom-scoped signal now
  that the pen lives there, or it is retired and `scene.daytime` is driven by the office
  fallback alone. **This is a design decision for you, not a config edit.**
- Add a failure signal — a persistent notification when the latch arms outside the macro
  window. Silent no-ops are the actual defect.

</details>

<details>
<summary><b>Tier B — stop the demonstrated IP drift</b></summary>

- Give the Red Lady bulb a fixed address in `192.168.1.150–.199` **with** a Kea reservation, then
  update its `tuya_local` host option in the same change.
- Reconcile the L40 vacuum: reservation says `.187`, the wire says `.203`.
- Repoint Plex, or fix `plex.direct` resolution. **Unproven** — the only evidence is that the
  `.4` address has not been scanned since June, and `watchyourlan` does not scan `.4` at all.
  Verify reachability before touching anything.
- Optional hygiene: the L40 leases `.203` dynamically with no reservation, which is your stated
  normal practice. Add a reservation only if you want its IP stable.
- Delete or reassign the stale `.187` reservation still held by `24:18:c6:16:08:3a`
  (`dreame_vacuum_p2029`) — the device that name refers to is not on that MAC.
- Add a reservation for `192.168.1.85`. The documented never-change pin for HAL has **no**
  entry in `kea.hosts`.
- Identify whatever serves `192.168.4.0/22` and decide whether it should. Anything on that
  network — HAL's default route included — is outside Kea's control.

</details>

<details>
<summary><b>Tier C — reduce noise so real faults are visible</b></summary>

- Replace the dead `radio_browser` station id in `matt-lights-bathroom`.
- Convert the two bathroom automations from `device_id` triggers to `entity_id` triggers.
- Either fix or disable the two `libreview` entries so there is exactly one source of truth.
- Honeywell `401 Key expired?` needs a re-auth — that one is likely to become a real problem
  since `sleep_temp` depends on it.
- Decide whether the Alexa and Dreame clusters should stay enabled while they are down.

</details>

<details>
<summary><b>Tier D — correct the documentation drift</b></summary>

- [`wiki/IP_ALLOCATION_STRATEGY.md`](../wiki/IP_ALLOCATION_STRATEGY.md:38) states HAL is
  `192.168.1.85` and **NEVER CHANGE**; reality is `192.168.4.85` default plus `192.168.1.198`.
- The same doc reserves `192.168.1.100–.110` for VOIP, but roughly a dozen `tuya_local` devices
  live there.
- `watchyourlan` is not scanning `192.168.4.0/22`, so half the estate is unobserved.
- The doc's own `PORTS_STRATEGY.md` cross-reference is already marked as missing.

</details>

---

## 8. Decisions I need from you

1. **Which failure is yours?** — the insulin workflow has *already* been replaced by a pen in
   the bathroom. Do you want the automations repaired to match the new routine, or frozen as-is
   until the fridge is back and then re-assessed?
2. **Is the fridge coming back?** Repair, replacement, or gone for good? That decides whether
   F1 is a device fault to wait out or a signal to design out.
3. ~~Two subnets or one?~~ **Answered — closed.** `.4` is eero, not Kea; HAL is hardcoded on both
   MACs and works across both. No action implied.
4. **How noisy is too noisy?** If ~129 Alexa entities and ~114 Dreame entities are acceptable
   background, Tier C is cosmetic. If you use the unavailable count as a health signal, it is
   currently useless as one — 293 of the 299 are those two clouds plus Plex, and only the front
   bench and the fridge are genuinely absent from the network.
