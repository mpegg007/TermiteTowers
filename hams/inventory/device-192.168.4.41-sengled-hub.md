<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: hams/inventory/device-192.168.4.41-sengled-hub.md % -->
<!-- %ccm_git_object_id: hams/inventory/device-192.168.4.41-sengled-hub.md@237 % -->
<!-- %ccm_git_commit_date: 2026-11-29 12:31:45 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: nov doc update % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
# Device 192.168.4.41 — Sengled Element hub

Identification of the unlabelled host that answers `http://192.168.4.41/home.htm` and
was resolving `us-elements.cloud.sengled.com`. Recorded 2026-11-16.

## Verdict

It is a **Sengled (Element) Zigbee/Wi-Fi hub** on the IoT subnet. It is not a rogue
device. The odd web page is the *unfinished Realtek reference firmware* that Sengled's
module ships with, left enabled on port 80 with no authentication.

## Evidence

| Check | Result | Meaning |
|---|---|---|
| MAC | `b0:ce:18:26:f6:9e` (ARP, `192.168.4.10` enp6s0) | — |
| MAC OUI | `B0:CE:18` → *Zhejiang Shenghui Lighting Co.,Ltd* | Sengled's manufacturing arm |
| Segment gateway | `192.168.4.1` → `28:ec:22:db:be:92` = *eero inc.* | Hub is a **Wi-Fi client of the eero mesh** (`192.168.4.0/22`), not wired |
| NetAlertX (`netalertx-dev1`) | same MAC, vendor *Zhejiang shenghui lighting co.,Ltd*, first seen **2026-06-10**, last seen 2026-11-16 21:20 | Present in the LAN inventory for 5+ months; `devName` unset, discovered by `ARPSCAN` |
| DNS client | `192.168.4.41` → `us-elements.cloud.sengled.com` every ~6 s | Sengled Element cloud endpoint |
| HTTP server | `Server: Boa/0.94.14rc21` | Realtek Ameba SDK embedded web server (`Boa` 0.94.14rc21, ~2002) |
| Page title | `Realtek WLAN AP Webserver` / `Realtek Semiconductor Corp. \| WIRELESS ROUTER` | Generic vendor sample template, not Sengled branding |
| Firmware strings | `ulinker`, `pocketRouter_Mode`, `isOtg_Auto`, 106 KB `wizard.htm` | Realtek "ULinker" pocket-router/repeater reference UI |
| `Date:` header | `Wed, 10 Jan 2018 17:26:26 GMT` (constant) | No RTC → fixed firmware build timestamp, not a live clock |
| Open ports (21/22/23/53/80/443/554/1883/8080/8443/9999) | **only 80** | No telnet/SSH/HTTP-S/MQTT exposed |

### The page itself

`/home.htm` is a `<FRAMESET>` that pulls `title.htm`, `code.htm`, `menu_empty.html` and
`wizard.htm` — all served HTTP 200, none requiring a login or cookie. `/index.htm` is a
367-byte `<meta http-equiv="refresh" ... url=index.htm>` page, i.e. it redirects to
itself: a half-configured UI that never resolves. `/goform/formWlanSetup` answers
`302 → home.htm`. So the UI is reachable but effectively broken — nobody is expected to
use it, and nothing in it is Sengled-specific.

The `home.htm` script contains a redirect to `realtek.com` / `realtkap.com` that only
fires when `pocketRouter_Mode != 0`; on this unit it is `0`, so **no such redirect
occurs** and `realtek.com` is never contacted from the page.

## DNS history (Pi-hole FTL, client `192.168.4.41`)

Single domain, nothing else — no NTP, no telemetry, no scanner traffic:

| Domain | Hits | First seen | Last seen | FTL status |
|---|---|---|---|---|
| `us-elements.cloud.sengled.com` | 3,165,703 | 2026-08-17 04:22 | 2026-11-15 11:53 | `2` forwarded |
| `us-elements.cloud.sengled.com` | 10,410 | 2026-08-17 04:41 | 2026-11-15 11:51 | `12` gravity via CNAME |
| `us-elements.cloud.sengled.com` | 61 | 2026-08-24 02:42 | 2026-11-04 02:13 | `3` cache |
| `us-elements.cloud.sengled.com` | 13,049 | 2026-11-15 11:53 | 2026-11-16 16:22 | `5` denylist (your deny) |

~3.17 M lookups in three months (~35 k/day) is the hub's normal cloud heartbeat, not an
attack — but it is a very loud device. The deny landed 2026-11-15 11:53:41 and the hub
has retried every 6 seconds since, without backoff.

Lookup: `scripts/…`-free, direct SQL

```bash
docker exec pihole-dev1 pihole-FTL sqlite3 -header -column /etc/pihole/pihole-FTL.db \
  "SELECT domain, count(*), status FROM queries WHERE client='192.168.4.41' GROUP BY domain, status;"
```

## Assessment

- **Not a compromise indicator.** One domain, one vendor, one HTTP port, a stock vendor
  web UI. No outbound to non-Sengled hosts, no lateral probing observed.
- **The real risk is the exposed UI**: an unauthenticated Boa 0.94.14rc21 admin
  interface (2002-era, long unmaintained) on port 80 of an IoT device, reachable from
  anything that can route to `192.168.4.0/22`. Nothing about it needs to be reachable.
- **Denying the DNS name is not egress control.** If the hub fails to resolve
  `us-elements.cloud.sengled.com` it may fall back to an embedded resolver or a cached
  address. eero exposes no per-client egress ACL or VLAN control, so the equivalent is
  blocking the *client* in eero — which removes it from the network entirely.
- **Consequence of blocking**: the Sengled cloud is how the app controls the hub. Fully
  cutting egress means the hub keeps its last-known state and local Zigbee schedules but
  loses app/cloud control. The hub has no documented local API, so this is not
  HA-controllable either way.

## Recommended handling (no physical access required)

The gateway on `192.168.4.0/22` is an **eero**, and eero is app-managed — so containment
happens in the eero app, not at the hardware.

1. **Block the client in eero** — the actual kill switch. In the eero app: *Devices*,
   find the entry by MAC `b0:ce:18:26:f6:9e` or IP `192.168.4.41`, then **Block**. That
   drops the Wi-Fi association, so no cloud retries, no exposed port 80, and no need to
   find the puck. `pihole-dev1` is not DHCP for this segment (`/etc/pihole/dhcp.leases`
   is empty), so eero is the only place that can cut it.
2. **Tighten the Pi-hole deny regardless** — the current rule is a single exact host
   (`us-elements.cloud.sengled.com`, `type 1`). One endpoint change and the hub is back.
   Use a whole-domain regex instead:

   ```bash
   docker exec pihole-dev1 pihole-FTL sqlite3 /etc/pihole/gravity.db \
     "INSERT INTO domainlist (type, domain, enabled, comment)
      VALUES (3, '(\.|^)sengled\.com\$', 1, 'Sengled hub - whole domain');"
   docker exec pihole-dev1 pihole reloaddns
   ```

   (`type 3` = regex deny. Keep the exact rule or delete it — the regex covers it.)
3. **Naming**: set `devName` in NetAlertX and add an inventory row as `sengled-hub` so it
   stops showing up as an unknown MAC.
4. **Delete the Pi-hole rule only if you block it in eero** — a blocked client cannot
   query anyway, so the deny rule becomes noise.

Do **not** rely on the Pi-hole deny as the containment boundary: it only stops name
resolution. If the hub falls back to a hardcoded resolver or cached address it can still
reach the cloud, and eero offers no per-client egress ACL.

## Finding it later (if you want to remove it)

The eero app shows **which eero node** a client is attached to. That narrows the hub to
one node's coverage area, which is enough to search by eye — a Sengled Element hub is a
small white puck or brick with a blue LED, usually on a USB power adapter, commonly
tucked behind a TV, inside a closet, or on a shelf near where the Sengled bulbs are.

There is no need to locate it to contain it; step 1 above is sufficient and reversible.

## Inventory cross-reference

Both exports in this directory list the MAC with every other field blank, because they
are Tuya-cloud exports and this device is **not** Tuya:

- [`network_devices-20250925.csv`](network_devices-20250925.csv) line 85 — `192.168.4.41,b0:ce:18:26:f6:9e,` (rest empty)
- [`network_devices-20250920.csv`](network_devices-20250920.csv) line 76 — IP only
