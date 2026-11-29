<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: poc/scorecard.md % -->
<!-- %ccm_git_object_id: poc/scorecard.md@237 % -->
<!-- %ccm_git_commit_date: 2026-11-29 12:31:45 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: nov doc update % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
# TTS measurements — dev1, 2026-11-18

A record of what was **measured**, not what was preferred. Voice judgement lives in
[`poc/voices.md`](voices.md), which is the source of truth for the audition and is read by
[`poc/audition.sh`](audition.sh).

Context for all of it: the intended use is **epub → chapter audio** for AudioBookshelf
(`wordbank.analacres.ca`, hosted on 192.168.4.63 — a different machine from this one).

## Environment

| Fact | Value |
|---|---|
| GPU | NVIDIA GeForce RTX 5060 Ti, **16,311 MiB** |
| Driver / CUDA | 580.178.04 / CUDA 13.0 — **Blackwell, sm_120** |
| Idle before anything ran | 1,690 MiB used, 14,137 MiB free |
| What the desktop costs | a container sees **15.45 GiB total, 11.3 GiB free** — ~4 GiB held outside it |
| Other GPU tenants | `comfyui-dev1` 128 MiB idle; `ollama-dev1` active, 0 models loaded |
| Free disk | 1.2 TB `/mnt/ai_storage`, 513 GB `/` |

The 4 GiB held by the desktop session is the single most consequential number here: it is why
Voxtral could not load, and it would be absent on a headless host.

## Kokoro-82M — works, on both paths

`ghcr.io/remsky/kokoro-fastapi-gpu:v0.9.1-cu128` (digest `sha256:a4184662…`, 8.9 GB),
healthy in ~8 s. **`-cu128` is required**: the `-cu126` image targets GTX 900 through RTX 40
and does not cover sm_120. CPU image `ghcr.io/remsky/kokoro-fastapi-cpu:v0.9.2`
(digest `sha256:cbcc2880…`).

| Measurement | GPU | CPU |
|---|---|---|
| 29-word greeting (9.74 s audio) | **120 ms** (RTF 0.012) | **1,338 ms** (RTF 0.137) |
| 34-word status (12.43 s audio) | 262 ms | — |
| 152-word paragraph (54.50 s audio) | **877 ms** (RTF 0.016) | **7,843 ms** (RTF 0.144) |
| Peak VRAM, whole card | 3,896 MiB (idle 1,690 → ~2.2 GB Kokoro's own) | **zero** |
| Output | 24,000 Hz mono | 24,000 Hz mono |

CPU is 8.9× slower and still ~7× faster than realtime: a 55-second paragraph renders in 7.8 s
with no VRAM at all. Output duration matched exactly and peak was within 0.4 dB, so the CPU path
is the same audio, slower. **For batch audiobook work this makes the GPU optional** — a 10-hour
book is roughly 85 minutes of CPU, unattended.

API surface, read from the running container's `openapi.json`:
`/v1/audio/speech` accepts `input, voice, model, response_format, speed, stream, lang_code,
normalization_options, ssml, volume_multiplier, voice_aliases, return_timestamps,
return_download_link, allow_voice_tags`. The **`normalization_options`** and **`ssml`** fields
are the hooks for a local text front end — the thing that decides whether numbers, dates and
abbreviations survive a book.

Voice packs are 256-dim style vectors. Multiple voices can be *averaged*, which is a blend, not
a clone — there is no voice cloning in Kokoro.

## Voxtral-4B-TTS — does not fit on this host

Model `mistralai/Voxtral-4B-TTS-2603`, image `vllm/vllm-omni:v0.32.0-x86_64`
(digest `sha256:6b44ee50…`, 24.8 GB). Weights downloaded in 62 s, unauthenticated and **not
gated**. Architecture resolved as `VoxtralTTSForConditionalGeneration`, two stages, stage 0
`max_model_len` 4096, stage 1 65536.

| Attempt | Flags | Result |
|---|---|---|
| 1. bf16 | none — default `gpu-memory-utilization`, deliberately | OOM allocating 1.12 GiB with 10.42 GiB resident |
| 2. fp8 | `--quantization fp8` + expandable segments + no graph estimate | OOM allocating **192 MiB**, 11.23 GiB resident |
| 3. fp8 + eager | above + `--enforce-eager` | OOM allocating **576 MiB**, 11.28 GiB resident |

All three died at stage-0 init. `/health` never returned 200 and **no audio was produced**. The
stage-0 budget was capped at **11.3 GiB** against the model's own request of 12.36 GiB.

Two findings worth more than the verdict:

1. **`--quantization fp8` is not a rescue for this model.** vLLM deprecates it to
   `fp8_per_tensor`, which quantized **104 decoder linear layers** in 0.08 s. The audio-codec
   stage, embeddings and activations stayed bf16, so peak in-use memory went *up* across the
   three runs rather than down.
2. **The blocker is the desktop session, not the card.** With ~15 GiB free on a headless host,
   the bf16 run would very likely have loaded. The honest statement is *"Voxtral TTS does not fit
   while a desktop session holds 4 GiB"*, not *"Voxtral needs more than 16 GB"*.

## Harness defects found and fixed

Recorded because each one produced a plausible-looking wrong answer:

- **Kokoro returns a streaming WAV with a `0xFFFFFFFF` data-size placeholder**, so Python's
  `wave` module reported 89,478 s for a 9.7 s clip. Duration is now measured by decoding.
- **Piper ships `<voice>-<quality>.onnx`**, not `<voice>.onnx`; a bare-name lookup reported
  installed voices as missing.
- **`en_GB-alba`, `en_GB-jenny_dioco` and `en_GB-cori-medium` abort** with
  `"aɪ" is not a single codepoint … Phonemes must be one codepoint` — the installed C++ piper
  binary rejects newer phoneme maps. `en_GB-cori-high` works. Upgrading the binary would fix it;
  the venv holds only `wyoming-piper`, so there is no newer fallback in place.
- **Level mismatch:** piper renders at **−0.0 dBFS**, Kokoro at **−3.2 … −8.3 dBFS**. Every
  audition is peak-matched to −3 dBFS at playback, or the comparison is a voice against a volume
  setting.

## Deliberately not measured

- **Whether any voice survives a chapter.** Nine-second clips cannot answer it. The fixtures are
  `01_greeting` (time, temperature, departure minute), `02_status` (durations, a percentage) and
  `03_paragraph` (152 words). None is book-length.
- **Whether numbers, dates and abbreviations survive at all** — the normalisation question. It
  needs the ugly-construct test: ordinals, money, initials, em-dash interruptions, ellipses,
  footnote markers, a two-word paragraph.
- **Anything about 192.168.4.63** — whether the AudioBookshelf host has a GPU, which would put
  Kokoro beside the library instead of here.

See [`plans/voice-audition-table.md`](../plans/voice-audition-table.md) for the audition design
and [`plans/voxtral-tts.md`](../plans/voxtral-tts.md) for the abandoned announcement-shaped build.
