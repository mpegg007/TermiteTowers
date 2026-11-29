<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: wiki/runbook-lan-latency-monitor.md % -->
<!-- %ccm_git_object_id: wiki/runbook-lan-latency-monitor.md@237 % -->
<!-- %ccm_git_commit_date: 2026-11-29 12:31:45 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: nov doc update % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
# Runbook — LAN latency monitor

Alerts when the LAN is **slow but up**, which is the failure mode that hid for five days on
2026-11-23 → 2026-11-28.

## The gap this closes

Every monitor on this estate asked *"is it up?"* and the answer was always yes. A port on the
office switch could not complete gigabit autonegotiation, so the basement uplink ran at **10 Mb
half duplex** and 24 hosts answered in **80–220 ms instead of 0.25 ms** — with *zero* packet loss
and *zero* downtime. Uptime Kuma recorded the response times faithfully for five days and raised
nothing, because a ping monitor has no latency threshold.

The full diagnosis is [`plans/network-lag-2026-11-25.md`](../plans/network-lag-2026-11-25.md) §13.

## Components

| File | Purpose |
|---|---|
| `scripts/check-lan-latency.py` | Pings six targets, compares against a ceiling, pushes a verdict to a Kuma **Push** monitor |
| `infra/systemd/user/tt-lan-latency.service` | `Type=oneshot`, runs the script |
| `infra/systemd/user/tt-lan-latency.timer` | Every 5 minutes, `Persistent=false` |

It measures latency **from this host** and touches nothing on the switch. That matters: the
switch's management interface speaks HTTP/0.9 (no current browser renders it) and its management
daemon crashed once when a config POST was sent. Nothing here can destabilise it.

## Setup

### 1. Create the Kuma Push monitor

In Uptime Kuma, **Add New Monitor**:

| Field | Value |
|---|---|
| Monitor Type | **Push** |
| Friendly Name | `LAN latency` |
| Heartbeat Interval | `300` seconds (5 min) |
| Retries | `1` |

Copy the generated push token.

### 2. Store the token

```bash
sudo sh -c 'printf "KUMA_LATENCY_PUSH_TOKEN=%s\n" "<token>" \
  >> /etc/tt-secrets/dev1/env/kuma-push.env'
```

The script reads the file directly. It is deliberately **not** an `EnvironmentFile` in the unit,
so the token never appears in `systemctl show`.

### 3. Install and enable

`@REPO_DIR@` in the unit files is a placeholder and **nothing substitutes it automatically** — copying
the files as-is leaves a literal `@REPO_DIR@` in `ExecStart`, and the unit then fails with
`No such file or directory`. This is the same convention the other `tt-*` units use; the substitution
is done at install time, by hand.

```bash
cd ~/source/TermiteTowers && REPO=$PWD

sed "s|@REPO_DIR@|$REPO|g" infra/systemd/user/tt-lan-latency.service \
  > ~/.config/systemd/user/tt-lan-latency.service
sed "s|@REPO_DIR@|$REPO|g" infra/systemd/user/tt-lan-latency.timer \
  > ~/.config/systemd/user/tt-lan-latency.timer
chmod 0644 ~/.config/systemd/user/tt-lan-latency.{service,timer}

# Verify the substitution before enabling anything:
grep ExecStart ~/.config/systemd/user/tt-lan-latency.service
# expect: ExecStart=/usr/bin/python3 /home/mpegg-adm/source/TermiteTowers/scripts/check-lan-latency.py

systemctl --user daemon-reload
systemctl --user enable --now tt-lan-latency.timer
```

**Run these from the repository root.** `infra/systemd/user/...` is a repo-relative path; from `~` it
does not exist.

### 4. Add plain ping monitors too

The push monitor covers the threshold; these give per-host history in the Kuma UI. Add ping
monitors for each, interval 60 s:

- `192.168.1.32` — NVR (near side of the boundary, control)
- `192.168.1.84` — westcam (far side)
- `192.168.1.110` — camera (far side)
- `192.168.1.184` — eastcam (far side)

These are cheap, need no script, and would have shown the Nov 23 step change in the UI immediately.

## Verify

```bash
DRY_RUN=1 python3 scripts/check-lan-latency.py      # measure, print, do not push
systemctl --user start tt-lan-latency.service       # one real run
systemctl --user status tt-lan-latency.service      # exit code is the verdict
journalctl --user -u tt-lan-latency.service -n 20
```

Healthy output looks like:

```
UP: all 6 targets <= 20ms: 192.168.1.32=0.66ms 192.168.1.84=0.63ms 192.168.1.110=0.60ms ...
```

## Exit codes are signal, not noise

| Code | Meaning |
|---|---|
| 0 | verdict UP, pushed |
| 1 | verdict DOWN, pushed — the unit also shows `failed`, which is locally visible |
| 2 | could not push (token or network) |
| 3 | signal unavailable — **never** a false OK |

Nothing suppresses a non-zero exit. A monitor that fails silently is the failure this exists to
catch.

## Threshold and targets

| Setting | Default | Why |
|---|---|---|
| `LATENCY_MAX_MS` | `20` | Healthy is 0.2–1.3 ms; the incident was 80–220 ms. 20 ms is an order of magnitude clear of both |
| `LATENCY_MAX_LOSS_PCT` | `20` | See below — zero was wrong |
| `LATENCY_TARGETS` | `.32 .84 .110 .184 .252 .253` | Wired boundary hosts plus both APs' management planes |
| `LATENCY_COUNT` | `10` | Packets per target |

### The loss tolerance is 20 %, and that is deliberate

The first version used **5 packets and a zero-loss tolerance**. On its first scheduled-shaped run it
reported `DOWN: DEGRADED: 192.168.1.32 loss=20% avg=0.50ms` against a perfectly healthy NVR — because
**one dropped ICMP out of five is 20 % loss**. A monitor that cries wolf on a single lost echo request
is ignored within a week, and an ignored monitor is worse than none.

Two changes, both grounded in the incident itself:

- **10 packets instead of 5.** Steadies the average, and one loss becomes 10 % instead of 20 %.
- **20 % loss tolerance instead of 0.** The 2026-11-23 incident had **zero packet loss** at 80–220 ms,
  so latency is the signal that detects it. Loss only has to catch a genuinely dead or badly degraded
  link, which 100 % loss still does.

Verified after the change: five consecutive live runs all reported UP (11–12 s each); 10 % loss is
tolerated; 30 % loss fires; and the incident replayed at **zero loss** still fires **purely on
latency**.

**2.4 GHz Wi-Fi clients are deliberately excluded.** They legitimately sit at 2–6 ms minimum and
20–140 ms average — that is the separate chronic issue in §6 of the plan, not a fault. Including
them would make this monitor permanently red and therefore worthless.

## What it would have caught

| Date | Signal | Outcome here |
|---|---|---|
| 2026-11-23 | WAP2/WAP3 management plane stepped from 0.3 ms to ~125 ms and stayed | DOWN within ~10 minutes |
| 2026-11-28 | Port 22 held at 10 Mb half duplex | DOWN within ~10 minutes |

Instead it took a four-day diagnosis reconstructed from 181 days of history.

## Deliberate non-goals

- **No SNMP.** The switch's agent is disabled, and enabling it crashes the management daemon.
- **No switch polling of any kind.** `dsPort.js` was useful once, but the CGI session is
  unreliable and its HTTP/0.9 responses are unreadable to modern browsers.
- **No LibreNMS.** It is an SNMP poller with nothing to poll on the segment that matters.
