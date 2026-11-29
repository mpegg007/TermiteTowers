<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: poc/voices.md % -->
<!-- %ccm_git_object_id: poc/voices.md@237 % -->
<!-- %ccm_git_commit_date: 2026-11-29 12:31:45 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: nov doc update % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
# Voice audition table

**This file is the source of truth.** `poc/audition.sh` reads it and plays the rows in this order,
top to bottom. Edit the table; the script follows. Nothing regenerates anything.

| Want | Do |
|---|---|
| Add a voice | add a row. A missing wav is synthesised first |
| Change the order | move the row |
| Retire a voice | set `Status` to `retired`. It stops playing but the row and its notes stay, so it is never re-auditioned by accident and never forgotten |
| Record a pass | append to `Notes` |
| Rank | set `Score` 1-5 to sort with `./poc/audition.sh -s` |

`Score` exists because `Y++` and `meh` cannot be sorted, and a voice choice you will want per-book
later needs a comparable number. Original verdicts are kept at the front of `Notes`, so nothing
that was said is lost.

Status values: `live` (plays) or `retired` (skipped). `./poc/audition.sh -a` includes retired ones
for a re-check, which is how a retired voice comes back rather than being re-added.

| Engine | Voice | Status | Score | Notes |
|---|---|---|---|---|
| piper | en_GB-northern_english_male | live | 5 | Y.like - already installed, never auditioned |
| kokoro | bf_emma | live | 5 | Y++ warm, but FEMALE - wrong for a male first-person narrator (heard on Starter Villain ch1: "my wife" jars instantly). Great voice, wrong books |
| kokoro | bm_fable | live | 5 | **NARRATOR PICK for Starter Villain** - gender-neutral, kept attention for a full chapter. Best of 3 male voices on prose (bm_fable > bm_daniel > bm_george) |
| kokoro | bm_george | retired | 4 | Y+ on a 9s clip, but bored of it inside 90s of prose; the sub-accent jars at length. Length is the honest test |
| kokoro | bm_daniel | live | 4 | Y+, third of three on prose - better than george, not as good as fable |
| kokoro | af_heart | live | 4 | Y+ but en-US, not the accent wanted |
| kokoro | af_heart_cpu | live | 4 | Y+ - CPU render of af_heart, same voice |
| kokoro | bf_isabella | live | 3 | Y |
| kokoro | bm_lewis | live | 3 | Y |
| kokoro | bm_atten_inno | live | 3 | Y |
| kokoro | af_nicole | live | 3 | Y.night - whisper slow pacing, 83s for the paragraph |
| kokoro | af_bella | live | 2 | Y- - en-US |
| kokoro | am_michael | live | 2 | Y- - en-US, best of the male set and only C+ |
| kokoro | bf_lily | retired | 2 | meh |
| kokoro | bf_alice | retired | 2 | meh |
| kokoro | bf_v0isabella | retired | 2 | meh |
| kokoro | bm_v0lewis | retired | 2 | meh |
| kokoro | bf_v0emma | live |  | untried - older emma checkpoint |
| kokoro | bm_v0george | live |  | untried - older george checkpoint |
| piper | en_US-lessac-medium | retired | 1 | nah.loud - the incumbent, for reference |
