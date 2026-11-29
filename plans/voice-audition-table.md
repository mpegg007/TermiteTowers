<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: plans/voice-audition-table.md % -->
<!-- %ccm_git_object_id: plans/voice-audition-table.md@237 % -->
<!-- %ccm_git_commit_date: 2026-11-29 12:31:45 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: nov doc update % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
# Plan: table-driven voice audition

Status: **planned**. Replaces the sheet/scorecard/ratings approach, which had the data flow backwards.
Scope: `poc/`. No services, no ports, no HA, no sudo.

## The problem, stated correctly

I made the **script** authoritative and generated the table from it. So:

- your notes lived downstream of an order you did not control;
- every time I changed the playlist, the table stopped matching what played;
- adding or moving a voice meant editing one artefact and regenerating another;
- and the judgement you were actually making — refining `Y++` into `Y.night` or `Y.loud` over
  several passes — had nowhere stable to accumulate.

The requirement is the reverse: **one table you own, one script that obeys it.**

## The table is the source of truth

`poc/voices.md`. Three columns. No numbering column, because a number is a second place to
maintain the order and the whole point is to stop doing that.

```markdown
| Engine | Voice | Notes |
|---|---|---|
| kokoro | bf_emma | Y++ warm, best so far |
| kokoro | bm_george | Y+ clear, slower pace |
| kokoro | bf_alice | rejected - thin |
| piper | en_GB-alan-low | Y.loud, needs level match |
```

**That is the entire interface.** Three operations, all just edits:

| Want | Do |
|---|---|
| Hear a new voice | add a row |
| Change the order | move the row |
| Record a pass | edit `Notes` — append, do not replace |

Row order is playback order. Nothing else has to agree with anything.

## The script obeys the table

`poc/audition.sh` becomes a table reader:

1. parse every `| engine | voice | notes |` row, in file order;
2. for each row, ensure `poc/out/<engine>/<voice>/<fixture>.wav` exists — if not, synthesise it
   via `tts-say.sh` first, so adding a row is the *only* step needed to hear a new voice;
3. play it, level-matched, printing position, voice, and your previous note:

```
[4/13] kokoro bf_emma — Y++ warm, best so far
```

4. print nothing else. No file written, no counter to maintain.

Argument handling:

```sh
./poc/audition.sh                 # the whole table, greeting fixture
./poc/audition.sh 4               # row 4 only, for a second opinion on one voice
./poc/audition.sh 4-9             # a range
./poc/audition.sh -f 03_paragraph # a different fixture, same table
```

Printing your own note before each voice is what makes multiple passes work: you hear the voice
with last pass's verdict in front of you and can sharpen it rather than start over.

## Why this survives additions

- Adding a voice touches **one line**.
- Moving a voice touches **one line**, and the script has no cached order to disagree with.
- The notes column is free text, so `Y.night`, `Y+-`, `mangles 1984`, `nasal after 2 min` all
  fit without a schema.
- Nothing regenerates anything, so there is no second copy to drift.

## Deleted by this plan

`poc/listening-sheets.md`, `poc/make-sheets.sh`, `poc/rank.sh`, `poc/ratings.tsv`, and the
`Results — listening` table inside `poc/scorecard.md`. The scorecard keeps its measured facts
(GPU, VRAM, timings, the Voxtral fit result) but stops carrying judgement rows.

## Deliberately deferred

Voice choice may later depend on the book. The shape that accommodates it without new machinery
is a fourth column — `Books` — or a second table per book, reusing the identical parser. Not now:
one table, one fixture, one verdict per voice. Adding the dimension before there is more than one
book would be the same over-building that caused this problem.

## Verification

- Edit the table to reorder two rows, run, and confirm the play order follows immediately.
- Add a row for a voice with no wav, run, and confirm it synthesises then plays with no other step.
- Remove the notes from one row and confirm the script still plays it and prints no note.
