<!--  TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  %
  %ccm_git_repo: TermiteTowers %
  %ccm_git_branch: dev1 %
  %ccm_git_object_id: wiki/runbook-epub-to-audiobook.md:167 %
  %ccm_git_author: Matthew Pegg %
  %ccm_git_author_email: mpegg@hotmail.com %
  %ccm_git_blob_sha: 87b2b6395f7f53dc8db3354a5274cfe26b867e23 %
  %ccm_git_commit_id: a8992852bf17c954c9c4f4b32ef0ca474dc98b55 %
  %ccm_git_commit_count: 167 %
  %ccm_git_commit_date: 2026-11-18 13:46:30 -0500 %
  %ccm_git_commit_author: Matthew Pegg %
  %ccm_git_commit_email: mpegg@hotmail.com %
  %ccm_git_commit_message: epub-to-audiobook runbook %
  %ccm_git_modify_date: 2026-11-18 13:46:31 %
  %ccm_git_file_last_modified: 2026-11-18 13:46:31 %
  %ccm_git_file_name: runbook-epub-to-audiobook.md %
  %ccm_git_path: wiki/runbook-epub-to-audiobook.md %
  %ccm_git_language_mode: markdown %
  %ccm_git_file_type: text/plain %
  %ccm_git_file_encoding: utf-8 %
  %ccm_git_file_eol: CRLF %
  %ccm_git_exec: no %
  %ccm_git_size: 8770 %
  TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  %  -->
# Runbook: EPUB → Audiobook (epub_to_audiobook, edge-tts)

> **Status: working — first end-to-end run verified 2026-11-18** (John Scalzi,
> *Starter Villain*, edge-tts). This is a **local Windows workstation tool**, not
> a dev1 service: it is a separate git clone with its **own venv**, living
> outside this repo. Nothing is deployed to the Docker host.

## What it is

Upstream project: [p0n1/epub_to_audiobook](https://github.com/p0n1/epub_to_audiobook).
Parses an EPUB, extracts chapter titles, renders each chapter to a separate MP3
via a TTS provider (Azure / OpenAI / **Edge** / Piper), and tags each file with
the chapter title. Chapter titles land in the MP3 metadata so Audiobookshelf /
Plex show real chapter names.

`--tts edge` uses Microsoft Edge's online TTS — **no API key, no cost**.

## Where everything lives

| Thing | Path |
|---|---|
| Repo (own clone) | `C:\Users\mpegg\Repos\epub_to_audiobook` |
| venv interpreter | `C:\Users\mpegg\Repos\epub_to_audiobook\venv\Scripts\python.exe` (Python 3.13.15) |
| CLI entrypoint | `main.py` |
| WebUI entrypoint | `main_ui.py` (Gradio, default `http://127.0.0.1:7860`) |
| Default output root | `C:\Users\mpegg\Repos\epub_to_audiobook\audiobook_output\<YYYY-MM-DD_HH-MM-SS>\` |
| Logs | `C:\Users\mpegg\Repos\epub_to_audiobook\logs\` |
| Book library | `C:\media.tt.omp\VG\books2025\` |

## The command that works (CLI)

```powershell
cd C:\Users\mpegg\Repos\epub_to_audiobook
.\venv\Scripts\Activate.ps1
python main.py "C:\media.tt.omp\VG\books2025\John Scalzi\Starter Villain\Starter Villain.epub" "C:\media.tt.omp\VG\books2025\John Scalzi\Starter Villain" --tts edge
```

Without activating the venv (call the interpreter directly):

```powershell
cd C:\Users\mpegg\Repos\epub_to_audiobook
.\venv\Scripts\python.exe main.py "C:\media.tt.omp\VG\books2025\John Scalzi\Starter Villain\Starter Villain.epub" "C:\media.tt.omp\VG\books2025\John Scalzi\Starter Villain" --tts edge
```

- Arg 1 = source `.epub` (quote it — paths have spaces).
- Arg 2 = output folder (required). Passing the **book's own folder** puts the
  MP3s next to the EPUB, which is the pattern used above. The WebUI instead
  defaults to the timestamped folder under `audiobook_output\`.
- CLI runs hit the same encoding trap — set `PYTHONUTF8=1` first in a fresh
  terminal (`set PYTHONUTF8=1` for cmd, `$env:PYTHONUTF8 = '1'` for PowerShell).

## WebUI (the current, preferred way)

> **Set `PYTHONUTF8=1` BEFORE launching.** On Windows the console here is code
> page **437**, and the converter logs chapter titles through a plain
> `logging.StreamHandler()`, so any non-ASCII character in the EPUB (curly quote,
> em dash, accented name) raises
> `UnicodeEncodeError: 'charmap' codec can't encode character ...` and kills the
> run. Python's UTF-8 mode fixes it. It has to be in the environment of the
> **parent** process: the WebUI calls `main()` in a `multiprocessing.Process`
> from the same interpreter, so setting it after launch does nothing.

```cmd
# cmd.exe
set PYTHONUTF8=1
python main_ui.py
```

```powershell
# PowerShell (same idea — 'set' does not work here)
$env:PYTHONUTF8 = '1'
python main_ui.py
```

```powershell
# from scratch, venv interpreter, both at once
cd C:\Users\mpegg\Repos\epub_to_audiobook
$env:PYTHONUTF8 = '1'
.\venv\Scripts\python.exe main_ui.py
# then browse to http://127.0.0.1:7860
```

Make it permanent (new terminals only): `setx PYTHONUTF8 1`.

If you already had the WebUI open when the error appeared: **close that window
(`Ctrl+C`), set `PYTHONUTF8=1`, start `main_ui.py` again** — restarting the
process is the only way for the child conversion process to inherit it.

Optional: `main_ui.py --host 127.0.0.1 --port 8080`. Stop with `Ctrl+C`.

Pick the **Edge** tab, set the output directory, hit Start, watch the live log
pane. No auth on the WebUI — localhost only, never expose it.

## Verified environment (2026-11-18)

- Python **3.13.15** venv (base `C:\Python\Python313`), `include-system-site-packages = false`
- `requirements.txt` pins: `edge-tts==7.3.1`, `EbookLib==0.19`, `pydub==0.25.1`,
  `mutagen==1.47.0`, `gradio==5.50.0`, `gradio_log==0.0.8`, `sentencex==0.6.1`,
  `openai==1.85.0`, `wyoming==1.6.0`, `docker==7.1.0`
- **ffmpeg 5.1.1-full_build** on `PATH` — required by `pydub`; without it the run
  fails with `FileNotFoundError: [Errno 2] ... 'ffmpeg'`
- Edge TTS needs **no** credentials. `--tts azure` needs `MS_TTS_KEY` +
  `MS_TTS_REGION`; `--tts openai` needs `OPENAI_API_KEY` (optionally
  `OPENAI_BASE_URL` for a local OpenAI-compatible endpoint, e.g. Kokoro).
- **Console code page is 437** on this workstation (`chcp`), so `PYTHONUTF8=1` is
  required for any book whose text/chapter titles contain non-ASCII characters —
  see the WebUI section and Gotchas.

## Output shape

- One MP3 **per EPUB chapter**, named `NNNN_<chapter_title>.mp3` — zero-padded
  index, spaces turned into underscores, and the title truncated (with an 8-char
  hash suffix) when it would exceed the filesystem name limit. The chapter title
  is written into the MP3 tags.
- WebUI/default runs go to `audiobook_output\<timestamp>\`; passing the book
  folder as arg 2 puts them straight into that book folder.
- `--output_text` additionally writes `NNNN_<chapter_title>.txt` next to each MP3
  with the parsed chapter text.
- Expect front-matter chunks as their own files (e.g.
  `0001_Begin_Reading_Table_of_Contents...`) — the EPUB spine becomes chapters,
  not the printed table of contents.

## Useful flags (edge-tts)

| Flag | Meaning |
|---|---|
| `--voice_name` | Edge neural voice; default for `en-US` is `en-US-GuyNeural` (e.g. `en-GB-LibbyNeural`, `en-US-AriaNeural`) |
| `--language` | Default `en-US`; also drives text chunking |
| `--voice_rate` / `--voice_volume` / `--voice_pitch` | Relative speed / volume / pitch, e.g. `--voice_rate=+10%` (negative values need `--flag=value`) |
| `--break_duration` | Silence between paragraphs in ms (default `1250`) |
| `--chapter_start` / `--chapter_end` | Convert a chapter range only (1-based; end `-1` = last) |
| `--preview` | Parse and list chapters + char counts, render nothing |
| `--output_text` | Also dump the parsed chapter text |
| `--no_prompt` | Skip the cost-confirmation prompt (use in scripts) |
| `--search_and_replace_file` | One `<search>==<replace>` regex per line, for pronunciation fixes |
| `--newline_mode` / `--title_mode` | Paragraph detection (`single`/`double`/`none`) and chapter-title parsing (`auto`/`tag_text`/`first_few`) |

## Reuse it later — batch a shelf

```powershell
$repo = 'C:\Users\mpegg\Repos\epub_to_audiobook'
$py   = Join-Path $repo 'venv\Scripts\python.exe'
$env:PYTHONUTF8 = '1'   # non-ASCII chapter titles otherwise crash the logger
Push-Location $repo
Get-ChildItem 'C:\media.tt.omp\VG\books2025' -Filter *.epub -Recurse | ForEach-Object {
    $out = Join-Path $_.DirectoryName $_.BaseName
    Write-Host "==> $($_.FullName)"
    & $py main.py $_.FullName $out --tts edge --no_prompt
}
Pop-Location
```

Dry-run first with `--preview` to see chapter splitting and character counts.

## Gotchas

- **`UnicodeEncodeError: 'charmap' codec can't encode character …`** = the run
  started without UTF-8 mode. This machine's console is code page 437 and the
  logger writes chapter titles straight to a `StreamHandler`. Fix: quit the
  WebUI/CLI, `set PYTHONUTF8=1` (cmd) or `$env:PYTHONUTF8 = '1'` (PowerShell),
  relaunch. It must be set in the parent shell — the WebUI's conversion runs in
  a child `multiprocessing.Process` that inherits the environment, so changing it
  in a running session has no effect.
- **Don't reuse that venv for other projects** and don't install TermiteTowers
  deps into it — `venv/` is gitignored inside that clone.
- `audiobook_output/` and `logs/` are also gitignored there, so generated audio
  is never committed; move finished books to the media library yourself.
- EPUB chapter detection is heuristic. If chapter titles come out wrong, try
  `--title_mode tag_text` (or `first_few`) before blaming the TTS.
- Edge voices need internet; a flaky connection surfaces as per-chapter failures
  and a non-zero failed-chapter count in the log.
- Updating: `git -C C:\Users\mpegg\Repos\epub_to_audiobook pull`, then
  `.\venv\Scripts\python.exe -m pip install -r requirements.txt`. Re-check the
  Gradio pin — the README notes a `pydantic-core` / PyO3 build break on newer
  Python with the old pin.
- Upstream also ships `Dockerfile` / `docker-compose.webui.yml` if this ever
  moves onto dev1 — no decision has been made to host it.

## Related

- `wiki/runbook-piper.md`, `wiki/runbook-tortoise.md`, `wiki/runbook-whisper.md` —
  the local TTS/STT services (separate stack; this tool only needs ffmpeg).
