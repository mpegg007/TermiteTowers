<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: wiki/ports.md % -->
<!-- %ccm_git_object_id: wiki/ports.md@237 % -->
<!-- %ccm_git_commit_date: 2026-11-29 12:31:45 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: nov doc update % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
<!-- %git_commit_history: 2026-11-13 mpegg changes 261113 -->
<!-- %git_commit_history: 2026-11-09 mpegg zoo.261109 -->
<!-- %git_commit_history: 2026-10-31 mpegg fix(docs): correct the edge model — WAN 443 is DNATed to 3261 -->
<!-- %git_commit_history: 2026-10-31 mpegg feat(nginx): expose wordbank and soundbank, make analacres hosts gate-ready -->
<!-- %git_commit_history: 2026-10-29 mpegg mkdocs updates -->
<!-- %git_commit_history: 2026-10-28 mpegg misc updates -->
<!-- %git_commit_history: 2026-09-25 mpegg chore(homarr): retire Homarr - configured but never used day to day -->
 <!-- %git_commit_history: 2026-06-10 mpegg  june bulk update  -->
<!-- %git_commit_history: 2026-03-22 mpegg  march updates  % -->
<!-- %git_commit_history: 2026-02-07 mpegg  comment cleanup  % -->
<!-- %git_commit_history: 2026-02-07 mpegg  feb2026  % -->
<!-- %git_commit_history: 2025-12-15 mpegg  monday drop  % -->
<!-- %git_commit_history: cleanup % -->
<!-- %git_commit_history: november changes % -->
<!-- %git_commit_history: commen block updates % -->
<!-- %git_commit_history: adding secret-service % -->
<!-- %git_commit_history: docker updates % -->
<!-- %git_commit_history: big update % -->
<!-- %git_commit_history: service updates % -->


# Ports Inventory 

This page tracks host and service ports used across TermiteTowers using a systematic range-based allocation.

## Docker Network Assignment

**Core Infrastructure Network:**

- Network: `powerdns-dev1_powerdns-net`
- Services: Pi-hole, PowerDNS (DNS/Admin), WebAI, and other services in the 3000-3099 range

**App Services Network:**

- Network: `app-services-net-dev1`
- Services: Homepage, Mealie, Homarr, LLM Server API, and other Home Automation/Daily Tools in the 3300-3399 range

**Other Categories:**

- Media, Security, Databases, Monitoring, AI, Asset Management: Use dedicated networks if needed, or default to app-services-net-dev1 if inter-app communication is required.

**Guidance:**

- When adding a new app, check its port category and attach it to the recommended network for isolation and management.

## Port Allocation Strategy

| Range | Category | Description |
|-------|----------|-------------|
| 3000-3099 | Core Infrastructure | Primary services, admin interfaces, DNS |
| 3100-3199 | Development & DevOps | Package registries, development tools |
| 3200-3299 | Content & Documentation | Wiki, documentation, CMS |
| 3300-3399 | Home Automation & Daily | Dashboard, kitchen, daily tools |
| 3400-3499 | Media & Entertainment | Photos, Plex, *arr services, torrents |
| 3500-3599 | Security & Secrets | Vault, SOPS, auth services |
| 3600-3699 | Databases & Data | DB admin tools, data management |
| 3700-3799 | Monitoring & Ops | Uptime, logs, metrics, observability |
| 3800-3899 | AI & Machine Learning | Ollama, LLM interfaces, AI tools |
| 3900-3999 | Asset & IT Management | Asset tracking, inventory, tickets |

## Current Service Allocation

| Service                        | Subdomain                        | Host Port | Container Port | Category  | Status           |
|--------------------------------|----------------------------------|-----------|----------------|-----------|------------------|
| Pi-hole Admin                  | pihole.termitetowers.ca          | 3010      | 80             | Core      | ✅ **NEW**       |
| Nginx Admin/Config UI          | nginxadmin.termitetowers.ca      | 3011      | TBD            | Core      | 🕒 Planned       |
| PowerDNS Admin                 | dns.termitetowers.ca             | 3020,3021 | 80,8080        | Core      | ✅ **UPDATED**   |
| DNS Management (PowerDNS Admin)| dnsadmin.termitetowers.ca        | 3022      | TBD            | Core      | 🕒 Planned       |
| Network Tools (DHCP Admin)     | nettools.termitetowers.ca        | 3030      | TBD            | Core      | 🕒 Planned       |
| Load Balancer Admin            | loadbalancer.termitetowers.ca    | 3040      | TBD            | Core      | 🕒 Planned       |
| PowerDNS DNS                   | (localhost only)                 | 3053      | 53             | Core      | ✅ **NEW**       |
| LobeChat                       | lobe.termitetowers.ca            | 3100      | 3210           | DevOps    | ✅ Correct       |
| WebAI                          | webai.termitetowers.ca           | 3101      | 8080           | DevOps    | ✅ UPDATED       |
| Private PyPI                   | packages.termitetowers.ca        | 3110      | 3141           | DevOps    | 🔄 **TO MIGRATE**|
| PyPI Proxy                     | pypi.termitetowers.ca            | 3120      | 4080           | DevOps    | 🔄 **TO MIGRATE**|
| SearXNG                        | search.termitetowers.ca          | 3130      | 8080           | DevOps    | ✅ Correct       |
| Git Services (Gitea/GitLab)    | git.termitetowers.ca             | 3131      | TBD            | DevOps    | 🕒 Planned       |
| CI/CD (Jenkins/GitHub Actions) | cicd.termitetowers.ca            | 3140      | TBD            | DevOps    | 🕒 Planned       |
| Wiki.js                        | wiki.termitetowers.ca            | 3200      | 3000           | Content   | ✅ Correct       |
| MkDocs Documentation           | docs.termitetowers.ca            | 3210      | 8000           | Content   | ✅ **NEW**       |
| Blog/CMS                       | blog.termitetowers.ca            | 3220      | TBD            | Content   | 🕒 Planned       |
| Nextcloud (filebank)           | filebank.analacres.ca            | 3230      | 80             | Content   | ✅ Live — listener 3261; nextcloud.termitetowers.ca redirects |
| File Sharing                   | fileshare.termitetowers.ca       | 3240      | TBD            | Content   | 🕒 Planned       |
| News/RSS                       | news.termitetowers.ca            | 3250      | TBD            | Content   | ✅ **NEW**       |
| justanotherhuman.ca (HTTP)     | justanotherhuman.ca              | 3259      | —              | Content   | ✅ External only |
| justanotherhuman.ca (HTTPS)    | justanotherhuman.ca              | 3260      | —              | Content   | ✅ External only |
| Mealie                         | mealie.termitetowers.ca          | 3301      | 80             | Home      | ✅ app-services-net-dev1 |
| Homarr — RETIRED 2026-09-26       | —                                | 3310 free | —              | —         | ⛔ Retired — see `runbook-homarr.md` |
| Radicale CalDAV                | calendars.termitetowers.ca       | 3320      | 5232           | Home      | ✅ **NEW**       |
| Note-Taking Apps               | notes.termitetowers.ca           | 3330      | TBD            | Home      | 🕒 Planned       |
| HA-MCP                         | (private LAN endpoint)           | 3340      | 8086           | Home      | ✅ app-services-net-dev1 |
| LLM Server API                 | llmapi.termitetowers.ca          | 3350      | 8000           | Home      | ✅ **NEW**       |
| Homepage                       | homepage.termitetowers.ca        | 3360      | 3000           | Home      | ✅ app-services-net-dev1 |
| Immich                         | immich.justanotherhuman.ca       | 3400      | 2283           | Media     | ✅ **UPDATED**   |
| Image Tag API v1               | (immich enhancement)             | 3410      | —              | Media     | ✅ **NEW**       |
| Image Tag API v2               | (immich enhancement)             | 3411      | —              | Media     | ✅ **NEW**       |
| Image Tag API v3               | (immich enhancement)             | 3412      | —              | Media     | ✅ **NEW**       |
| Water Meter Viewer             | (localhost)                       | 3414      | —              | Media     | ✅ **NEW**       |
| Plex                           | media.termitetowers.ca           | 3420      | 32400          | Media     | 🔒 Reserved      |
| Sonarr                         | sonarr.termitetowers.ca          | 3421      | 8989           | Media     | 🔒 Reserved      |
| Radarr                         | radarr.termitetowers.ca          | 3422      | 7878           | Media     | 🔒 Reserved      |
| Prowlarr                       | prowlarr.termitetowers.ca        | 3423      | 9696           | Media     | 🔒 Reserved      |
| qBittorrent                    | qbit.termitetowers.ca            | 3424      | 8080           | Media     | 🔒 Reserved      |
| Lidarr                         | lidarr.termitetowers.ca          | 3425      | 8686           | Media     | 🔒 Reserved      |
| Readarr                        | readarr.termitetowers.ca         | 3426      | 8787           | Media     | 🔒 Reserved      |
| Vault                          | vault.termitetowers.ca           | 3500      | 3000           | Security  | 🔄 **TO MIGRATE**|
| Authelia SSO portal            | auth.analacres.ca (planned)      | 3530      | 9091           | Security  | 🕒 Planned — Phase 2, loopback only |
| Certificate Management         | certs.termitetowers.ca           | 3540      | TBD            | Security  | 🕒 Planned       |
| dbGate                         | dba.termitetowers.ca             | 3600      | 3000           | Database  | ✅               |
| MySQL Workbench Equivalent     | mysqlworkbench.termitetowers.ca  | 3620      | TBD            | Database  | 🕒 Planned       |
| Redis Admin                    | redisadmin.termitetowers.ca      | 3630      | TBD            | Database  | 🕒 Planned       |
| MongoDB Admin                  | mongodbadmin.termitetowers.ca    | 3640      | TBD            | Database  | 🕒 Planned       |
| Uptime Kuma                    | kuma.termitetowers.ca            | 3700      | 3001           | Monitor   | ✅ **UPDATED**   |
| Dozzle                         | dozzle.termitetowers.ca          | 3710      | 8080           | Monitor   | ✅ **UPDATED**   |
| Prometheus                     | prometheus.termitetowers.ca      | 3720      | 9090           | Monitor   | ✅ loopback+auth |
| node-exporter                  | (none — scraped on monitor net)  | —         | 9100           | Monitor   | ✅ **NEW**       |
| watchYourLan                   | watchyourlan.termitetowers.ca    | 3730      | 8840           | Monitor   | ✅ **NEW**       |
| NetAlertX                      | netalert.termitetowers.ca        | 3731      | 8840           | Monitor   | ✅ **NEW**       |
| Grafana                        | grafana.termitetowers.ca         | 3721      | 3000           | Monitor   | ✅ loopback+login |
| Log Aggregation                | logs.termitetowers.ca            | 3740      | TBD            | Monitor   | 🕒 Planned       |
| Performance Monitoring         | perfmon.termitetowers.ca         | 3750      | TBD            | Monitor   | 🕒 Planned       |
| Ollama API                     | ollama.termitetowers.ca          | 3800      | 11434          | AI        | 🔄 **TO MIGRATE**|
| Text Generation UI             | textgen.termitetowers.ca         | 3811      | TBD            | AI        | 🕒 Planned       |
| Stable Diffusion               | stablediff.termitetowers.ca      | 3820      | TBD            | AI        | 🕒 Planned       |
| ComfyUI                        | comfyui.termitetowers.ca         | 3830      | 8188           | AI        | ✅ **INTEGRATED**|
| Model Management               | modelmgmt.termitetowers.ca       | 3840      | TBD            | AI        | 🕒 Planned       |
| AI Training Tools              | aitrain.termitetowers.ca         | 3850      | TBD            | AI        | 🕒 Planned       |
| Snipe-IT                       | asset.termitetowers.ca           | 3900      | 80             | Assets    | ✅ **UPDATED**   |
| Inventory Management           | inventory.termitetowers.ca       | 3910      | TBD            | Assets    | 🕒 Planned       |
| IT Documentation               | itdocs.termitetowers.ca          | 3920      | TBD            | Assets    | 🕒 Planned       |
| Ticketing System               | tickets.termitetowers.ca         | 3930      | TBD            | Assets    | 🕒 Planned       |
| EspHome                        | esphome.termitetowers.ca         | 6052      | 6052           | Home      | ✅ **HOST**      |

### analacres.ca listener (3261)

`memorylab`, `wordbank` and `soundbank` are proxy-only vhosts sharing one TLS
listener on monolith, port `3261`. They add **no** host port of their own: one
router forward covers all of them, and nginx picks the vhost by SNI. Each has a
per-host certificate and its own A record in `infra/dns/godaddy-ddns.sh`.

`auth.analacres.ca` joins them in Phase 2, publishing Authelia on loopback
`127.0.0.1:3530` to container port `9091`. Because it is bound to loopback,
nginx is its only client; the portal port never appears on the LAN or WAN.

LAN clients reach these hostnames exactly as external clients do: WAN `443` is
DNATed to monolith `3261` and hairpin NAT works, so a LAN query that resolves to
the WAN IP still lands on monolith. There is no `analacres.ca` zone in
PowerDNS, which only means LAN traffic hairpins through the router instead of
staying local — an optimisation to make later, not a fault. See
`runbook-authelia.md` §8.

Note also that `3261` is **not** exposed at the WAN. Only `443` is, and the
router translates it to `3261` internally. Every analacres.ca URL is therefore
portless.

## Migration Progress

Track the migration of services to the new port allocation:

| Service | Old Port | New Port | Docker ✅ | Nginx ✅ | Complete |
|---------|----------|----------|-----------|----------|----------|
| Private PyPI | 3141 | 3110 | ⏳ | ⏳ | ❌ |
| PyPI Proxy | 4080 | 3120 | ⏳ | ⏳ | ❌ |
| Ollama API | 11434 | 3800 | ⏳ | ⏳ | ❌ |
| Immich | 3370 | 3400 | ✅ | ✅ | ✅ |
| Image Tag API | 3812-3814 | 3410-3412 | ✅ | ✅ | ✅ |

## Notes

- Port allocation follows systematic ranges for easy management and discovery
- Each category has 100 ports available for growth
- Migration should be done service by service: Docker first, then Nginx
- Test each service after migration to ensure functionality
- Update this document as migrations are completed

Updated: 2026-07-18

Additional Information: Port Allocation Rationale & Strategy

🎯 Port Allocation Strategy

Legacy Issues:

Ports are scattered (3000, 3100, 3200, 3141, 3300-3310, 4080, 11434)
No logical grouping by service type
Hard to remember and manage
Gaps make it unclear what's available
Better Approach: Range-Based Allocation

3000-3099: Core Infrastructure & Admin
3100-3199: Development & DevOps Tools
3200-3299: Content & Documentation
3300-3399: Home Automation & IoT
3400-3499: Media & Entertainment
3500-3599: Security & Secrets Management
3600-3699: Databases & Data Tools
3700-3799: Monitoring & Observability
3800-3899: AI & Machine Learning
3900-3999: Reserved/Future Use
Proposed Port Reassignment:

Core Infrastructure (3000-3099):

3000 - WebAI (keep as-is, primary web interface)
3010 - Nginx Admin/Config UI (future)
3020 - DNS Management (PowerDNS Admin)
3030 - Network Tools (future DHCP admin)
3040 - Load Balancer Admin (future)
Development & DevOps (3100-3199):

3100 - LobeChat (keep as-is)
3110 - Package Registry (PyPI)
3120 - PyPI Proxy
3130 - Git Services (future Gitea/GitLab)
3140 - CI/CD (future Jenkins/GitHub Actions runner)
Content & Documentation (3200-3299):

3200 - Wiki.js (keep as-is)
3210 - Documentation sites (future)
3220 - Blog/CMS (future)
3230 - File sharing (future)
Home Automation & Daily Tools (3300-3399):


3310 - (freed) Home Dashboard — Homarr retired 2026-09-26
3320 - Calendar/Planning tools (future)
3330 - Note-taking apps (future)
Media & Entertainment (3400-3499):

3400 - Immich (photo management)
3410 - 3412 - Image Tag API (Immich enhancement)
3414 - Water Meter Viewer
3420 - Plex/Media Server
3421 - Sonarr
3422 - Radarr
3423 - Prowlarr
3424 - qBittorrent
3425 - Lidarr
3426 - Readarr
Security & Secrets (3500-3599):

3500 - Vault (Infisical)

3530 - Auth/SSO services (future)
3540 - Certificate management (future)
Databases & Data (3600-3699):

3600 - dbGate (primary DB admin)
3610 - pgAdmin (PostgreSQL specific)
3620 - MySQL Workbench equivalent
3630 - Redis admin (future)
3640 - MongoDB admin (future)
Monitoring & Ops (3700-3799):

3700 - Uptime Kuma
3710 - Dozzle (container logs)
3720 - Prometheus (127.0.0.1 only; nginx + auth_basic)
3721 - Grafana (127.0.0.1 only; nginx + Grafana's own login, no auth_basic)
3730 - watchYourLan
3731 - NetAlertX
3740 - Log aggregation (Syslog-ng)
3750 - Performance monitoring (future)
AI & ML (3800-3899):

3800 - Ollama API (move from 11434)
3810 - Text generation UI
3820 - Stable Diffusion
3830 - ComfyUI
3840 - Model management
3850 - AI training tools
Asset Management (3900-3999):

3900 - Snipe-IT (asset tracking)
3910 - Inventory management
3920 - IT documentation
3930 - Ticketing system (future)
Benefits of This Approach:

🧠 Memorable: Easy to remember service types by range
📈 Scalable: Room for growth in each category
🔍 Discoverable: Know immediately what type of service a port hosts
🛠️ Maintainable: Easy to add new services without conflicts
📚 Self-Documenting: Port number tells you the service category