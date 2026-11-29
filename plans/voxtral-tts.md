<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: plans/voxtral-tts.md % -->
<!-- %ccm_git_object_id: plans/voxtral-tts.md@237 % -->
<!-- %ccm_git_commit_date: 2026-11-29 12:31:45 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: nov doc update % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
# Plan: Voxtral TTS on dev1 — on-demand, serialised against Ollama + ComfyUI

Status: **Voxtral rejected on this host, 2026-11-18.** The POC
([`plans/tts-poc.md`](tts-poc.md), [`poc/scorecard.md`](../poc/scorecard.md)) ran the fit test
and Voxtral failed in three configurations — bf16, fp8, and fp8 + enforce-eager — all at
stage-0 init, never reaching `/health`. It asked for 12.36 GiB against the 11.3 GiB a container
can actually get, because the desktop session holds ~4 GiB of the card. **Kokoro-82M passed, and
passes on CPU with no VRAM at all**, which removes the serialisation design below. Phases 1-4
are retained only as the shape of a Voxtral build if the desktop session ever goes away.
Scope: dev1/monolith, single 16 GB NVIDIA card shared by Ollama, ComfyUI and a new TTS backend.
Backend: **not settled.** Voxtral TTS and Kokoro-82M are compared below; Phase 0 is a two-way
bake-off rather than a Voxtral fit test.
Decision taken: whatever the backend, it must not assume VRAM is free. Voxtral needs explicit
start-on-demand and self-stop; Kokoro parks itself natively (see the alternative section).

**Blocked on [`plans/tts-poc.md`](tts-poc.md).** The immediate work is a throwaway ear test — paste
a paragraph, synthesise it in every candidate voice, listen — with no serialisation logic, no
bridge, no HA entity and no service. Everything from Phase 1 below is productionisation and stays
parked until that POC says the voice is worth building for. The POC's local Voxtral run also
answers this plan's Phase 0 fit question as a side effect, by failing at model load or not.

## Problem statement

The house has one TTS engine, Piper, on [`wyoming-piper-dev1.service`](../scripts/system/wyoming-piper-dev1.service:41)
(`en_US-lessac-medium`, port 10200, `tts.piper` in HA). It is fast and cheap and
sounds like 2019. The voice the house actually wants — the cloned H.U.E. voice — was
attempted with Tortoise ([`runbook-tortoise.md`](../wiki/runbook-tortoise.md:1),
`--voice hal`), which is a GPU-hungry, minutes-per-sentence pipeline that ends in a
container that pips at boot and then dies.

Voxtral TTS is the credible replacement: a 4B model, 24 kHz mono, preset voices in
nine languages, and **voice cloning from a reference clip** — i.e. the Tortoise use
case, at real-time speed.

The stated reason for choosing it — "best for my 16 GB VRAM" — **is not supported by
the upstream numbers**, so this plan is built around that risk rather than on it:

| Fact | Value | Consequence |
|---|---|---|
| vLLM-Omni recipe hardware support | 1x RTX 4090 24 GB, 1x RTX 5090 32 GB. No 16 GB entry | 16 GB is untested upstream |
| Memory after warmup, 5090 run | ~27.3 GiB total, Stage 0 ~25.5 GiB, Stage 1 ~1.7 GiB | That figure is a default `gpu-memory-utilization` reservation on a 32 GB card, so it scales down — but the 4B bf16 weights alone are ~8-9 GB |
| Other tenants on the card | Ollama (`gpt-oss:20b` alone is listed at 16 GB) and ComfyUI | **Never two simultaneous.** Serialisation is mandatory, not an optimisation |
| Output | 24 kHz mono WAV/PCM, streaming and non-streaming | Wyoming bridge must resample or declare 24000 |

## Verified facts

Everything below was read, not assumed.

- **Model.** `mistralai/Voxtral-4B-TTS-2603`, task: text-to-speech with model-provided
  voice presets **or** voice cloning. Served by **vLLM-Omni**, not plain vLLM:
  `vllm serve mistralai/Voxtral-4B-TTS-2603 --omni --port 8091` (`--omni` is required,
  `--trust-remote-code` recommended, deploy config auto-loads from
  `vllm_omni/deploy/voxtral_tts.yaml`).
- **API.** OpenAI-compatible `POST /v1/audio/speech`: `model`, `input`, `voice`,
  `response_format` (`wav`/`pcm`), `stream`, `language`, `instructions`, `task_type`,
  `max_new_tokens`, `sample_rate`; cloning via `ref_audio` + `ref_text`, or
  `x_vector_only_mode`, or a precomputed `speaker_embedding`. Health at `/health`,
  voice enumeration at `GET /v1/audio/voices`.
- **Voices (default set).** English: `neutral_female`, `neutral_male`, `casual_female`,
  `casual_male`, `cheerful_female`; plus `ar`, `de`, `es`, `fr`, `hi`, `it`, `nl`, `pt`
  female/male pairs.
- **Reference stack.** Ubuntu 24.04, Python 3.12, PyTorch 2.11.0+cu130, driver 580 /
  CUDA 13, vLLM 0.23.0, vLLM-Omni 0.23.0rc2, `mistral-common==1.11.5`. Version
  pinning here is load-bearing — `mistral-common` is imported by the TTS path.
- **HA side, measured on the live instance.** Three TTS entities exist:
  `tts.piper` (Wyoming), `tts.google_translate_en_com`, `tts.home_assistant_cloud`.
  Two Wyoming config entries are loaded: `piper` and `faster-whisper`. A **third
  Wyoming entry is therefore a first-class integration path** — no custom component,
  no `configuration.yaml`, no `rest`/`command_line` TTS hack.
- **Speaker constraint** ([`hal-context.md`](../hams/docs/hal-context.md:102)). Echo
  speakers are fixed-voice: `notify.speak`/`notify.announce` only, so they inherit
  Alexa's timbre. A Voxtral voice is only audible on a target with
  `play_media`/`tts.speak` — Cast or ESP32. The house's only Cast speaker,
  `media_player.bathroom_speaker`, has been `unavailable` since 2026-10-14. **A new
  voice is not audible anywhere until that is fixed**; this plan cannot make it so.
- **Existing Wyoming ports.** Whisper 10300 (`--model base`, CPU), Piper 10200. Both
  are systemd + venv under `/srv/dev1/…`, recording config in `/mnt/ai_storage/…`.
- **Port inventory** ([`ports.md`](../wiki/ports.md:130)). AI range 3800-3899 in use
  through 3850; 3860 and 10201 are free.

## Alternative evaluated: Kokoro-82M via Kokoro-FastAPI

Evaluated after the Voxtral path turned out to be VRAM-hostile on this specific card. Kokoro
changes the cost model by an order of magnitude, and it changes nearly every decision below.

**Verified facts**

- **Model.** Kokoro-82M: 82 million parameters, **Apache-licensed weights**, 24 kHz output,
  `kokoro>=0.9.4` plus `espeak-ng` for the OOD fallback path. Language codes: `a` en-US,
  `b` en-GB, `e` es, `f` fr-fr, `h` hi, `i` it, `p` pt-br, `j` ja, `z` zh.
  Apache licensing matters here: unlike the Voxtral weights, these can be redistributed in
  this repo without a licence question.
- **Server.** Kokoro-FastAPI ships **official multi-arch images**:
  `ghcr.io/remsky/kokoro-fastapi-gpu:latest` (cu126, GTX 900 → RTX 40),
  `…-gpu:latest-cu128` (RTX 50 / Blackwell), `…-cpu:latest`, `…-rocm:latest`. Port **8880**.
  The `/v1/*` OpenAI-compatible routes are the **stable** API; `/dev/*` and `/debug/*` are
  operational helpers behind flags.
- **Measured VRAM, upstream.** 3.11 GB loaded for a 6-second utterance, **floor 2.37 GB**
  (host + CUDA context), 3.98 GB on a 7.5-minute long-form job. Unload reclaims 758 MiB
  (short) to 1,656 MiB (long-form). This is a *measured* number, not an estimate — the exact
  thing Phase 0 cannot currently give us for Voxtral.
- **Native idle parking.** `MODEL_AUTO_UNLOAD_TIMEOUT_SECONDS` (default `0` = disabled)
  unloads after an idle timeout; `POST /dev/unload` / `POST /dev/reload` behind
  `ALLOW_DEV_UNLOAD=true`, returning 409 while speech is generating. Reload costs
  **+4.9-5.1 s** — not the 40-90 s a vLLM-Omni cold start implies.
- **No voice cloning.** Voice packs are 256-dim style vectors; `load_voice` accepts
  comma-separated names and **averages** them. An average of two voices is a blend, not a
  clone. This is the one capability Kokoro cannot provide.

### Head-to-head on this hardware

| | Voxtral-4B-TTS-2603 | Kokoro-82M |
|---|---|---|
| Parameters | 4B | 82M |
| VRAM at first audio | ~9-11 GB estimated; **unverified on 16 GB**; upstream tested only 24/32 GB | **3.11 GB measured**, floor 2.37 GB |
| Cold start to first audio | ~40-90 s estimated, unverified | **~5 s** after auto-unload; instant when resident |
| Coexist with Ollama on 16 GB | No. Needs every Ollama model evicted, and blocks ComfyUI | **Usually yes.** ~3.1 GB leaves ~12 GB |
| Eviction machinery | Required: ctl wrapper, ComfyUI queue check, post-eviction VRAM verify | **None.** Native auto-unload |
| Voice cloning (the H.U.E. voice) | Yes: `ref_audio` + `ref_text`, or `speaker_embedding` | **No.** Averaging only |
| Languages | en + ar, de, es, fr, hi, it, nl, pt preset voices | en-US/GB, es, fr, hi, it, pt, ja, zh |
| Licence | To verify — Mistral weight licences are typically non-production | **Apache** |
| Packaging | No official image; needs a pinned vLLM-Omni build | Official GPU/CPU/ROCm images |
| Failure mode when it does not fit | Project stalls at the gate | Falls back to the **CPU image** — 82M is small enough that CPU TTS is viable for announcement-length text |

### What this changes

- **The eviction problem disappears.** Kokoro at ~3.1 GB is a *third* tenant the 16 GB card can
  actually carry alongside a mid-size Ollama model, and it never needs ComfyUI's queue consulted.
- **The cold-start trick becomes optional.** With a ~5 s reload, the 45 s raw-presence warm-up in
  the Design decisions section is a nicety, not a requirement.
- **The cloned voice is the only thing lost.** That is precisely the reason Tortoise exists, so it
  is not a small loss — but Tortoise has never actually produced the voice either.
- **The bridge is the same work either way.** Both backends speak OpenAI-compatible
  `POST /v1/audio/speech` at **24 kHz**. One Wyoming bridge serves both, with the base URL as
  configuration. Building it backend-agnostic is therefore free and makes the choice reversible.

### Recommendation

Build the bridge once, run the bake-off in Phase 0, and **ship Kokoro first**: it is the
low-risk, always-on option that answers the real question — is a better voice than Piper worth
the plumbing? If the answer is yes and a cloned voice is then judged essential, escalate to
Voxtral as a second backend behind the same bridge, on the evidence from the gate rather than on
hope. Choosing Voxtral first risks spending the whole effort on VRAM mechanics before hearing a
single sentence.

## Design decisions

| Decision | Choice | Why |
|---|---|---|
| VRAM policy | **On-demand; idle-exit.** Backend is not resident by default | Two tenants already own a 16 GB card. A third always-on service would be a promise the hardware cannot keep |
| Serialisation unit | The **backend**, not the bridge | The bridge is a few MB of Python; the model is 9+ GB. Only the model needs to stop |
| Idle-exit mechanism | Supervisor **inside** the container (`scripts/voxtral/idle_exit.py`) runs `vllm serve` as a child and SIGTERMs it after N seconds with no `/v1/audio/speech` traffic | Self-contained. No host cron, no HA `shell_command`, nothing to forget when the box reboots |
| Contender eviction | Explicit, before start: `ollama stop` every loaded model, refuse to start while ComfyUI has a queued/running job | "Start TTS" must not silently OOM the GPU mid-image; and Ollama will happily reload a 16 GB model on the next chat if not told to let go |
| Bridge runtime | systemd + venv at `/srv/dev1/voxtral/`, unit `wyoming-voxtral-tts-dev1`, port **10201** | Matches its two neighbours, Piper and Whisper. The bridge is always-on and cheap |
| Backend runtime | Docker Compose, [`infra/docker/voxtral-tts-dev1.yml`](../infra/docker/voxtral-tts-dev1.yml), `127.0.0.1:3860 -> 8091` | Matches Tortoise/Whisper GPU pattern, gives a one-word `stop` that actually returns VRAM, and keeps a bleeding-edge CUDA stack off the host |
| HA integration | New **Wyoming** config entry pointing at 10201 → `tts.voxtral_tts` | Wyoming is already how this house does TTS. Coexists with `tts.piper`; selection is per-automation |
| Cloned voice | Bridge exposes clone profiles as extra Wyoming **voices** (`hue`, `hal`) mapped to `ref_audio` + `ref_text` on disk | Wyoming carries a voice name per request, so cloning needs no API change. This is the Tortoise replacement |
| Piper | **Stays, and stays the default** | Sub-second latency is a feature Piper has and Voxtral does not. Latency-critical paths keep piper |
| Cold-start latency | Accepted (~40-90 s model load), with a **warm-up trigger** | See below — the 45 s debounce the house already built is exactly the window needed |

### The cold-start trick this house already owns

[`hal-context.md`](../hams/docs/hal-context.md:128) documents
`binary_sensor.mwave_1stbath_presence_confirmed`: a template helper gating the raw
mmWave PIR behind a native **45 s `delay_on`**, whose single consumer,
`automation.steve_morning_greeting`, triggers on the *confirmed* entity. That 45 s
delay is a free warm-up window — trigger the backend on the **raw** presence entity
and the model is loading while the debounce runs. That is the difference between a
90 s late greeting and a correct one.

## Architecture

```mermaid
flowchart LR
    subgraph HA [Home Assistant]
        ASST[Assist pipeline]
        TTSVOX[tts.voxtral_tts]
        TTSPIP[tts.piper]
        AUTOM[automation and scripts]
    end

    subgraph D1 [dev1 monolith]
        BRIDGE[wyoming-voxtral-tts<br/>port 10201 systemd venv]
        WRAP[voxtral-ctl start stop status<br/>evict and wait wrapper]
        subgraph CT [container voxtral-tts-dev1]
            SUP[idle_exit supervisor]
            VLLM[vLLM-Omni vllm serve --omni<br/>127.0.0.1:3860 to 8091]
        end
        OLL[ollama-dev1<br/>11434]
        COMFY[ComfyUI<br/>3830]
    end

    ASST --> TTSVOX
    AUTOM --> TTSVOX
    AUTOM --> TTSPIP
    TTSVOX -->|Wyoming Synthesize| BRIDGE
    BRIDGE -->|first request triggers start| WRAP
    WRAP -->|ollama stop| OLL
    WRAP -->|queue check| COMFY
    WRAP -->|docker compose up| SUP
    BRIDGE -->|POST v1 audio speech| VLLM
    SUP -->|SIGTERM after idle| VLLM
```

### Request path

1. HA asks `tts.voxtral_tts` to speak; Wyoming `Synthesize` lands on the bridge at 10201.
2. Bridge asks the wrapper to ensure the backend is up. The wrapper evicts Ollama
   models, waits out any ComfyUI job, starts the container, polls `/health`.
3. Bridge POSTs `{model, input, voice, response_format: pcm, language}` to
   `127.0.0.1:3860/v1/audio/speech` and streams the s16le chunks back as Wyoming
   `AudioChunk`s inside an `AudioStart`/`AudioStop` pair.
4. With no further requests for `VOXTRAL_IDLE_TIMEOUT` (default 180 s) the supervisor
   stops the child and the container exits; the GPU is Ollama's again.

## Phases

### Phase 0 — feasibility gate, before any repo change

This phase can end the project, and that is the point. Nothing downstream is worth
building until the model fits.

1. Confirm the exact card and the free-VRAM picture: `nvidia-smi` at idle, with an
   Ollama model loaded, and with a ComfyUI job running.
2. Pull the weights only and record the on-disk real size of
   `mistralai/Voxtral-4B-TTS-2603` (weights size is the single best predictor).
3. Run the backend **by hand** in the smallest possible config and measure actual VRAM
   at first synthesis, not at load:
   `vllm serve … --omni --port 8091 --gpu-memory-utilization 0.60 --enforce-eager --trust-remote-code`
4. Run the **Kokoro-FastAPI GPU image** alongside an Ollama model (no eviction first, on purpose)
   and confirm the upstream 3.11 GB figure on this card. Record cold start to first audio with
   `MODEL_AUTO_UNLOAD_TIMEOUT_SECONDS` set, and the reload time after `/dev/unload`.
5. Judge both by ear on the same three sentences — a greeting, a two-clause status announcement,
   and one with a number and a time in it. Voice quality is the tiebreak that no benchmark settles.
4. Ladder of fallbacks, in order, stopping at the first that fits with ~1.5 GB headroom:
   - `--gpu-memory-utilization` lowered until it fits
   - `--quantization fp8`
   - smaller concurrency / single-request batching
   - **stop**: if a single utterance still cannot be served in 16 GB, Voxtral TTS moves
     to the Mistral API (zero VRAM, costs money per character) or is dropped for a
     lighter local model. Piper remains.
5. Verify the licence on the weights before design continues — Mistral weight licences
   are typically non-production; home use is fine, redistribution in this repo is not.

**Exit criteria:** a wav on disk, produced locally, with a measured VRAM ceiling and a
recorded wall-clock cold-start time.

### Phase 1 — backend container

1. `infra/docker/voxtral-tts-dev1.yml`: nvidia runtime, `127.0.0.1:3860:8091`,
   `HF_HOME=/cache/huggingface` → `/mnt/ai_storage/models/huggingface`,
   `VOXTRAL_IDLE_TIMEOUT`, `--gpu-memory-utilization` from Phase 0, logging block per
   house convention (`json-file`, `50m`, `5`), on `ai-services-net-dev1`.
2. Pinned CUDA/PyTorch/vLLM-Omni/`mistral-common` versions as reviewed in Phase 0 —
   no floating tags.
3. `scripts/voxtral/idle_exit.py`: child supervisor with `/health` gating and
   request-idle accounting; unit-testable without a GPU.
4. `scripts/voxtral/voxtral-ctl.sh start|stop|status|warm`:
   - `stop`: `docker compose stop`, then confirm VRAM is actually returned
   - `start`: Ollama eviction → ComfyUI queue check → `compose up -d` → `/health` poll
     with timeout → clear failure message on timeout
   - never starts a second instance; idempotent
5. Voice assets: `/mnt/ai_storage/voxtral/voices/{hue,hal}.wav` + matching `.txt`
   transcripts, `2001:1006`, group-writable.

### Phase 2 — Wyoming bridge

1. `/srv/dev1/voxtral/` venv (`wyoming` package) mirroring the Piper layout.
2. `scripts/voxtral/wyoming_voxtral_tts.py`:
   - `Describe` → `Info` advertising the TTS program, its languages and its voices
     (presets + clone profiles) so HA enumerates them in the UI
   - `Synthesize` → backend POST → `AudioChunk` stream; declared rate 24000
   - voice name → `{voice: …}` for presets, or `{ref_audio, ref_text}` for clone profiles
   - a clear, logged error type when the backend is cold-stopped or a Phase 0 guard trips
   - `--self-test` that synthesises a fixed sentence and exits non-zero on silence
3. `scripts/system/wyoming-voxtral-tts-dev1.service` + `scripts/system/setup-voxtral-tts-dev1.sh`
   following piper's `SERVICE_USER`/`SERVICE_GROUP` convention.
4. Add 10201 to the port checks in `scripts/system/startup.sh` (it currently checks
   10300, 10200, 5000).

### Phase 3 — HA wiring

1. Add the Wyoming integration at `192.168.1.10:10201`; rename the entry to
   `voxtral` so the entity is predictable (`tts.voxtral_tts`).
2. Verify `Describe` round-trip in HA — voices visible, one test utterance to
   `media_player.bathroom_speaker` **once it is available again**, or to an ESP32.
3. Switch exactly one low-stakes automation to `tts.voxtral_tts` and add the
   raw-presence warm-up trigger described above.
4. Do **not** change the default TTS. Piper stays the default until Voxtral has run a
   week without a cold-start miss.

### Phase 4 — docs, monitoring, tests

1. `wiki/runbook-voxtral-tts.md`: start/stop, ports, paths, VRAM policy, eviction
   commands, the idle timeout, and "why your greeting was late".
2. `wiki/ports.md`: row for 10201 (systemd/Wyoming) and 3860 (loopback, AI range).
3. `wiki/voice-assistant-architecture.md`: TTS section gains the second engine and the
   serialisation rule.
4. Uptime Kuma monitor on the bridge's health port; the backend is deliberately allowed
   to be down and must **not** be monitored as availability.
5. `tests/voxtral/`: bridge protocol handshake test (no GPU), `idle_exit.py` unit test,
   `voxtral-ctl.sh` guard tests with a stubbed `docker`/`nvidia-smi`.
6. Retire Tortoise: `runbook-tortoise.md`, `infra/docker/tortoise-dev1.yml` and its
   `/mnt/ai_storage/tortoise` data dir, once `hue`/`hal` clone profiles are confirmed —
   Voxtral is the replacement. Keep the voices directory until the profiles are copied.

## Risks and unknowns

| Risk | Impact | Mitigation |
|---|---|---|
| Model does not fit in 16 GB at usable quality | Project ends at Phase 0 | Phase 0 is designed to find this cheaply. Fallbacks: fp8, API, lighter model |
| Cold start (~40-90 s) misses a spoken event | Late or dropped announcement | Raw-presence warm-up; piper remains available as fallback for time-critical paths |
| Ollama silently reloads a 16 GB model after eviction | TTS start OOMs or the next chat evicts TTS mid-utterance | Wrapper verifies free VRAM *after* eviction, before `compose up`; log the verdict |
| ComfyUI holds VRAM with an empty queue | Start fails intermittently | Queue+VRAM check, explicit "busy" error rather than a half-loaded model |
| No audible target for a custom voice | Feature built, nobody hears it | `media_player.bathroom_speaker` is `unavailable`; a Cast/ESP32 target is a **prerequisite for the payoff**, tracked separately |
| Upstream churn | Version pins rot fast | Pin everything; treat upgrades as a deliberate re-run of Phase 0 |
| Licence | Weights may be non-production | Record the licence in the runbook; do not vendor weights into the repo |
| Kokoro ships, cloned voice wanted later anyway | Two backends to maintain | The bridge is backend-agnostic by design: Voxtral slots in behind the same base-URL config, no second bridge |
| Kokoro's `MODEL_AUTO_UNLOAD_TIMEOUT_SECONDS` unloads mid-conversation | A long announcement stalls on a 5 s reload | Set the timeout well above announcement length; `/dev/unload` returns 409 while generating, so an unload cannot truncate speech |

## Verification

- `voxtral-ctl.sh start` returns only when `/health` is 200, and prints measured free VRAM.
- One sentence → wav on disk, correct duration, audible.
- `voxtral-ctl.sh stop` returns the card: `nvidia-smi` free memory back to the pre-start figure.
- Idle timeout observed once end to end: container exits on its own, no manual `stop`.
- `nvidia-smi` during a warm utterance shows the expected ceiling from Phase 0, not more.
- HA: entity exists, voices enumerated, one automation speaks through it.
- Cold path exercised on purpose: `stop`, then speak, and record the real latency.

## Rollback

Everything is additive and reversible: `docker compose stop`, disable the bridge unit,
delete the Wyoming config entry. Piper, Whisper and `startup.sh` keep working untouched.
No HA YAML is edited by this plan.

## Open questions

1. Which cloned voice is the goal — an existing Tortoise `hal` sample, or a fresh
   reference clip? A clean 10-30 s mono clip matters more than model choice.
2. Is `192.168.1.10` the right address for the Wyoming entry, or does HA reach dev1 by
   hostname (`homeassistant.local` is used elsewhere in the repo for the reverse direction)?
3. Should the idle timeout be a flat 180 s, or a "stay warm during the morning window,
   idle-exit otherwise" schedule?
4. **Is a cloned H.U.E. voice a requirement or a nice-to-have?** If a stock voice is
   acceptable, Kokoro wins outright on this hardware and the Voxtral work should be dropped
   rather than deferred. If the clone is the point, Voxtral is the only one of the two that
   can deliver it, and the fp8 ladder earns its keep.
5. Does Kokoro's voice set actually satisfy the house? `af_heart`, `am_michael` and the rest
   are public-domain-trained blends, not a character. The bake-off in Phase 0 exists to settle
   this by ear before any plumbing is built.
