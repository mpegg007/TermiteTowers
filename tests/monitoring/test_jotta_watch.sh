#!/usr/bin/env bash
# TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  %
#  %ccm_git_repo: TermiteTowers %
#  %ccm_git_branch: dev1 %
#  %ccm_git_object_id: tests/monitoring/test_jotta_watch.sh@223 %
#  %ccm_git_author: mpegg %
#  %ccm_git_author_email: mpegg@hotmail.com %
#  %ccm_git_blob_sha: 21a9031e7bfd3fa78b26d9c9b3c64a030b470c52 %
#  %ccm_git_commit_id: 108e2380f35dbab2c1b12d57622577aef50446b4 %
#  %ccm_git_commit_count: 223 %
#  %ccm_git_commit_date: 2026-11-14 10:58:30 -0500 %
#  %ccm_git_commit_author: mpegg %
#  %ccm_git_commit_email: mpegg@hotmail.com %
#  %ccm_git_commit_message: kuma monitor for jotta %
#  %ccm_git_modify_date: 2026-11-14 10:58:31 %
#  %ccm_git_file_last_modified: 2026-11-14 10:30:44 %
#  %ccm_git_file_name: test_jotta_watch.sh %
#  %ccm_git_path: tests/monitoring/test_jotta_watch.sh %
#  %ccm_git_language_mode: shellscript %
#  %ccm_git_file_type: text/x-shellscript %
#  %ccm_git_file_encoding: us-ascii %
#  %ccm_git_file_eol: LF %
#  %ccm_git_exec: yes %
#  %ccm_git_size: 13560 %
#  TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  %  
# Contract tests for scripts/check-jotta-uploads.py.
#
# WHAT IS BEING TESTED
#   The verdict rules, because a backup monitor that is wrong in either direction
#   is worse than none:
#     - nothing pending is UP;
#     - the FIRST sighting of a backlog is UP, not instantly red, or every nightly
#       dump would raise an alarm before it has had a chance to upload;
#     - a shrinking backlog is UP however large it is, which is what stops the
#       20 GiB immich first cut from sitting red for hours;
#     - a single huge file whose queued size never moves but whose live
#       Remaining.Bytes shrinks is UP, the case a backlog-only check misreads;
#     - a backlog that stops shrinking past STALL_MINUTES is DOWN;
#     - jottad not running is DOWN (nothing can ever upload);
#     - a root that vanished from the backup set while its files are still on
#       disk is DOWN, the silent-unwatched case;
#     - a changed JSON shape exits 3 with a DOWN verdict rather than reporting a
#       false OK from an unreadable signal;
#     - zero roots is DOWN, because "nothing pending" from nothing is a lie.
#
# WHY NO JOTTA ACCOUNT AND NO JOTTAD
#   STATUS_JSON / UPLOADS_JSON / JOTTAD_ACTIVE replace the three live probes, so
#   every case is deterministic and CI-safe. The live path is proved separately
#   by the runbook procedure.
#
# Usage: bash tests/monitoring/test_jotta_watch.sh
# Exit:  0 all checks pass, 1 at least one failure
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="${REPO_ROOT}/scripts/check-jotta-uploads.py"
SERVICE="${REPO_ROOT}/infra/systemd/user/tt-jotta-watch.service"
TIMER="${REPO_ROOT}/infra/systemd/user/tt-jotta-watch.timer"

pass=0
fail=0

ok()  { pass=$((pass + 1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$1"; }

if ! command -v python3 >/dev/null 2>&1; then
    printf 'python3 is required to run these tests\n' >&2
    exit 1
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/tt-jotta-watch-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

FAKE_OK="${WORK}/root_ok"
FAKE_LOST="${WORK}/root_lost"
FAKE_GONE="${WORK}/root_gone"
mkdir -p "$FAKE_OK" "$FAKE_LOST"

# fixture <outfile> <python-expr-contributing-the-Backups-list>
# Builds a jotta-cli status --json document. Count is what reached the server,
# Uploading is the backlog; both are {} when zero, exactly as jotta-cli emits.
fixture() {
    python3 - "$1" "$2" "$FAKE_OK" "$FAKE_LOST" "$FAKE_GONE" <<'PY'
import json, sys
out, kind, ok_dir, lost_dir, gone_dir = sys.argv[1:6]

def root(path, name, files=1, size=10, up_files=0, up_bytes=0, errors=None):
    return {
        "Name": name,
        "Path": path,
        "Count": {"Files": files, "Bytes": size},
        "Uploading": ({"Files": up_files, "Bytes": up_bytes} if up_bytes else {}),
        "Errors": errors or {},
        "ErrorFilesCount": {},
        "DeviceID": "test-device",
        "History": [],
        "LastUpdateMS": 1794666689851,
        "LastScanStartedMS": 1794666689851,
        "NextBackupMS": 1794670289851,
    }

GIB = 1024 ** 3

doc = {"User": {}, "Sync": {}, "State": {}}
if kind == "ok":
    doc["Backups"] = [root(ok_dir, "ok")]
elif kind == "pending":
    doc["Backups"] = [root(ok_dir, "ok"), root(lost_dir, "pics", up_files=5, up_bytes=GIB)]
elif kind == "pending_half":
    doc["Backups"] = [root(ok_dir, "ok"), root(lost_dir, "pics", up_files=5, up_bytes=GIB // 2)]
elif kind == "pending_big":
    doc["Backups"] = [root(lost_dir, "pics", up_files=1, up_bytes=5 * GIB)]
elif kind == "errors":
    doc["Backups"] = [root(ok_dir, "ok", errors={"Files": [{"Path": "x", "Error": "permission denied"}]})]
elif kind == "drop_ok":
    doc["Backups"] = [root(ok_dir, "ok"), root(lost_dir, "lost", files=3, size=30)]
elif kind == "drop_gone":
    doc["Backups"] = [root(ok_dir, "ok"), root(gone_dir, "gone", files=3, size=30)]
elif kind == "drift":
    doc["Backups"] = [{"Name": "ok", "Path": ok_dir, "Count": {"Files": 1, "Bytes": 10}}]
elif kind == "empty":
    doc["Backups"] = []
elif kind == "no_backups_key":
    doc.pop("State", None)
else:
    raise SystemExit(f"unknown fixture kind {kind}")

with open(out, "w", encoding="utf-8") as fh:
    json.dump(doc, fh)
PY
}

# uploads_fixture <outfile> <remaining-bytes>   (0 = no transfer in flight)
uploads_fixture() {
    python3 - "$1" "$2" <<'PY'
import json, sys
out, remaining = sys.argv[1], int(sys.argv[2])
entries = []
if remaining > 0:
    entries.append({"Id": "abc", "Remote": "/archive/x", "Total": {"Files": 1, "Bytes": remaining},
                    "Remaining": {"Files": 1, "Bytes": remaining}})
else:
    entries.append({"Id": "abc", "Remote": "/archive/x", "Total": {"Files": 1, "Bytes": 10},
                    "Remaining": {}, "CompletedTimeMs": 1793137131493})
with open(out, "w", encoding="utf-8") as fh:
    json.dump(entries, fh)
PY
}

# seed_state <statedir> <path> <work> <stall_seconds_ago>
seed_state() {
    mkdir -p "$1"
    python3 - "$1" "$2" "$3" "$4" <<'PY'
import json, os, sys, time
state_dir, path, work, stall_ago = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
now = int(time.time())
state = {"version": 1, "checked_at": now, "roots": {
    path: {"name": os.path.basename(path), "work": work,
           "stall_since": now - stall_ago,
           "last_progress_ts": now - stall_ago}}}
with open(os.path.join(state_dir, "state.json"), "w", encoding="utf-8") as fh:
    json.dump(state, fh)
PY
}

LAST_OUT="${WORK}/last.out"
LAST_RC="${WORK}/last.rc"

# run_check <statedir> <status-fixture|-> <uploads-fixture|-> [extra env...]
# Echoes the script's combined output. The exit code goes through a file, not a
# variable: the caller captures stdout with $(...), so this runs in a subshell
# and any variable it set would be discarded.
run_check() {
    local statedir="$1" status="$2" uploads="$3"
    shift 3
    local -a env_args=(
        "DRY_RUN=1"
        "STATE_DIR=${statedir}"
        "JOTTAD_ACTIVE=active"
        "JOTTA_CLI=/bin/false"
    )
    [ "$status" != "-" ] && env_args+=("STATUS_JSON=${status}")
    [ "$uploads" != "-" ] && env_args+=("UPLOADS_JSON=${uploads}")
    env "${env_args[@]}" "$@" python3 "$SCRIPT" > "$LAST_OUT" 2>&1
    printf '%s' "$?" > "$LAST_RC"
    cat "$LAST_OUT"
}

expect_verdict() {  # <label> <want-status> <want-exit> <want-substring> <captured-output>
    local label="$1" want_status="$2" want_exit="$3" want_text="$4" out="$5"
    local rc
    rc="$(cat "$LAST_RC" 2>/dev/null || echo 99)"
    if [ "$rc" -ne "$want_exit" ]; then
        bad "${label}: exit ${rc}, expected ${want_exit} (output: $(printf '%s' "$out" | tr '\n' ' ' | cut -c1-160))"
        return
    fi
    if ! printf '%s' "$out" | grep -q "status=${want_status}"; then
        bad "${label}: expected status=${want_status} (output: $(printf '%s' "$out" | tr '\n' ' ' | cut -c1-160))"
        return
    fi
    if ! printf '%s' "$out" | grep -qi -- "$want_text"; then
        bad "${label}: output does not mention '${want_text}' (output: $(printf '%s' "$out" | tr '\n' ' ' | cut -c1-160))"
        return
    fi
    ok "$label"
}

printf 'check-jotta-uploads: verdict rules\n'

# --- nothing pending ---------------------------------------------------------
fixture "${WORK}/ok.json" ok
uploads_fixture "${WORK}/no-uploads.json" 0
out="$(run_check "${WORK}/s1" "${WORK}/ok.json" "${WORK}/no-uploads.json")"
expect_verdict "nothing pending is UP" up 0 "nothing pending" "$out"

# --- first sighting of a backlog is a grace period, not an alarm -------------
fixture "${WORK}/pending.json" pending
out="$(run_check "${WORK}/s2" "${WORK}/pending.json" "${WORK}/no-uploads.json")"
expect_verdict "first pending sample is UP (no stall clock yet)" up 0 "pending" "$out"

# --- a shrinking backlog is UP -------------------------------------------------
fixture "${WORK}/pending_half.json" pending_half
fixture "${WORK}/pending_big.json" pending_big
seed_state "${WORK}/s3" "$FAKE_LOST" $((1024 ** 3)) 3600
out="$(run_check "${WORK}/s3" "${WORK}/pending_half.json" "${WORK}/no-uploads.json")"
expect_verdict "shrinking backlog is UP despite a long wait" up 0 "uploading 512.0MiB" "$out"

# --- a frozen backlog older than the threshold is DOWN -------------------------
seed_state "${WORK}/s4" "$FAKE_LOST" $((1024 ** 3)) 3600
out="$(run_check "${WORK}/s4" "${WORK}/pending.json" "${WORK}/no-uploads.json")"
expect_verdict "frozen backlog past STALL_MINUTES is DOWN" down 1 "STALLED" "$out"

# --- ...but only past the threshold --------------------------------------------
seed_state "${WORK}/s5" "$FAKE_LOST" $((1024 ** 3)) 60
out="$(run_check "${WORK}/s5" "${WORK}/pending.json" "${WORK}/no-uploads.json")"
expect_verdict "frozen backlog inside STALL_MINUTES stays UP" up 0 "pending 1m" "$out"

# --- a huge single file that is genuinely moving is UP -------------------------
# Queued set never changes size; only Remaining.Bytes moves. A backlog-only
# check would call this stalled and cry wolf on every large upload.
seed_state "${WORK}/s6" "$FAKE_LOST" $((10 * 1024 ** 3)) 3600
uploads_fixture "${WORK}/uploads-moving.json" $((4 * 1024 ** 3))
out="$(run_check "${WORK}/s6" "${WORK}/pending_big.json" "${WORK}/uploads-moving.json" STALL_MINUTES=30)"
expect_verdict "large file still moving is UP" up 0 "uploading 9.0GiB" "$out"

# --- jottad not running --------------------------------------------------------
out="$(run_check "${WORK}/s7" "${WORK}/ok.json" "${WORK}/no-uploads.json" JOTTAD_ACTIVE=inactive)"
expect_verdict "jottad not running is DOWN" down 1 "jottad is not running" "$out"

# --- upload errors -------------------------------------------------------------
fixture "${WORK}/errors.json" errors
out="$(run_check "${WORK}/s8" "${WORK}/errors.json" "${WORK}/no-uploads.json")"
expect_verdict "per-root upload errors are DOWN" down 1 "upload errors" "$out"

# --- shape drift must never read as healthy ------------------------------------
fixture "${WORK}/drift.json" drift
out="$(run_check "${WORK}/s9" "${WORK}/drift.json" "${WORK}/no-uploads.json")"
expect_verdict "missing 'Uploading' key exits 3 and is DOWN" down 3 "cannot read Jotta state" "$out"

fixture "${WORK}/nokey.json" no_backups_key
out="$(run_check "${WORK}/s10" "${WORK}/nokey.json" "${WORK}/no-uploads.json")"
expect_verdict "missing 'Backups' key exits 3 and is DOWN" down 3 "cannot read Jotta state" "$out"

# --- zero roots is not "nothing pending" ---------------------------------------
fixture "${WORK}/empty.json" empty
out="$(run_check "${WORK}/s11" "${WORK}/empty.json" "${WORK}/no-uploads.json")"
expect_verdict "zero backup roots is DOWN" down 3 "zero backup roots" "$out"

# --- a root that left the backup set while its files remain --------------------
fixture "${WORK}/drop.json" drop_ok
out="$(run_check "${WORK}/s12" "${WORK}/drop.json" "${WORK}/no-uploads.json")"
expect_verdict "first sighting records the root" up 0 "nothing pending" "$out"
out="$(run_check "${WORK}/s12" "${WORK}/ok.json" "${WORK}/no-uploads.json")"
expect_verdict "root dropped while still on disk is DOWN" down 1 "dropped out of the backup set" "$out"

# --- a root that is properly retired is not an alarm ---------------------------
fixture "${WORK}/gap.json" drop_gone
out="$(run_check "${WORK}/s13" "${WORK}/gap.json" "${WORK}/no-uploads.json")"
expect_verdict "retired root is recorded once" up 0 "nothing pending" "$out"
out="$(run_check "${WORK}/s13" "${WORK}/ok.json" "${WORK}/no-uploads.json")"
expect_verdict "root gone from disk is pruned silently" up 0 "nothing pending" "$out"

# --- a corrupt state file must not wedge the monitor ---------------------------
mkdir -p "${WORK}/s14"
printf 'not json at all' > "${WORK}/s14/state.json"
out="$(run_check "${WORK}/s14" "${WORK}/ok.json" "${WORK}/no-uploads.json")"
expect_verdict "corrupt state file recovers to a clean verdict" up 0 "nothing pending" "$out"

# --- missing token is a configuration error, not a silent green ----------------
out="$(run_check "${WORK}/s15" "${WORK}/ok.json" "${WORK}/no-uploads.json" \
        DRY_RUN=0 KUMA_PUSH_ENV="${WORK}/absent.env")"
rc="$(cat "$LAST_RC" 2>/dev/null || echo 99)"
if [ "$rc" -eq 2 ] && printf '%s' "$out" | grep -q "no push token"; then
    ok "missing push token exits 2"
else
    bad "missing push token exits 2 (exit ${rc}, output: $(printf '%s' "$out" | tr '\n' ' ' | cut -c1-160))"
fi

# --- units ship and point at the script ----------------------------------------
for unit in "$SERVICE" "$TIMER"; do
    if [ -f "$unit" ]; then
        ok "unit present: $(basename "$unit")"
    else
        bad "unit missing: $(basename "$unit")"
    fi
done
if grep -q 'scripts/check-jotta-uploads.py' "$SERVICE" 2>/dev/null; then
    ok "service ExecStart names the monitor"
else
    bad "service ExecStart does not name the monitor"
fi
if grep -qE '^User=' "$SERVICE" 2>/dev/null; then
    bad "service is a USER unit and must not set User="
else
    ok "user unit does not set User="
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
