<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: plans/netalertx-device-inventory.md % -->
<!-- %ccm_git_object_id: plans/netalertx-device-inventory.md@237 % -->
<!-- %ccm_git_commit_date: 2026-11-29 12:31:45 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: nov doc update % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
# NetAlertX Device Inventory Plan

Goal: every device NetAlertX knows about carries a standard-compliant `devName` plus
useful `devType` / `devOwner` / `devLocation` / `devGroup` / `devComments`, the data
lives in git, and it can be re-applied after a rebuild. Today 79 of 100 devices carry a
placeholder instead of a name, so the device list and the alerts are unreadable.

## What the names actually contain (measured 2026-11-16)

`devName` is **not** empty. Every one of the 100 rows has a value, which is why this
looked like a UI problem. Measured from a WAL-consistent read-only copy of `app.db`:

| Stored value | Count | `devNameSource` | Readable? |
|---|---|---|---|
| `(name not found)` | 52 | `NEWDEV` | no — literal placeholder |
| `dhcp-<ip>.kea.tt.omp` | 27 | `DIGSCAN` | no — the IP, spelled as a domain |
| a real name | 21 | `DIGSCAN` 9, `NBTSCAN` 8, `AVAHISCAN` 1, `USER` 1 | partly |

So 79 of 100 are placeholders, and several of the 21 "real" names are still junk:
`qca4002`, `tt0uoip`, `108905306`, `lwip0`. Roughly ten devices are genuinely named.
By subnet: `192.168.4.0/22` holds 52 devices of which 41 are `(name not found)` and
only the 8 `NBTSCAN` hits plus the `.41` you set by hand say anything; `192.168.1.0/24`
holds 47, mostly `DIGSCAN` DDNS names.

Two further facts fall out of the same read:

- **The `USER`-sourced name is the one you just set**, `Element.Wi-Fi.Hub` at `.41`
  (`b0:ce:18:26:f6:9e`). It is the only human-curated row in the database, which makes
  it the only row whose name must never be silently overwritten.
- **There is one junk device row**: `198.251.57.103` named
  `client-198-251-57-103.vianetdsl.com`, vendor `internet`. That is a WAN address
  recorded as a LAN device by a scan artifact, not an asset.

## Why the names are like that

Not one cause, three, and only the third is worth automating:

1. **The auto-name sources are junk by construction.** Kea holds 62 reservations but
   only 15 with a hostname, and those are device self-reports: `lwip0`, `ESP_18777C`,
   `108905306`, `QCA4002`, `TT0UOIP`, `Gateway75A2A4`. Kea DDNS then rewrites them into
   `dhcp-192-168-1-207.kea.tt.omp`, which is the IP address with extra steps. `DIGSCAN`
   recorded exactly that, which is where 27 of the placeholders come from.
2. **The one good source is DNS history, and it is not wired in.** Pi-hole FTL records
   every query per client IP. That is how `192.168.4.41` was identified as a Sengled
   hub, and it is the strongest signal for the `192.168.4.0/22` side, where Kea is not
   the DHCP server and nothing has a hostname at all.
3. **`devName` is a curated field, and nothing preserves it.** NetAlertX has no plugin
   that writes it from evidence, so it only ever holds what a human typed — and a
   rebuilt volume silently reverts to factory config
   ([`netalertx-dev1.yml`](../infra/docker/netalertx-dev1.yml:106),
   [`active-context.md`](../docs/status/active-context.md:306)). Your `.41` edit is the
   only such value in existence and it is one volume rebuild from being lost.

## Source inventory, verified 2026-11-16

| Source | Access | Holds | Use |
|---|---|---|---|
| NetAlertX devices | `app.db` read-only copy, or device API | MAC, last IP, vendor, current `devName`, first/last seen, source plugin, subnet | The target of the work |
| Pi-hole FTL | `docker exec pihole-dev1 pihole-FTL sqlite3` | per-client-IP domain history, ~3 months | **Primary attribution evidence** |
| `kea.hosts` | Postgres `ttdb_dev1`, schema `kea` | 62 reservations, 15 hostnames | IP ↔ MAC ↔ hostname for `192.168.1.0/24` |
| `kea.lease4` | same | **0 rows** — this Kea uses memfile for leases | no history available |
| `watchyourlan.now` | Postgres schema `watchyourlan` | 105 devices, 41 named, vendor string | Historic names; `.4` rows frozen ~June |
| `dhcp_history.device_summary` | Postgres schema `dhcp_history` | 58 devices, `hostnames[]` **always empty** | see optional step 6.4 |
| PowerDNS `192.168.x` A records | Postgres schema `powerdns` | **none** | dead end, no local DNS names |
| **HAL config entries + area registry** | `http://192.168.4.85:8123`, token from `/etc/tt-secrets/dev1/env/ha-mcp.env` | 111 entries; `host` per entry via the options flow; area and device name per entity via one template render | **Primary naming source.** 27 `tuya_local` entries carry `host` + a room-encoding title; yields 17 derived names, 15 of them `confirmed` |
| HA device registry | ha-mcp tools | only 4 `device_tracker` entities; no NetAlertX integration | no downstream risk when renaming |
| Snipe-IT | MariaDB, not reachable read-only from here | asset records | optional, probably sparse |

Not a source, deliberately: `NSLOOKUP` / `DIGSCAN` stay disabled. Re-enabling them is
what produced the 3,391/hr PTR burst on 2026-11-14.

## Design

![pipeline](plans/netalertx-device-inventory.md)

```mermaid
flowchart LR
    A[NetAlertX app.db readonly copy] --> E[Evidence worksheet]
    B[Pi-hole FTL domains per client] --> E
    C[Kea hosts reservations] --> E
    D[watchyourlan now] --> E
    F[HA config entries CSV] --> E
    E --> G[Human triage per subnet]
    G --> H[device-inventory.yaml in git]
    H --> I[apply_inventory dry run diff]
    I --> J[NetAlertX update-column API]
    H --> K[Generated network-devices wiki table]
    J --> L[Read back and verify]
```

### Artifacts

| Path | Kind | Purpose |
|---|---|---|
| `infra/netalertx/device-inventory.yaml` | source of truth | MAC-keyed curated record per device |
| `infra/netalertx/README.md` | doc | how to add or enrich a device |
| `scripts/netalertx/harvest_evidence.py` | tool | builds the attribution worksheet from every source above |
| `scripts/netalertx/apply_inventory.py` | tool | read, diff, patch `devName` and metadata, verify |
| `scripts/netalertx/report_unidentified.py` | tool | lists blank-name devices plus their evidence, for periodic triage |
| `wiki/hams/inventory/network-devices.md` | generated | the human-readable table, rendered from the YAML |
| `tests/netalertx/test_netalertx_inventory.sh` | test | schema, vocabulary, uniqueness, and dry-run safety |

### Inventory record shape

```yaml
version: 1
devices:
  b0:ce:18:26:f6:9e:
    name: hub-sengled-kitchen
    type: Zigbee hub
    vendor: Sengled
    owner: household
    location: kitchen
    group: iot
    confidence: confirmed          # confirmed | probable | provisional | unknown
    evidence: [pihole-dns, oui, http-banner]
    wiki: hams/inventory/device-192.168.4.41-sengled-hub.md
    comments: "Sengled Element hub; HA name not present; cloud endpoint us-elements.cloud.sengled.com"
```

Rules the apply tool enforces: MAC normalised to lowercase colon form; `name` unique
across the file; `name` matches the naming regex; `location` and `group` come from a
fixed vocabulary; a curated name is never overwritten by a blank or provisional one.

Because of the baseline above, the tool also has to understand three NetAlertX
behaviours that a naive sync gets wrong:

- `(name not found)` and `dhcp-<ip>.<zone>` are **placeholders, not names**. Any device
  whose `devName` matches either pattern is treated as unnamed and is fair game.
- A `devNameSource` of `USER` means a human typed it. The tool refuses to change those
  unless `--force` is passed, so the `.41` name cannot be clobbered by a bulk run.
- NBTSCAN has already produced duplicate and wrong names in this database (three
  distinct MACs share `HPFC3FDB1BD75D`, one of them flagged `(IP match)`). Name
  uniqueness is therefore enforced on the curated YAML, never assumed of the live data.

### Naming scheme

Prefix-first per [`Device-Naming-Standard.md`](../wiki/Device-Naming-Standard.md), with
a documented IoT sub-pattern:

```
<prefix>-<vendor><nn>-<location>      e.g. bulb-tuya03-basement, hub-sengled-kitchen, vacuum-dreame-main
```

`<nn>` is a two-digit index, part of the identity segment, so that location stays last —
the same shape as the standard's own `esp32-temp01-garage`. The index is omitted when
only one device of that kind exists.

Existing prefixes reused: `alexa`, `google`, `chromecast`, `roku`, `tv`, `bulb`,
`camera`, `print`, `ups`, `nas01`, `sw01`, `ap01`, `rt01`, `esp32`.
New prefixes the corpus needs (add to the standard in step 2.1): `hub`, `plug`,
`vacuum`, `thermo`, `lock`, `speaker`, `bridge`, `appliance`, `phone`, `tablet`,
`laptop`, `desktop`.

Controlled vocabularies: `group` in {infrastructure, network, servers, iot, media,
appliances, personal, cameras, printers, unknown}; `owner` in {matt, steve, household,
service}; `location` from the standard's location table, extended only where the house
has a room the table lacks.

## Phases

### Phase 0 — access and baseline

1. Confirm which `hams` tree is canonical — both `hams/` and `wiki/hams/` exist and
   already both hold the `.41` page. Check `git ls-files` and `namei -l` before writing
   anything, so the generated table lands in one place only.
2. Locate the live database and confirm the device corpus:
   `ls -l /mnt/ai_storage/netalertx/db/` then copy `app.db` and read it with
   `sqlite3 'file:app.db?mode=ro'` — count devices, count with non-empty `devName`,
   split by subnet. This gives the real number to work against instead of 105 from
   watchyourlan.
3. **API: already enabled, verified 2026-11-16.** No enablement step was needed. The
   API is a Werkzeug app served by `python3 -m server` on `GRAPHQL_PORT`, which is set
   to **20212** here, not the documented default 20211. `GET /devices` returns 200 with
   `Authorization: Bearer <API_TOKEN>` and 403 without it; `X-API-KEY` is not accepted.
   The token already exists in `app.conf` as `API_TOKEN` (22 chars). Note that the CLI
   and UI ports are different things: `:3731` is nginx/php and `/server/*` there returns
   403 because it is the frontend's own proxy, not the API.
   Remaining gap: that token lives only in `/mnt/ai_storage/netalertx/config/app.conf`,
   which is on the volume, so a volume rebuild resets it. Pinning it via
   `/etc/tt-secrets/dev1/env/netalertx.env` with `env_file:` needs sudo and is the one
   outstanding Phase 0 item. The harvester and apply tool read the token from
   `--token`, then `$NETALERTX_API_TOKEN`, then `--app-conf`, so nothing depends on the
   pinning having happened.
4. Extend the compose post-rebuild block: assert `SETTING_API_TOKEN` is present, and
   name `apply_inventory.py --apply` as the documented restore step. This turns the
   current tripwire into something actionable.

### Phase 1 — evidence worksheet

5. Write `scripts/netalertx/harvest_evidence.py`. Per live device it emits: IP, MAC,
   vendor (OUI or NetAlertX), Kea reservation hostname, `watchyourlan` name, the HAL
   integration/device/area, the top three Pi-hole domains for that client IP, current
   `devName`, and the derived name.
   - **HAL is read directly, not via a maintained file.** No hand-kept CSV: `host` comes
     from each entry's options flow, the room from the area registry in one template
     render, and the device identity from the device registry. TLS noted below.
   - DNS aggregation only: `GROUP BY client, domain ORDER BY count DESC`, filtered to
     the last 30-90 days and to the two scanned subnets; drop noise domains such as
     `*.plex.direct`, connectivity checks and PTR chatter.
   - Output `plans/netalertx-evidence-<date>.md`, JSON, and a seeded inventory YAML.

   Three HAL facts the implementation had to accommodate, all measured:

   - **Config-entry options are not on any REST endpoint.** `GET
     /api/config/config_entries/entry` returns metadata only. The only programmatic read
     is to start the entry's options flow and take the field default, which is also what
     ha-mcp does. Each flow is deleted immediately so HAL accumulates nothing.
   - **`config_entry_id()` resolves `switch_as_x` shadows to the wrapper entry**, so a
     Tuya light reports an entry whose options are `invert`, not `host`. The join is by
     device title, not entry id.
   - **`area_name()` returns display names** (`Living Room`), not area ids, so both are
     slugged before mapping to a location token.

   Two quality signals fall out and are worth keeping: a title that names a room the
   area registry disagrees with (`.124` is titled `office` but registered to Library;
   `.118` is titled `bathroom` but registered to Master Bath), and a title shared by
   several entries so the room cannot be attributed (three `tl.USB 4way powerstrip`
   devices). Both are reported, neither is guessed.

### Phase 2 — vocabulary and first pass

6. Update [`wiki/Device-Naming-Standard.md`](../wiki/Device-Naming-Standard.md): add
   the IoT/appliance prefix table, the `<prefix>-<vendor><nn>-<location>` sub-pattern,
   the `group`/`owner` vocabularies, and the rule that an unidentifiable device keeps a
   blank name rather than a guessed one.
7. Create `infra/netalertx/device-inventory.yaml` seeded with what is already known:
   the Sengled hub, `monolith`, the Bosgame/Plex host, `esp32-node06`, the Dreame L40
   and its sibling, the `.1` Tuya devices that HA can name by IP, the Linksys PAP, the
   UniFi U-Bolt, the IPCAM, and the Galaxy Tab S2. Each with evidence and confidence.
8. Triage the worksheet subnet by subnet, filling name/type/location/owner/group and
   marking confidence. Ambiguous rows are recorded as `confidence: unknown` with the
   evidence attached, not guessed.

### Phase 3 — apply and verify

9. Write `scripts/netalertx/apply_inventory.py`: load YAML, read live devices, normalise
   MACs, print a field-level diff. Default is dry run. `--apply` PATCHes only changed
   fields via `update-column`, one column at a time, with the current values written to
   `plans/netalertx-preapply-<timestamp>.json` first as the rollback artifact.
   `--verify` re-reads and asserts the expected count of named devices.
10. Apply, then read back: number of devices with non-empty `devName` before and after,
    and a spot check that a renamed device still shows correctly in the UI.

### Phase 4 — documentation

11. Add `--write-docs` to the apply tool, rendering
    `wiki/hams/inventory/network-devices.md` from the YAML: name, type, MAC, last IP,
    location, owner, group, confidence, evidence link. Deep-dive pages like the Sengled
    one stay hand-written and are linked from the row.
12. Link the new table from `wiki/hams/README.md` and from the standard's
    "Current Device Assignments" section, so the naming standard and reality point at
    each other.

### Phase 5 — stop it rotting

13. `scripts/netalertx/report_unidentified.py` plus a weekly systemd timer in the
    `tt-*` house style: report blank-name devices with their evidence, so new arrivals
    are triaged instead of accumulating. Report only — no automatic naming, because a
    guessed name defeats the purpose of an unknown-device alert.
14. Write `tests/netalertx/test_netalertx_inventory.sh` proving: YAML parses; every MAC
    is normalised and unique; every name is unique and regex-valid; every location and
    group is in vocabulary; dry run against a fixture database touches no API; and the
    token is sourced from the secret file rather than inline in compose.
15. Optional, separate: fix `dhcp_history` so the parser actually fills `hostnames[]`
    (`infra/dhcp/scripts/monitoring/parse-kea-logs.py` already parses a hostname field,
    yet all 58 rows are empty). It would make IP↔hostname history durable and reduce
    future triage. Out of scope unless wanted.

## Risks and how the plan handles them

| Risk | Handling |
|---|---|
| Guessing names creates false confidence | `confidence` field; unknown stays blank; evidence recorded per row |
| Names drift from what you call devices day to day | HA/vendor name always in `devComments`, generated table shows both |
| The `192.168.4.0/22` side has no DHCP history and no scanner | Pi-hole DNS is the attribution source there; expect more `probable` and `unknown` rows on that subnet |
| Randomized private MACs (`42:aa:e5:...` style) | Cannot be named reliably; record as unknown with owner from the eero app |
| A rebuilt volume wipes curated config | Inventory lives in git; `apply --apply` is the documented restore |
| Renaming breaks something | Verified: HA has no NetAlertX integration and only 4 device trackers, so nothing consumes `devName` |
| Bulk API writes mis-target devices | Dry run by default, field-level diff, pre-apply snapshot, read-back verification |
| Re-enabling name lookups brings back the PTR storm | `NSLOOKUP`/`DIGSCAN` remain disabled; DNS evidence is read from FTL, never queried |

## Definition of done

- `infra/netalertx/device-inventory.yaml` covers every device NetAlertX lists, each
  either named with a confidence and an evidence trail, or explicitly `unknown`.
- Every name in NetAlertX matches the YAML and passes the vocabulary and regex checks.
- `wiki/hams/inventory/network-devices.md` is generated, committed, and linked from the
  naming standard and the HAMS README.
- A weekly report surfaces anything new that has no name.
- `bash tests/netalertx/test_netalertx_inventory.sh` exits 0.
