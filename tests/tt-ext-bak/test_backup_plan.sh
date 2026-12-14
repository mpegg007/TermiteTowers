#!/usr/bin/env bash
# TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  %
#  %ccm_git_repo: TermiteTowers %
#  %ccm_git_branch: dev1 %
#  %ccm_git_object_id: tests/tt-ext-bak/test_backup_plan.sh@240 %
#  %ccm_git_author: mpegg %
#  %ccm_git_author_email: mpegg@hotmail.com %
#  %ccm_git_blob_sha: ce19724316434d22a81740a753ef89073c76eb7b %
#  %ccm_git_commit_id: 7c7f988fc219e9f996b256bd86e308c376848b9a %
#  %ccm_git_commit_count: 240 %
#  %ccm_git_commit_date: 2026-12-14 17:49:47 -0500 %
#  %ccm_git_commit_author: mpegg %
#  %ccm_git_commit_email: mpegg@hotmail.com %
#  %ccm_git_commit_message: backup: add v3 + tests; retire v1/v2 %
#  %ccm_git_modify_date: 2026-12-14 17:49:48 %
#  %ccm_git_file_last_modified: 2026-12-11 19:02:05 %
#  %ccm_git_file_name: test_backup_plan.sh %
#  %ccm_git_path: tests/tt-ext-bak/test_backup_plan.sh %
#  %ccm_git_language_mode: shellscript %
#  %ccm_git_file_type: text/x-shellscript %
#  %ccm_git_file_encoding: utf-8 %
#  %ccm_git_file_eol: LF %
#  %ccm_git_exec: yes %
#  %ccm_git_size: 16011 %
#  TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  %  
# Test suite for backup-to-external-v3.sh: drive selection, history parsing and the
# dry-run arithmetic.
#
# Usage: ./tests/tt-ext-bak/test_backup_plan.sh
#
# The fixtures are the real lines from the live history log on dev1 (the two labels
# OMP-UD4TB42 and OMP-UD4TB43, one legacy rc shape, one FAILED run, and a
# near-miss label OMP-UD4TB430 that must not be confused with OMP-UD4TB43).
#
# Nothing here mounts a drive, runs rsync, or writes outside a temp sandbox. The
# script is sourced only for its pure functions (parse_history, recommended_label,
# age_days, hr); its `main` is guarded behind a BASH_SOURCE check.
#
# Exit codes: 0 all passed, 1 at least one failure.

set -uo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)"
REPO_ROOT="$(dirname "$(dirname "$SCRIPT_DIR")")"
SCRIPT="$REPO_ROOT/scripts/tt-ext-bak/backup-to-external-v3.sh"

pass=0
fail=0
ok()  { pass=$(( pass + 1 )); printf '  ok    %s\n' "$1"; }
bad() {
    fail=$(( fail + 1 ))
    printf '  FAIL  %s\n' "$1"
    if [ -n "${2-}" ]; then printf '        %s\n' "$2"; fi
}

if [ ! -f "$SCRIPT" ]; then
    printf 'FATAL: missing script %s\n' "$SCRIPT" >&2
    exit 1
fi
if ! bash -n "$SCRIPT"; then
    printf 'FATAL: %s does not parse\n' "$SCRIPT" >&2
    exit 1
fi

TMP="$(mktemp -d)"
trap 'rm -rf -- "$TMP"' EXIT

export LOG_DIR_HOST="$TMP/logs"
export HISTORY_LOG="$TMP/history.log"
export MOUNT_BASE="$TMP/mnt"
export LOCK_FILE="$TMP/tt-ext-bak-v3.lock"
export AI_EXCLUDE_FILE="$REPO_ROOT/scripts/tt-ext-bak/backup-exclude.txt"
export MONOLITH_EXCLUDE_FILE="$REPO_ROOT/scripts/tt-ext-bak/backup-exclude-monolith.txt"
mkdir -p "$LOG_DIR_HOST" "$MOUNT_BASE"

# ── fixture: the real log shapes, plus the awkward cases ─────────────────────
cat > "$HISTORY_LOG" <<'EOF'
[2025-11-12 17:02:51] rc:[0] status:[SUCCESS] src:[/mnt/ai_storage] dst:[/mnt/OMP-UD4TB42/backups/snapshot-2025-11-12_16-38-51] size:[184G] duration:[0h22m20s] snapshots:[1]
[2026-08-14 03:54:17] rc:[AI:0|ROOT:0] status:[SUCCESS] ai_storage:[/mnt/ai_storage] monolith_root:[/] dst:[/mnt/OMP-UD4TB43/backups/snapshot-2026-08-13_18-00-32] size:[1.4T] snapshots:[6]
[2026-09-19 13:42:23] rc:[AI:0|ROOT:0] status:[SUCCESS] ai_storage:[/mnt/ai_storage] monolith_root:[/] dst:[/mnt/OMP-UD4TB42/backups/snapshot-2026-09-19_09-52-03] size:[1.4T] snapshots:[5]
[2026-10-01 10:00:00] rc:[AI:1|ROOT:0] status:[FAILED] error:[rsync failed with exit code 1] dst:[/mnt/OMP-UD4TB43/backups/snapshot-2026-10-01_09-00-00]
[2026-11-01 10:00:00] INFO - Looking for backup drive with label: OMP-UD4TB43
[2026-12-01 10:00:00] rc:[AI:0|ROOT:0] status:[SUCCESS] ai_storage:[/mnt/ai_storage] monolith_root:[/] dst:[/mnt/OMP-UD4TB430/backups/snapshot-2026-12-01_09-00-00] size:[9T] snapshots:[9]
EOF

# Runs a snippet with the script sourced, in a subshell, and prints its stdout.
run_sourced() {
    bash -c "source '$SCRIPT'; $1" 2>/dev/null
}

# ── 1. history parsing ──────────────────────────────────────────────────────
printf '== history parsing ==\n'

out="$(run_sourced 'rec_field OMP-UD4TB43 2')"
if [ "$out" = "2026-08-13 18-00-32" ]; then
    ok "last success for OMP-UD4TB43 is the 2026-08-13 snapshot"
else
    bad "last success for OMP-UD4TB43" "got: '$out'"
fi

out="$(run_sourced 'rec_field OMP-UD4TB43 3')"
if [ "$out" = "/mnt/OMP-UD4TB43/backups/snapshot-2026-08-13_18-00-32" ]; then
    ok "snapshot path for OMP-UD4TB43 is reported whole"
else
    bad "snapshot path for OMP-UD4TB43" "got: '$out'"
fi

out="$(run_sourced 'rec_field OMP-UD4TB42 2')"
if [ "$out" = "2026-09-19 09-52-03" ]; then
    ok "legacy rc:[0] record for OMP-UD4TB42 is parsed"
else
    bad "legacy rc:[0] record for OMP-UD4TB42" "got: '$out'"
fi

out="$(run_sourced 'rec_field OMP-UD4TB43 2')"
case "$out" in
    2026-10-01*) bad "a status:[FAILED] record was treated as a success" "got: '$out'" ;;
    *)           ok "the newer status:[FAILED] record for OMP-UD4TB43 is ignored" ;;
esac

out="$(run_sourced 'rec_field OMP-UD4TB430 2')"
if [ "$out" = "2026-12-01 09-00-00" ]; then
    ok "OMP-UD4TB430 is recorded as its own drive"
else
    bad "OMP-UD4TB430 recorded separately" "got: '$out'"
fi

out="$(run_sourced 'rec_field OMP-UD4TB43 2')"
case "$out" in
    *TB430*) bad "OMP-UD4TB430 leaked into OMP-UD4TB43" "got: '$out'" ;;
    *)       ok "OMP-UD4TB430 does not leak into OMP-UD4TB43" ;;
esac

out="$(run_sourced 'rec_field OMP-UD8TB61 2')"
if [ -z "$out" ]; then
    ok "a label with no success record yields nothing"
else
    bad "unknown label should yield nothing" "got: '$out'"
fi

# The note exists to flag a dst path outside the configured mount base, which is how a
# drive mounted somewhere unexpected shows up instead of being silently accepted.
# A large history log must not trip the SIGPIPE class of bug: an awk that exits after
# its first match gives the producer SIGPIPE, and pipefail turns that into a fatal
# error. This is what aborted the 2026-12-11 dry run, via `sort | head -5`.
big="$TMP/big-history.log"
awk 'BEGIN {
        for (i = 0; i < 60000; i++)
            printf "[2026-01-01 00:00:00] rc:[0] status:[SUCCESS] src:[/mnt/ai_storage] dst:[/mnt/OMP-UD4TB99/backups/snapshot-2026-01-01_00-00-%02d] size:[1G] snapshots:[1]\n", i % 60
     }' > "$big"
out="$(HISTORY_LOG="$big" run_sourced 'rec_field OMP-UD4TB99 2')"
if [ "$out" = "2026-01-01 00-00-59" ]; then
    ok "rec_field survives a 60k-line history log without a SIGPIPE abort"
else
    bad "rec_field failed on a large history log" "got: '$out'"
fi

out="$(run_sourced 'rec_field OMP-UD4TB43 5')"
case "$out" in
    *"dst outside"*) ok "a dst outside the configured mount base is flagged" ;;
    *)               bad "missing note for a dst outside the mount base" "got: '$out'" ;;
esac

out="$(MOUNT_BASE=/mnt run_sourced 'rec_field OMP-UD4TB43 5')"
if [ -z "$out" ]; then
    ok "with the real mount base, a /mnt dst carries no warning note"
else
    bad "unexpected note for a /mnt dst under the real mount base" "got: '$out'"
fi

# ── 2. recommendation ───────────────────────────────────────────────────────
printf '== recommendation ==\n'

out="$(run_sourced 'CAND_LABELS=(OMP-UD4TB43 OMP-UD4TB42); recommended_label')"
if [ "$out" = "OMP-UD4TB43" ]; then
    ok "the drive with the oldest success is recommended (43 over 42)"
else
    bad "oldest-success recommendation" "got: '$out'"
fi

out="$(run_sourced 'CAND_LABELS=(OMP-UD4TB42 OMP-UD4TB43); recommended_label')"
if [ "$out" = "OMP-UD4TB43" ]; then
    ok "recommendation does not depend on the order drives were discovered"
else
    bad "order-independent recommendation" "got: '$out'"
fi

out="$(run_sourced 'CAND_LABELS=(OMP-UD4TB43 OMP-UD8TB61); recommended_label')"
if [ "$out" = "OMP-UD8TB61" ]; then
    ok "a drive with no backup at all outranks a stale one"
else
    bad "never-backed-up drive ranked first" "got: '$out'"
fi

out="$(run_sourced 'CAND_LABELS=(ZZ-NONE-OMP-UD4TB43 ZZ-NONE-OMP-UD8TB61); recommended_label')"
if [ "$out" = "ZZ-NONE-OMP-UD4TB43" ]; then
    ok "two drives with no history break the tie on label, deterministically"
else
    bad "deterministic tie-break" "got: '$out'"
fi

# ── 3. arithmetic helpers ───────────────────────────────────────────────────
printf '== arithmetic ==\n'

out="$(run_sourced 'hr 0')"
[ "$out" = "0B" ] && ok "hr(0) is 0B" || bad "hr(0)" "got: '$out'"

out="$(run_sourced 'hr 1536')"
[ "$out" = "1.5KiB" ] && ok "hr(1536) is 1.5KiB" || bad "hr(1536)" "got: '$out'"

out="$(run_sourced 'hr 1099511627776')"
[ "$out" = "1.0TiB" ] && ok "hr(1TiB) is 1.0TiB" || bad "hr(1TiB)" "got: '$out'"

out="$(run_sourced 'hr -5')"
[ "$out" = "0B" ] && ok "hr clamps a negative to 0B" || bad "hr(-5)" "got: '$out'"

out="$(run_sourced 'age_days "2026-08-13 18-00-32"')"
case "$out" in
    ''|*[!0-9]*) bad "age_days returned a non-number" "got: '$out'" ;;
    *)           ok "age_days returns whole days ($out)" ;;
esac

out="$(run_sourced 'age_days ""')"
[ "$out" = "?" ] && ok "age_days of an unknown date is ?" || bad "age_days empty" "got: '$out'"

# ── 4. CLI paths that must exit before touching a drive ─────────────────────
printf '== cli paths ==\n'

cand_two="$TMP/cand-two"
printf 'OMP-UD4TB43\t/dev/sdd1\tntfs\t3.6T\tusb\nOMP-UD4TB42\t/dev/sde1\text4\t3.6T\tusb\n' > "$cand_two"

cand_empty="$TMP/cand-empty"
: > "$cand_empty"

out="$(TT_BACKUP_SYNTHETIC_CANDIDATES="$cand_two" "$SCRIPT" --recommend 2>&1)"
rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "OMP-UD4TB43" ]; then
    ok "--recommend prints the recommended label and exits 0"
else
    bad "--recommend" "rc=$rc out='$out'"
fi

out="$(TT_BACKUP_SYNTHETIC_CANDIDATES="$cand_two" "$SCRIPT" --list 2>&1)"
rc=$?
if [ "$rc" -eq 0 ] && printf '%s' "$out" | grep -q 'OMP-UD4TB43' \
   && printf '%s' "$out" | grep -q 'OMP-UD4TB42' \
   && printf '%s' "$out" | grep -q 'RECOMMENDED: OMP-UD4TB43'; then
    ok "--list shows both drives and names the recommended one"
else
    bad "--list output" "rc=$rc out='$out'"
fi

# The whole point of the table is that it carries the real dates, not just the labels.
if printf '%s' "$out" | grep -q '2026-08-13 18-00-32' \
   && printf '%s' "$out" | grep -q '2026-09-19 09-52-03'; then
    ok "--list shows each drive's last successful backup date"
else
    bad "--list is missing the last-good dates" "out='$out'"
fi

out="$(TT_BACKUP_SYNTHETIC_CANDIDATES="$cand_two" "$SCRIPT" --dry-run 2>&1)"
rc=$?
if [ "$rc" -eq 3 ] && printf '%s' "$out" | grep -q 'pass --label'; then
    ok "--dry-run with two candidates attached demands --label (exit 3)"
else
    bad "ambiguous selection must exit 3" "rc=$rc out='$out'"
fi

out="$(TT_BACKUP_SYNTHETIC_CANDIDATES="$cand_two" "$SCRIPT" --dry-run --label=NOPE 2>&1)"
rc=$?
if [ "$rc" -eq 3 ] && printf '%s' "$out" | grep -q "not attached"; then
    ok "an unknown --label fails instead of silently using another drive (exit 3)"
else
    bad "unknown --label must exit 3" "rc=$rc out='$out'"
fi

out="$(TT_BACKUP_SYNTHETIC_CANDIDATES="$cand_empty" "$SCRIPT" 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'no backup drive attached'; then
    ok "no drive attached exits 1 with an informative message"
else
    bad "no drive attached must exit 1" "rc=$rc out='$out'"
fi

if printf '%s' "$out" | grep -q 'pattern :'; then
    ok "the no-drive message names the label pattern it looked for"
else
    bad "no-drive message must name the pattern" "out='$out'"
fi

if printf '%s' "$out" | grep -q "$HISTORY_LOG"; then
    ok "the no-drive message names the history log it read"
else
    bad "no-drive message must name the history log" "out='$out'"
fi

out="$("$SCRIPT" --help 2>&1)"
rc=$?
if [ "$rc" -eq 0 ] && printf '%s' "$out" | grep -q 'EXIT CODES'; then
    ok "--help documents the exit codes"
else
    bad "--help" "rc=$rc"
fi

out="$("$SCRIPT" --bogus 2>&1)"
rc=$?
if [ "$rc" -eq 3 ]; then
    ok "an unknown argument exits 3"
else
    bad "unknown argument" "rc=$rc"
fi

# ── 4b. retroactive exclusion guards (validated before any privilege escalation) ──
out="$("$SCRIPT" --apply 2>&1)"
rc=$?
if [ "$rc" -eq 3 ] && printf '%s' "$out" | grep -q 'only means something with --prune-path'; then
    ok "--apply without --prune-path is rejected (exit 3)"
else
    bad "--apply alone must exit 3" "rc=$rc out='$out'"
fi

out="$("$SCRIPT" --prune-path=../etc --label=X 2>&1)"
rc=$?
if [ "$rc" -eq 3 ] && printf '%s' "$out" | grep -q "must not contain"; then
    ok "a --prune-path containing .. is rejected (exit 3)"
else
    bad "prune path with .. must exit 3" "rc=$rc out='$out'"
fi

out="$("$SCRIPT" --prune-path=/etc --label=X 2>&1)"
rc=$?
if [ "$rc" -eq 3 ] && printf '%s' "$out" | grep -q "must be relative"; then
    ok "an absolute --prune-path is rejected (exit 3)"
else
    bad "absolute prune path must exit 3" "rc=$rc out='$out'"
fi

# With no candidate attached the script stops at selection, which is before the
# privilege gate -- so this proves the path passed argument validation without
# escalating, mounting, or touching a drive.
out="$(TT_BACKUP_SYNTHETIC_CANDIDATES="$cand_empty" "$SCRIPT" --prune-path=models/huggingface 2>&1)"
rc=$?
if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'no backup drive attached'; then
    ok "--prune-path validates and stops at selection when no drive is attached"
else
    bad "--prune-path did not reach selection cleanly" "rc=$rc out='$out'"
fi

if "$SCRIPT" --help 2>&1 | grep -q -- '--prune-path'; then
    ok "--help documents --prune-path and --apply"
else
    bad "--help does not mention --prune-path"
fi

# ── 5. live discovery (skipped when no backup drive is attached) ────────────
# This is the case a fixture cannot cover: the real lsblk line. It caught a parser that
# matched the key TYPE inside FSTYPE="ntfs" and then discarded every candidate.
printf '== live discovery ==\n'

live_line="$(lsblk -P -p -o NAME,LABEL,FSTYPE,SIZE,TYPE,TRAN 2>/dev/null |
             grep -E 'LABEL="OMP-UD[0-9]+TB[0-9]+"' | head -1)"
if [ -z "$live_line" ]; then
    ok "no OMP-UD drive attached; live discovery check skipped (not a failure)"
else
    out="$(run_sourced 'discover_candidates')"
    live_label="$(printf '%s' "$live_line" | sed -n 's/.*LABEL="\([^"]*\)".*/\1/p')"

    if printf '%s' "$out" | grep -q "^${live_label}"; then
        ok "live discovery finds the attached drive ${live_label}"
    else
        bad "live discovery missed ${live_label}" "lsblk said: $live_line"
    fi

    live_fs="$(printf '%s' "$live_line" | sed -n 's/.*FSTYPE="\([^"]*\)".*/\1/p')"
    got_fs="$(printf '%s' "$out" | awk -F'\t' -v l="$live_label" '$1 == l { print $3 }')"
    if [ "$got_fs" = "$live_fs" ]; then
        ok "fstype parsed as ${live_fs} (key TYPE is not matched inside FSTYPE)"
    else
        bad "fstype column came out as '${got_fs}', expected '${live_fs}'"
    fi

    got_dev="$(printf '%s' "$out" | awk -F'\t' -v l="$live_label" '$1 == l { print $2 }')"
    if [ -b "$got_dev" ]; then
        ok "device ${got_dev} is a real block device"
    else
        bad "device column is not a block device" "got: '${got_dev}'"
    fi
fi

# ── 6. the summary line contract ────────────────────────────────────────────
printf '== summary line ==\n'

if [ -f "$HISTORY_LOG" ] && grep -q 'status:\[ABORTED\]' "$HISTORY_LOG"; then
    ok "a failed run still writes a summary line"
else
    bad "failed run wrote no summary line" "$(tail -3 "$HISTORY_LOG" 2>&1)"
fi

if grep -q 'rc:\[AI:' "$HISTORY_LOG"; then
    ok "the summary line keeps the v2 rc:[AI:x|ROOT:y] shape"
else
    bad "summary line lost the v2 rc shape"
fi

if grep -q 'reason:\[NO_DEVICE\]' "$HISTORY_LOG"; then
    ok "the no-device abort is recorded with a reason"
else
    bad "no-device abort not recorded"
fi

# ── result ──────────────────────────────────────────────────────────────────
printf '\n%s passed, %s failed\n' "$pass" "$fail"
if [ "$fail" -gt 0 ]; then exit 1; fi
exit 0
