#!/usr/bin/env python3
# TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  %
#  %ccm_git_repo: TermiteTowers %
#  %ccm_git_branch: dev1 %
#  %ccm_git_object_id: scripts/check-jotta-uploads.py@223 %
#  %ccm_git_author: mpegg %
#  %ccm_git_author_email: mpegg@hotmail.com %
#  %ccm_git_blob_sha: 44e3e671dec2271bb30ffb314547d5428f389565 %
#  %ccm_git_commit_id: 108e2380f35dbab2c1b12d57622577aef50446b4 %
#  %ccm_git_commit_count: 223 %
#  %ccm_git_commit_date: 2026-11-14 10:58:30 -0500 %
#  %ccm_git_commit_author: mpegg %
#  %ccm_git_commit_email: mpegg@hotmail.com %
#  %ccm_git_commit_message: kuma monitor for jotta %
#  %ccm_git_modify_date: 2026-11-14 10:58:31 %
#  %ccm_git_file_last_modified: 2026-11-14 10:52:42 %
#  %ccm_git_file_name: check-jotta-uploads.py %
#  %ccm_git_path: scripts/check-jotta-uploads.py %
#  %ccm_git_language_mode: python %
#  %ccm_git_file_type: text/x-script.python %
#  %ccm_git_file_encoding: utf-8 %
#  %ccm_git_file_eol: LF %
#  %ccm_git_exec: yes %
#  %ccm_git_size: 18648 %
#  TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  %  
"""check-jotta-uploads.py — is anything actually reaching Jottacloud?

WHY THIS EXISTS
    Every other backup signal proves a *file was written*, not that it *left the
    host*. `BackupStale` in infra/docker/prometheus/rules/backup.yml reads file
    mtimes in the backup tree, so a job writing happily into a directory that
    jottad cannot read alerts nothing at all. That is not hypothetical: the
    documented failure is a backup file that sits in `have not been backed up`
    forever with no error in ~/.jottad/jottabackup.log, because the transfer is
    never *started* (see infra/backups/README.md, "Failure mode to recognise").

    This script asks the process that owns the state instead of inferring it.

WHAT IT READS (and why not the obvious things)
    `jotta-cli status` prints a decorative "Up to date - <date>" line, and the date
    is NOT a heartbeat: infra/backups/README.md shows it as healthy at 2026-10-04
    in a 2026-11-08 document. So the timestamp cannot measure staleness.

    `jotta-cli status --json` gives per-root `Count` and `Uploading`. Measured on
    this host 2026-11-14: `Count` for all seven roots equals the per-root totals of
    `jotta-cli dump` (4168 / 21678543604 for pics, and so on), and `dump` contains
    only files that reached the server. So:

        Count      = files already backed up to Jottacloud
        Uploading  = {Files, Bytes} still owed to Jottacloud  (empty {} = nothing)

    `Uploading` is the backlog this monitor watches. `jotta-cli list uploads --json`
    adds the live counter (`Remaining.Bytes`) for transfers in flight, which is what
    keeps a single very large upload from looking frozen when `Uploading` only
    counts the queued set.

VERDICT
    DOWN when any of these hold:
      * jottad is not running                      (nothing can ever upload)
      * `jotta-cli status --json` fails or its shape changed
      * any root reports upload errors
      * a root's backlog stopped shrinking for STALL_MINUTES while still non-zero
      * a root that is still on disk dropped out of the backup set
    UP otherwise. Slow-but-progressing uploads stay UP by design: the 20 GiB
    `/gallery/immich/pics` first cut must not sit red for hours, or the monitor
    stops being read.

USAGE
    scripts/check-jotta-uploads.py                 # check, push verdict to Kuma
    DRY_RUN=1 scripts/check-jotta-uploads.py       # print verdict, push nothing
    STATUS_JSON=f.json UPLOADS_JSON=u.json DRY_RUN=1 ...   # offline (tests)

    Runs as a user unit because jotta-cli needs the invoking user's jottad
    socket. See infra/systemd/user/tt-jotta-watch.{service,timer}.

EXIT
    0  verdict UP, pushed
    1  verdict DOWN, pushed
    2  the verdict could not be pushed (Kuma unreachable or token missing)
    3  the signal was unavailable or the shape changed (verdict pushed if possible,
       always DOWN — an unreadable monitor must never look healthy)
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

JOTTA_CLI = os.environ.get("JOTTA_CLI", "jotta-cli")
JOTTAD_UNIT = os.environ.get("JOTTAD_UNIT", "jottad")
STALL_MINUTES = int(os.environ.get("STALL_MINUTES", "30"))
STATE_DIR = Path(
    os.environ.get("STATE_DIR")
    or Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local" / "state"))
    / "tt-jotta"
)
STATE_FILE = STATE_DIR / "state.json"

KUMA_PUSH_BASE = os.environ.get(
    "KUMA_PUSH_BASE", "http://127.0.0.1:3700/api/push"
).rstrip("/")
# Per-tier secrets root. The flat /etc/tt-secrets/env/ is empty and nothing reads
# it any more (plans/per-tier-secrets.md §4). Overridable for tests.
KUMA_PUSH_ENV = os.environ.get(
    "KUMA_PUSH_ENV", "/etc/tt-secrets/dev1/env/kuma-push.env"
)
TOKEN_KEY = "KUMA_JOTTA_PUSH_TOKEN"

# Test hooks: when set, the live commands are not run.
STATUS_JSON = os.environ.get("STATUS_JSON")
UPLOADS_JSON = os.environ.get("UPLOADS_JSON")
JOTTAD_ACTIVE = os.environ.get("JOTTAD_ACTIVE")
DRY_RUN = os.environ.get("DRY_RUN") in ("1", "true", "yes")

CLI_TIMEOUT = 30


def log(msg: str) -> None:
    print(f"check-jotta-uploads: {msg}", file=sys.stderr)


def human_bytes(n: float) -> str:
    for unit in ("B", "KiB", "MiB", "GiB", "TiB"):
        if abs(n) < 1024 or unit == "TiB":
            return f"{n:.0f}{unit}" if unit == "B" else f"{n:.1f}{unit}"
        n /= 1024
    return f"{n:.1f}TiB"


class SignalError(Exception):
    """The data source could not be read, or no longer has the documented shape."""


def run_json(argv: list[str]) -> object:
    try:
        proc = subprocess.run(
            argv, capture_output=True, text=True, timeout=CLI_TIMEOUT
        )
    except FileNotFoundError as exc:
        raise SignalError(f"{argv[0]} not found on PATH") from exc
    except subprocess.TimeoutExpired as exc:
        raise SignalError(f"{' '.join(argv)} timed out after {CLI_TIMEOUT}s") from exc
    if proc.returncode != 0:
        detail = (proc.stderr or proc.stdout or "").strip().splitlines()
        detail = detail[-1] if detail else f"exit {proc.returncode}"
        raise SignalError(f"{' '.join(argv)} failed: {detail}")
    try:
        return json.loads(proc.stdout)
    except json.JSONDecodeError as exc:
        raise SignalError(f"{' '.join(argv)} did not return JSON: {exc}") from exc


def load_json_file(path: str, label: str) -> object:
    try:
        with open(path, encoding="utf-8") as handle:
            return json.load(handle)
    except OSError as exc:
        raise SignalError(f"{label} fixture unreadable: {exc}") from exc
    except json.JSONDecodeError as exc:
        raise SignalError(f"{label} fixture is not JSON: {exc}") from exc


def _non_empty(value: object) -> bool:
    """jotta-cli serialises an absent counter as {} rather than 0."""
    if value is None:
        return False
    if isinstance(value, dict):
        return any(_non_empty(v) for v in value.values())
    if isinstance(value, (list, tuple, set)):
        return len(value) > 0
    return bool(value)


def _counter(obj: dict, key: str) -> int:
    value = obj.get(key) or 0
    return int(value) if isinstance(value, (int, float)) else 0


def read_status() -> list[dict]:
    """Per-root backlog, from `jotta-cli status --json`."""
    if STATUS_JSON:
        data = load_json_file(STATUS_JSON, "STATUS_JSON")
    else:
        data = run_json([JOTTA_CLI, "status", "--json"])

    if not isinstance(data, dict) or "Backups" not in data:
        raise SignalError("status JSON has no 'Backups' key")

    backups = data["Backups"]
    if not isinstance(backups, list):
        raise SignalError("status JSON 'Backups' is not a list")
    if not backups:
        # Zero roots would otherwise read as "nothing pending" = healthy.
        raise SignalError("status JSON reports zero backup roots")

    roots = []
    for entry in backups:
        if not isinstance(entry, dict):
            raise SignalError("status JSON backup entry is not an object")
        for key in ("Name", "Path", "Count", "Uploading"):
            if key not in entry:
                raise SignalError(f"status JSON backup entry has no '{key}'")
        if not isinstance(entry["Uploading"], dict):
            raise SignalError("status JSON 'Uploading' is not an object")
        if not isinstance(entry["Count"], dict):
            raise SignalError("status JSON 'Count' is not an object")

        uploading = entry["Uploading"]
        roots.append(
            {
                "name": str(entry["Name"]),
                "path": str(entry["Path"]),
                "pending_files": _counter(uploading, "Files"),
                "pending_bytes": _counter(uploading, "Bytes"),
                "backed_up_files": _counter(entry["Count"], "Files"),
                "backed_up_bytes": _counter(entry["Count"], "Bytes"),
                "has_errors": _non_empty(entry.get("Errors"))
                or _non_empty(entry.get("ErrorFilesCount")),
            }
        )
    return roots


def read_live_remaining() -> int | None:
    """Bytes still to send for transfers already in flight, or None.

    `Uploading` counts what is queued. A single multi-gigabyte file can sit in
    that set at a constant size while it uploads, so the per-file remaining
    counter is the only thing that proves real movement. Failure here is not
    fatal: the backlog still works, just with less resolution.
    """
    try:
        if UPLOADS_JSON:
            data = load_json_file(UPLOADS_JSON, "UPLOADS_JSON")
        else:
            data = run_json([JOTTA_CLI, "list", "uploads", "--json"])
    except SignalError as exc:
        log(f"warning: live transfer counter unavailable ({exc})")
        return None

    if not isinstance(data, list):
        log("warning: 'list uploads --json' is not a list; ignoring live counter")
        return None

    total = 0
    found = False
    for entry in data:
        if not isinstance(entry, dict):
            continue
        remaining = entry.get("Remaining")
        if not isinstance(remaining, dict) or not remaining:
            continue  # completed transfers carry Remaining: {}
        found = True
        total += _counter(remaining, "Bytes")
    return total if found else None


def jottad_active() -> bool:
    if JOTTAD_ACTIVE is not None:
        return JOTTAD_ACTIVE.strip() == "active"
    try:
        proc = subprocess.run(
            ["systemctl", "--user", "is-active", JOTTAD_UNIT],
            capture_output=True,
            text=True,
            timeout=15,
        )
    except (FileNotFoundError, subprocess.TimeoutExpired) as exc:
        log(f"warning: cannot query {JOTTAD_UNIT}: {exc}")
        return True  # never fail on the liveness probe alone
    return proc.stdout.strip() == "active"


def read_state() -> dict:
    try:
        with open(STATE_FILE, encoding="utf-8") as handle:
            data = json.load(handle)
    except FileNotFoundError:
        return {"version": 1, "roots": {}}
    except (OSError, json.JSONDecodeError) as exc:
        # A corrupt state file must not wedge the monitor.
        log(f"warning: state file unreadable ({exc}); starting fresh")
        return {"version": 1, "roots": {}}
    if not isinstance(data, dict) or not isinstance(data.get("roots"), dict):
        log("warning: state file shape unexpected; starting fresh")
        return {"version": 1, "roots": {}}
    data.setdefault("version", 1)
    return data


def write_state(state: dict) -> None:
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=STATE_DIR, prefix=".state.", suffix=".json")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(state, handle, indent=1, sort_keys=True)
            handle.write("\n")
        os.replace(tmp, STATE_FILE)
    except Exception:
        Path(tmp).unlink(missing_ok=True)
        raise


def load_push_target() -> str | None:
    """Return the complete push URL for the configured token.

    The secrets value may be either a bare push token or a full push URL. Both are
    accepted because the Kuma UI hands you the URL, so pasting it into a KEY=VALUE
    file is an easy mistake to make - and a URL stored under a key named
    `..._PUSH_TOKEN` reads as a bug waiting to happen.

    A bare token is still the preferred form: the URL is not secret, it is the same
    for every monitor, and duplicating it into three secrets means changing the host
    or port becomes a three-file edit.
    """
    raw = os.environ.get(TOKEN_KEY) or os.environ.get("KUMA_PUSH_TOKEN")
    if not raw:
        # A tiny KEY=VALUE file, not shell: nothing here is eval'd.
        try:
            with open(KUMA_PUSH_ENV, encoding="utf-8") as handle:
                for line in handle:
                    line = line.strip()
                    if not line or line.startswith("#") or "=" not in line:
                        continue
                    key, _, value = line.partition("=")
                    if key.strip() == TOKEN_KEY:
                        raw = value
                        break
        except FileNotFoundError:
            return None
        except OSError as exc:
            log(f"warning: cannot read {KUMA_PUSH_ENV}: {exc}")
            return None

    raw = (raw or "").strip().strip("'\"")
    if not raw:
        return None

    # Only the token is meaningful. Kuma's UI and docs hand you a complete example
    # URL, often with `?status=up&msg=OK&ping=` already attached; appending our own
    # query to that would produce `...?status=up&msg=OK&ping=?status=down`, which
    # Kuma ignores. So: drop any query/fragment, then take the last path segment.
    raw = raw.split("?", 1)[0].split("#", 1)[0].rstrip("/")
    if not raw:
        return None
    if raw.startswith(("http://", "https://")):
        base, _, token = raw.rpartition("/")
        return f"{base}/{token}" if token and base else None
    return f"{KUMA_PUSH_BASE}/{raw}"


def push(url: str, ok: bool, msg: str) -> None:
    query = urllib.parse.urlencode(
        {"status": "up" if ok else "down", "msg": msg[:900]}
    )
    try:
        with urllib.request.urlopen(f"{url}?{query}", timeout=15) as response:
            response.read()
    except (urllib.error.URLError, OSError) as exc:
        # Never print the URL: it carries the token.
        raise SignalError(f"push to Kuma failed: {exc}") from exc


def evaluate(roots: list[dict], live_remaining: int | None, state: dict) -> tuple[bool, str]:
    """Return (ok, message) and update `state` in place."""
    now = int(time.time())
    prev_roots = state["roots"]
    next_roots: dict[str, dict] = {}

    problems: list[str] = []
    notes: list[str] = []

    for root in roots:
        path = root["path"]
        prev = prev_roots.get(path) or {}
        work = root["pending_bytes"] + (live_remaining or 0)
        prev_work = prev.get("work")

        if work <= 0:
            # Idle: nothing owed, so no stall clock.
            next_roots[path] = {
                "name": root["name"],
                "work": 0,
                "stall_since": None,
                "last_progress_ts": now,
            }
            if root["has_errors"]:
                problems.append(f"{root['name']} reports upload errors")
            continue

        # First sighting is a grace sample, not evidence of progress: there is no
        # earlier number to compare against, so it must not start a stall clock.
        first_sighting = prev_work is None
        progressed = first_sighting or work < prev_work
        stall_since = now if progressed else int(prev.get("stall_since") or now)
        stalled_for = now - stall_since

        next_roots[path] = {
            "name": root["name"],
            "work": work,
            "stall_since": None if progressed else stall_since,
            "last_progress_ts": now if progressed else int(
                prev.get("last_progress_ts") or now
            ),
        }

        if root["has_errors"]:
            problems.append(f"{root['name']} reports upload errors")
        if first_sighting:
            notes.append(f"{root['name']} {human_bytes(work)} pending (first sample)")
            continue
        if progressed:
            notes.append(f"{root['name']} uploading {human_bytes(work)}")
            continue

        if stalled_for >= STALL_MINUTES * 60:
            minutes = stalled_for // 60
            problems.append(
                f"{root['name']} STALLED {minutes}m at {human_bytes(work)} pending"
            )
        else:
            notes.append(
                f"{root['name']} {human_bytes(work)} pending {stalled_for // 60}m"
            )

    # A root that is still on disk but vanished from the backup set is the
    # silent-unwatched case: the data exists and nothing will ever upload it.
    for path, prev in prev_roots.items():
        if path in next_roots:
            continue
        if os.path.isdir(path):
            problems.append(f"{prev.get('name') or path} dropped out of the backup set")
            next_roots[path] = prev

    state["roots"] = next_roots
    state["checked_at"] = now

    if problems:
        return False, "; ".join(problems)
    if notes:
        return True, "OK - " + "; ".join(notes)
    total_files = sum(r["backed_up_files"] for r in roots)
    return True, f"OK - {len(roots)} roots, {total_files} files, nothing pending"


def main() -> int:
    state = read_state()
    ok = False
    msg = ""

    try:
        roots = read_status()
        live_remaining = read_live_remaining()
        if not jottad_active():
            ok = False
            msg = f"jottad is not running (systemctl --user is-active {JOTTAD_UNIT})"
            # Still record observed backlog so recovery is not a full reset.
            evaluate(roots, live_remaining, state)
        else:
            ok, msg = evaluate(roots, live_remaining, state)
    except SignalError as exc:
        log(f"signal error: {exc}")
        ok = False
        msg = f"monitor cannot read Jotta state: {exc}"
        _push_and_exit(ok, msg)
        return 3

    try:
        write_state(state)
    except OSError as exc:
        # Losing the state file costs resolution, not correctness.
        log(f"warning: cannot write state ({exc}); staleness will restart from now")

    return _push_and_exit(ok, msg)


def _push_and_exit(ok: bool, msg: str) -> int:
    if DRY_RUN:
        print(f"VERDICT status={'up' if ok else 'down'} msg={msg}")
        return 0 if ok else 1

    target = load_push_target()
    if not target:
        log(
            f"error: no push token (set {TOKEN_KEY} in {KUMA_PUSH_ENV} or the environment)"
        )
        print(f"VERDICT status={'up' if ok else 'down'} msg={msg}")
        return 2
    try:
        push(target, ok, msg)
    except SignalError as exc:
        log(f"error: {exc}")
        return 2

    log(f"{'up' if ok else 'down'}: {msg}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
