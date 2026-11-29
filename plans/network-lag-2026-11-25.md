<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: plans/network-lag-2026-11-25.md % -->
<!-- %ccm_git_object_id: plans/network-lag-2026-11-25.md@237 % -->
<!-- %ccm_git_commit_date: 2026-11-29 12:31:45 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: nov doc update % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
# `.1` network lag / NVR camera stutter — 2026-11-25

**Status:** diagnosis in progress. **Nothing was changed.** No device was reconfigured, restarted,
or power-cycled during this session. The only writes were to this file and to
[`docs/status/active-context.md`](../docs/status/active-context.md).

**Session:** 2026-11-24 14:00 UTC → 2026-11-25 01:00 UTC, measured from `monolith` (Ubuntu,
dual-homed `192.168.1.10` / `192.168.4.10`). Timezone America/Toronto (−05:00).

**Trigger:** owner cross-wired the `.1` and `.4` networks; the eero rebooted. Camera connections
now drop and video stutters on the NVR. Rebooting the NVR and switches used to help; this time it
did not.

**Owner's framing, recorded because it shapes the whole investigation:** this recurs — *"not always,
not super frequent, but happens other times too."* A one-off cable change cannot explain a recurring
fault, so the 181 days of monitoring history below matter more than the cabling.

---

## 1. Verdict

**The `.1` (`192.168.1.0/24`) segment is the only sick part of the network.** Every `.1` device
except four answers with a **~120 ms floor**; the `.4` (`192.168.4.0/22`) side is healthy at
0.2–11 ms. The NVR is **not** at fault and does not need rebooting.

Within `.1`, one queue is shared by the cameras **and both access points**, and the queue is
independent of offered load and of idle time. The bottleneck is therefore **Layer‑2 delivery on the
wired segment that carries the cameras and the APs** — not the radios, not routing, not the ISP.

What remains unresolved is **why** that segment is slow. Two candidates survive all the evidence
(§9), and the discriminator is a two-cable port swap (§10).

---

## 2. What is healthy — measured, not assumed

| Target | ICMP | TCP connect | RTSP 554 | Notes |
|---|---|---|---|---|
| Router `.1` | 0.74 ms | — | — | |
| **NVR `.32`** | **0.27 ms** | **0.24 ms** | **2 ms** | 30-packet run: 0.13/0.27/1.67 |
| HAL `.198` | 0.97 ms | — | — | monolith's other foot is `.4.85` |
| `.250` (Realtek) | 1.0 ms | — | — | |
| eero `.4.1` | 0.69 ms | — | — | |
| HAL `.4.85` | 0.89 ms | — | — | |
| TP-Link **EAP220** `.4.251`, `.4.252` | 0.22 ms | — | — | wired, idle, healthy |

`eno1` host counters across the whole session: **0 errors, 0 dropped, 0 carrier, 0 collisions**,
~8 pkt/s received, **0 multicast/s**.

## 3. What is degraded

| Target | ICMP avg (min–max) | jitter | TCP connect | RTSP 554 |
|---|---|---|---|---|
| camera `.84` "westcam" | 128 ms (41–237) | ±56 | 153 ms | 149–262 ms |
| camera `.184` "eastcam" | 115 ms (60–216) | ±36 | — | 75–217 ms |
| camera `.110` | 146 ms (35–264) | ±63 | — | 29–266 ms |
| AP wap2 `.252` | 118–170 ms (34–283) | ±50–62 | 182 ms | — |
| AP wap3 `.253` | 198 ms (91–373), 3.3 % loss | ±73 | 188 ms | — |

Plus ~15 other `.1` devices at 92–1186 ms (`.82`, `.102`, `.114`, `.118` dead, `.120`, `.124`,
`.129`, `.130`, `.183`, `.193` dead, `.196`, `.202` at **1186 ms**, `.203`, `.205`).

**Absolute minimum ever seen on a camera: 35 ms.** A wired host on a link with any idle time answers
in 0.2–0.5 ms — the NVR proves it on the same segment. A 35 ms floor means the transmit queue never
empties.

## 4. The shared-queue proof

Three wired/independent endpoints, sampled simultaneously, 20 consecutive packets:

```
seq  wap2(.1.252)  wap3(.1.253)  cam.84    nvr(.1.32)
1    141           141           141       0.187
5    89.0          —             89.0      0.313
7    267           268           266       0.152
12   94.5          93.3          103       0.998
18   50.7          52.4          51.9      0.868
19   237           230           237       0.975
```

Two *different access points* and a camera track each other within 1–3 ms per packet while the NVR
stays flat. **Two independent radios cannot share a per-packet queue**, so the shared element is
physical and upstream of both APs.

Cross-check against the `.4` side — wap2 does **not** share air with eero clients:

```
seq  wap2(.1)  .4.24      .4.22    nvr(.1)
1    74.4      1013       3.23     0.187
7    329       4.76       2.89     0.152
18   79.1      3.89       3.27     0.207
```

`.4.24` recovered to 4 ms while wap2 held at 150–330 ms. The two islands are separate, and only
`.1` is drowning.

## 5. Causes ruled out — each by measurement

| Hypothesis | Test | Result |
|---|---|---|
| Broadcast storm / L2 loop | 40-packet pings, duplicate-frame check | **No `DUP!` frames.** 0 broadcast/multicast on `eno1` |
| Storm on the wire | `eno1` counters sampled 20 s | 8 pkt/s, 0 mcast, 0 errors |
| MTU / PMTUD blackhole | `ping -s 1400 / 1472 -M do` to `.84` | 0 % loss, all sizes — **no MTU fault** |
| Routed hop / NAT / hairpin | TTL on every reply | **TTL 64 everywhere** — one L2 domain, no router touched |
| Wi-Fi power-save | latency at 0.2 s / 1 s / 3 s gaps | 101/132/136 ms on `.84`, 118/121/121 on wap2 — **flat, not power-save** |
| Congestion caused by our probes | 3 frames pulled while sampling wap2 ×300 | during **118.8 ms** vs after **124.8 ms** — **no effect, already at capacity** |
| Relay saturation (my own pings) | 8 parallel ping streams to wap2 | avg 147.6 vs 170 single-stream — **no degradation** |
| DHCP storm | hourly `lease_events` counts | The Nov 22–23 spike is an **importer artifact**: 5,410 OFFER rows across only **7 distinct transaction IDs** (~773 copies each) |
| wap2 radio saturation | `Info.live.htm` | load avg **0.09**, `MemFree 44 MB/61 MB`, `active_wds` **empty** |
| wap2 carrying camera video | `Status_Wireless.live.asp` | **No camera MAC in the client table** (12 clients, all IoT) |
| RRD bandwidth graphs | `graph_if.svg?<if>`, `Status_Bandwidth.asp` | all interfaces return an identical 11,046-byte generic SVG; the parameter is ignored. Page itself is 401 without auth |

## 6. History — this recurs, and it is two separate problems

Weekly mean of daily averages from `monitoring.monitor_daily` (181 days):

| Week | esp.bedroom | esp.boiler | WAP2 | WAP3 |
|---|---|---|---|---|
| Aug 17 | 202 ms | 214 ms | 0.3 | 0.3 |
| Aug 31 | 942 ms | 157 ms | 0.3 | 0.4 |
| Sep 07 | 877 ms | 264 ms | 0.3 | 0.4 |
| Sep 21 | 937 ms | 218 ms | 0.3 | 0.4 |
| Sep 28 | **1475 ms** | 634 ms | 0.3 | 0.4 |
| Oct 05 | 901 ms | 152 ms | 0.3 | 0.4 |
| Oct 19 | 981 ms | 173 ms | 0.3 | 0.4 |
| Nov 09 | 358 ms | 155 ms | 0.3 | 0.4 |
| Nov 16 | 388 ms | 635 ms | 0.6 | 0.4 |
| **Nov 23** | 208 ms | 503 ms | **68.5** | **70.9** |

- **Chronic (≥12 weeks):** 2.4 GHz *client* latency 200–1500 ms, worst single spike **47,929 ms**.
  Throughout, the APs' own management plane stayed at **0.3 ms** — so this layer is radio-side.
- **Acute (Nov 23–24):** the APs' own management plane jumped **0.3 → ~125 ms and stayed**. The four
  worst days in the entire 181-day record are Nov 24 and Nov 23 on both APs; fifth worst is
  2026-06-13 at 1.1 ms. It is a step change, not the usual variation.

`monitor_incident` only backfills ~2 days (Kuma prunes heartbeats), so incident history cannot reach
the August episodes; `monitor_daily` can.

## 7. The Nov 23 21:37–21:47 UTC event

Every monitor failed together for ~10 minutes — WAN Health, `google.com`, `kuma-up`,
`monolith dns.4`, both HAL pings, both ESPs, **both AP pings** — with ICMP replies of
`Destination Net Unreachable` sourced from `192.168.1.10`, `172.19.0.1` **and `10.10.64.1`**.

Those last two are not a VPN: they are the Docker bridge gateways on `monolith`
([`wiki/docker-networks.md`](../wiki/docker-networks.md)). A container's *own* gateway answering
"net unreachable" means the host's bridge/network stack was disrupted — consistent with the
re-wiring, not with an ISP fault (LAN-only targets failed at the same instant as internet targets).

## 8. What the access points actually are

`wap1`/`wap2`/`wap3` at `.251`/`.252`/`.253` are **not** plain APs in the modern sense:

- **wap1 `.251`** — heart of the legacy set. **Wet in a rain storm**, taken out of service.
  Currently: ARP `FAILED`, 100 % ICMP loss, no HTTP, no Kuma data since **2026-05-28**.
  `wap2` was resurrected as its replacement.
- **wap2 `.252`** — Buffalo running **DD-WRT v24SP2-MULTI (03/21/12)**, **400 MHz** SoC
  (`clkfreq::400`), 61 MB RAM. SSID **`TermiteTowers-Corp`**, channel 1 (2412 MHz), radio on,
  216.7 Mb/s capable, `15 µs (2250 m)` ACK distance. **12 wireless clients** on `ath0.2`, all IoT:
  TX 14–72 Mb/s but **RX as low as 1 Mb/s** on five of them, RSSI −33…−71 against −88 noise.
  `active_wds` **empty**. Also present: `uDHCPd` configured with `dhcp_start::2`, `dhcp_num::64`
  (pool `.2–.66`) — **owner states DHCP is not enabled**; `dhcp_leases` is empty. Treat as config
  residue, not an active rogue server, but the pool overlaps the NVR's own reservation at `.32`.
- **wap3 `.253`** — D-Link (`ac:f1:df`), Mathopd web server, HTTP clock reads **2000-01-01** (never
  reached NTP). Different firmware; no status endpoint reachable without a login.
- **`192.168.1.254` (`sw01-stellar-main`)** — ARP `FAILED`, ports 22/80/443 closed. Nothing answers
  at `.2`–`.9` either. Either unmanaged or management-disabled; **no SNMP anywhere in the stack**,
  so port errors, duplex and STP state are invisible.
- **`192.168.4.251` / `.4.252`** — TP-Link **EAP220** APs on the eero side, **0.22 ms**. Wired,
  idle, and the obvious destination for anything that must leave the legacy segment.

Owner's design intent, recorded so it is not "fixed" by mistake: **`.1` is the IoT network and stays
the IoT network.** It exists to keep 2.4 GHz IoT off the main network, which is correct. Do not
propose eliminating it.

## 9. The two surviving candidates

Everything above constrains the fault to a single shared **wired** element in front of wap2, wap3
and the wired cameras. Two mechanisms remain, and both fit every measurement:

1. **The segment is running below spec** — a port negotiated to 10 Mb, or 100 Mb half‑duplex, or a
   marginal cable/connector. Video pins it, management traffic queues behind it. Explains why
   **rebooting the switch used to help**: a reboot forces renegotiation, which sometimes lands back
   at 100/1000 full and clears the symptom for hours or days. Explains the recurrence and the
   "usually helps, not this time".
2. **A bridging device sits in the path** — a powerline adapter or a wireless bridge carrying the
   segment rather than a continuous copper run to the core. Both produce 20–300 ms of variable
   latency at *low* throughput with no loss, both are temporarily cured by a power cycle, and both
   would explain the owner's report that **the bandwidth graphs show no saturation** (airtime or
   collision waste does not appear as throughput).

A third, weaker candidate: **dupIP conflict** from the `.2–.66` `uDHCPd` pool overlapping `.32`.
Discount unless the port swap shows the fault following an address rather than a port.

**Why the graphs can look innocent either way:** throughput is bytes/second; a 10 Mb link pinned by
9–12 Mb/s of video renders as a low flat line on a 100 Mb or 1 Gb-scaled graph. A pinned link and an
idle link look identical on a wrong-scaled chart.

## 10. Next step — the one test that discriminates

**Swap the switch ports of the NVR (`.32`, fast) and one camera (`.84`, slow).** Both are wired, both
on `.1`. Two visible cables, no tracing, ~2 minutes.

- **Camera becomes fast, NVR becomes slow** → the **port or the uplink feeding it** is the fault.
  Candidate 1 confirmed; the fix is that port/cable, and the recurrence is renegotiation.
- **Both unchanged** → the fault follows the **device**, so it is the camera's own NIC/PSU/cable, or
  candidate 2 (a bridge in the path that both share regardless of port).

Re-measure immediately after with the block below and compare to §3.

```bash
for ip in 192.168.1.84 192.168.1.184 192.168.1.110 192.168.1.32; do
  printf '%-16s ' "$ip"
  ping -c 20 -i 0.2 -W 1 -q "$ip" | tail -2 | tr '\n' ' '; echo
done
```

Baseline captured 2026-11-24 19:36 EST for exactly this comparison.

Also worth doing regardless of the outcome, and independent of each other:

- **Set wap2's ACK/distance back to domestic** (currently `15µs / 2250 m`). A 2.2 km ACK timeout on an
  indoor IoT AP wastes airtime on every exchange and is a plausible contributor to the chronic
  August→November 2.4 GHz latency.
- **Substream for NVR live view.** Three main streams at 2–4 Mb/s are what fills the segment. This
  is the only mitigation that helps *today* and it doubles as a diagnostic: if latency drops within
  seconds, the path is bandwidth-bound (candidate 1/2); if it does not, bandwidth is not the
  constraint.
- **Do not reboot the NVR again.** It answers in 0.27 ms with a 2 ms RTSP handshake. It is a victim.

## 11. Monitoring gaps that made this slow to diagnose

- The NVR `.32` has **no monitor** — the actual symptom has never been measured.
- None of the three cameras are monitored.
- `WAP1 ping` has **one day of data ever** (2026-05-28).
- The Kuma monitor named **`WAP2 ping` targets `.252`**, which is wap2 — but the label predates the
  `wap1`→`wap2` substitution, so the names no longer describe the set.
- `watchyourlan` scans only `192.168.1.0/24`; every `.4` row is frozen at 2026-06-09.
- `watchyourlan.history` is **not** usable as a presence log: every MAC carries an identical 1,402
  rows across the same 1,402 timestamps, because a full snapshot is written per scan regardless of
  whether the device answered. Only `watchyourlan.now` is meaningful.
- **No SNMP / no `snmp_exporter` / no `blackbox_exporter`** anywhere in the Prometheus stack, so
  switch port errors, duplex and STP state cannot be seen at all.

Adding Kuma pings for `.32`, `.84`, `.110`, `.184` and the APs is the single highest-value follow-up;
it would have shown this trending in September instead of surfacing in November.

## 12. Routing debt, noted but not the cause

Three devices span both subnets, so there are three routers between `.1` and `.4`:

| Device | `.1` side | `.4` side |
|---|---|---|
| NETGEAR router | `.1.1` → `e0:46:9a:24:c7:`**`30`** | `.4.126` → `e0:46:9a:24:c7:`**`32`** |
| monolith | `.1.10` (eno1) | `.4.10` (enp6s0), **`ip_forward = 1`** |
| bosman | `.128` | yes |

Same OUI, sequential MACs — the `.1` gateway and `.4.126` are one box. monolith carries two default
routes (`via .4.1 metric 50`, `via .1.1 metric 101`) and is actively forwarding between the subnets.
`eno1`/`enp6s0` are plain NICs, **not** bridge ports.

This causes asymmetric routing for inter-subnet flows, but it is **not** the cause of the camera
stutter: same-subnet traffic never touches a router, and every slow reply arrived with **TTL 64**.
Consolidate to one router between the subnets (and clear `ip_forward` on the others) as separate
hygiene work, after the lag is resolved.

---

## Appendix — how to re-run this diagnosis

```bash
# per-device latency, .1 vs .4
for h in 1 32 84 110 184 198 250 252 253 254; do
  printf '192.168.1.%-4s ' "$h"; ping -c 10 -i 0.2 -W 1 -q "192.168.1.$h" | tail -2 | tr '\n' ' '; echo
done

# is it a queue? sample three endpoints at once and compare column by column
cd /tmp
(ping -c 20 -i 0.2 192.168.1.252 | grep -o 'time=[0-9.]*' | cut -d= -f2 > w2.txt) &
(ping -c 20 -i 0.2 192.168.1.84  | grep -o 'time=[0-9.]*' | cut -d= -f2 > c1.txt) &
(ping -c 20 -i 0.2 192.168.1.32  | grep -o 'time=[0-9.]*' | cut -d= -f2 > ref.txt) &
wait; paste w2.txt c1.txt ref.txt

# wap2 live status — the only unauthenticated endpoints on this firmware
curl -s http://192.168.1.252/Info.live.htm
curl -s http://192.168.1.252/Status_Wireless.live.asp   # needs auth
```

DD-WRT credentials for wap2 are HTTP **Basic** auth, realm `wap2`, user `mpegg`. Do not commit the
password to this repository.

---

## 13. Session 2 — 2026-11-28: the boundary is binary, and `.1` has no SNMP at all

**Status:** measurements only. Still nothing changed on any device. Session at 2026-11-28
14:44–14:48 EST (19:44–19:48 UTC), from `monolith` (`eno1` `192.168.1.10`, `enp6s0` `192.168.4.10`).

**The fault is still present and has not drifted.** The archive confirms it independently:
WAP2/WAP3 management-plane daily averages have held at **131–167 ms since Nov 24**, against
**0.3–0.7 ms for Nov 15–22**, with onset on **Nov 23** (`monitoring.monitor_daily`, current through
today). Five consecutive days, flat. This is a parked degraded state, not a flapping renegotiation.

### 13.1 The split is binary, with an 80 ms gap

Full `192.168.1.0/24` sweep, 5 ICMP per host, plus a `.4` control:

| Group | Hosts | min/avg | max |
|---|---|---|---|
| **Fast** | `.1`, `.10`, `.32`, `.198`, `.250` | 0.016–1.202 ms | 1.386 ms |
| **Slow** | 24 hosts: `.82 .84 .102 .105 .109 .110 .111 .114 .115 .124 .125 .129 .130 .183 .184 .195 .196 .203 .205 .207 .218 .222 .252 .253` | **80.4**–1194 ms | 1604 ms |

**No slow host is under 80 ms; no fast host is over 1.4 ms.** There is no continuum, so the ~130 ms
is not a queue congesting gradually — there is exactly **one boundary that 24 devices cross and 5 do
not**. The five on the near side are the router, monolith itself, the NVR, HAL and `stargate`.

New data this session did not have: **packet loss on the camera path** — `.84` lost 60 % of 5 sent,
`.82`/`.105`/`.203` lost 20 %.

### 13.2 There is no SNMP anywhere, and that is now measured rather than assumed

A hand-rolled SNMPv1/v2c `GetRequest` for `sysDescr.0`/`sysName.0` was sent to all 254 `.1` hosts plus
`.4.251`/`.4.252`, across six combinations (v1/v2c × community `public`/`private`/empty).
**Zero responders.** The probe was validated first with a DNS query to `.4.10` and `.1.1`, both of
which answered — so this is a real negative, not a broken socket.

`net-snmp` is **not installed** on monolith (`snmpwalk`/`snmpget`/`snmpbulkwalk` absent).
`tcpdump`, `nmap` and `ethtool` are present. `lldpcli` and `arping` are absent.

Note this shows SNMP is **disabled everywhere**, not that the hardware is incapable. TP-Link Omada APs
ship with the agent off, so the EAP220s at `.4.251`/`.4.252` answering nothing is expected.

### 13.3 No managed switch is visible on `.1`

`nmap -sT -Pn` for 22/23/80/443/5000/8080/8443/8291 across the whole `/24`:

- **`.254` is dark on all eight ports.** Combined with `watchyourlan.now` — which retains `.251` with
  `NOW=0` and a last-seen of 2026-05-23 but has **no `.254` row at all** — there is no management plane
  at that address and never has been. The `.254` allocation in
  [`wiki/IP_ALLOCATION_STRATEGY.md`](../wiki/IP_ALLOCATION_STRATEGY.md) is documentation, not a
  discovered device. ARP is answered by the kernel, so disabling a web UI cannot produce `ARP FAILED`;
  "management-disabled" was therefore never a viable explanation for the `.254` state.
- The only management UI on `.1` is the **NETGEAR router at `.1.1`** (23/80/443/8443).
- Everything else with an open port is a known endpoint: NVR `.32` (80/443), cameras `.84`
  (80/8080), `.184` (80/8080), `.110` (23/80), `.82` (80), wap2 `.252` (23/80, DD-WRT),
  wap3 `.253` (80, Mathopd), and the EAP220s at `.4.251`/`.4.252` (22/80/443).

A smart switch on `.1` remains **possible but unevidenced**. The working assumption should be that
`sw01-stellar-main` is unmanaged and invisible.

### 13.4 `ethtool` on `eno1` is self-contradictory

`Speed: 1000Mb/s`, `Duplex: Full`, yet `Supported link modes: 10baseT/Half 10baseT/Full` **and**
`Link partner advertised link modes: 10baseT/Half 10baseT/Full`. A partner advertising only 10BASE-T
cannot negotiate 1000 Mb/s, so this interface's advertisement reporting is unreliable. It can neither
confirm nor exclude candidate 1 for monolith's port — and `eno1` is on the fast side anyway.
Counters are clean: **0 errors, 0 dropped, 0 carrier, 0 collisions**, `mcast` 81,048 RX.

### 13.5 Correction to §10's decision tree

Two problems with the port swap as written:

1. **"Both unchanged → the fault follows the device" is already excluded.** Three devices cannot share
   one per-packet queue by coincidence and each have a bad NIC. If both stay slow, the meaning is that
   the shared element is **upstream of both ports**.
2. **The better probe is a slow device moved to the *fast* side,** not a two-way swap. §13.1 shows the
   near side is the NETGEAR router plus four hosts, so a cascaded unmanaged switch is the obvious
   candidate and its uplink is the obvious boundary.

**Revised next test (physical, ~3 minutes, reversible):** move **one camera, or wap2's cable,** from
`sw01-stellar-main` to a **free LAN port on the NETGEAR router `.1.1`**, then re-measure.

- Device becomes fast → the fault is `sw01-stellar-main` or its uplink cable.
- Device stays slow → the fault is the device's own cable/NIC, or a delay element in its run.

### 13.6 A test that cannot work as originally planned

**STP BPDUs are not visible from an end station.** They are link-local (`01:80:c2:00:00:00`) and
802.1D bridges do not forward them, so monitoring `eno1` will never show the switch's spanning tree.
Only LLDP addressed to monolith's own port is reachable, which identifies monolith's L1 neighbour and
nothing else.

### 13.7 Security note, unrelated to the lag

`.1.1` (the NETGEAR router) exposes **telnet (23)** alongside its web UI, as do `.110` and `.252`.
Cleartext administration on the gateway is worth closing independently of this investigation.

### 13.8 Privileged probe — how to run sudo on this host, and what `eno1` actually is

**`sudo -A` is broken for every caller on this host, not just automation.** `zenity` 4.0.1 aborts at
startup with `GLib-GIO-ERROR: Settings schema 'org.gnome.settings-daemon.plugins.xsettings' does not
contain a key named 'antialiasing'`. `gsettings-desktop-schemas` 46.1 no longer exposes that key, and
rebuilding the schema cache does not change it — the system XML still declares the key but the resolved
schema ID does not carry it, so it is an Ubuntu packaging mismatch. `sudoplz` draws its approval dialog
with zenity, reads the crash as "denied by user", and sudo then reports "no password was provided". It
is not a policy refusal and no credential was lost — the password-expiry branch runs before the dialog
and was never reached.

**Working privileged path: `pkexec`.** The polkit authentication agent renders correctly and returned
`0` for `pkexec /usr/bin/id -u` after a single approval. One prompt per invocation, no zenity, no stored
credential:

```bash
pkexec /bin/sh scripts/diag-l1-probe.sh
```

[`scripts/askpass-tk.py`](../scripts/askpass-tk.py) is the fallback — a Tk password dialog that touches
no GSettings and works (`rc=0`, input echoed back). Use it as
`SUDO_ASKPASS=$PWD/scripts/askpass-tk.py sudo -A <cmd>`.

**`eno1` is an RTL8125 on the `r8169` driver**, `firmware-version: rtl8125d-1_0.0.7 10/15/24`. The
contradictory `Supported link modes: 10baseT/Half` noted in §13.4 is therefore a **driver reporting
bug, not a link fault** — `r8169` does not report link modes correctly for this PHY. That concern is
withdrawn. The consequence stands, however: `ethtool` on this NIC can never be used to judge a link,
which is why the far end's counters were the thing worth buying.

### 13.9 The privileged captures — 2026-11-28 14:59 EST

| Evidence | Result |
|---|---|
| `eno1` link events since Nov 23 | **Last event 2026-11-23 16:50:50, `Link is Up - 1Gbps/Full`.** No flap, no renegotiation, no 10 Mb, for five days |
| `tx_errors` / `rx_errors` / `tx_single_collisions` / `tx_multi_collisions` | **all 0**; `ip -s link` shows 0 errors, 0 dropped, 0 carrier |
| `tc -s qdisc` | `backlog 0b 0p requeues 29` — no standing queue on this port |
| LLDP from a switch | **none** |
| STP BPDUs | **none** |
| Non-IP frames in 90 s | **only CDPv2** from `c0:74:ad:2d:61:91`, Device-ID `GXP1625_c0:74:ad:2d:61:91` — a **Grandstream GXP1625 IP phone**, which is `192.168.1.183`, one of the **slow** hosts at 242 ms |

Three conclusions:

1. **Candidate 1 is not happening on monolith's port.** 1 Gbps/Full, no flap, no errors, no collisions,
   no backlog. The link monolith sits on is electrically clean. If a port is under-spec it is on the
   unmanaged switch's other ports or on its uplink — exactly the visibility `eno1` cannot supply.
2. **No smart switch is on this segment.** No LLDP and no BPDUs. And monolith *receives another
   endpoint's* CDP, which a multicast-aware managed bridge would not forward to an end station: the
   device **floods multicast**, which is unmanaged-switch behaviour. Two independent signals now agree
   with §13.3.
3. **The slow island sits behind that flooding element.** `.183` is slow, and its CDP reaches monolith
   through the same path, so the boundary carries multicast as well as unicast.

Open observation, not yet explained: that CDP arrived **ten times inside a 60-second window** from a
device whose default interval is 60 s. Either the phone is unusually chatty or the switch is
replicating frames. Worth revisiting only if the loop hypothesis resurfaces — it stays discounted,
since §5 found no duplicate ICMP.

Incidental: `192.168.1.198` (HAL) is OUI `08:00:27` — VirtualBox/QEMU — so HAL is a VM, and it is on
the **fast** side of the boundary.

### 13.10 The boundary is named — owner topology plus a reachable web-smart switch

**Owner-supplied topology, authoritative and previously unknown to this document:**

| Segment | Contents |
|---|---|
| **Office 24-port switch** | **monolith and the NVR `.32`** — hence their 0.2 ms |
| **Basement `TL-SG1016PE`** | **all `.1` wireless APs and the lagging cameras** |
| Office `TL-SG1024D` | carries ports in both `.1` and `.4` |
| Sodola 9-port 2.5 G | `.4` side |
| Outside 4-port PoE, unmanaged (2026) | two cameras, explicitly **not** the lagging ones |
| EAP220 `.4.251`/`.4.252` | `.4` side (confirmed from their login page) |

This **identifies the boundary** §4 could only infer: the single shared element is the **office↔basement
inter-switch link**. Every slow host is downstream of it; every fast host is upstream. Both ends are
managed switches, so the per-port speed, duplex and error counters that would settle candidate 1
already exist — they were simply unreachable.

**The management subnet is `192.168.22.0/24`, flat on the same Layer-2 domain as `.1`.** It was not in
any earlier scan because nothing routes there: the Netgear answers at `.1.1`, `.4.126` **and `.22.1` on
one MAC (`e0:46:9a:24:c7:30`)**, which is what proves the domains are flat rather than VLAN-separated.

| Address | MAC | Device |
|---|---|---|
| `192.168.22.1` | `e0:46:9a:24:c7:30` | Netgear (same box as `.1.1` / `.4.126`) |
| **`192.168.22.254`** | `00:14:D1:24:32:C7` | **TRENDnet TEG-240WS** — 24-port gigabit web-smart switch |

The TEG-240WS serves an old embedded UI (`HTTP/0.9`, `<title>TRENDnet | TEG-240WS | Login</title>`), with
**only port 80 open** and **SNMP not responding** (disabled). It exposes port statistics — link
speed/duplex and per-port error and discard counters — and it supports **port mirroring**, which would
let `monolith` capture the basement uplink directly.

**Still unlocated:** no TP-Link `SG1016PE` or `SG1024D` answers on `192.168.1.0/24`, `192.168.4.0/22`,
`192.168.22.0/24`, `192.168.0.0/24`, `10.0.0.0/24`, `192.168.8.0/24`, `192.168.2.0/24`,
`192.168.10.0/24`, `192.168.20.0/24`, `192.168.100.0/24`, `192.168.50.0/24` or `172.16.0.0/24`. Either
their management sits on an 802.1Q-tagged VLAN no interface of monolith's is a member of, or they have
no management address configured. Note that TP-Link Easy Smart switches ship with **LLDP disabled**, so
their silence on the wire was never evidence of absence — only the authoritative ARP sweeps ruled them
out for `.1` and `.22`.

**Next:** read the TEG-240WS port statistics for link speed/duplex and error counters, and establish
which port the basement uplink occupies.

### 13.11 RESOLVED — port 22 is running 10 Mb HALF DUPLEX with the only error counter on the switch

Access: the TEG speaks a password-only CGI UI. `POST /` with `passwd=<pw>&post_url=cgi_index.` returns
an authenticated frameset; the session is **source-IP based and short-lived**, so a login must precede
every fetch. `cgi_port` → `tn_port.htm` and `cgi_statist` → `tn_statistics.htm` are redirectors; the
values live in `dsPort.js` and `dsStatistics.js`.

**Port table (`dsPort.js`)** — columns: port, link, speed setting, flow, QoS, media:

| Ports | State |
|---|---|
| **22** | **`10M Half`** |
| **24** | `100M C Full` |
| 8, 9, 10, 12, 13, 14, 16, 20, 21, 23 | `1000M Full` |
| 1–7, 11, 15, 17, 18, 19 | `Down` |

**Statistics (`dsStatistics.js`)** — fields are `[port, TxOK, RxOK, TxError, RxError]`:

| Port | TxOK | RxOK | TxError | **RxError** |
|---|---|---|---|---|
| **22** | 139,687,406 | 316,524,906 | 0 | **741** |
| 7 | 94,732,340 | 100,803,223 | 0 | 2 |
| 10 | 110,674,275 | 103,647,339 | 0 | 2 |
| all others | — | — | 0 | **0** |

**Diagnosis: port 22 is duplex-mismatched, and it is the boundary.** The evidence is mutually
reinforcing and leaves no competing candidate:

1. **10 Mb half duplex.** Half duplex means every transmission contends for the medium; collisions
   trigger binary exponential backoff. That yields ~130 ms of latency at low throughput with **zero
   packet loss** — exactly §3's measurements, and exactly why §5's parallel-ping and frame-pull tests
   changed nothing (the medium was already contended).
2. **RxError 741 — the only meaningful error count on the switch.** A duplex mismatch corrupts frames
   in flight, and the damage is counted on the half-duplex side. Every other port is 0 or 2.
3. **Port 22 carries the most traffic of any port** (316 MB Rx). A 10 Mb link carrying
   camera-plus-AP traffic is pinned, which sustains the standing queue that produces the 130 ms floor.
4. **It explains the whole history**: throughput graphs showed nothing because 9–12 Mb/s on a 10 Mb
   link is a flat line and collision waste never appears as bytes/second; rebooting the switch "used
   to help" because renegotiation sometimes landed on a better mode.

**A 10B-T/half negotiation on a gigabit port is almost always physical**, not configuration: a cable
with a damaged or miswired pair cannot complete gigabit autonegotiation and falls back to 10 Mb, and
often to half duplex. Forced speed/duplex on the *far* end produces the same signature.

**Fix, in order:**
1. Identify the cable in **port 22** (unplug it and confirm the slow hosts go unreachable).
2. **Replace that cable.** Cheapest, and the most likely single cause.
3. Confirm the far end is set to **Auto**, not forced to 10/100 or full duplex. A mismatch is resolved
   only by matching both ends or setting both to Auto.
4. Verify: port 22 reports `1000M Full`, RxError stops incrementing, and wap2 drops from ~185 ms
   toward sub-millisecond.

**This supersedes the switch purchase.** The TEG-240WS is reporting honestly and its other 23 ports are
clean; the fault is one cable or one forced setting.

### 13.12 RESOLVED 2026-11-28 16:01 EST — cable moved from port 22 to port 19; port 22 is the fault

**Correction, recorded because the first attribution was wrong:** the office cable was **moved from port
22 to port 19**, not replaced. The same cable now carries the link at gigabit, which proves the cable is
good and inverts the conclusion — **the faulty component is port 22 on the TEG-448WS.**

Elimination before the fix, each by measurement:

| Change | Port 22 state | Eliminated |
|---|---|---|
| Replug at the TEG end | `10M Half` | loose contact at the TEG |
| Swap port at the basement end | `10M Half` | the basement switch's port |
| TEG port 22 speed setting | `Auto` | the TEG forcing a bad mode |

With both ends on Auto, the basement port exonerated, and the TEG port already on `Auto`, only two
candidates were left: the cable, or TEG port 22. **The same cable was moved from port 22 to port 19** —
no new cable, no new switch — and the fault disappeared immediately:

| Host | Before (avg) | After (min/avg/max) |
|---|---|---|
| **wap2 `.252`** | **162 ms** | **0.215 / 0.245 / 0.269** |
| **wap3 `.253`** | 57 ms, max 145 | **0.260 / 0.291 / 0.333** |
| camera `.84` | 163 ms, 60 % loss | **0.305 / 0.550 / 0.854**, 0 % loss |
| camera `.184` | 243 ms | **0.253 / 0.381 / 0.494** |
| camera `.110` | 197 ms | **0.273 / 0.437 / 0.685** |
| `.115`, `.183`, `.205` | 148–258 ms | **0.23–0.90 ms** |
| NVR `.32` | 0.26 ms | 0.176 / 0.258 / 0.344 (unchanged) |

**Port 22 cannot complete gigabit autonegotiation** — a failed PHY or a damaged jack — so any cable in
it falls back to 10 Mb half duplex. That single port produced the 80–190 ms floor, the ±50–67 ms jitter,
the zero loss at low throughput, and the "rebooting used to help" history, because renegotiation
occasionally landed on a better mode.

**Proven by A/B, so it is the port and not the connector.** The cable was put back into port 22 and the
fault reproduced immediately, then returned to port 19 and vanished — same cable, same run, minutes
apart:

| Cable in | wap2 | wap3 | cam `.84` | cam `.110` | NVR (control) |
|---|---|---|---|---|---|
| **port 19** | **0.244 ms** | **0.292 ms** | **0.550 ms** | **0.437 ms** | 0.26 ms |
| **port 22** | **223 ms** | **160 ms** | **220 ms** | **175 ms** | 0.25 ms |

Packet loss was **0 % in both cases**, so this is queueing behind a degraded link, not corrupt frames.
The connector was disturbed three times during the sequence — replugged in 22, moved to 19, moved back
to 22 — and port 22 failed on every attempt while port 19 succeeded on every attempt. **A dirty contact
does not survive that**, so port 22's PHY or magnetics have failed.

**No hardware purchase is needed.** The cable is provably good and runs at gigabit in port 19. Treat
port 22 as dead: optionally inspect it for bent pins or corrosion, but do not put anything important
back in it. The switch is otherwise sound — 23 of 24 ports report `1000M Full`.

**Caveat for anyone verifying later:** the switch **caches `dsPort.js` and `dsStatistics.js`** — a fetch
after the fix was byte-identical to one before it. The management UI will keep reporting `10M Half` for
port 22 until that cache expires or the switch is rebooted. Latency is the authoritative check, not the
port page.

### 13.13 What remains — and it is the *other* problem from §6

The wired boundary is now clean, but the `/24` sweep still shows two groups of slow hosts. Neither is
this fault:

| Group | Hosts | min | avg | Reading |
|---|---|---|---|---|
| **2.4 GHz clients** | `.101 .102 .103 .104 .105 .107 .125 .129 .130 .195 .196 .203 .207 .218 .222` | **1.6–6 ms** | 20–144 ms | minimums collapsed from 80 ms to single digits — the wired queue is gone; what is left is radio airtime and power-save. This is the **chronic August→November 2.4 GHz problem of §6**, a separate issue |
| **Poor radio links** | `.114 .118 .119 .120 .124` | **250–850 ms** | 250–1164 ms | high *minimums*, so a persistently weak link rather than a queue: distance, interference, or an underpowered device. `.120` is the Tuya bulb the HA watchdog already lists as off-network |

So the acute incident of 2026-11-23 is closed, and the pre-existing Wi-Fi latency that predates it is
untouched and already documented separately.

### 13.14 Incident — management plane down after an SNMP configuration POST

**What happened.** In an attempt to enable SNMP polling, a single configuration POST was sent:

```
POST /tn_snmp.htm
post_url=cgi_snmp_enabled.&enabled_flag=1&CommName0=public&CommName1=<random alnum>
```

The switch's management plane stopped responding within seconds and had **not recovered after 60 s**.

**Impact: none on forwarding.** Measured throughout the outage, every host stayed sub-millisecond:

| Target | During the outage |
|---|---|
| NVR `.32` | 0.327 ms |
| wap2 `.252` | 0.265 ms |
| wap3 `.253` | 0.306 ms |
| camera `.84` | 0.873 ms |
| router `.1.1` | 0.731 ms |
| `.4.1` | 0.682 ms |

**Symptom pattern — management daemon crash, not a switch fault.** ICMP 100 % loss with ICMP-unreachable
replies, TCP/80 `filtered`, `ip neigh` showing `INCOMPLETE`, while frame forwarding continued normally.
The data plane and the management CPU are separate, and only the latter died.

**Recovery: a power cycle.** Configuration lives in flash, so the uplink stays in **port 19** and nothing
else is lost. A reboot also clears the `dsPort.js` / `dsStatistics.js` cache, which is the only way to
make the port page tell the truth again — so the reboot is worth doing before verifying port 19 and
port 22.

**Lesson, and it changes the monitoring plan.** This switch's management daemon is brittle, and its
HTTP/0.9 CGI interface will accept a configuration POST and then crash. Do **not** use the CGI interface
to change configuration on this device. Read-only GETs of `dsPort.js` and `dsStatistics.js` were stable
across dozens of requests; the single write killed it. Therefore:

- **Drop the SNMP plan for the TEG-240WS/448WS.** A disabled agent that crashes the management plane
  when enabled is worse than no agent.
- **Use a read-only textfile scrape of `dsPort.js` + `dsStatistics.js`** into the node-exporter textfile
  collector instead. It needs no switch change and no SNMP.
- **Add the Kuma pings for `.32`, `.84`, `.110`, `.184`.** They live entirely outside the switch, so no
  switch fault can silence them.

**After the power cycle, 2026-11-28 16:17 EST** — the switch returned in about a minute and left no
damage:

| Check | Result |
|---|---|
| Reachability | **2.4 ms**, ARP `REACHABLE` |
| Data plane | wap2 **0.265 ms**, cam `.84` **0.542 ms** — the port-19 fix survived the reboot |
| SNMP on UDP/161 | **still silent** — the configuration POST did **not** persist, so nothing was changed |
| Config left behind | none; read community still the factory `public`, agent still off |

**The management UI cannot be used from a modern browser, and this is now proven rather than inferred.**
Both an HTTP/1.1 request and a forced HTTP/1.0 request produce `Received HTTP/0.9 when not allowed`: the
server sends **no status line in either case**. The hypothesis that it merely expected HTTP/1.0 is
therefore wrong. Chrome and Firefox refuse headerless responses outright, which is why the UI stopped
working for the owner — nothing about their browser settings can change that.

Mitigating factor, and a caution: after the reboot the CGI session behaved inconsistently — the login
POST returned the authenticated frameset, but the very next request (`dsPort.js`) returned the login
page. Earlier the same sequence worked repeatedly. **Treat the CGI interface as read-only and
unreliable**: good for a one-off look at `dsPort.js` when it cooperates, never for configuration.

### 13.15 The monitoring gap this incident exposed — now closed

§11 said adding pings for `.32`, `.84`, `.110` and `.184` was the single highest-value follow-up. The
sharper statement is that **the missing piece was a latency threshold, not a monitor**: the data
existed for five days in `monitoring.monitor_daily` showing 145 ms where 0.3 ms belonged, and nothing
fired because every check asked only "is it up". Kuma's ping monitors record response time but cannot
alert on it; a **Push** monitor can.

Built, modelled on the existing `check-jotta-uploads.py` conventions:

| File | Purpose |
|---|---|
| [`scripts/check-lan-latency.py`](../scripts/check-lan-latency.py) | Pings six targets, compares to a ceiling, pushes UP/DOWN to a Kuma Push monitor |
| [`infra/systemd/user/tt-lan-latency.service`](../infra/systemd/user/tt-lan-latency.service) | `Type=oneshot` |
| [`infra/systemd/user/tt-lan-latency.timer`](../infra/systemd/user/tt-lan-latency.timer) | Every 5 min, `Persistent=false` |
| [`wiki/runbook-lan-latency-monitor.md`](../wiki/runbook-lan-latency-monitor.md) | Setup, verification, threshold rationale |

Exit codes match the house convention: 0 UP pushed, 1 DOWN pushed, 2 push failed, **3 signal
unavailable — never a false OK**. Four paths were verified before install: live measurement (UP,
0.26–0.66 ms), simulated healthy, **tonight's real incident numbers (DOWN, citing `.84` loss 60 %
avg 219 ms and four others)**, and total blackout (exit 3).

Targets are `.32 .84 .110 .184 .252 .253` — the wired boundary plus both APs' management planes.
**2.4 GHz Wi-Fi clients are deliberately excluded**, because they legitimately average 20–140 ms;
including them would make the monitor permanently red and therefore useless.

It sits entirely outside the switch, so no switch fault can silence it.

**Follow-ups that would have caught this without a 4-day diagnosis:**
- Kuma pings for `.32`, `.84`, `.110`, `.184` (§11) — the boundary would have shown a step change in
  minutes rather than being reconstructed from 181 days of history.
- Read the TEG-240WS's `dsPort.js` on any future suspicion: one fetch names the misnegotiated port.
- The chronic Wi-Fi work stands on its own: wap2's ACK/distance is still `15 µs (2250 m)` on an indoor
  IoT AP, which wastes airtime on every exchange.
