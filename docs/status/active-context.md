<!-- %ccm_compact: path=docs/status/active-context.md branch=dev1 committed=2026-12-03T19:55:29-05:00 sha=6af7ed9 -->
# Active Context

What the project is doing right now. Freshness is deliberately **not** hand-written —
it comes from git:

```bash
git log -1 --format=%cI -- docs/status/active-context.md
```

`docs/` is outside `docs_dir: wiki`, so this page is tracked and CCM-managed but never
published.

Line 1 is a **compact CCM header**: the hook maintains `committed=` and `sha=` from the
last commit that touched this file, so the file states its own provenance without the
9-line block and the 50-entry history trail the full header carries. Everything after
line 1 is content. Do not hand-edit the `committed=` or `sha=` values — the hook
overwrites them, and a hand-written date is how the retired memory bank came to claim a
date nine commits behind reality.

## Current work focus

Twelve threads, ordered by whether they are live risk:

1. **Database backups for `ttdb_dev1` and `ttphoto_dev1` — built, installed, scheduled and
   proven once.** Both databases had no backup at all until 2026-11-13. A user-level job
   (`infra/backups/scripts/backup-db-user.sh`) dumps over the local socket as `mpegg-adm`
   with peer auth, asserts the expected schemas are present in the dump's table of
   contents, encrypts with `age` under the `general` tier and prunes at 14 days. Four units
   in `infra/systemd/user/` are installed in `~/.config/systemd/user`, both timers are
   enabled, `Linger=yes`, and the next fires are **Sat 2026-11-14 03:54 and 04:10 EST**.
   First manual dumps verified and uploaded to Jotta. What is *not* done: no timer-triggered
   run has occurred yet, no restore has ever been tested, and `infra/backups/README.md` does
   not mention either job.
2. **Monitoring archive, Kuma → Postgres — done 2026-11-13.** The `monitoring` schema is applied
   to `ttdb_dev1` and backfilled: 2,337 daily rows across 181 days (2026-05-17 .. 2026-11-13) for
   15 monitors, plus 11 incidents. The source is **`kuma.db`, not Prometheus** — `/metrics` returns
   401 and a Prometheus-only path would have started from the scrape day and dropped the backlog.
   [`scripts/archive-monitor-history.sh`](../../scripts/archive-monitor-history.sh) snapshots the
   database with SQLite's online backup API inside the container.

   **Scheduled and running as of 2026-11-14.** `tt-monitor-archive.timer` is a **system** timer,
   not a user unit — `systemctl --user list-timers` reports nothing for it while
   `systemctl list-timers` shows last fire 2026-11-14 09:41:13 EST and next 05:15. It is writing:
   `monitoring.monitor_daily` has grown 2,337 → 2,351 rows and `monitor_incident` 11 → 18.
   Backup needs nothing new — the daily `tt-backup-db-ttdb` dump covers the whole database and
   asserts `monitoring` in `EXPECT_SCHEMAS`. `monitor_incident` only backfills ~2 days because
   Kuma prunes `heartbeat`; it accumulates from each run forward.
3. **Backup key custody redesign** (`infra/backups/`). Per-tier DEKs wrapped by a master
   keyring. Phases 1, 2, 3 and 5 are committed; see `wiki/system-patterns.md` §5. Phase 4
   still has no commit.
4. **Promotion manifest redesign — parked, and on 2026-11-13 the deploy-side half was removed
   from the deploy path.** See [`promotion-manifest-handoff.md`](promotion-manifest-handoff.md).
   Cross-repo promotion and the promote repo as the approval boundary are settled and written
   into `docs/design/promotion-model.md` §4.5/§4.6; the manifest field list is open and nothing
   is implemented. The §4.5 ownership table is known-wrong: policy and manifests move to the
   promote repo.

   **Deploy record: reverted, not patched.** `deploy-dev1.yml` and `deploy-prd.yml` are back to
   `actions/checkout@v4` + `rsync -a --delete` with no archive or record step. The record step
   failed every dev1 push because its state directory was `/srv/dev1` — the *parent* of the run
   area — which is `mpegg-adm:tt-docker 0755` while the job runs as `tt-deploy` (uid 2006,
   group `tt-deploy` only). `-w /srv/dev1` was never true; verified with
   `sudo -u tt-deploy test -w /srv/dev1` → not writable. `/srv/dev1/tt` passed the earlier
   checks only because it has its own owner. Commit `17fef65` had *named* the failure rather
   than fixed it, which is why it read as addressed and kept recurring.

   The scripts stay in `scripts/deploy/` with `--state-dir` now required (the old default was
   the broken location) and `tests/deploy/test_deploy_state.sh` passing 6/6, but **no workflow
   invokes them and CI does not gate on them**. Resuming needs one host step that has not been
   run: `sudo install -d -o tt-deploy -g tt-deploy -m 0750 /var/lib/tt-deploy`.
5. **MkDocs live-reload defect** (`scripts/mkdocs/`). The staging fix is **designed and
   approved, partially written, and NOT deployed**. `stage-docs.sh` has since been repaired
   in the working tree (the writable-scratch guard has its `exit 1` and `fi` again, and
   `cleanup` is defined before the `trap`), so the earlier "not currently runnable" note is
   stale. Live state is unchanged: `mkdocs.yml` still declares `docs_dir: wiki`, the
   entrypoint is not overridden, the container runs `mkdocs serve` directly, and a reload
   build still aborts on `/docs/wiki/infra/docker/env/ha-mcp.env`. **Hold** until instructed.
6. **Project-context housekeeping.** `memory-bank/` is retired; volatile status lives here.
   This page and [`progress.md`](progress.md) had drifted three weeks behind reality and were
   rewritten on 2026-11-13 from measured host state rather than from the repo.
7. **Jotta upload watchdog — built 2026-11-14, deliberately not armed yet.** Nothing before
   today proved a backup file actually *left the host*: `BackupStale` reads file mtimes and
   `tt-backup-*.service` proves only that a job ran. Neither can see the documented failure
   where a file sits in `have not been backed up` forever with no error in
   `~/.jottad/jottabackup.log`, because the transfer is never *started*.
   [`scripts/check-jotta-uploads.py`](../../scripts/check-jotta-uploads.py) reads
   `jotta-cli status --json` and pushes a verdict to a Kuma **Push** monitor: red when
   `jottad` is down, when a root's backlog stops shrinking for 30 min, on per-root transfer
   errors, or when a root still on disk leaves the backup set. Plateau detection rather than
   "not up to date" is what keeps a legitimate 20 GiB `/gallery/immich/pics` transfer green.
   Measured: `Count` in that JSON equals `jotta-cli dump` per-root totals, so `Count` means
   "already on the server" and `Uploading` is the backlog — and the `Up to date - <date>` line
   is **not** a heartbeat (the repo's own healthy example shows it a month old). Units are
   staged in `~/.config/systemd/user` and daemon-reloaded, but the **timer is disabled** until
   the Kuma monitor exists and holds a token. Runbook:
   [`wiki/runbook-jotta-uploads-monitor.md`](../../wiki/runbook-jotta-uploads-monitor.md).

   The same session rotated all three Kuma push tokens into
   `/etc/tt-secrets/dev1/env/kuma-push.env` and exposed two defects that rotation set off. The
   DHCP and DNS health checks **never read that file at all** — DNS silently fell back to an
   inline token and DHCP used a hardcoded one — so rotating broke monitors 11 and 12 with no
   error, because both wrapped `curl` in `curl … | logger`, which returns logger's status and
   not curl's. All three readers now take a bare token, a full URL, or a URL with a query
   string, and log a failed push instead of swallowing it.
8. **TTS engine trial — Voxtral rejected, Kokoro works, the listening verdict is the only thing
   left. 2026-11-18.** **Purpose, confirmed late and the omission that wasted the session: this is
   for epub → chapter audio for AudioBookshelf** (`wordbank.analacres.ca`, served from
   192.168.4.63 — a different machine from this one). It is **not** for spoken announcements;
   piper/Wyoming keeps working and is unrelated. That framing changes every test: chapter-length
   endurance and number/abbreviation handling matter, while cold start, VRAM contention with
   Ollama and any playback target do not.
   Voxtral TTS (`mistralai/Voxtral-4B-TTS-2603` under
   `vllm/vllm-omni:v0.32.0`) **does not fit this host**: bf16, `--quantization fp8`, and
   fp8 + `--enforce-eager` all died at stage-0 init, never returning `/health` and never
   producing audio. The binding constraint is the **desktop session, not the card** — a container
   sees 15.45 GiB of the 16,311 MiB RTX 5060 Ti (Blackwell, sm_120, driver 580.178.04 / CUDA 13.0)
   with only **11.3 GiB free**, against the model's own 12.36 GiB request. fp8 is not a rescue: it
   resolves to `fp8_per_tensor` and quantizes only the 104 decoder linear layers, leaving the
   codec stage bf16, so peak in-use memory went *up* across the runs (10.42 → 11.23 → 11.28 GiB).
   **Kokoro-82M works and is cheap**: `ghcr.io/remsky/kokoro-fastapi-gpu:v0.9.1-cu128` (the
   `-cu126` image does not cover sm_120), 24 kHz, ~2.2 GB VRAM, 877 ms for a 54.5 s paragraph —
   and the **CPU image needs no VRAM at all**, 7,843 ms for the same text, still 7× faster than
   realtime. Voxtral is not disproven on quality; nobody has heard it.
   Carry-forward facts: neither engine has an en-ZA, en-HK, en-SG, en-AU or en-IN voice, so those
   accents require cloning, not a voice list; piper renders at −0.0 dBFS against Kokoro's
   −3.2..−8.3 dBFS, so any A/B must be level-matched or it compares a voice to a volume setting;
   `poc/free-vram.sh` releases VRAM through the Ollama and ComfyUI HTTP APIs and **the whole trial
   ran without `sudo`**. Unchanged blocker for the payoff: `media_player.bathroom_speaker` has been
   `unavailable` since 2026-10-14 and Echo speakers are fixed-voice, so no new voice is audible
   anywhere yet.
   Files: [`plans/tts-poc.md`](../../plans/tts-poc.md),
   [`plans/voxtral-tts.md`](../../plans/voxtral-tts.md) (productionisation, parked),
   [`poc/scorecard.md`](../../poc/scorecard.md) (measurements).
   **Process lesson, stated plainly:** the data flow was inverted. The table was generated *from*
   the script, so the user's notes sat downstream of an order they did not control, and every
   playlist change broke the alignment; then audio was repeatedly played back while validating the
   tooling itself. Corrected 2026-11-18: [`poc/voices.md`](../../poc/voices.md) is the **source of
   truth** — three columns, `Engine | Voice | Notes`, row order is playback order — and
   [`poc/audition.sh`](../../poc/audition.sh) reads it, synthesises any missing voice, and prints
   the note from the previous pass so verdicts sharpen across passes. Add a row, move a row,
   append to `Notes`; nothing regenerates anything. `listening-sheets.md`, `make-sheets.sh`,
   `rank.sh` and `ratings.tsv` were deleted.
   **End to end, 2026-11-19 — epub → chapter audio → AudioBookshelf is proven on one book.** The
   whole path runs and the result is playable in the library. `Starter Villain` was pulled from
   AudioBookshelf with [`scripts/abs-api.sh`](../../scripts/abs-api.sh) `ebook`, converted with
   `epub_to_audiobook` (venv at `~/source/epub_to_audiobook/.venv`, Kokoro driven through its
   `openai` provider) and pushed back with the same client. One chapter measured: 17,557 chars →
   11 chunks → 15:56 of audio, i.e. **no truncation** — a 1,800-char chunk against Kokoro's
   ~400-char context is not a problem. Whole book: **37 files, 338 MB, 6 h 19 m of audio produced
   in 7 min 4 s, 0 errors.** Per-chapter durations are 8–22 min, which is what makes
   chapter-length endurance testable at all.
   `--search_and_replace_file` is a working deterministic front end: of the 12 `text=[` lines sent
   to Kokoro, **0 still contained `CNBC`** and 3 contained `C N B C`; 0 contained `Mr.` and 3
   contained `Mister`. Acronyms and abbreviations are a rules-file problem, not a model problem.
   **The upload gotcha that cost two wrong diagnoses:** `POST /api/upload` takes `folder` as the
   folder **id** (`5104c7ba-eb6c-46eb-9f04-283e6468bf05`), **not a path** — a path returns 404
   "Folder not found", which reads like a permission failure and is not. Two further facts were
   only learned by trying: the endpoint **appends to the existing item and rescans it itself** (no
   separate scan call, and no duplicate item even though `<folderDir>/<author>/<title>` already
   existed), and it is **idempotent** — a second run reports `already-there=37 uploaded=0
   failed=0`. `POST /api/libraries/<id>/scan` is **403 for a non-admin token**, so scanning is not
   the delivery path. The token is deliberately least-privilege — type `user`, `upload` and
   `update` true, **`delete` false** — so the 10 stray `eg-*` samples still on the item are removed
   in the UI, by design.
   **Privilege decision, recorded because the reasoning was inverted twice in this session:**
   `poc/books/deliver.sh` (rsync over CIFS) was written and then deleted unused. A `sudo mount` is
   root over the whole volume with no audit trail; a scoped upload token that can add files and
   cannot delete them is the smaller privilege. The API won.
   **Two defects this exposed, neither fixed yet:** the **voice is not written into the output** —
   sibling dirs `out/bm_george/` and `out/bm_daniel/` name the voice by convention, `out/full/` does
   not, and ID3 carries only album/artist/title/track, so the narrator of a finished render is
   unrecoverable from the artefacts (durations prove `full/` is a fourth render: 922.8 s against
   emma 956.9, daniel 914.1, george 1093.2); and the render includes five junk tracks,
   `0033`–`0037` (other-books ad, about-the-author, purchase boilerplate, CONTENTS, fiction
   disclaimer), which `--chapter_start 4 --chapter_end 32` drops.
9. **Next thread — the per-book parameter file is the real interface, and the audio can carry its
   own provenance. 2026-11-19, from the user's own read of the work.** Two ideas to open with next
   time; both are his, recorded because they change the shape of the pipeline rather than just
   adding to it.
   **(a) Pre-scan the book once, then derive the rules from it.** The pipeline currently hard-codes
   `poc/books/rules-starter-villain.txt` for one title, which is a smell, not a design: retyping a
   rules file per book is exactly the "this is work" complaint in a new costume. The shape his
   suggestion points at is a **pre-scan step baked into the pipeline** that reads the epub before any
   synthesis and emits that book's parameter file — pronunciation rules, which front/back matter is
   boilerplate, the chapter range, and the voice decision — so the rules file is *derived from the
   text*, reviewed once, then reused by every re-render. He went further: **use an LLM to help build
   the parameters.** That is defensible precisely because the job is judgement over extracted text
   (which acronyms are spoken as words, which abbreviations need expanding, whether the narrator is
   male), and the output is a reviewable rules file rather than a live dependency. Keep the model out
   of the synthesis path — let it propose rules that go through `--search_and_replace_file`, whose
   determinism is already proven (0 of 12 lines still carried `CNBC` after one pass).
   **(b) Embed provenance in the audio itself — the exiftool equivalent for audio.** The gap found
   today is that the narrator of a finished render cannot be recovered from the files. Verified this
   evening, on a copy, then deleted: **`TXXX` frames work.** `mutagen` 1.47.0 is already installed in
   `~/source/epub_to_audiobook/.venv`; writing `TXXX:TTVOICE`, `TTENGINE`, `TTRULES`, `TTEPUB` plus a
   `COMM` comment round-trips, and `ffprobe` reads all five back in `format_tags`. Do **not** reach
   for `exiftool`: version 12.76 on this host answers `Error: Writing of MP3 files is not yet
   supported` and will not define `TXXX` tags at all; `id3v2` and `eyeD3` are not installed; `ffmpeg`
   writes only the keys it already knows. `MVNM`/`MVIN` (movement name/index — the frames most
   players map to "chapter") do write as frames, but **`ffprobe` does not surface them in
   `format_tags`**, so their value depends entirely on the reader and is untested against
   AudioBookshelf's scanner. What this buys: a render becomes self-describing, and a re-render can be
   diffed against the recipe that produced it without keeping a sidecar in step by hand.
   **Open question for next time:** does the AudioBookshelf scanner expose `TXXX` anywhere, or does
   provenance have to live in a sidecar beside the chapters? Test by tagging one chapter, uploading
   it, and re-reading the item — the upload verb is idempotent, but a tagged re-upload of an
   existing file is a no-op, so the test needs a file that is not already present.
10. **`.1` network lag / NVR camera stutter — RESOLVED 2026-11-28; one monitoring step remains.**
    Root cause: **port 22 on the TRENDnet TEG-448WS office switch** could not complete gigabit
    autonegotiation, so the basement uplink ran at **10 Mb half duplex** for five days — 80–220 ms
    latency with **zero packet loss**. Moving the same cable to **port 19** took wap2 from 162 ms to
    **0.24 ms** and the cameras from 163–243 ms with 60 % loss to sub-millisecond with none. A/B
    proven, dirty connector excluded. **Port 22 should stay unused.**
    - **Management is at `192.168.22.254`, not `.1.254`.** `.22.0/24` is a flat management subnet
      riding the same L2 as `.1`; [`wiki/IP_ALLOCATION_STRATEGY.md`](../../wiki/IP_ALLOCATION_STRATEGY.md)
      is wrong on this. The switch's web UI sends **no HTTP status line**, so no current browser
      renders it: read-only CGI GETs work via `curl --http0.9`, and a config POST once crashed the
      management daemon and needed a power cycle. **Do not write to that interface.**
    - **Monitoring: steps 1–3 done 2026-11-29 09:00 EST.** Kuma Push monitor and token in place, units
      installed with the `@REPO_DIR@` substitution applied, timer enabled and firing every 5 minutes,
      and a real run exits 0 with `pushed UP` at 0.25–1.20 ms. Packet count went 5 → 10 and loss
      tolerance 0 % → 20 % after the first version raised a false DOWN. **Only step 4 remains:** add
      plain ping monitors for `.32`, `.84`, `.110`, `.184` (interval 60 s) for per-host history.
    - **Loose end:** `192.168.22.250/24` is still on `eno1` from the diagnosis. Harmless on a flat L2
      subnet; remove it with `pkexec ip addr del 192.168.22.250/24 dev eno1`.
    - **Separate, pre-existing, not fixed:** 2.4 GHz clients still average 20–140 ms and five hosts on
      weak links sit at 250–1164 ms. Also worth doing: set wap2's ACK/distance back to domestic
      (`15 µs (2250 m)` on an indoor IoT AP), substream for NVR live view, and **stop rebooting the
      NVR**. wap1 (`.251`) is dead since 2026-05-28; wap3's clock is stuck at 2000-01-01;
      `.254 sw01-stellar-main` is ARP `FAILED`. TP-Link EAP220s at `.4.251`/`.4.252` answer in
      0.22 ms and are the exit if anything must leave the legacy segment. **Owner's design intent:
      `.1` stays the IoT network — do not propose eliminating it.**

    The full record — every measurement, the ruled-out table, the surviving-candidate reasoning and
    the re-run commands — is [`plans/network-lag-2026-11-25.md`](../../plans/network-lag-2026-11-25.md)
    §13.11–§13.15. Do not re-derive or re-litigate it from a fresh scan; extend that file instead.

## Repository state

A **snapshot**, not a live claim — it describes the working tree when this page was last
rewritten. Re-derive before relying on it:

```bash
git log --oneline -1 && git status --short
```

Measured 2026-11-13 19:10 EST: `HEAD` is `9502b53 git action fix`, and `git status -sb` reports
`## dev1...origin/dev1` with no ahead/behind marker — the branch is **in sync with origin**, so
the 2026-11-13 backup, Prometheus and monitoring work is committed *and pushed*. The earlier
"nothing is committed" note in this section was a 12:44 EST snapshot taken before commits
`ff9cd00` (backup, Prometheus, monitoring, ttmail) and `9502b53` (the three workflows).

The working tree now carries ~20 modified tracked files, 5 tracked deletions and ~16 untracked
paths, none of them the monitoring archive: that was committed in `ff9cd00`. Do not trust a CCM
header's `%ccm_git_commit_id` as a pointer to `HEAD` — the post-commit hook stamps the id and then
amends the commit, so the recorded id is the *pre-amend* hash and no longer resolves.

Untracked and material:

- `infra/backups/scripts/backup-db-user.sh`, `install-tt-backup-db-user.sh`,
  `infra/backups/sql/tt-read-grant-mpegg.sql`
- `infra/systemd/user/tt-backup-db-{ttdb,ttphoto}.{service,timer}`
- `infra/sql/monitoring/schema.sql` (the monitoring archive itself — schema, script, units, tests
  and runbook — is tracked; the Prometheus-sourced archiver was removed in favour of
  `scripts/archive-monitor-history.sh`)
- `infra/docker/prometheus/`, `infra/systemd/tt-prometheus-{alerts,metrics}.*`,
  `tests/prometheus/`, `tests/tier-paths/`, `scripts/check-tier-paths.py`
- `ttmail/` (now documented at `ttmail/README.md`), `scripts/mkdocs/`, `.roo/`,
  `.clinerules/workflows/`, `util/cline-titles/`
- Deploy-state remainder (2026-11-13): `scripts/deploy/lib-deploy-state.sh`,
  `tests/deploy/test_deploy_state.sh`, `plans/deploy-backup-by-rsync-diff.md`,
  `plans/agent-namespace-deploy-state.md`

Tracked deletions: `memory-bank/cline-per-window-isolation.md`,
`memory-bank/host-deploy-runbook.md`, `infra/docker/tensorflow-dev1.yml`,
`infra/nginx/sites-available/tensorflow.conf`, `scripts/deploy-prometheus-tensorflow.sh`,
`infra/docker/env/tensorflow.env.example`.
11. **Disk health became monitorable, and it immediately found a dead spare. 2026-11-28.** The
   trigger was a false alarm in both directions. The owner reported a "reboot around 6pm" and
   "Pi-hole blocking not enabled"; neither was true. `uptime -s`, `who -b` and
   `journalctl --list-boots` all agree the host has been up since **2026-11-23 16:50**, and
   Pi-hole blocking is off by explicit config (`FTLCONF_dns_blocking_active: 'false'` in
   [`infra/docker/pihole-dev1.yml`](../../infra/docker/pihole-dev1.yml)). The real event was the
   GNOME **Wayland compositor being SIGKILLed at 2026-11-28 08:09:02**, with a burst of
   `NVRM: VM: invalid mmap` beside it — indistinguishable in signature from **2026-11-14
   18:10:35**, which is the "6pm" the owner was actually remembering. The cause recorded here at
   the time — "preceded by large Ollama CUDA allocations" — **is refuted and superseded by item
   13**: the 2026-12-01 recurrence happened with the card idle and the allocation being
   *released*, not grown. What does still hold is that the compositor lives on the card that
   drives all four displays (`card1`, RTX 5060 Ti, all connectors `connected`; the amdgpu iGPU
   has none). **Mitigated, not proven fixed**:
   `OLLAMA_CONTEXT_LENGTH` 64000 → 16384, `OLLAMA_GPU_OVERHEAD` 2 GiB, one loaded model and one
   parallel request — and all of it moved into
   [`infra/systemd/ollama-dev1.service.d/`](../../infra/systemd/ollama-dev1.service.d/) because
   the settings that mattered were host-only drop-ins the repo could not see. Measured after:
   12,327 of 16,311 MiB with the crash model resident, ~4.0 GiB left for the desktop;
   [`tt-gpu-vram-sampler`](../../infra/systemd/tt-gpu-vram-sampler.service) records the curve
   every 5 s so a recurrence arrives with evidence rather than a guess.

   Chasing that exposed something worse. **Nothing monitored disk health at all**, and the only
   thing reading SMART was a mailer that did not exist: `/usr/bin/mail` is absent on this host, so
   smartd's `run.d/10mail` exited 1 and every warning was discarded from build time. The gallery
   pool's spare `WD-WCC4EHJF6EEZ` had **167 pending sectors**, reports
   **`Completed: read failure` at LBA 27,397,256** from its own extended self-test, and a raw
   `dd` reproduces it independently (`Medium Error … Unrecovered read error - auto reallocate
   failed`) at 0.35% into a 4 TB disk. `Reallocated_Sector_Ct` reads 0 precisely because the remap
   *failed* — not because the drive is clean. The two mirror members are **older** than the failed
   spare (63,449 h and 61,148 h against 50,155 h), so this is an end-of-life pool rather than one
   bad disk. Both gaps are closed:
   [`scripts/tt-smartd-mail.sh`](../../scripts/tt-smartd-mail.sh) as `run.d/50-ttmail` (proven
   end-to-end), and [`scripts/emit-disk-metrics.sh`](../../scripts/emit-disk-metrics.sh) →
   `tt_disk.prom` → six `disk-health` rules → the `tt-disks` dashboard.
   Runbooks: [`wiki/runbook-smartd.md`](../../wiki/runbook-smartd.md),
   [`wiki/runbook-ollama.md`](../../wiki/runbook-ollama.md) §VRAM budget.
   **Operator action outstanding:** `zpool remove` the failed spare, then buy replacements —
   two, not one.
12. **Front door lock assurance — software phase live, hardware proof still missing. 2026-11-29.**
   The front door was found unlocked on the morning of 2026-11-28 while HA reported `locked`.
   Root cause: the SmartThings device subscription was silently dead — **17 h 21 m with zero
   state writes** and no `unlocked` state anywhere in five days of history. Full record:
   [`../investigations/front-door-lock-trust.md`](../investigations/front-door-lock-trust.md);
   procedure: [`../runbooks/front-door-lock-assurance.md`](../runbooks/front-door-lock-assurance.md).
   - **The finding that decides the design:** `lock.termite_towers` is **push-only**.
     `homeassistant.update_entity` returns success and changes nothing (verified: epoch
     `1795963785.272584` identical before and after), while a config-entry reload drops
     `sensor.front_door_last_sync` to `0` immediately. The existing 6-hourly
     `smartthings_subscription_self_heal` reload therefore **is** the poll — and a reload cannot
     be scoped to one entity, it blips every SmartThings device.
   - **A dead control was found and fixed.** The stale-feed template used a 12 h threshold, but
     every 6-hourly reload rewrites `last_updated`, capping the age at ~6 h. It could never fire,
     and `last_triggered` was `null` since creation. Now **7 h**, where `on` means exactly one
     thing: the resubscribe did not run.
   - **Built:** `script.front_door_verify` (reload → lock → resubscribe fallback → alarm),
     `script.front_door_alarm` (two-channel loud push + Echo + 10-min repeats that stop only on a
     human acknowledgement), `front_door_auto_lock` now verifies after its **unconditional**
     `lock.lock`, `front_door_night_verify` (23:15 / 01:15 reload-backed, 02:00 light),
     `front_door_alert_ack`, `front_door_health_watchdog`, `front_door_weekly_test`, plus
     `sensor.front_door_trust` and `sensor.front_door_last_sync`.
   - **Verified live 2026-11-29:** verify script `stopped/finished` in 26.3 s after a forced
     reload, no false alarm; all four notify channels accepted the test at `16:58:45Z`; the
     `FRONTDOOR_ACK` event set the ack boolean and timestamp, then was reset. **Unverified:** that
     a banner actually rendered on each device — HA accepting a notify is not a visible alert.
   - **Ceiling today is grade A2 — cloud-locked.** The device exposes only `lock` and battery
     (`supported_features: 0`): no tamper, no door-position, no jam. An engaged deadbolt cannot be
     proven and a jam cannot be detected. Next step is a hardware witness (door contact plus a
     thumb-turn or jamb bolt sensor) — note all four SONOFF contacts are already spent per
     [`../../hams/docs/zigbee-door-sensor-rollout.md`](../../hams/docs/zigbee-door-sensor-rollout.md).
   - **Owner actions outstanding:** SmartThings push on *unlocked*, the U-Tec native auto-lock
     timer, and phone permission for the alarm channel. **Not built:** an external dead-man, so HA
     dying is still silent. First scheduled weekly test is **2026-12-06** — today's 10:00 predates
     its creation.
   - **2026-12-02 — quiet hours, pixel-8 dropped, and a door-use witness.** All Echo speech in
     `script.front_door_alarm` is gated to **06:00–22:00**; push is unchanged. `notify.pixel_8`
     removed from the ladder and the weekly test. New `automation.front_door_use_correlate` pairs
     `sensor.front_door_last_activity` (Ring) with `binary_sensor.mwave_entry_presence` inside
     `input_number.front_door_pair_window` (300 s): the earlier of the two gives the direction
     (Ring first = inbound, mmWave first = outbound), the pair announces `Front door in.` /
     `Front door out.` inside the same 06:00–22:00 window, and a pair whose lock write is older
     than `input_number.front_door_link_stale` (180 s) raises one quiet push (daytime) and the
     persistent notification `front_door_link_down`. Reason: **a successful reload rewrites
     `last_updated`**, so every age-based check reads green on a dead subscription — a door use is
     the only moment where silence is evidence. Procedure:
     [`../runbooks/front-door-lock-assurance.md`](../runbooks/front-door-lock-assurance.md) §7.
13. **Third compositor death, and the recorded cause did not survive the sampler. 2026-12-01.**
   Monitors went black and the session ended at **16:12:36**; the host never rebooted —
   `uptime -s`, `journalctl --list-boots` and the single `system boot` record in wtmp all still
   point at 2026-11-23 16:50, and Pi-hole never dropped. `org.gnome.Shell@wayland.service` exited
   `code=killed, status=9/KILL`, every client lost its display in the same second, and
   `OnFailure=gnome-session-shutdown.target` took the session down. systemd logged no preceding
   `Stopping`/`Killing` for the unit: it is the coroner here, not the killer. Third instance of
   the same fingerprint: **2026-11-14 18:10:35**, **2026-11-28 08:09:02**, **2026-12-01 16:12:36**.
   - **Item 11's cause is refuted.** In the four minutes before the kill VRAM was flat at
     11,318 of 16,311 MiB with the GPU at **0 %** and **35 °C**; the only movement was a
     *release* to 1,241 MiB two seconds earlier. The peak-side settings were in force and held,
     and the crash happened anyway, so "large CUDA allocation" is not the mechanism.
   - **The timing is not coincidence.** All three kills land **5 min 02 s** after the last
     inference completed — `all slots are idle` 18:05:33 → 18:10:35, 08:03:58 → 08:09:02,
     16:07:34 → 16:12:36 — which is the `OLLAMA_KEEP_ALIVE=5m` eviction. All three also carry an
     `NVRM: VM: invalid mmap` burst, and no other minute in any retained boot contains one.
   - **The eviction is not sufficient.** The same model was unloaded again on request at
     18:32:44 with no NVRM burst and no kill, and this boot holds **83 model loads against 2
     crashes**. What separates the fatal evictions from the benign one is **unknown**.
   - **Ruled out with evidence:** any OOM (zero `systemd-oomd` entries and zero OOM-killer
     records in the boot — the shell unit is `OOMPolicy=stop`, so a cgroup OOM would have
     stopped rather than killed), any GPU fault record (no Xid in any boot), systemd as the
     actor, and this repo's automation (nothing under `scripts/`, `infra/`, `setup/` or
     `git-automation/` kills processes or sessions).
   - **Open: the SIGKILL sender.** Kernel audit cannot answer it on this host — no `auditd` and
     no `auditctl` are installed and `/proc/sys/kernel/audit_enabled` does not exist — so
     attribution needs an in-kernel trace. **Nothing has been installed or enabled for this.**
     The tracer and the extended sampler are written and deliberately held **uncommitted** as a
     pending option ([`tt-sigkill-trace.bt`](../../scripts/tt-sigkill-trace.bt),
     [`tt-gpu-vram-sampler.sh`](../../scripts/tt-gpu-vram-sampler.sh)); `bpftrace` 0.20.2 was
     already present before this work.
   - **Ollama is 0.32.13** (installed 2026-08-14), eight releases behind **0.40.19**.
     Deliberately not upgraded: no release note across that range names this fault, and 0.40
     migrates the stored models, so dropping back below 0.40 would need a re-pull.
   - **Next idea, 2026-12-01: drop to two monitors.** The owner does not want a four-monitor desk
     anyway (one panel is dedicated to Bosman, one is shared with a work laptop, and the remaining
     two are not conducive to desktop work), and reports that the daytime two-monitor configuration
     has never produced this event. Measured scanout today is **17.4 Mpix over four `enabled`
     outputs**: `DP-1` 3440x1440, `DP-2` 3840x2160, `DP-3` 1920x1080, `HDMI-A-1` 1920x1080. Two
     variants, deliberately distinguished:
     - **two outputs on `card1`** — cuts scanout and output count while leaving the compositor on
       the card that takes the hits: a correlation test, not a fix;
     - **both monitors on `card0`, the iGPU** — the only arrangement that *fully* decouples the
       compositor from `card1`, and therefore the only one robust to an unattributed SIGKILL. The
       cost is real and should be stated before it is relied on: 2 CU RDNA2 driving up to ~13 Mpix,
       sharing DDR5 bandwidth that Ollama also consumes during model load.
   - **Hardware note, measured 2026-12-01.** The Ryzen 5 9600X **does** have an iGPU and it binds:
     `card0` is `0d:00.0` `1002:13c0` (Raphael, 2 CU RDNA2) on `amdgpu`, exposing `DP-4` and
     `HDMI-A-2`, **both `disconnected`**, with `amdgpu` at refs 0. All four working displays are on
     `card1` (`nvidia`). So "two monitors on the iGPU" is exactly two outputs — **the preferred desk
     and the decoupling fix coincide**. Moving all four is not possible: the iGPU has two connectors
     and Mutter does not drive outputs across two GPUs.
   - **Lead, unverified: the Thunderbird AI mail loop.** The owner reports a Thunderbird "AI thing"
     that continuously pulls new mail and triggers scans, and that the failure has not occurred in
     the daytime two-monitor configuration. This fits the timing evidence without contradicting it —
     a mail-driven scan is a recurring inference, and every event lands 5 min 02 s after an inference
     goes idle, so the eviction follows whatever was driving the model. Untested. The observation
     that would settle it: whether each event is preceded by a mail-triggered request in
     `journalctl -u ollama-dev1`.
   - **Paused 2026-12-01.** Nothing applied. Next session starts from the two-monitor trial; the
     attribution tracer and extended sampler stay uncommitted until someone approves deploying them.

### Verified host state, 2026-11-13

The repo cannot tell you any of this; it was measured.

| Fact | Value |
|---|---|
| `mpegg-adm` role membership | `pg_read_all_data`, `tthealth_dev1_owner`, `ttphoto_dev1_owner`, `test_dev1_owner` |
| `ttdb_dev1` size | 1622 MB |
| `ttdb` dump | `ttdb_dev1_20261113_123001__general-2026Q4.dump.age`, 75 M, 818 objects; schemas verified `dhcp_history` 24, `kea` 525, `powerdns` 15, `snipeit` 1, `water_meter` 4, `watchyourlan` 11 |
| `ttphoto` dump | `ttphoto_dev1_20261113_120019__general-2026Q4.dump.age`, 53 M, 189 objects; `public` 47 and `v2` 73 TOC entries |
| Timer schedule | `ttdb` 03:50 + 10 m jitter, `ttphoto` 04:10; `Persistent=true`; last run `-` (never fired) |
| Jotta backup roots | `/gallery/immich/pics`, `backups/{mealie,thunderbird,tt-keys,ttdb,tthealth,ttphoto}` — all reported **Up to date**; 7 roots, 4,235 files (2026-11-14) |
| Kuma | pinned `louislam/uptime-kuma:2.5.11`, rollback tag `2.4.0-rollback`, snapshot `pre-2.4.0-20261113`; `/metrics` returns 401 without an API key |
| Kuma push tokens | `/etc/tt-secrets/dev1/env/kuma-push.env`, `0640 root:mpegg-adm`; keys `KUMA_JOTTA_PUSH_TOKEN`, `KUMA_DHCP_PUSH_TOKEN`, `KUMA_DNS_PUSH_TOKEN`. Bare tokens only — a URL or a URL+query is tolerated by the readers but is the wrong thing to store |
| `monitoring` schema | **exists** in `ttdb_dev1`: `monitor_daily` 2,351 rows, `monitor_incident` 18, still growing nightly |

## Live decisions

1. **Database backups run as user-level systemd timers, not root.** Peer auth over
   `/var/run/postgresql` as `mpegg-adm`, `general` tier, no service account and no pgpass, so
   the whole job installs without sudo. The accepted cost is stated plainly: that identity
   can also unlock the `general` DEK, so "the backup identity cannot decrypt what it
   protects" does **not** hold for these two jobs. The alternative was a root-only install,
   and these databases had no backup at all for exactly that reason.
2. **The database backup gap closes before the monitoring archive lands.** Adding a second
   schema to a database with no backup multiplies an unbacked surface rather than shrinking
   it. That ordering was respected and has now paid off: the backups fired on schedule
   2026-11-14 03:54/04:10, and the `monitoring` schema landed afterwards, so it has been inside
   a verified daily dump since it existed.
3. **Do not "fix" the TT production deploy.** The `Install production dependencies` step
   fails by design. `Synchronize approved revision` (rsync) is step 1, so code lands before
   the failing step runs. Watch step 1 for green; treat the job conclusion as expected-red.
   If a real dependency need appears, add **root** packaging metadata (Option B).
4. **The publishing filter stays restrictive.** `exclude_docs` publishes only `*.md` and
   `stylesheets/**`, because `wiki/` symlinks whole trees containing live secrets. Any
   relaxation is a security change. The approved staging fix makes this filter defence in
   depth; it does not license relaxing it.
5. **The MkDocs fix is staging, not relocation** (2026-10-30). Only `*.md` plus
   `stylesheets/*.css` are staged into a separate `docs_dir`; no documentation file changes
   repository location.
6. **MkDocs is the live wiki; Wiki.js is deprecated but must not be decommissioned yet.**
7. **The 1st-bath morning greeting keeps the Echo Pop's Alexa voice — only its wording
   changes.** The trigger is the 45 s-debounced
   `binary_sensor.mwave_1stbath_presence_confirmed`; the "not Matt" identity gate was
   **deferred deliberately**.
8. **Cline stages and commits; the user pushes. Never run `git push`.**
9. **Volatile project context lives in `docs/status/`, not a memory-bank directory.**
10. **Backup key custody is per-tier DEKs wrapped by a master keyring.** Tier and master
    *recipients* are public and committed; private material (`master.txt`,
    `master-identity*.txt`, `*.escrow.age`, `keyring.tar.age`) must never be.
11. **Kuma is pinned, not floating.** A Kuma upgrade migrates `kuma.db` forward-only, so the
    tag is bumped deliberately after snapshotting the data directory.
12. **The deploy stays a plain checkout-and-rsync until the state-directory question is
    settled** (2026-11-13). The manifest/archive/record steps were removed from both workflows
    rather than patched on the spot, because "where does the deploy write state" is a design
    decision and not a line edit. Parked code stays in-tree and tested so a resumption does not
    start from a default that is known to be wrong.

## Open questions and unverified claims

- **Kuma `/metrics` still needs an API key** (401), so it remains unusable as a source. That
  no longer blocks the archiver, which reads `kuma.db`, but it does still block any Kuma
  series in Prometheus.
- **The scheduled backup runs have now happened** (measured 2026-11-14): `tt-backup-db-ttdb`
  last ran 03:54:40 and `tt-backup-db-ttphoto` 04:10:40, each producing a `…20261114…dump.age`.
  The unproven half is the *restore*, below — "a file exists offsite" is still all this is.
- **The Jotta watchdog has never observed a non-empty `Uploading`.** Every root was
  `Up to date` when it was written, so the backlog field is inferred from its `{Files, Bytes}`
  shape rather than seen. Confirm it during the 03:50/04:10 dump window before trusting a long
  green run; the procedure is in the runbook under *Confirming the signal*.
- **No restore has been tested.** Only `restore-tthealth.sh` exists; there is no
  `restore-db-user.sh`, and the general-tier dumps need `tt-keys.sh unlock general:2026Q4`
  with the master. Until one restore runs, "backed up" means "a file exists offsite".
- **`infra/backups/README.md` does not document the two new jobs**, although their units
  name it as `Documentation=`.
- **A duplicate `ttphoto` dump exists** from the 12:00 retry. Harmless under 14-day
  retention; noted so it is not mistaken for a scheduling fault.
- **Jotta CLI is outdated**: 0.17.148769 installed, 0.17.176206 available.
- **Backup phase 4 has no commit.** Log shows 1 (`b154cfa`), 2 (`0e8a93b`), 3 (`142d3b3`),
  5 (`897329f`). Either folded elsewhere or outstanding.
- **The five-layer `tt-backup` constraint description predates the keyring redesign** and
  has not been re-verified against `install-tt-keys.sh` or the hardened unit.
- **The MkDocs staging fix is half-written and unverified.** Verified facts only: uid 2001
  can write `/mnt/ai_storage/mkdocs/` and **cannot** write the repo mount, so `docs_dir` must
  be an absolute path or a mount point (`/staging/docs` in the current draft). Unverified:
  whether `watchdog` is present in `squidfunk/mkdocs-material:latest`, whether debounced
  re-staging produces exactly one rebuild, and whether the tripwire's `find` expressions
  behave identically under the image's BusyBox.
- **The Kuma snapshot directory is not in the backup-metrics job list.** Adding
  `/mnt/ai_storage/uptime-kuma/backups/` to `emit-backup-metrics.sh` would make Kuma
  snapshots a `BackupStale` series like everything else. Cheap, not done.
- **CI packaging contradiction is unresolved.** `ci.yml` runs `pip install -e ".[dev]"` from
  the repo root, where no packaging metadata exists.
- **Root `README.md` and `infra/README.md` are stale**, describing root `docker/`/`nginx/`
  compatibility symlinks that do not exist. Root `README.md` is a UTF-8/UTF-16 hybrid.
- **`deploy-prd.yml` uses `group: jah-prd-deploy`** — a copy-paste artefact.
- **JAH sudoers grant unverified.** `/etc/sudoers.d/jah-deploy` could not be diffed
  non-interactively; if it omits `--quiet`, `systemctl is-active --quiet` is uncovered.
- **Web-root relocation is script-ready, apply-pending**, blocked by an ordering guard until
  the mirror carries the published page.
- **`uat1`/`prd1` secrets roots do not exist.** Per-tier separation is complete for `dev1`
  only.

## Next steps

1. ~~Confirm the first scheduled backup runs.~~ **Done 2026-11-14** — both timers show a
   `LAST` (03:54:40, 04:10:40) and both dumps exist on disk.
2. Write `restore-db-user.sh` and test one restore of each database, documenting the DEK
   unlock step. A backup that has never been restored is unproven.
3. Document the two jobs in `infra/backups/README.md` — install path, schedule, tier,
   retention, and the decryption/restore route.
4. ~~Commit the 2026-11-13 backup work.~~ **Done** — `ff9cd00` (backups, schema) and `b457b5f`
   (archiver, units, tests); `dev1` is in sync with `origin/dev1`.
5. ~~Add the `uptime-kuma` scrape job …~~ **Superseded** — the archive reads `kuma.db`, so
   there is no scrape job, no API key and no bearer credential. Schema, timer, tests and runbook
   all exist and the timer is firing.
6. Housekeeping: refresh both stale READMEs, fix `concurrency.group`, verify the JAH sudoers
   grant, resolve the CI packaging contradiction, close the backup phase 4 question.
7. **Hold.** Do not resume the MkDocs staging work until instructed. When resumed: change
   `docs_dir`, then compose, then prove reload three times.
8. **Decide the deploy backup/state question before re-enabling any of it.** Either resume
   [`plans/deploy-backup-by-rsync-diff.md`](../plans/deploy-backup-by-rsync-diff.md) — back up
   what `rsync` reports it will destroy, needing no recorded state — or provision
   `/var/lib/tt-deploy` and re-wire the manifest scripts. Until one is chosen, a push
   overwrites and purges host-local drift with no copy taken first.
9. **Audiobook pipeline: turn the proven one-off into a triggerable job.** `Starter Villain` is
   already converted and delivered, so nothing is blocked — but every step was run by hand.
   The job needs to be one command: pick an item, `ebook` it down, render to a
   voice-named directory, `upload` the chapters back, and skip chapters already present (the
   upload verb is already idempotent). Fix the two defects found first: **write the voice into
   the output** (name the directory after it and set an ID3 tag or a manifest, because the tags
   currently carry no voice and the narrator of a finished render is unrecoverable), and default
   to `--chapter_start 4 --chapter_end 32` where the epub's front/back matter is boilerplate.
   Both of those now have a designed shape — **thread 9** above proposes a pre-scan that generates
   the per-book rules file, and `TXXX` frames (verified working via `mutagen`; `exiftool` cannot
   write MP3 on this host) for provenance that travels inside the audio.
10. **Then argue about voices, not plumbing.** `bm_fable` is the narrator pick on one chapter of
    one book; `bf_emma` was rejected for a male first-person narrator. The open question is
    whether the voice should be chosen per book, and whether a second voice is needed for
    dialogue. Do not re-open the engine question — Kokoro is good enough to ship, Voxtral does
    not fit this host.
11. **House history archive is live — extend it, and visualise it.** `ttdb_dev1` schema `home`
    is capturing Home Assistant binary-sensor history. `scripts/archive-home-history.sh` runs
    from `tt-home-archive.timer` every six hours **as this account, no sudo** (same pattern as
    the Thunderbird mail archive; linger is already on). 2,348 transitions were recovered from
    2026-11-23 onward. Follow-ups, in the order they matter:
    - **Grafana: add panels for this in a future session.** Nothing is visualised yet. The data
      is `home.state_event` (raw transitions), `home.statistic` (gauges — created but **empty**)
      and later `home.night_event` (derived wakes — **not built**). The panel worth having is
      nightly wake count plotted against bedroom temperature and humidity, because that
      correlation is the entire reason the archive exists.
    - **Extend to the other mmWave and PIR devices.** Not done on purpose. The mechanism is a
      row in `home.sensor_allowlist` with `kind='binary'`; no name-pattern match was used,
      because each mmWave device also exposes calibration/unit/indicator entities that must not
      be archived as measurements. Which rooms to add, and whether granularity should differ by
      location or time of day, is undecided — the allowlist is per-entity, so it can carry that
      later without a schema change.
    - **Gauge backfill and night derivation are still unbuilt**, so the correlation cannot run
      yet. Design and verified numbers are in
      [`plans/ha-home-history-archive.md`](../../plans/ha-home-history-archive.md).
    - **The read-only role for `jah` needs a superuser.** `mpegg-adm` has `CREATEROLE=false`, so
      `home_ro` (the grant block at the foot of `infra/sql/home/schema.sql`) cannot be created
      here.

## Learnings worth keeping

- **Home Assistant's history API does not default its `end_time` to now.** `/api/history/period/<start>`
  returns about **one day** from `<start>` when `end_time` is omitted. It fails silently: a
  12-day request came back with 2 rows where 89 were available, and it is easy to misread as
  recorder retention because a start older than the buffer returns *nothing*. Pass `end_time`
  explicitly, always. Found on the first live run of the house archiver, 2026-12-04.
- **"Backup done" needs four proofs**: job installed, dump produced, schema asserted,
  offsite copy confirmed. The 2026-11-13 failures show why all four matter — `pg_dump` exited
  5 before the grant, and `ttphoto` refused to publish a dump with no `public` schema.
- **Ask the tool that owns the state, not a grep.** A search of `jottabackup.log` found no
  `ttdb` entry while `jotta-cli status` listed the root as present and already up to date.
  The log records what the daemon did; the CLI records what the service holds.
- **A directory being scheduled for backup is not the same as its files being offsite.**
  `jotta-cli status` is the only authority for that, per root.
- **`/srv/dev1/kea/scripts` is a symlink into the working tree**
  (`→ infra/dhcp/scripts`), so the root-owned Kea health unit executes whatever the checkout
  contains right now — `git checkout`, `git restore`, `git stash` or `git clean` changes
  production with no review and no deploy step. `namei -l` settled it after inode comparison
  was ambiguous: same inode, link count 1, not a mountpoint. DNS is the opposite shape —
  `/srv/dev1/tt` is a real rsync copy owned by `tt-deploy`, so only a push to `dev1` changes it.
- **Hook guards that grep whole files are blunt instruments.** Existing bypass markers work
  by whole-file `grep`, which is why the hook READMEs themselves carry no CCM header. The
  `%ccm_compact` check is **first-line-only** on purpose.
- **A hand-maintained "updated" line will drift.** The retired memory bank claimed
  `Updated: 2026-10-17` while containing 2026-10-27 content, and pinned a HEAD nine commits
  stale. Derive freshness from git instead of asserting it.
- **Verify before asserting emptiness.** An earlier note claimed batched reads returned empty
  for non-empty files; the real causes were encoding-related and client behaviour. Confirm
  independently before concluding a file — or a backup root — is missing.
- **A guard that names a failure is not a fix.** The dev1 deploy carried an explicit
  `-w /srv/dev1` check with the message "the deploy cannot record what is live" for four days.
  It made a broken assumption legible without changing it, so the failure looked newly
  addressed each time someone read the code. When a precondition has never held, the fix is to
  change the precondition, not to describe it. (2026-11-15: the NetAlertX post-rebuild check in
  [`netalertx-dev1.yml`](../../infra/docker/netalertx-dev1.yml) is knowingly only a tripwire —
  it fails loudly instead of re-applying the policy, which still needs the env-var or timer path.)
- **A volume rebuild is a silent config reset when the image only seeds a *missing* file.**
  NetAlertX deploys `/app/back/app.conf` **only** when `app.conf` is absent
  (`/entrypoint.d/20-first-run-config.sh`), so a rebuilt volume comes up healthy with factory
  defaults and no error. Curation is lost without a warning, and `ALWAYS_FRESH_INSTALL=true`
  makes that happen on *every* start, not just rebuilds.
- **NetAlertX's first-run generator scans Docker bridges.** It builds `SCAN_SUBNETS` from
  `ip -o -4 addr show scope global` while skipping only `^(lo|docker|veth)`. User-defined
  Docker bridges are named `br-<id>`, so they slip through and every container subnet gets
  ARP-scanned and reverse-resolved. That is how `10.10.32.0/20`, `10.10.64.0/20` and
  `172.19.0.0/16` produced a 3,391/hr PTR burst through Pi-hole on 2026-11-14 — and a fresh
  volume reproduces it. Fix the skip pattern, not the symptom.
- **Dead config reads exactly like live config.** On 2026-11-15 Pi-hole v6 turned out to ignore
  both the legacy `REV_SERVER*` block and `FTLCONF_dns_blocking_active: 'false'` in
  [`pihole-dev1.yml`](../../infra/docker/pihole-dev1.yml) — `dns.revServers` is empty even with
  a valid target, while FTL logs blocked statuses anyway. Conditional forwarding actually lives
  in `/mnt/ai_storage/pihole/dnsmasq.d/02-custom-forwarding.conf`, and `bogusPriv` overrides
  explicit `server=` entries for private reverse zones, so LAN PTR lookups return NXDOMAIN
  authoritatively. Verify a setting through the running process, never by reading the file.
  (That file is now inert as well — see the next entry.)
- **2026-11-27 follow-up — that file then went inert too.** Pi-hole 6.9 rewrote `pihole.toml` on
  2026-11-23 with `misc.etc_dnsmasq_d = false`, so FTL stopped reading `/etc/dnsmasq.d/*.conf`
  entirely: the forwarding file was intact and bind-mounted but never parsed, and every `.omp`
  query was NXDOMAIN via Cloudflare. The 12 `server=` lines now live in `misc.dnsmasq_lines`
  (FTL generates them into `/etc/pihole/dnsmasq.conf`), which survives recreates because
  `/etc/pihole` is bind-mounted. Check `misc.etc_dnsmasq_d`, `misc.dnsmasq_lines` and
  `dns.revServers` — not the file. Forward **and** reverse `.omp` zones verified working.
  As of 2026-12-01 there are **10** `server=` entries, not 12: the `4.168.192` reverse
  domain and its two lines were dropped on 2026-11-27. The two keys are also inert as
  *documentation* — `pihole.toml` is not in git, and `FTLCONF_*` env vars overlay it
  without being written back (`dns.blocking.active` is `true` on disk, `false` in the
  process). See [`wiki/domains.md`](../../wiki/domains.md).
- **`cap_drop: ALL` means root is not root inside the container.** `docker exec` inherits the
  image `USER` (20211 for NetAlertX), and even `-u 0` cannot write a 20211-owned file because
  `CAP_DAC_OVERRIDE` is dropped — the failure is `Permission denied` on a temp file. Use
  `docker exec -u 20211:20211`. Likewise `pihole reloaddns` is the right way to apply a
  `dnsmasq.d` change: it re-reads config without restarting FTL, and the restart is not the
  multi-minute DB import it was assumed to be (382,929 rows import in ~4 s).
- **A metric family that never existed looks exactly like a healthy zero.** On 2026-11-18
  `node_systemd_unit_state` turned out never to have been published: `--collector.systemd` is
  configured and the dbus socket is mounted, but the container has no `/var/run` (godbus'
  default address) and, once that was corrected, **AppArmor denied the dbus `Hello`** —
  `node_scrape_collector_success{collector="systemd"}` was `0` the whole time. Consequences: the
  `SystemdUnitFailed` rule could never fire, and the `tt-health` panel rendered a confident green
  `0` from `or vector(0)` while four units were failed, one of them the alert-delivery unit.
  Query the metric before writing a rule on it; `or vector(0)` is only honest when the series can
  exist.
- **Alert delivery can die without saying so.** `tt-prometheus-alerts.service` has failed on
  every tick since 2026-11-14 15:33 because
  `/etc/tt-secrets/dev1/env/prometheus-alerts.env` does not exist, and nothing noticed because
  the only thing watching unit state was the collector described above. Every Prometheus alert
  in this stack is currently going nowhere. Creating that file needs root and an `ALERT_TO`
  recipient.
- **A healthy backup chain says nothing about the data inside it.** `health.reading` has an
  empty day (2026-11-13) and a 2d01h gap (2026-11-14) while every dump in that window was fresh,
  encrypted and uploaded. "Is the data still arriving" has to be measured from the database
  itself — [`scripts/emit-health-metrics.sh`](../../scripts/emit-health-metrics.sh) now does,
  on the `tt-health` page.
- **`exiftool` is not the tool for audio tags on this host.** 12.76 is installed and reads fine,
  but writing an MP3 fails outright (`Writing of MP3 files is not yet supported`) and it does not
  define `TXXX` tags, so the natural "exiftool but for audio" instinct costs a round trip. The
  route that works is `mutagen`, already present in the `epub_to_audiobook` venv — `TXXX` and
  `COMM` frames round-trip and `ffprobe` reads them back. `id3v2` and `eyeD3` are not installed.
- **A hand-written per-book config file is a missing pre-scan, not a configuration.** Writing
  `rules-starter-villain.txt` by hand for one title was the tell: the parameters are derivable
  from the text, so a file that must be retyped per book is a step that should be generated and
  reviewed once. Same shape as the inverted-table lesson above — if a human is the only thing
  keeping a generated artefact in step, generate the artefact from the source instead.
