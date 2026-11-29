<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: plans/tts-poc.md % -->
<!-- %ccm_git_object_id: plans/tts-poc.md@237 % -->
<!-- %ccm_git_commit_date: 2026-11-29 12:31:45 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: nov doc update % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
# Plan: TTS proof of concept — is either engine good enough to hear?

Status: **executed 2026-11-18.** Track A (Kokoro) succeeded on both GPU and CPU; Track B
(Voxtral) failed to fit in three configurations and produced no audio. Outcome section at the
end; the numbers are in [`poc/scorecard.md`](../poc/scorecard.md).
Scope: dev1/monolith. Paste a paragraph, synthesise it in every candidate voice, listen, decide.

## What this is, and what it deliberately is not

The question is **quality**, not architecture. So this POC strips every piece of the
production plan that exists to solve a problem that only matters once the answer is yes:

| Not in scope | Why it can wait |
|---|---|
| Wyoming bridge, HA integration, `tts.*` entity | Nothing is being spoken by the house yet |
| Ollama eviction *logic*, ComfyUI queue checks, VRAM verification | **Two API calls by hand instead.** Releasing a model needs no root — see §No sudo |
| Idle-exit supervisors, warm-up triggers, idle timeouts | These are answers to cold-start latency, which is only a problem for a system that runs on a schedule |
| Auto-unload, `/dev/unload` wiring | Kokoro's only relevant behaviour for a POC is "does it sound right" |
| systemd units, ports.md registry, runbooks, CI tests | Throwaway harness. Two ports, both loopback, never registered |

What *is* in scope: a paragraph on disk, a script that posts it to whichever backend is
running, one wav per voice, a listening session, and a filled-in scorecard.

**The failure mode is informative and harmless.** If Voxtral does not fit in the card, it
dies at model load with a CUDA out-of-memory error. That *is* the answer to the VRAM
question, obtained in the least expensive possible way, as long as the card was emptied
by hand first.

## No sudo

The whole POC must run as `mpegg-adm`. Stopping `ollama-dev1` or `comfyui-dev1` is a
systemd operation and needs root, so **the POC does not stop them**. Both GPU tenants
release VRAM through their own HTTP APIs instead — which is better than stopping a
service, because nothing has to be restarted afterwards and nothing can be left down.

| Need | Command | Root |
|---|---|---|
| List models holding VRAM | `ollama ps` or `curl -s localhost:11434/api/ps` | No |
| Release an Ollama model | `ollama stop <model>` or `curl -X POST localhost:11434/api/generate -d '{"model":"<model>","keep_alive":0}'` | No |
| Release ComfyUI's cached model | `curl -X POST localhost:3830/free -d '{"unload_models":true,"free_memory":true}'` | No |
| Read free VRAM | `nvidia-smi --query-gpu=memory.used,memory.free --format=csv` | No |
| Start, remove a container | `docker run`, `docker rm -f` | No — docker group |

Ollama self-heals: the next chat request reloads whatever model it needs, so an eviction is
not a state change anyone has to undo. That is the entire reason the POC evicts rather than
stops a unit.

If anything genuinely needs root, the harness **stops and tells you** — it does not reach
for `sudo`. A proof of concept that quietly escalates is not a proof of concept.

## Test material

Three strings, chosen for what actually breaks TTS. Same text, every backend, every voice.

1. **Greeting with a time, a number and a unit** — the shape of a real morning announcement:
   > Good morning. It is six fourteen, it is minus three outside, and the van is still plugged in.
   > Coffee is ready and the first bus leaves in eleven minutes.

2. **Multi-clause status with durations** — the shape of a state report:
   > The laundry finished twenty minutes ago. The basement dehumidifier has been running for four
   > hours, the water meter has seen no flow since midnight, and the back door sensor battery is
   > at fourteen percent.

3. **A long paragraph, 150-200 words** — the chunking test. This is where both engines have a
   hard limit (Kokoro: a 510-phoneme context, 512 positions; Voxtral: `max_new_tokens`), and
   where a silent truncation hides. **Check the output duration against a stopwatch reading of
   the source** — a wav that stops mid-sentence is the failure this string exists to catch.

Store them as `poc/text/01_greeting.txt`, `02_status.txt`, `03_paragraph.txt`.

## Harness

One script, `poc/tts-say.sh`, taking `<backend> <voice> <textfile>`. It does four things and
nothing else:

1. Prints free VRAM from `nvidia-smi` — as **information**, not a gate. No refusal, no eviction.
2. POSTs to the backend's OpenAI-compatible `POST /v1/audio/speech`.
3. Writes `poc/out/<backend>/<voice>/<textfile-stem>.wav`.
4. Prints the wav's duration and peak/RMS via `ffprobe`/`sox`, so a silent or truncated file is
   visible without listening.

A second script, `poc/free-vram.sh`, performs the no-sudo eviction from §No sudo and then
reports the result. It is **run by hand** before the Voxtral track, and deliberately *not*
called by `tts-say.sh` — that is where the "no serialisation logic" line sits. Kokoro needs
neither script: at ~3 GB it sits alongside whatever Ollama already has loaded.

Bind both backends to `127.0.0.1` only. Ports 8880 (Kokoro) and 8091 (Voxtral) are temporary
POC ports and must **not** be added to [`wiki/ports.md`](../wiki/ports.md).

## Track A — Kokoro (expect 15-20 minutes, no build)

1. `curl -s localhost:8880/v1/audio/voices | jq` for the real voice list — do not guess names.
2. Run the official image, pinned to a **release tag**, not `:latest`:
   `docker run --rm --gpus all -p 127.0.0.1:8880:8880 ghcr.io/remsky/kokoro-fastapi-gpu:<tag>`
   (`-cu128` variant if the card is RTX 50-series; the `-cpu` variant for the comparison below).
3. Synthesise all three strings in every shortlisted English voice. Start with `af_heart`,
   `af_bella`, `am_michael`, `bm_george`, `bf_emma`, and add anything the voice list suggests.
4. **Repeat string 3 on the `-cpu` image.** Same paragraph, same voice. Record the wall-clock
   difference. If CPU is tolerable, the GPU question is moot and that is a significant result.
5. Record measured VRAM from `nvidia-smi` during synthesis, to confirm or contradict the
   upstream 3.11 GB figure on this specific card.

## Track B — Voxtral (the expensive one)

Two ways in. **Pick one; they answer different questions.**

### Option B1 — local, answers the fit question

- Build a pinned image or venv: vLLM-Omni plus `mistral-common==1.11.5`, on a CUDA base that
  matches the card's driver. **Confirm the driver version first** — the reference environment is
  driver 580 / cu130, and a consumer 16 GB card on an older driver needs cu126/cu128 wheels.
- Run `poc/free-vram.sh` by hand first and read its output. If VRAM is still short, that is the
  fit answer, and the server will confirm it with an allocation error.
- `vllm serve mistralai/Voxtral-4B-TTS-2603 --omni --port 8091 --trust-remote-code`, leaving
  `--gpu-memory-utilization` at its default. **Deliberately do not tune it** — the POC wants the
  honest answer to "does it fit", and a hand-tuned 0.4 would tell us about a configuration nobody
  would run.
- Synthesise strings 1-3 across `neutral_male`, `neutral_female`, `casual_female`,
  `casual_male`, `cheerful_female`.
- **Then the clone test**, which is the only real reason to prefer Voxtral: send `ref_audio` +
  `ref_text` using an existing Tortoise sample if one survives under
  `/mnt/ai_storage/tortoise/voices`, or a fresh 10-30 s mono clip. Judge whether the clone is
  actually convincing — this is the question Tortoise never answered.

### Option B2 — hosted, answers the voice question in minutes

Mistral serves the same model family behind an OpenAI-shaped audio endpoint. Quality is a
property of the model, not of where it runs, so **the ear test is valid either way**: same
paragraph, same voice presets, zero VRAM, zero build. Caveat to accept explicitly: the text
leaves the house and it costs per character. Use it to decide *whether* the local build is
worth attempting, and keep B1 for the fit question.

Do not do B2 and then treat B1 as settled — they answer different things.

## Scorecard

Fill this in while listening, not afterwards. One row per backend-voice pair.

| Backend | Voice | Numbers and units correct | Natural prosody | Long paragraph complete | Latency | VRAM | Would I put this in the bathroom |
|---|---|---|---|---|---|---|---|
| piper | en_US-lessac-medium | *(baseline — synthesise string 1 for reference)* | | | | | |
| kokoro | af_heart | | | | | | |
| kokoro | bm_george | | | | | | |
| … | | | | | | | |
| voxtral | neutral_male | | | | | | |
| voxtral | casual_female | | | | | | |
| voxtral | clone: hal | | | | | | |

The `piper` row is the control. Every judgement is "better than piper, or not" — that is the
only comparison that decides anything, because piper is what the house has today.

## Decision rules

Read the scorecard, then:

- **Neither beats piper enough to matter** → stop. Keep piper, delete both tracks, close
  [`plans/voxtral-tts.md`](plans/voxtral-tts.md) as not-warranted. This is a legitimate and
  cheap outcome.
- **Kokoro wins on quality and the clone is not needed** → productionise Kokoro. It is the
  Apache-licensed, 3 GB, 5 s-reload option and the whole eviction problem does not exist.
- **The clone is convincing and is the point** → productionise Voxtral, and the fp8/utilisation
  ladder from the main plan earns its effort.
- **Kokoro is good enough and the clone is merely nice** → productionise Kokoro now, keep Voxtral
  as a second backend behind the same bridge later. Both speak the same API shape, so this is
  genuinely cheap to defer.

## Run order

1. `nvidia-smi` — record card, driver and free VRAM. Fill the top of `poc/scorecard.md`.
2. Write the three text files. Nothing else starts until they exist, because every comparison
   depends on identical input.
3. **Track A** — Kokoro up, voices listed, all three strings synthesised, CPU comparison run, VRAM
   recorded. No eviction needed. Listen as you go.
4. **Control** — piper string 01, for the baseline row.
5. **Track B** — `poc/free-vram.sh`, then the Voxtral build and serve, then the same three strings,
   then the clone test.
6. Fill the scorecard fully *before* applying the decision rules. Writing the verdict first and
   assembling the evidence afterwards is how a POC turns into a justification.

## Outputs

- `poc/out/` — wavs, one directory per backend and voice
- `poc/tts-say.sh`, `poc/free-vram.sh` — the harness, reusable if a second round is wanted
- `poc/scorecard.md` — the filled table plus one paragraph of "what I actually heard"
- A one-line verdict appended to the Status line of [`plans/voxtral-tts.md`](plans/voxtral-tts.md)

## Cleanup

`docker rm -f` both POC containers and delete `poc/out` if the wavs are not wanted. **Nothing
needs restarting** — no systemd unit was ever stopped, so there is nothing to bring back up, and
Ollama reloads its next model on demand. No ports were registered, no HA entity was created, no
service was written and nothing was installed on the host, so nothing else needs unwinding.

## Risks

| Risk | Mitigation |
|---|---|
| Voxtral does not fit even with the card emptied | That is the gate result. Record it and stop Track B — do not start tuning flags to force a fit that will not hold in production |
| Evicted Ollama models make the next chat slow on first token | Expected and self-healing. Note it in the scorecard so the delay is not later mistaken for a regression |
| Voxtral's CUDA OOM at load is mistaken for a broken build | Read the error: an allocation failure at model load is the *measurement*, not a bug |
| Driver too old for the required CUDA wheel | Confirm driver version before building anything — todo item 1 |
| Long-paragraph truncation mistaken for good output | Duration check against the source is mandatory, not optional |
| Hosted B2 results used to justify a local build that cannot fit | They are explicitly separate questions; only B1 answers fit |
| Kokoro voice list guessed from memory | Read `/v1/audio/voices`; the names change between releases |

## Outcome, 2026-11-18

Executed end to end with **no `sudo` at any point**, as designed. Full measurements in
[`poc/scorecard.md`](../poc/scorecard.md); the shape of the result:

| Track | Result |
|---|---|
| **A — Kokoro** | **Works.** 20 wavs across 7 voice variants, no truncation. GPU: 877 ms for a 54.5 s paragraph (~2.2 GB VRAM). CPU: 7,843 ms for the same paragraph, **zero VRAM**, ~7× faster than realtime. |
| **B — Voxtral** | **Does not fit.** bf16, fp8 and fp8+enforce-eager all died at stage-0 init. `/health` never returned 200; no audio was ever produced. |

Three findings worth carrying forward:

1. **The blocker is the desktop session, not the card.** A container sees 15.45 GiB of a
   16.3 GB card with only **11.3 GiB free** — about 4 GiB is held outside it. Voxtral asked for
   12.36 GiB. On a headless card the same model would very likely have loaded, so the honest
   verdict is *"does not fit while a desktop session holds 4 GiB"*, not *"needs more than 16 GB"*.
2. **`--quantization fp8` is not a rescue for this model.** It resolves to `fp8_per_tensor` and
   quantized only the 104 decoder linear layers in 0.08 s; the audio-codec stage and activations
   stayed bf16, so peak in-use memory went *up*, 10.42 → 11.23 → 11.28 GiB across the three runs.
3. **Kokoro's CPU path removes the whole design problem.** No VRAM, no eviction, no idle
   timeout, no warm-up trigger. That deletes most of
   [`plans/voxtral-tts.md`](voxtral-tts.md)'s Phase 1 before it is written.

A small harness defect the POC caught: Kokoro returns a **streaming WAV with a `0xFFFFFFFF`
data-size placeholder**, so the stdlib `wave` module reported 89,478 s for a 9.7 s clip.
`tts-say.sh` now decodes and counts bytes instead, which is header-agnostic.

**Not settled by this POC:** whether any Kokoro voice sounds better than `lessac-medium`.
That is a listening judgement and the wavs are in `poc/out/`.
