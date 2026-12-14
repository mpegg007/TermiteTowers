#!/usr/bin/env bash
# TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  %
#  %ccm_git_repo: TermiteTowers %
#  %ccm_git_branch: dev1 %
#  %ccm_git_object_id: scripts/tt-ext-bak/backup-to-external-v3.sh@240 %
#  %ccm_git_author: mpegg %
#  %ccm_git_author_email: mpegg@hotmail.com %
#  %ccm_git_blob_sha: 7f4830fd4b0c5c30153ad5ce121248e4f26c775e %
#  %ccm_git_commit_id: 7c7f988fc219e9f996b256bd86e308c376848b9a %
#  %ccm_git_commit_count: 240 %
#  %ccm_git_commit_date: 2026-12-14 17:49:47 -0500 %
#  %ccm_git_commit_author: mpegg %
#  %ccm_git_commit_email: mpegg@hotmail.com %
#  %ccm_git_commit_message: backup: add v3 + tests; retire v1/v2 %
#  %ccm_git_modify_date: 2026-12-14 17:49:47 %
#  %ccm_git_file_last_modified: 2026-12-12 15:18:59 %
#  %ccm_git_file_name: backup-to-external-v3.sh %
#  %ccm_git_path: scripts/tt-ext-bak/backup-to-external-v3.sh %
#  %ccm_git_language_mode: shellscript %
#  %ccm_git_file_type: text/x-shellscript %
#  %ccm_git_file_encoding: utf-8 %
#  %ccm_git_file_eol: LF %
#  %ccm_git_exec: yes %
#  %ccm_git_size: 69647 %
#  TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  %  
# TermiteTowers v3 External & Root Disk Backup Script
#
# v3 = v2 behaviour plus the features in plans/backup-drive-selection-and-dryrun.md.
# v2 is not modified by this file and is not affected by it: separate lock path, and
# v3 never writes into a snapshot directory it did not create.
#
# Over v2:
#   * discovers every attached backup drive by label instead of one hardcoded string
#   * reports the last successful backup per drive from the history log, and confirms
#     the referenced snapshot is still present on the attached device
#   * recommends the drive whose last successful backup is oldest; requires --label
#     when more than one candidate is attached
#   * --dry-run predicts the file count and the space the copy will consume, taking
#     the previous snapshot's hardlinks into account, and refuses a run that will not
#     fit instead of discovering ENOSPC hours in
#   * --prune-first applies retention before the copy, removing the MAX_SNAPSHOTS+1 peak
#   * a completion marker, so a partial snapshot is never used as --link-dest and
#     `latest` is never pointed at one
#   * filesystem-aware rsync flags: ACLs and xattrs are dropped on a target that cannot
#     store them (NTFS/exFAT) instead of producing rc 23 on every file
#   * rsync exit codes captured with PIPESTATUS and classified; 23/24 are warnings
#   * a trap guarantees the summary line is written and the drive is unmounted
#
# Exit codes: 0 ok | 1 no drive attached | 2 insufficient space | 3 label invalid or
# ambiguous | 4 mount/unmount failure | 5 rsync fatal | 6 locked | 7 pre-flight refused

set -euo pipefail

# ── configuration ────────────────────────────────────────────────────────────
AI_STORAGE_SOURCE="${AI_STORAGE_SOURCE:-/mnt/ai_storage}"
MONOLITH_ROOT_SOURCE="${MONOLITH_ROOT_SOURCE:-/}"
BACKUP_LABEL_REGEX="${BACKUP_LABEL_REGEX:-^OMP-UD[0-9]+TB[0-9]+$}"
MOUNT_BASE="${MOUNT_BASE:-/mnt}"
MAX_SNAPSHOTS="${MAX_SNAPSHOTS:-8}"
SLACK_PCT="${SLACK_PCT:-5}"
RESERVE_BYTES="${RESERVE_BYTES:-$((200 * 1024 * 1024 * 1024))}"
LOG_RETAIN="${LOG_RETAIN:-20}"
LOCK_FILE="${LOCK_FILE:-/run/lock/tt-ext-bak-v3.lock}"

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)"
AI_EXCLUDE_FILE="${AI_EXCLUDE_FILE:-${SCRIPT_DIR}/backup-exclude.txt}"
MONOLITH_EXCLUDE_FILE="${MONOLITH_EXCLUDE_FILE:-${SCRIPT_DIR}/backup-exclude-monolith.txt}"

LOG_DIR_HOST="${LOG_DIR_HOST:-/mnt/ai_storage/metadata/logs}"
# Shared with v2 deliberately: it is the only record of a run's outcome, and the
# last-good-backup column must see v2's successes while v3 is brought up.
HISTORY_LOG="${HISTORY_LOG:-${LOG_DIR_HOST}/backup-to-external.history.log}"

RUN_TS="$(date +%Y-%m-%d_%H-%M-%S)"
LOG_HOST_DETAIL="${LOG_DIR_HOST}/backup-to-external-v3.${RUN_TS}.log"
LOG_DRIVE_DETAIL=""   # set only after a writable drive mount; empty = drive untouched

# ── runtime state ────────────────────────────────────────────────────────────
MODE="run"
WANT_LABEL=""
PRUNE_FIRST=0
NO_UNMOUNT=0
FORCE=0
CROSS_FS=0
ESTIMATE_PRUNE_FREED=0

TARGET_LABEL=""
TARGET_DEVICE=""
TARGET_FSTYPE=""
TARGET_SIZE=""
BACKUP_MOUNT=""
BACKUP_DEST=""
SNAPSHOT_DIR=""
MOUNTED_BY_SCRIPT=0
MOUNT_READ_ONLY=0
HAVE_LOCK=0
SUMMARY_WRITTEN=0
NO_SUMMARY=0
POSIX_META=1
FS_TYPE="unknown"
RC_AI="-"
RC_ROOT="-"
LEG_RC=0
VERIFY_REMAINING=0
FREE_BEFORE=""
FREE_AT_COPY_START=""
FREE_AFTER=""
FREE_AFTER_PRE_PRUNE=""
RECLAIMED_BYTES=""
COST_BYTES=""
TOTAL_SNAPSHOTS=""
SNAPSHOT_SIZE=""
RUN_MODE_LABEL=""
FINAL_STATUS="ABORTED"
FINAL_REASON="did not complete"
FINAL_CODE=1

PRUNE_APPLY=0
PRUNE_PATHS=()

# ── privilege bootstrap ──────────────────────────────────────────────────────
# v3 needs root for all of it: it mounts, it reads root-only paths under /, and it writes
# the history log under /mnt/ai_storage/metadata/logs. Without root it cannot even create
# its own log, so escalation happens before any other work, and a failure to escalate is a
# hard, explained exit rather than a run that dies halfway with no record.
SUDO=""
ensure_root() {
    if [ "$(id -u)" -eq 0 ]; then return 0; fi

    # We already re-executed once through sudo and are still not root.
    if [ "${TT_BAK_SUDO_REEXEC:-0}" = "1" ]; then
        printf 'ERROR: still not root after re-executing under sudo; refusing to run\n' >&2
        exit 7
    fi

    if [ -z "${SUDO_ASKPASS:-}" ] && [ -x "${HOME}/.local/bin/askpass" ]; then
        SUDO_ASKPASS="${HOME}/.local/bin/askpass"
        export SUDO_ASKPASS
    fi

    # sudo resets the environment, so the configuration is carried across explicitly
    # rather than relying on -E, which the default sudoers policy often refuses.
    local -a pass=()
    local v
    for v in AI_STORAGE_SOURCE MONOLITH_ROOT_SOURCE BACKUP_LABEL_REGEX MOUNT_BASE \
             MAX_SNAPSHOTS SLACK_PCT RESERVE_BYTES LOG_RETAIN LOCK_FILE \
             AI_EXCLUDE_FILE MONOLITH_EXCLUDE_FILE LOG_DIR_HOST HISTORY_LOG \
             TT_BACKUP_SYNTHETIC_CANDIDATES; do
        if [ -n "${!v:-}" ]; then pass+=("${v}=${!v}"); fi
    done

    if ! command -v sudo >/dev/null 2>&1; then
        printf 'ERROR: root is required and sudo is not installed (uid %s)\n' "$(id -u)" >&2
        printf '  re-run as root: su - -c "%s %s"\n' "$0" "$*" >&2
        exit 7
    fi

    # sudo -A takes the password from SUDO_ASKPASS and never touches the tty; sudo -n
    # never prompts. Prefer both over an interactive prompt so this works unattended.
    if [ -n "${SUDO_ASKPASS:-}" ] && [ -x "${SUDO_ASKPASS}" ]; then
        printf 'INFO - re-executing under sudo -A using %s\n' "$SUDO_ASKPASS" >&2
        exec sudo -A -- env "${pass[@]}" TT_BAK_SUDO_REEXEC=1 "$0" "$@"
    fi
    if sudo -n true 2>/dev/null; then
        printf 'INFO - re-executing under sudo -n (passwordless)\n' >&2
        exec sudo -n -- env "${pass[@]}" TT_BAK_SUDO_REEXEC=1 "$0" "$@"
    fi
    if [ -t 0 ] || [ -t 2 ]; then
        printf 'INFO - re-executing under sudo (a password may be requested)\n' >&2
        exec sudo -- env "${pass[@]}" TT_BAK_SUDO_REEXEC=1 "$0" "$@"
    fi

    printf 'ERROR: root is required and sudo cannot prompt on this terminal\n' >&2
    printf '  uid     : %s\n' "$(id -u)" >&2
    printf '  option 1: sudo bash %s %s\n' "$0" "$*" >&2
    printf '  option 2: export SUDO_ASKPASS=%s/.local/bin/askpass  (sudoplz helper)\n' "$HOME" >&2
    printf '  option 3: export SUDO_ASKPASS to any askpass helper, then re-run\n' >&2
    exit 7
}

# ── logging ──────────────────────────────────────────────────────────────────
# host_* are always available: they never write to a path that may not be mounted.
# v2's log() tees to a file on the drive, which fails before mount and after unmount.
host_log() {
    local line
    line="[$(date '+%Y-%m-%d %H:%M:%S')] $*"
    printf '%s\n' "$line"
    printf '%s\n' "$line" >> "$LOG_HOST_DETAIL" 2>/dev/null || true
}

log() {
    local line
    line="[$(date '+%Y-%m-%d %H:%M:%S')] $*"
    printf '%s\n' "$line"
    printf '%s\n' "$line" >> "$LOG_HOST_DETAIL" 2>/dev/null || true
    if [ -n "$LOG_DRIVE_DETAIL" ]; then
        printf '%s\n' "$line" >> "$LOG_DRIVE_DETAIL" 2>/dev/null || true
    fi
}

# Un-timestamped output for report lines that are read as a block.
say() {
    printf '%s\n' "$*"
    printf '%s\n' "$*" >> "$LOG_HOST_DETAIL" 2>/dev/null || true
}

summary_raw() {
    printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$HISTORY_LOG" 2>/dev/null || true
}

hr() {
    awk -v b="${1:-0}" 'BEGIN{
        if (b < 0) b = 0
        split("B KiB MiB GiB TiB PiB", u, " "); i = 1
        while (b >= 1024 && i < 6) { b /= 1024; i++ }
        if (i == 1) printf "%.0f%s", b, u[i]; else printf "%.1f%s", b, u[i]
    }'
}

usage() {
    cat <<'EOF'
backup-to-external-v3.sh - external disk backup with drive selection and a space-predicting dry run

USAGE
  backup-to-external-v3.sh --list
  backup-to-external-v3.sh --recommend
  backup-to-external-v3.sh --dry-run  [--label=LABEL] [options]
  backup-to-external-v3.sh --label=LABEL [options]

MODES
  --list               list attached backup drives with last successful backup and age
  --recommend          print the recommended drive (oldest successful backup) and exit
  --dry-run            predict file counts and space required; writes nothing to the drive
  (default)            run the backup

SELECTION
  --label=LABEL        which drive to use. Required when more than one candidate is
                       attached; when exactly one is attached it is used automatically.

OPTIONS
  --prune-first        apply retention before the copy instead of after, so peak usage
                       is MAX_SNAPSHOTS snapshots rather than MAX_SNAPSHOTS+1
  --max-snapshots=N    retention for this run (default 8)
  --estimate-prune-freed
                       in --dry-run, measure what pruning the oldest snapshot would free
                       (an upper bound; reads the whole snapshot, so it is slow)
  --cross-filesystems  allow the root leg to descend into other mounts (default: it does
                       not, so a stray network or fuse mount cannot hang the run)
  --force              continue despite a pre-flight warning (SMART health)
  --no-unmount         leave the drive mounted when finished

RECLAIMING SPACE FROM EXISTING SNAPSHOTS
  --prune-path=REL     remove REL (relative to each tree root; repeatable) from every
                       snapshot on the selected drive, to apply a new exclusion
                       retroactively. Dry run unless --apply is also given.
  --apply              actually delete the --prune-path targets

                       Deleting a path from one snapshot frees nothing: every other
                       snapshot holds hardlinks to the same inodes. Space returns only
                       when the last link is gone, so this touches every snapshot and
                       reports an inode-deduplicated figure. Snapshots stop being
                       point-in-time once it has run.

ENVIRONMENT
  BACKUP_LABEL_REGEX   default ^OMP-UD[0-9]+TB[0-9]+$
  SLACK_PCT            headroom added to the estimate (default 5)
  RESERVE_BYTES        free space never to consume (default 200 GiB)
  LOG_RETAIN           drive-side detail logs to keep (default 20)

EXIT CODES
  0 success / list / recommend / passing dry run
  1 no backup drive attached
  2 insufficient space for the predicted copy
  3 label missing, unknown, or ambiguous
  4 mount or unmount failure
  5 rsync failed at a fatal exit code
  6 another instance holds the lock
  7 pre-flight refused
EOF
}

die() {
    local code="$1"; shift
    log "ERROR: $*"
    FINAL_STATUS="FAILED"
    FINAL_REASON="$*"
    FINAL_CODE="$code"
    exit "$code"
}

# ── summary + cleanup, always ────────────────────────────────────────────────
write_summary() {
    # --list and --recommend are queries: they must not append to the run history.
    if [ "$NO_SUMMARY" -eq 1 ]; then return 0; fi
    if [ "$SUMMARY_WRITTEN" -eq 1 ]; then return 0; fi
    SUMMARY_WRITTEN=1
    local line
    line="rc:[AI:${RC_AI}|ROOT:${RC_ROOT}] status:[${FINAL_STATUS}]"
    if [ -n "$TARGET_LABEL" ]; then line+=" drive:[${TARGET_LABEL}]"; fi
    line+=" ai_storage:[${AI_STORAGE_SOURCE}] monolith_root:[${MONOLITH_ROOT_SOURCE}]"
    if [ -n "$SNAPSHOT_DIR" ]; then
        line+=" dst:[${SNAPSHOT_DIR}] size:[${SNAPSHOT_SIZE:-?}]"
    else
        line+=" dst:[-] size:[-]"
    fi
    line+=" snapshots:[${TOTAL_SNAPSHOTS:-?}]"
    if [ -n "$COST_BYTES" ]; then line+=" cost:[$(hr "$COST_BYTES")]"; fi
    if [ -n "$FREE_AFTER" ]; then line+=" free_after:[$(hr "$FREE_AFTER")]"; fi
    if [ -n "$RUN_MODE_LABEL" ]; then line+=" mode:[${RUN_MODE_LABEL}]"; fi
    if [ -n "$FS_TYPE" ] && [ "$FS_TYPE" != "unknown" ]; then line+=" fs:[${FS_TYPE}]"; fi
    if [ "$POSIX_META" -eq 0 ]; then line+=" metadata:[degraded]"; fi
    case "$FINAL_STATUS" in
        FAILED|ABORTED) line+=" reason:[${FINAL_REASON}]" ;;
    esac
    summary_raw "$line"
}

cleanup() {
    local rc=$?
    trap - EXIT INT TERM
    # A path that exits without setting a status -- a set -e abort, a SIGPIPE, a signal --
    # must still say what happened. "did not complete" is the one string that tells you
    # nothing and is exactly what an interrupted run used to record.
    if [ "$FINAL_REASON" = "did not complete" ]; then
        FINAL_REASON="unexpected exit, status ${rc}"
    fi
    write_summary
    if [ "$MOUNTED_BY_SCRIPT" -eq 1 ]; then
        if [ "$NO_UNMOUNT" -eq 1 ]; then
            log "INFO - --no-unmount: leaving $BACKUP_MOUNT mounted"
        else
            log "INFO - Unmounting $BACKUP_MOUNT"
            cd /tmp || true
            sync
            sleep 2
            if ! $SUDO umount "$BACKUP_MOUNT" 2>&1; then
                log "WARNING - normal unmount failed, trying lazy unmount"
                if ! $SUDO umount -l "$BACKUP_MOUNT" 2>&1; then
                    summary_raw "WARNING - failed to unmount $BACKUP_MOUNT - unmount manually before unplugging"
                fi
            fi
        fi
    fi
    if [ "$HAVE_LOCK" -eq 1 ]; then exec 9>&-; fi
    exit "$rc"
}
trap cleanup EXIT INT TERM

# ── argument parsing ─────────────────────────────────────────────────────────
parse_args() {
    local arg
    for arg in "$@"; do
        case "$arg" in
            --list)                 MODE="list" ;;
            --recommend)            MODE="recommend" ;;
            --dry-run|--dryrun)     MODE="dry-run" ;;
            --label=*)              WANT_LABEL="${arg#*=}" ;;
            --label)                usage >&2; die 3 "--label requires a value: --label=OMP-UD4TB43" ;;
            --prune-first)          PRUNE_FIRST=1 ;;
            --max-snapshots=*)      MAX_SNAPSHOTS="${arg#*=}" ;;
            --estimate-prune-freed) ESTIMATE_PRUNE_FREED=1 ;;
            --cross-filesystems)    CROSS_FS=1 ;;
            --force)                FORCE=1 ;;
            --no-unmount)           NO_UNMOUNT=1 ;;
            --prune-path=*)         MODE="prune"; PRUNE_PATHS+=("${arg#*=}") ;;
            --apply)                PRUNE_APPLY=1 ;;
            -h|--help)              usage; NO_SUMMARY=1; exit 0 ;;
            *)                      usage >&2; die 3 "unknown argument: $arg" ;;
        esac
    done

    case "$MAX_SNAPSHOTS" in
        ''|*[!0-9]*) die 3 "--max-snapshots must be a positive integer" ;;
    esac
    if [ "$MAX_SNAPSHOTS" -lt 1 ]; then die 3 "--max-snapshots must be at least 1"; fi

    local f
    for f in "$AI_EXCLUDE_FILE" "$MONOLITH_EXCLUDE_FILE"; do
        if [ ! -r "$f" ]; then die 7 "exclude file not readable: $f"; fi
    done

    if [ "$PRUNE_APPLY" -eq 1 ] && [ "$MODE" != "prune" ]; then
        die 3 "--apply only means something with --prune-path"
    fi

    # Validated here as well as in prune_paths, so a bad path fails before the privilege
    # gate rather than after the drive has been mounted.
    if [ "${#PRUNE_PATHS[@]}" -gt 0 ]; then
        local pp
        for pp in "${PRUNE_PATHS[@]}"; do
            case "$pp" in
                ''|/*|.|..|*..*) die 3 "--prune-path must be relative and must not contain '..': '${pp}'" ;;
            esac
        done
    fi
}

# Creating the log directory needs root; this is called only after the privilege gate.
ensure_log_dir() {
    if ! mkdir -p "$LOG_DIR_HOST" 2>/dev/null; then
        printf 'ERROR: cannot create log directory %s (root required)\n' "$LOG_DIR_HOST" >&2
        exit 7
    fi
}

# ── drive discovery ──────────────────────────────────────────────────────────
# Emits one record per candidate: label<TAB>device<TAB>fstype<TAB>size<TAB>tran
# lsblk -P is used rather than -r or white-space field splitting because a label may
# contain a space, which would silently shift every column.
discover_candidates() {
    if [ -n "${TT_BACKUP_SYNTHETIC_CANDIDATES:-}" ]; then
        # File-only: --recommend's stdout must stay exactly the label.
        printf '[%s] WARN - synthetic candidate list in use: %s\n' \
            "$(date '+%Y-%m-%d %H:%M:%S')" "$TT_BACKUP_SYNTHETIC_CANDIDATES" \
            >> "$LOG_HOST_DETAIL" 2>/dev/null || true
        if [ ! -r "$TT_BACKUP_SYNTHETIC_CANDIDATES" ]; then
            die 7 "synthetic candidate list not readable"
        fi
        grep -v '^[[:space:]]*$' "$TT_BACKUP_SYNTHETIC_CANDIDATES" || true
        return 0
    fi
    lsblk -P -p -o NAME,LABEL,FSTYPE,SIZE,TYPE,TRAN 2>/dev/null |
    awk -v re="$BACKUP_LABEL_REGEX" '
        # Parse KEY="value" pairs by scanning whole tokens. A naive match($0, key "=...")
        # finds TYPE inside FSTYPE and SIZE inside FSTYPE, which silently classifies every
        # NTFS partition as type "ntfs" and filters it out.
        function pairs(   rest, pair, k, v) {
            split("", KV)
            rest = $0
            while (match(rest, /[A-Za-z_]+="[^"]*"/)) {
                pair = substr(rest, RSTART, RLENGTH)
                k = pair; sub(/=.*/, "", k)
                v = pair; sub(/^[^=]*="/, "", v); sub(/"$/, "", v)
                KV[k] = v
                rest = substr(rest, RSTART + RLENGTH)
            }
        }
        function val(key) { return (key in KV) ? KV[key] : "" }
        {
            pairs()
            label = val("LABEL");   if (label == "") next
            if (label !~ re) next
            fstype = val("FSTYPE"); if (fstype == "") next
            type = val("TYPE");     if (type != "part" && type != "disk") next
            printf "%s\t%s\t%s\t%s\t%s\n", label, val("NAME"), fstype, val("SIZE"), val("TRAN")
        }'
}

all_labels() {
    lsblk -P -p -o NAME,LABEL,FSTYPE 2>/dev/null |
    awk '
        function pairs(   rest, pair, k, v) {
            split("", KV)
            rest = $0
            while (match(rest, /[A-Za-z_]+="[^"]*"/)) {
                pair = substr(rest, RSTART, RLENGTH)
                k = pair; sub(/=.*/, "", k)
                v = pair; sub(/^[^=]*="/, "", v); sub(/"$/, "", v)
                KV[k] = v
                rest = substr(rest, RSTART + RLENGTH)
            }
        }
        { pairs(); if (("LABEL" in KV) && KV["LABEL"] != "") print KV["LABEL"] }' |
    sort -u | awk '{ printf "%s ", $0 }'
}

# ── history log ──────────────────────────────────────────────────────────────
# Emits one record per label:
#   label<TAB>snapshot_ts<TAB>snapshot_path<TAB>completed_at<TAB>note
# Handles both record shapes found in the live log:
#   v1: rc:[0]           status:[SUCCESS] src:[...] dst:[...] size:[...] duration:[...]
#   v2: rc:[AI:0|ROOT:0] status:[SUCCESS] ai_storage:[...] monolith_root:[...] dst:[...]
# The label is taken from a whole path component that matches BACKUP_LABEL_REGEX, so
# OMP-UD4TB43 can never be matched inside OMP-UD4TB430.
parse_history() {
    if [ ! -r "$HISTORY_LOG" ]; then return 0; fi
    local re="$BACKUP_LABEL_REGEX" prefix="${MOUNT_BASE}/"
    awk -v re="$re" -v prefix="$prefix" '
        function fld(key) {
            if (match($0, key ":\\[[^]]*\\]"))
                return substr($0, RSTART + length(key) + 2, RLENGTH - length(key) - 3)
            return ""
        }
        function label_of(path,   n, p, i) {
            n = split(path, p, "/")
            for (i = 2; i < n; i++) if (p[i] ~ re) return p[i]
            return ""
        }
        function line_ts() {
            if (match($0, /^\[[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] [0-9][0-9]:[0-9][0-9]:[0-9][0-9]\]/))
                return substr($0, 2, 19)
            return ""
        }
        index($0, "status:[SUCCESS]") > 0 {
            dst = fld("dst")
            if (dst == "") next
            lab = label_of(dst)
            if (lab == "") next
            snap = dst
            if (sub(/.*\/snapshot-/, "", snap) == 0) next
            if (snap == "") next
            ts = snap; gsub(/_/, " ", ts)
            note = (substr(dst, 1, length(prefix)) == prefix) ? "" : "dst outside " prefix
            if (!(lab in best) || ts > best[lab]) {
                best[lab] = ts; pth[lab] = dst; at[lab] = line_ts(); nt[lab] = note
            }
        }
        END {
            for (l in best)
                printf "%s\t%s\t%s\t%s\t%s\n", l, best[l], pth[l], at[l], nt[l]
        }' "$HISTORY_LOG"
}

rec_field() { # rec_field <label> <field> [fallback]
    local v
    # No early `exit`: awk leaving early would SIGPIPE parse_history and, with pipefail,
    # turn a successful lookup into a fatal error.
    v="$(parse_history | awk -F'\t' -v l="$1" -v f="$2" '$1 == l && !seen { print $f; seen = 1 }')"
    if [ -z "$v" ] && [ $# -ge 3 ]; then v="$3"; fi
    printf '%s' "$v"
}

age_days() {
    # Snapshot directory names carry the time as 18-00-32; date(1) wants 18:00:32.
    local ts="$1" then_s now_s day time
    if [ -z "$ts" ]; then printf '?'; return 0; fi
    day="${ts:0:10}"
    time="${ts:11}"
    time="${time//-/:}"
    then_s=$(date -d "${day} ${time}" +%s 2>/dev/null || echo 0)
    if [ "$then_s" -le 0 ]; then printf '?'; return 0; fi
    now_s=$(date +%s)
    printf '%s' $(( (now_s - then_s) / 86400 ))
}

# ── selection ────────────────────────────────────────────────────────────────
load_candidates() {
    local rec
    CAND_LABELS=(); CAND_DEVICES=(); CAND_FSTYPES=(); CAND_SIZES=()
    while IFS= read -r rec; do
        if [ -z "$rec" ]; then continue; fi
        CAND_LABELS+=("$(printf '%s' "$rec" | cut -f1)")
        CAND_DEVICES+=("$(printf '%s' "$rec" | cut -f2)")
        CAND_FSTYPES+=("$(printf '%s' "$rec" | cut -f3)")
        CAND_SIZES+=("$(printf '%s' "$rec" | cut -f4)")
    done < <(discover_candidates)
}

print_no_device() {
    local found
    found="$(all_labels)"
    if [ -z "$found" ]; then found="(no labelled block devices)"; fi
    say "ERROR: no backup drive attached"
    say "  pattern : ${BACKUP_LABEL_REGEX}"
    say "  found   : ${found}"
    say "  history : ${HISTORY_LOG}"
    say "  action  : plug in a backup drive and re-run, or run --list to see what is attached"
}

mount_key() { # mount_key <label>
    local mp="${MOUNT_BASE}/$1"
    if mountpoint -q "$mp" 2>/dev/null; then printf '%s' "$mp"; else printf ''; fi
}

# Free space on a candidate. Read-only: this never mounts anything.
free_for() {
    local mp bytes
    mp="$(mount_key "$1")"
    if [ -z "$mp" ]; then printf '%s' "-"; return 0; fi
    bytes="$(df -B1 --output=avail "$mp" 2>/dev/null | tail -1 | tr -d ' ' || true)"
    if [ -z "$bytes" ]; then printf '%s' "-"; return 0; fi
    hr "$bytes"
}

snapshot_count_for() {
    local mp n
    mp="$(mount_key "$1")"
    if [ -z "$mp" ] || [ ! -d "${mp}/backups" ]; then printf '%s' "-"; return 0; fi
    n="$(find "${mp}/backups" -maxdepth 1 -mindepth 1 -type d -name 'snapshot-*' 2>/dev/null | wc -l)"
    printf '%s' "$(( n ))"
}

print_table() {
    local i lab last age snaps free_note
    say ""
    say "== attached backup drives =="
    printf '%-20s %-12s %-8s %-6s %-9s %-19s %-5s %s\n' \
        LABEL DEVICE FS SIZE FREE "LAST GOOD BACKUP" AGE SNAPS
    for i in "${!CAND_LABELS[@]}"; do
        lab="${CAND_LABELS[$i]}"
        last="$(rec_field "$lab" 2)"
        if [ -n "$last" ]; then age="$(age_days "$last")d"; else last="never"; age="-"; fi
        snaps="$(snapshot_count_for "$lab")"
        free_note="$(free_for "$lab")"
        printf '%-20s %-12s %-8s %-6s %-9s %-19s %-5s %s\n' \
            "$lab" "${CAND_DEVICES[$i]}" "${CAND_FSTYPES[$i]}" "${CAND_SIZES[$i]}" \
            "$free_note" "$last" "$age" "$snaps"
    done
    say ""
}

# Oldest last-successful backup wins. A drive with no history ranks oldest: it holds
# no backup at all, which is the most urgent state there is. Ties break on label so
# the answer is deterministic.
recommended_label() {
    local i lab rank best best_rank
    best=""; best_rank=""
    for i in "${!CAND_LABELS[@]}"; do
        lab="${CAND_LABELS[$i]}"
        rank="$(rec_field "$lab" 2)"
        if [ -z "$rank" ]; then rank="0000-00-00 00-00-00"; fi
        if [ -z "$best_rank" ]; then
            best="$lab"; best_rank="$rank"
        elif [[ "$rank" < "$best_rank" ]]; then
            best="$lab"; best_rank="$rank"
        elif [ "$rank" = "$best_rank" ] && [[ "$lab" < "$best" ]]; then
            best="$lab"
        fi
    done
    printf '%s' "$best"
}

select_target() {
    load_candidates
    local n="${#CAND_LABELS[@]}"

    if [ "$n" -eq 0 ]; then
        print_no_device
        FINAL_STATUS="ABORTED"; FINAL_REASON="NO_DEVICE"; FINAL_CODE=1
        write_summary
        exit 1
    fi

    if [ -n "$WANT_LABEL" ]; then
        local i found=-1
        for i in "${!CAND_LABELS[@]}"; do
            if [ "${CAND_LABELS[$i]}" = "$WANT_LABEL" ]; then found=$i; break; fi
        done
        if [ "$found" -lt 0 ]; then
            print_table
            die 3 "label '${WANT_LABEL}' is not attached (attached: ${CAND_LABELS[*]})"
        fi
        TARGET_LABEL="${CAND_LABELS[$found]}"
        TARGET_DEVICE="${CAND_DEVICES[$found]}"
        TARGET_FSTYPE="${CAND_FSTYPES[$found]}"
        TARGET_SIZE="${CAND_SIZES[$found]}"
        log "INFO - selected by --label: $TARGET_LABEL ($TARGET_DEVICE)"
        return 0
    fi

    if [ "$n" -eq 1 ]; then
        TARGET_LABEL="${CAND_LABELS[0]}"
        TARGET_DEVICE="${CAND_DEVICES[0]}"
        TARGET_FSTYPE="${CAND_FSTYPES[0]}"
        TARGET_SIZE="${CAND_SIZES[0]}"
        log "INFO - exactly one candidate attached, selecting: $TARGET_LABEL ($TARGET_DEVICE)"
        return 0
    fi

    print_table
    local rec
    rec="$(recommended_label)"
    say "RECOMMENDED: ${rec}  (oldest last successful backup)"
    say "REQUIRED   : --label=${rec}"
    die 3 "more than one backup drive is attached; pass --label to choose one"
}

# ── mount ────────────────────────────────────────────────────────────────────
# A stale mountpoint left behind by a drive that was never unmounted is the failure
# this guards: without the check, the run writes onto the previous drive.
verify_mount_source() {
    local want have
    want="$(lsblk -no MAJ:MIN "$TARGET_DEVICE" 2>/dev/null | tr -d ' ' || true)"
    have="$(findmnt -no MAJ:MIN --target "$BACKUP_MOUNT" 2>/dev/null | tr -d ' ' || true)"
    if [ -z "$want" ] || [ -z "$have" ]; then
        die 7 "cannot determine the mount source of $BACKUP_MOUNT"
    fi
    if [ "$want" != "$have" ]; then
        die 7 "$BACKUP_MOUNT is mounted from $have but the selected drive is $TARGET_DEVICE ($want); unmount it and re-run"
    fi
    log "INFO - mount verified: $BACKUP_MOUNT <- $TARGET_DEVICE ($want)"
}

enable_drive_log() {
    LOG_DRIVE_DETAIL="${BACKUP_MOUNT}/logs/backup-to-external-v3.${RUN_TS}.log"
    if ! mkdir -p "${BACKUP_MOUNT}/logs" 2>/dev/null || ! : >> "$LOG_DRIVE_DETAIL" 2>/dev/null; then
        LOG_DRIVE_DETAIL=""
        log "WARN - cannot write a detail log on the drive; continuing with the host log only"
    fi
}

mount_target() {
    BACKUP_MOUNT="${MOUNT_BASE}/${TARGET_LABEL}"
    BACKUP_DEST="${BACKUP_MOUNT}/backups"

    if mountpoint -q "$BACKUP_MOUNT" 2>/dev/null; then
        verify_mount_source
        log "INFO - $BACKUP_MOUNT is already mounted on the expected device"
        # A dry run must not add a single byte to the drive, even when some other
        # process already has it mounted read-write.
        if [ "$MODE" != "dry-run" ]; then enable_drive_log; fi
        return 0
    fi

    $SUDO mkdir -p "$BACKUP_MOUNT"
    if [ "$MODE" = "dry-run" ]; then
        MOUNT_READ_ONLY=1
        log "INFO - mounting $TARGET_DEVICE read-only at $BACKUP_MOUNT (dry run)"
        if ! $SUDO mount -o ro "$TARGET_DEVICE" "$BACKUP_MOUNT"; then
            die 4 "failed to mount $TARGET_DEVICE read-only at $BACKUP_MOUNT"
        fi
    else
        log "INFO - mounting $TARGET_DEVICE at $BACKUP_MOUNT"
        if ! $SUDO mount "$TARGET_DEVICE" "$BACKUP_MOUNT"; then
            die 4 "failed to mount $TARGET_DEVICE at $BACKUP_MOUNT"
        fi
    fi
    MOUNTED_BY_SCRIPT=1
    verify_mount_source
    if [ "$MODE" != "dry-run" ]; then enable_drive_log; fi
}

# ── filesystem capability ────────────────────────────────────────────────────
# rsync -A and -X against NTFS/exFAT cannot work: ACLs are not stored at all, and
# xattrs exist only when ntfs-3g is mounted with streams_interface=xattr. Passing them
# anyway turns every file into an rc 23 partial transfer and makes any verify pass
# permanently non-empty.
detect_fs_caps() {
    FS_TYPE="$(stat -f -c '%T' "$BACKUP_MOUNT" 2>/dev/null || echo unknown)"
    case "$FS_TYPE" in
        ext2/ext3|ext3|ext4|xfs|btrfs|zfs|jfs|reiserfs|f2fs|unknown) POSIX_META=1 ;;
        *) POSIX_META=0 ;;
    esac
    if [ "$POSIX_META" -eq 0 ]; then
        log "WARN - target filesystem '${FS_TYPE}' cannot store POSIX owner, mode, ACLs or xattrs"
        log "WARN - dropping -A and -X (they would report a partial transfer for every file)"
        log "WARN - a restore from this drive will not reproduce uid/gid, permissions or ACLs"
        log "WARN - treat this drive as a data archive, not a faithful system image"
    fi
}

smart_gate() {
    command -v smartctl >/dev/null 2>&1 || { log "INFO - smartctl not installed; skipping health check"; return 0; }
    local parent health
    parent="$(lsblk -no PKNAME "$TARGET_DEVICE" 2>/dev/null | head -1 | tr -d ' ' || true)"
    if [ -z "$parent" ]; then parent="$(basename "$TARGET_DEVICE")"; fi
    health="$(smartctl -H "/dev/${parent}" 2>/dev/null | awk -F': ' '/overall-health|SMART overall-health/{print $2}' || true)"
    if [ -z "$health" ]; then
        log "INFO - SMART health unavailable for /dev/${parent} (USB bridge); continuing"
        return 0
    fi
    case "$health" in
        PASSED) log "INFO - SMART health /dev/${parent}: PASSED" ;;
        *)
            if [ "$FORCE" -eq 1 ]; then
                log "WARN - SMART health /dev/${parent}: ${health} (continuing because of --force)"
            else
                die 7 "SMART health of /dev/${parent} is '${health}'; use --force to override"
            fi
            ;;
    esac
}

rsync_flags() { # rsync_flags <tree>
    local tree="$1"
    RSYNC_FLAGS=(-aH --numeric-ids --protect-args)
    if [ "$POSIX_META" -eq 1 ]; then
        RSYNC_FLAGS+=(-AX)
    else
        # The target cannot store POSIX owner or mode, so asking rsync to preserve them is
        # what broke incrementals: --link-dest only hardlinks a file rsync judges unchanged,
        # and "unchanged" includes mode/uid/gid whenever -p -o -g are in force. On a fuseblk
        # volume every file reads back root:root 0777, so nothing is ever unchanged, nothing
        # is ever linked, and every run is a full copy. Dropping these is what makes
        # hardlinked increments work on NTFS/exFAT at all.
        RSYNC_FLAGS+=(--no-perms --no-owner --no-group --no-specials --no-devices)
    fi
    if [ "$tree" = "monolith_root" ]; then
        if [ "$CROSS_FS" -eq 0 ]; then RSYNC_FLAGS+=(-x); fi
        # Never copy the backup drive into itself, wherever it happens to be mounted.
        RSYNC_FLAGS+=(--exclude="$BACKUP_MOUNT")
    fi
}

# ── snapshots ────────────────────────────────────────────────────────────────
# Newest-first, skipping incomplete trees: an unfinished snapshot is not restorable
# and must never become a --link-dest, which is how a gap in one run propagates into
# every later run.
complete_snapshots() {
    local d
    if [ ! -d "$BACKUP_DEST" ]; then return 0; fi
    while IFS= read -r d; do
        if [ -z "$d" ]; then continue; fi
        if [ -e "${BACKUP_DEST}/${d}/.incomplete" ]; then continue; fi
        printf '%s\n' "$d"
    done < <(find "$BACKUP_DEST" -maxdepth 1 -mindepth 1 -type d -name 'snapshot-*' -printf '%f\n' 2>/dev/null | sort -r)
}

all_snapshots() {
    if [ ! -d "$BACKUP_DEST" ]; then return 0; fi
    find "$BACKUP_DEST" -maxdepth 1 -mindepth 1 -type d -name 'snapshot-*' -printf '%f\n' 2>/dev/null | sort -r
}

prev_snapshot() { # prev_snapshot <tree> -> path or empty
    local tree="$1" d
    while IFS= read -r d; do
        if [ -z "$d" ]; then continue; fi
        if [ -d "${BACKUP_DEST}/${d}/${tree}" ]; then
            printf '%s' "${BACKUP_DEST}/${d}/${tree}"
            return 0
        fi
    done < <(complete_snapshots)
}

count_snapshots() {
    local n
    if [ ! -d "$BACKUP_DEST" ]; then printf '0'; return 0; fi
    n="$(find "$BACKUP_DEST" -maxdepth 1 -mindepth 1 -type d -name 'snapshot-*' 2>/dev/null | wc -l)"
    printf '%s' "$(( n ))"
}

prune_snapshots() { # prune_snapshots <reason>
    local reason="$1"
    local all=() complete=() victims=() d i

    while IFS= read -r d; do
        if [ -n "$d" ]; then all+=("$d"); fi
    done < <(all_snapshots)

    # Incomplete snapshots first: not restorable, not a link target, pure waste -- but never
    # the one this run just created. Discarding it here, in the same run that wrote it, threw
    # away 765.9 GiB and ten hours on 2026-12-11 ("kept but marked PARTIAL" followed half a
    # second later by its own deletion). A later run may prune it; this one may not.
    local protect="${SNAPSHOT_DIR:-}"
    for d in "${all[@]}"; do
        if [ -n "$protect" ] && [ "${BACKUP_DEST}/${d}" = "$protect" ]; then continue; fi
        if [ -e "${BACKUP_DEST}/${d}/.incomplete" ]; then victims+=("$d"); fi
    done
    for d in "${all[@]}"; do
        if [ ! -e "${BACKUP_DEST}/${d}/.incomplete" ]; then complete+=("$d"); fi
    done
    for (( i = MAX_SNAPSHOTS; i < ${#complete[@]}; i++ )); do
        victims+=("${complete[$i]}")
    done

    if [ "${#victims[@]}" -eq 0 ]; then
        log "INFO - nothing to prune (${reason}; ${#complete[@]} complete snapshots, keep ${MAX_SNAPSHOTS})"
        return 0
    fi
    for d in "${victims[@]}"; do
        case "$d" in
            snapshot-*) ;;
            *) log "WARN - refusing to remove unexpected entry: ${d}"; continue ;;
        esac
        log "INFO - pruning ${d} (${reason})"
        rm -rf -- "${BACKUP_DEST:?}/${d}"
    done
}

# ── estimation ───────────────────────────────────────────────────────────────
# The dry run's destination is the previous snapshot. That makes rsync answer the same
# question --link-dest answers during the real run, so the itemised set is exactly
# what would be copied, and nothing is written anywhere.
# Byte accounting: with -H a hardlinked sibling is itemised as `hf`, not `>f`, so
# summing %l over `>f` only gives the inode-deduped figure for free -- no per-file stat.
estimate_tree() { # estimate_tree <tree> <src> <excl> <prev|""> <outdir>
    local tree="$1" src="$2" excl="$3" prev="$4" outdir="$5"
    local itemized="${outdir}/${tree}.itemized"
    local list="${outdir}/${tree}.transfers"
    local rc=0

    # The estimate must ask the same question the real run asks, so it uses the same flag set
    # (including -x for the root leg). Comparing against a target that cannot store the
    # metadata rsync is told to preserve made every file look changed while reporting zero
    # bytes to move: the pre-flight once passed with 196 GiB to spare on a copy that filled
    # the drive. Same flags in, honest estimate out.
    rsync_flags "$tree"

    if [ -n "$prev" ] && [ -d "$prev" ]; then
        set +e
        rsync -n "${RSYNC_FLAGS[@]}" --delete --delete-excluded --exclude-from="$excl" \
              --protect-args --itemize-changes --out-format='%i|%l|%n' \
              "$src/" "$prev/" > "$itemized" 2> "${outdir}/${tree}.err"
        rc=$?
        set -e
        case "$rc" in
            0|23|24) ;;
            *) die 5 "dry run of ${tree} failed with rsync rc ${rc} (see ${outdir}/${tree}.err)" ;;
        esac

        awk -v listout="$list" '
            {
                i = index($0, "|"); if (i == 0) next
                flags = substr($0, 1, i - 1)
                rest  = substr($0, i + 1)
                j = index(rest, "|"); if (j == 0) next
                len   = substr(rest, 1, j - 1) + 0
                path  = substr(rest, j + 1)
                if (flags !~ /^[*<>ch.][fdLD.]/) next
                if (flags ~ /^>f/) {
                    transferred++; bytes += len
                    if (flags ~ /^>f[+]{9}$/) created++
                    print len "\t" path >> listout
                } else if (flags ~ /^hf/) {
                    hardlinks++
                } else if (flags ~ /^\*deleting/) {
                    deleted++
                } else if (flags ~ /^cd/) {
                    newdirs++
                } else if (flags ~ /^cL/) {
                    newlinks++
                } else {
                    metadata++
                }
            }
            END {
                printf "transferred=%d\ncreated=%d\nhardlinks=%d\ndeleted=%d\nnewdirs=%d\nnewlinks=%d\nmetadata=%d\nbytes=%d\n",
                    transferred, created, hardlinks, deleted, newdirs, newlinks, metadata, bytes
            }' "$itemized" > "${outdir}/${tree}.counts"
        printf 'mode=incremental\n' >> "${outdir}/${tree}.counts"
    else
        # No usable previous snapshot: this run costs the whole tree. --stats is used
        # instead of a full itemisation, which on a multi-million-file tree would be a
        # multi-gigabyte temporary file.
        mkdir -p "${outdir}/empty-${tree}"
        set +e
        rsync -n "${RSYNC_FLAGS[@]}" --stats --exclude-from="$excl" --protect-args \
              "$src/" "${outdir}/empty-${tree}/" > "${outdir}/${tree}.stats" 2>&1
        rc=$?
        set -e
        case "$rc" in
            0|23|24) ;;
            *) die 5 "full-copy estimate of ${tree} failed with rsync rc ${rc}" ;;
        esac
        : > "$list"
        awk '
            /^Number of files:/ {
                if (match($0, /reg: [0-9,]+/)) { s = substr($0, RSTART + 5, RLENGTH - 5); gsub(/,/, "", s) }
                if (match($0, /dir: [0-9,]+/)) { d = substr($0, RSTART + 5, RLENGTH - 5); gsub(/,/, "", d) }
            }
            /^Total file size:/ {
                # ": " + digits/commas + " bytes" is 8 + L characters, so RLENGTH - 8 is the
                # number exactly. This was RLENGTH - 9, which silently dropped the last digit
                # and under-reported every full copy by a factor of ten -- invisible until now
                # because a full copy was only estimated when no previous snapshot existed.
                if (match($0, /: [0-9,]+ bytes/)) { b = substr($0, RSTART + 2, RLENGTH - 8); gsub(/,/, "", b) }
            }
            END {
                printf "transferred=%d\ncreated=%d\nhardlinks=0\ndeleted=0\nnewdirs=%d\nnewlinks=0\nmetadata=0\nbytes=%d\n",
                    s, s, d, b
            }' "${outdir}/${tree}.stats" > "${outdir}/${tree}.counts"
        printf 'mode=full\n' >> "${outdir}/${tree}.counts"
    fi
}

read_estimate() { # read_estimate <counts-file> <key>
    awk -F= -v k="$2" '$1 == k { print $2; exit }' "$1"
}

# ── dry run ──────────────────────────────────────────────────────────────────
dry_run_report() {
    local last_good="$1"
    local outdir
    outdir="$(mktemp -d /tmp/tt-bak-v3.XXXXXX)"

    local tree src excl prev counts
    local total_bytes=0 total_changed=0 total_new=0 total_deleted=0

    say ""
    say "== dry run: ${TARGET_LABEL} (${TARGET_DEVICE}, ${TARGET_SIZE}, ${FS_TYPE}) =="
    say ""

    for tree in ai_storage monolith_root; do
        case "$tree" in
            ai_storage)    src="$AI_STORAGE_SOURCE";    excl="$AI_EXCLUDE_FILE" ;;
            *)             src="$MONOLITH_ROOT_SOURCE"; excl="$MONOLITH_EXCLUDE_FILE" ;;
        esac
        prev="$(prev_snapshot "$tree")"
        log "INFO - estimating ${tree} (source ${src}, link-dest ${prev:-none})"

        counts="${outdir}/${tree}.counts"
        estimate_tree "$tree" "$src" "$excl" "$prev" "$outdir"

        local emode transferred created hardlinks deleted bytes
        emode="$(read_estimate "$counts" mode)"
        transferred="$(read_estimate "$counts" transferred)"
        created="$(read_estimate "$counts" created)"
        hardlinks="$(read_estimate "$counts" hardlinks)"
        deleted="$(read_estimate "$counts" deleted)"
        bytes="$(read_estimate "$counts" bytes)"
        transferred="${transferred:-0}"; created="${created:-0}"
        hardlinks="${hardlinks:-0}"; deleted="${deleted:-0}"; bytes="${bytes:-0}"

        say "== ${tree} =="
        if [ "$emode" = "full" ]; then
            say "  NO PREVIOUS SNAPSHOT -> FULL COPY"
            say "  files to write : ${transferred}"
            say "  bytes to write : $(hr "$bytes")"
        else
            say "  changed files  : ${transferred}  (${created} new)"
            say "  hardlinks      : ${hardlinks}"
            say "  removed at src : ${deleted}"
            say "  bytes to write : $(hr "$bytes")"
        fi
        if [ -s "${outdir}/${tree}.transfers" ]; then
            say "  largest changed paths:"
            # sed, not head: under `set -o pipefail`, head exiting after 5 lines gives
            # sort a SIGPIPE (141) which pipefail turns into an errexit that kills the run.
            sort -rn "${outdir}/${tree}.transfers" | sed -n '1,5p' |
            while IFS=$'\t' read -r len path; do
                # say, not printf: this list is the actionable part of the report and must
                # land in the log, not only on the console.
                say "    $(printf '%10s' "$(hr "$len")")  ${path}"
            done
        fi
        say ""

        total_bytes=$(( total_bytes + bytes ))
        total_changed=$(( total_changed + transferred ))
        total_new=$(( total_new + created ))
        total_deleted=$(( total_deleted + deleted ))

        if [ "$deleted" -gt 0 ]; then
            log "WARN - ${deleted} paths in the previous ${tree} snapshot are missing from the source"
            log "WARN - if ${src} is not mounted, stop now: the snapshot would record an empty tree"
        fi
    done

    local slack required available
    slack=$(( total_bytes * SLACK_PCT / 100 ))
    required=$(( total_bytes + slack ))
    available=$(( FREE_BEFORE - RESERVE_BYTES ))
    if [ "$available" -lt 0 ]; then available=0; fi

    say "== verdict =="
    say "  total to write : $(hr "$total_bytes")  (+${SLACK_PCT}% = $(hr "$required"))"
    say "  changed files  : ${total_changed}  (${total_new} new)"
    say "  free on drive  : $(hr "$FREE_BEFORE")   reserve $(hr "$RESERVE_BYTES")   available $(hr "$available")"
    say ""

    if [ "$required" -le "$available" ]; then
        say "VERDICT: PASS - the copy fits, $(hr $(( available - required ))) to spare"
    else
        say "VERDICT: FAIL - $(hr "$required") required exceeds $(hr "$available") available"
        say "  this run would stop part-way with the drive full"
        say "  options:"
        say "    1. use a drive with more room (see --list)"
        if [ "$ESTIMATE_PRUNE_FREED" -eq 0 ]; then
            say "    2. --estimate-prune-freed to measure what pruning the oldest snapshot frees"
        fi
        say "    3. exclude more of the largest changed paths listed above"
        FINAL_STATUS="ABORTED"; FINAL_REASON="INSUFFICIENT_SPACE"; FINAL_CODE=2
        write_summary
        rm -rf -- "$outdir"
        exit 2
    fi

    local now_snaps
    now_snaps="$(count_snapshots)"
    if [ "$now_snaps" -ge "$MAX_SNAPSHOTS" ]; then
        say ""
        say "note: ${now_snaps} snapshots exist, retention is ${MAX_SNAPSHOTS}"
        if [ "$PRUNE_FIRST" -eq 1 ]; then
            say "      --prune-first would remove $(( now_snaps - MAX_SNAPSHOTS )) before copying"
        else
            say "      pruning happens AFTER the copy, so peak usage is $(( MAX_SNAPSHOTS + 1 )) snapshots"
            say "      use --prune-first to lower the peak"
        fi
        if [ "$ESTIMATE_PRUNE_FREED" -eq 1 ]; then
            local oldest freed
            oldest="$(complete_snapshots | tail -1)"
            if [ -n "$oldest" ]; then
                say "      measuring ${oldest} (reads the whole snapshot; slow)..."
                freed="$(du -sb -- "${BACKUP_DEST}/${oldest}" 2>/dev/null | cut -f1 || echo 0)"
                say "      pruning ${oldest} would free up to $(hr "${freed:-0}") (upper bound)"
            fi
        fi
    fi

    say ""
    say "DRY RUN COMPLETE - nothing was written to ${BACKUP_MOUNT}"
    rm -rf -- "$outdir"
}

# ── the real run ─────────────────────────────────────────────────────────────
rsync_leg() { # rsync_leg <tree> <src> <excl> <dest> <prev|"">; sets LEG_RC
    local tree="$1" src="$2" excl="$3" dest="$4" prev="$5"
    rsync_flags "$tree"

    local args=("${RSYNC_FLAGS[@]}" --delete --delete-excluded --exclude-from="$excl")
    if [ -n "$prev" ] && [ -d "$prev" ]; then args+=(--link-dest="$prev"); fi

    log "INFO - rsync ${tree}: ${src} -> ${dest} (link-dest: ${prev:-none})"
    set +e
    rsync "${args[@]}" "$src/" "$dest/" 2>&1 | tee -a "${LOG_DRIVE_DETAIL:-/dev/null}" >> "$LOG_HOST_DETAIL"
    LEG_RC=${PIPESTATUS[0]}
    set -e

    case "$LEG_RC" in
        0)  log "INFO - ${tree}: rsync clean" ;;
        23) log "WARN - ${tree}: rsync rc 23 - some files could not be transferred (partial)" ;;
        24) log "WARN - ${tree}: rsync rc 24 - source files vanished during the copy" ;;
        *)  log "ERROR - ${tree}: rsync rc ${LEG_RC}" ;;
    esac
}

# Verification must ask the same question the copy answered, so it now uses the same flag
# set the copy used, -x and the backup-mount exclusion included. It did not, and that failed
# in both directions. Dropping -o/-g/-p made it blind to the metadata mismatch that forced
# every file to be re-copied (it reported a re-copied leg as nearly clean). Dropping -x made
# it walk into /boot/efi and /gallery -- filesystems the copy had correctly skipped -- and
# report 644,580 files missing from a snapshot that verifies clean with the copy's own flags.
# Kept in step, a difference here means a real difference.
verify_leg() { # verify_leg <tree> <src> <excl> <dest>; sets VERIFY_REMAINING
    local tree="$1" src="$2" excl="$3" dest="$4"
    local tmp
    tmp="$(mktemp)"
    rsync_flags "$tree"
    set +e
    rsync -n "${RSYNC_FLAGS[@]}" --exclude-from="$excl" --protect-args \
          --itemize-changes --out-format='%i|%l|%n' "$src/" "$dest/" > "$tmp" 2>&1
    set -e
    VERIFY_REMAINING="$(awk '
        { i = index($0, "|"); if (i == 0) next
          f = substr($0, 1, i - 1)
          if (f ~ /^>f/) n++ }
        END { print n + 0 }' "$tmp")"
    if [ "$VERIFY_REMAINING" -gt 0 ]; then
        log "WARN - ${tree}: verification found ${VERIFY_REMAINING} files that would still transfer"
        sed -n '1,5p' "$tmp" | while IFS= read -r l; do log "    ${l}"; done
    else
        log "INFO - ${tree}: verification clean"
    fi
    rm -f -- "$tmp"
}

manifest_write() { # manifest_write <verify_ai> <verify_root> <last_good>
    local v_ai="$1" v_root="$2" last_good="$3" excl_sha
    excl_sha="$(cat "$AI_EXCLUDE_FILE" "$MONOLITH_EXCLUDE_FILE" 2>/dev/null | sha256sum | cut -c1-16)"
    if ! {
        printf '{\n'
        printf '  "script": "backup-to-external-v3.sh",\n'
        printf '  "created": "%s",\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')"
        printf '  "label": "%s",\n' "$TARGET_LABEL"
        printf '  "device": "%s",\n' "$TARGET_DEVICE"
        printf '  "fs": "%s",\n' "$FS_TYPE"
        printf '  "posix_metadata": %s,\n' "$([ "$POSIX_META" -eq 1 ] && echo true || echo false)"
        printf '  "excludes_sha256_16": "%s",\n' "$excl_sha"
        printf '  "mode": "%s",\n' "${RUN_MODE_LABEL:-unknown}"
        printf '  "previous_good_backup": "%s",\n' "${last_good:-none}"
        printf '  "ai_storage_rc": "%s",\n' "$RC_AI"
        printf '  "monolith_root_rc": "%s",\n' "$RC_ROOT"
        printf '  "status": "%s",\n' "${FINAL_STATUS}"
        printf '  "verify_remaining": { "ai_storage": %s, "monolith_root": %s },\n' "${v_ai:-0}" "${v_root:-0}"
        printf '  "free_at_copy_start_bytes": %s,\n' "${FREE_AT_COPY_START:-0}"
        printf '  "free_after_bytes": %s,\n' "${FREE_AFTER:-0}"
        printf '  "snapshot_size_apparent": "%s"\n' "${SNAPSHOT_SIZE:-?}"
        printf '}\n'
    } > "${SNAPSHOT_DIR}/MANIFEST.json" 2>/dev/null; then
        log "WARN - could not write MANIFEST.json"
    fi
}

prune_drive_logs() {
    local dir="${BACKUP_MOUNT}/logs" count
    if [ -d "$dir" ]; then
        count="$(find "$dir" -maxdepth 1 -type f -name 'backup-to-external*.log' 2>/dev/null | wc -l)"
        if [ "$count" -gt "$LOG_RETAIN" ]; then
            find "$dir" -maxdepth 1 -type f -name 'backup-to-external*.log' -printf '%T@ %p\n' 2>/dev/null |
                sort -n | sed -n "1,$(( count - LOG_RETAIN ))p" | cut -d' ' -f2- |
                while IFS= read -r old; do
                    if [ -n "$old" ]; then
                        rm -f -- "$old"
                        log "INFO - removed old detail log $(basename "$old")"
                    fi
                done
        fi
    fi
}

# Cheap upper bound on what a full copy would write: the used bytes of each source filesystem.
# Not a prediction of the delta -- that is what --dry-run is for -- but a ceiling that a full
# copy cannot exceed without also filling the source.
source_ceiling_bytes() {
    local a b
    a="$(df -B1 --output=used "$AI_STORAGE_SOURCE" 2>/dev/null | tail -1 | tr -d ' ')"
    b="$(df -B1 --output=used "$MONOLITH_ROOT_SOURCE" 2>/dev/null | tail -1 | tr -d ' ')"
    printf '%s' "$(( ${a:-0} + ${b:-0} ))"
}

run_backup() {
    local last_good="$1"
    local prev_ai prev_root n base

    prev_ai="$(prev_snapshot ai_storage)"
    prev_root="$(prev_snapshot monolith_root)"
    RUN_MODE_LABEL="incremental"
    if [ -z "$prev_ai" ] && [ -z "$prev_root" ]; then RUN_MODE_LABEL="full"; fi

    if ! mkdir -p "$BACKUP_DEST"; then die 2 "cannot create $BACKUP_DEST"; fi

    # Refuse a run that cannot fit, before creating anything. Checked before a snapshot
    # directory exists so a refusal leaves no litter, and before --prune-first so it is
    # deliberately conservative. This is the cheap backstop for the failure the detailed
    # pre-flight missed: on 2026-12-11 it promised 352 GiB, the copy needed ~766 GiB, and the
    # drive filled nine hours in. A full run must fit; an incremental one gets a loud note
    # rather than a refusal, because only --dry-run can predict a believable delta.
    local free_now src_ceiling avail need
    free_now="$(df -B1 --output=avail "$BACKUP_MOUNT" | tail -1 | tr -d ' ')"
    src_ceiling="$(source_ceiling_bytes)"
    avail=$(( free_now - RESERVE_BYTES ))
    need=$(( src_ceiling * (100 + SLACK_PCT) / 100 ))
    if [ "$RUN_MODE_LABEL" = "full" ]; then
        if [ "$avail" -lt "$need" ]; then
            die 2 "full copy needs ~$(hr "$need") (source ceiling $(hr "$src_ceiling") +${SLACK_PCT}%) but only $(hr "$avail") is free above the $(hr "$RESERVE_BYTES") reserve"
        fi
        log "INFO - full-copy space check passed: need ~$(hr "$need"), available $(hr "$avail")"
    else
        log "INFO - incremental run: source ceiling $(hr "$src_ceiling") (worst case only), available $(hr "$avail")"
        log "INFO - run --dry-run to predict the actual delta before committing to a long copy"
    fi

    if [ "$PRUNE_FIRST" -eq 1 ]; then
        log "=========================================="
        log "Pruning before the copy (peak = ${MAX_SNAPSHOTS} snapshots)"
        log "=========================================="
        prune_snapshots "prune-first"
    fi

    # Unique destination: two runs in the same second must never share a path.
    base="${BACKUP_DEST}/snapshot-${RUN_TS}"
    SNAPSHOT_DIR="$base"
    n=1
    while [ -e "$SNAPSHOT_DIR" ]; do
        n=$(( n + 1 ))
        SNAPSHOT_DIR="${base}-${n}"
    done

    if ! mkdir -p "${SNAPSHOT_DIR}/ai_storage" "${SNAPSHOT_DIR}/monolith_root"; then
        die 2 "cannot create snapshot directory ${SNAPSHOT_DIR}"
    fi
    : > "${SNAPSHOT_DIR}/.incomplete"
    log "INFO - created snapshot: ${SNAPSHOT_DIR} (marked incomplete)"

    FREE_AT_COPY_START="$(df -B1 --output=avail "$BACKUP_MOUNT" | tail -1 | tr -d ' ')"

    log "=========================================="
    log "Backing up ai_storage"
    log "=========================================="
    rsync_leg ai_storage "$AI_STORAGE_SOURCE" "$AI_EXCLUDE_FILE" "${SNAPSHOT_DIR}/ai_storage" "$prev_ai"
    RC_AI="$LEG_RC"

    log "=========================================="
    log "Backing up monolith_root"
    log "=========================================="
    rsync_leg monolith_root "$MONOLITH_ROOT_SOURCE" "$MONOLITH_EXCLUDE_FILE" "${SNAPSHOT_DIR}/monolith_root" "$prev_root"
    RC_ROOT="$LEG_RC"

    local fatal=0
    case "$RC_AI" in 11|12|13|30) fatal=1 ;; esac
    case "$RC_ROOT" in 11|12|13|30) fatal=1 ;; esac
    if [ "$fatal" -eq 1 ]; then
        die 5 "rsync failed fatally (AI:$RC_AI ROOT:$RC_ROOT); snapshot left marked incomplete"
    fi

    log "=========================================="
    log "Verifying"
    log "=========================================="
    verify_leg ai_storage "$AI_STORAGE_SOURCE" "$AI_EXCLUDE_FILE" "${SNAPSHOT_DIR}/ai_storage"
    local v_ai="$VERIFY_REMAINING"
    verify_leg monolith_root "$MONOLITH_ROOT_SOURCE" "$MONOLITH_EXCLUDE_FILE" "${SNAPSHOT_DIR}/monolith_root"
    local v_root="$VERIFY_REMAINING"

    SNAPSHOT_SIZE="$(du -sh "$SNAPSHOT_DIR" 2>/dev/null | cut -f1 || true)"
    SNAPSHOT_SIZE="${SNAPSHOT_SIZE:-?}"

    # Structural completeness is decided by the copy, not by the verifier. These are two
    # different questions and conflating them was a defect with teeth:
    #
    #   * "the copy was cut short" -- a leg that failed to transfer files. This tree must
    #     never become a --link-dest, because a gap in it propagates into every later run.
    #   * "files changed while we read them" -- inevitable on a live system. A running
    #     MariaDB under ai_storage rewrites its InnoDB pages throughout the copy, so
    #     verification can never reach zero and re-checking an hour later gives a different
    #     number (154, then 190). That is churn, not a gap.
    #
    # Treating churn as incompleteness meant the snapshot was never a link target, so every
    # run re-copied everything -- 820.9 GiB each time -- forever. rc 0 means the leg copied
    # what it was asked to; rc 24 means source files vanished mid-copy, which is churn too.
    # rc 23 means files genuinely could not be transferred, and only that leaves the tree
    # unfinished (a fatal rc has already exited with code 5 above).
    local struct_ok=1 churn=0
    case "$RC_AI"   in 0) ;; 24) churn=1 ;; *) struct_ok=0 ;; esac
    case "$RC_ROOT" in 0) ;; 24) churn=1 ;; *) struct_ok=0 ;; esac
    if [ "$v_ai" -gt 0 ] || [ "$v_root" -gt 0 ]; then churn=1; fi

    if [ "$struct_ok" -eq 1 ]; then
        rm -f -- "${SNAPSHOT_DIR}/.incomplete"
        rm -rf -- "${BACKUP_DEST}/latest"
        mkdir -p "${BACKUP_DEST}/latest"
        ln -s "${SNAPSHOT_DIR}/ai_storage"    "${BACKUP_DEST}/latest/ai_storage"
        ln -s "${SNAPSHOT_DIR}/monolith_root" "${BACKUP_DEST}/latest/monolith_root"
        log "INFO - completion marker cleared: snapshot is complete"
        log "INFO - latest -> ${SNAPSHOT_DIR}"
        if [ "$churn" -eq 1 ]; then
            log "WARN - ${v_ai} ai_storage and ${v_root} monolith_root files differ at verification time"
            log "WARN - those changed while being read (live databases, logs): churn, not gaps"
            log "WARN - recorded in MANIFEST.json; the snapshot is a valid link target and a changed file is re-copied next run"
        fi
        FINAL_STATUS="SUCCESS"
        FINAL_REASON=""
        FINAL_CODE=0
    else
        log "ERROR - snapshot kept but marked PARTIAL: a copy leg did not complete (AI:${RC_AI} ROOT:${RC_ROOT})"
        FINAL_STATUS="PARTIAL"
        FINAL_REASON="copy leg incomplete (AI:${RC_AI} ROOT:${RC_ROOT}); verification found ${v_ai} and ${v_root} remaining transfers"
        FINAL_CODE=5
        # The marker stays: this tree is not a link target and not a restore point.
    fi

    # Free space before and after pruning are different numbers, and only the first one is the
    # cost of the copy. Reporting the pre-prune value as "free after" made a 21%-free drive
    # look permanently full and sent everyone hunting a disk-capacity emergency.
    FREE_AFTER_PRE_PRUNE="$(df -B1 --output=avail "$BACKUP_MOUNT" | tail -1 | tr -d ' ')"
    FREE_AFTER="$FREE_AFTER_PRE_PRUNE"
    manifest_write "$v_ai" "$v_root" "$last_good"

    prune_snapshots "retention ${MAX_SNAPSHOTS}"
    prune_drive_logs

    FREE_AFTER="$(df -B1 --output=avail "$BACKUP_MOUNT" | tail -1 | tr -d ' ')"
    TOTAL_SNAPSHOTS="$(count_snapshots)"
    if [ -n "$FREE_AT_COPY_START" ] && [ -n "$FREE_AFTER_PRE_PRUNE" ]; then
        COST_BYTES=$(( FREE_AT_COPY_START - FREE_AFTER_PRE_PRUNE ))
        if [ "$COST_BYTES" -lt 0 ]; then COST_BYTES=0; fi
    fi
    if [ -n "$FREE_AFTER" ] && [ -n "$FREE_AFTER_PRE_PRUNE" ]; then
        RECLAIMED_BYTES=$(( FREE_AFTER - FREE_AFTER_PRE_PRUNE ))
        if [ "$RECLAIMED_BYTES" -lt 0 ]; then RECLAIMED_BYTES=0; fi
    fi

    log "=========================================="
    log "Backup Summary"
    log "=========================================="
    log "Snapshot: ${SNAPSHOT_DIR}"
    log "Snapshot size (apparent, all links): ${SNAPSHOT_SIZE}"
    log "Cost of this run: $(hr "${COST_BYTES:-0}")"
    if [ -n "$RECLAIMED_BYTES" ]; then
        log "Reclaimed by prune: $(hr "$RECLAIMED_BYTES")"
    fi
    log "Total snapshots: ${TOTAL_SNAPSHOTS}"
    log "Free after: $(hr "${FREE_AFTER:-0}")"
    log "Status: ${FINAL_STATUS}"
    if [ "$FINAL_STATUS" = "SUCCESS" ]; then
        log "Backup completed successfully"
    elif [ "$FINAL_STATUS" = "PARTIAL" ]; then
        log "Backup incomplete: snapshot is marked partial and will not be used as a link target"
    else
        log "Backup ${FINAL_STATUS}: ${FINAL_REASON}"
    fi
    write_summary
    exit "$FINAL_CODE"
}

# ── retroactive exclusion ────────────────────────────────────────────────────
# Remove named paths from every snapshot, so a new exclusion can be applied to backups
# taken before it existed.
prune_paths() { # prune_paths <0|1 apply> <relpath>...
    local apply="$1"; shift
    local -a snaps=() targets=()
    local d rel tree snap p line inode size n_here
    local nfiles=0 tot=0 uniq=0
    local -A seen_inode=()

    while IFS= read -r d; do
        if [ -n "$d" ]; then snaps+=("$d"); fi
    done < <(all_snapshots)
    if [ "${#snaps[@]}" -eq 0 ]; then
        log "INFO - no snapshots on ${TARGET_LABEL}; nothing to prune"
        return 0
    fi

    for rel in "$@"; do
        case "$rel" in
            ''|/*|.|..|*..*) die 3 "prune path must be relative and must not contain '..': '${rel}'" ;;
        esac
        while [ "${rel%/}" != "$rel" ]; do rel="${rel%/}"; done
        if [ -z "$rel" ]; then die 3 "prune path is empty after trimming"; fi
        targets+=("$rel")
    done
    if [ "${#targets[@]}" -eq 0 ]; then die 3 "--prune-path needs at least one path"; fi

    say ""
    say "== retroactive exclusion on ${TARGET_LABEL} (${TARGET_DEVICE}) =="
    if [ "$apply" -eq 1 ]; then
        say "  mode      : APPLY - matching files will be deleted"
    else
        say "  mode      : DRY RUN - nothing will be deleted"
    fi
    say "  snapshots : ${#snaps[@]}"
    for rel in "${targets[@]}"; do say "  path      : ${rel}"; done
    say ""

    # Measure first: space only returns when the last hardlink is gone, so each inode is
    # counted once across all snapshots rather than once per snapshot.
    for tree in ai_storage monolith_root; do
        for snap in "${snaps[@]}"; do
            for rel in "${targets[@]}"; do
                p="${BACKUP_DEST}/${snap}/${tree}/${rel}"
                if [ ! -e "$p" ]; then continue; fi
                n_here=0
                while IFS= read -r line; do
                    inode="${line%% *}"; size="${line#* }"
                    n_here=$(( n_here + 1 ))
                    nfiles=$(( nfiles + 1 ))
                    tot=$(( tot + size ))
                    if [ -z "${seen_inode[$inode]:-}" ]; then
                        seen_inode[$inode]=1
                        uniq=$(( uniq + size ))
                    fi
                done < <(find "$p" -type f -printf '%i %s\n' 2>/dev/null)
                say "  present   : ${snap}/${tree}/${rel}  (${n_here} files)"
            done
        done
    done

    if [ "$nfiles" -eq 0 ]; then
        say ""
        say "No matching paths in any snapshot. Nothing to do."
        return 0
    fi

    say ""
    say "  files matching     : ${nfiles}"
    say "  summed per snapshot: $(hr "$tot")"
    say "  unique on disk     : $(hr "$uniq")   <- what deleting actually frees"

    if [ "$apply" -ne 1 ]; then
        say ""
        say "DRY RUN - nothing deleted. Re-run with --apply to delete these paths."
        say "Snapshots stop being point-in-time once this has run."
        return 0
    fi

    say ""
    for tree in ai_storage monolith_root; do
        for snap in "${snaps[@]}"; do
            for rel in "${targets[@]}"; do
                p="${BACKUP_DEST}/${snap}/${tree}/${rel}"
                if [ ! -e "$p" ]; then continue; fi
                case "$p" in
                    "${BACKUP_DEST}"/*) ;;
                    *) die 3 "refusing to remove ${p}: outside ${BACKUP_DEST}" ;;
                esac
                log "INFO - removing ${p}"
                rm -rf -- "$p"
            done
        done
    done

    local free_now
    free_now="$(df -B1 --output=avail "$BACKUP_MOUNT" | tail -1 | tr -d ' ')"
    say "Deleted. Free on ${TARGET_LABEL} now: $(hr "$free_now")"
}

# ── main ─────────────────────────────────────────────────────────────────────
main() {
    # --help first: it must work for a user who has no sudo at all.
    local a
    for a in "$@"; do
        case "$a" in
            -h|--help) usage; NO_SUMMARY=1; exit 0 ;;
        esac
    done

    parse_args "$@"

    if [ ! -r "$HISTORY_LOG" ]; then
        say "WARN - ${HISTORY_LOG} is not readable; last-good dates will read as never"
        say "WARN - re-run with sudo to see them"
    fi

    # list/recommend are read-only queries: no banner, and --recommend's stdout is
    # only the label, so both are usable in a pipe or a command substitution.
    case "$MODE" in
        list)
            NO_SUMMARY=1
            load_candidates
            if [ "${#CAND_LABELS[@]}" -eq 0 ]; then print_no_device; exit 1; fi
            print_table
            say "RECOMMENDED: $(recommended_label)  (oldest last successful backup)"
            exit 0
            ;;
        recommend)
            # Only the label goes to stdout, so this is usable in a command substitution.
            # Everything else main() logs goes to the host detail log only.
            NO_SUMMARY=1
            load_candidates
            if [ "${#CAND_LABELS[@]}" -eq 0 ]; then print_no_device; exit 1; fi
            printf '%s\n' "$(recommended_label)"
            exit 0
            ;;
    esac

    log "=========================================="
    log "External Disk Backup v3 - mode: ${MODE}"
    log "=========================================="
    log "INFO - script: $0"
    log "INFO - user: $(id -un) (uid $(id -u))"
    log "INFO - label pattern: ${BACKUP_LABEL_REGEX}"
    log "INFO - history log: ${HISTORY_LOG}"
    log "INFO - host detail log: ${LOG_HOST_DETAIL}"

    select_target

    # Every mode that reaches this point touches the drive or the root-only log
    # directory, so this is the privilege gate.
    #
    # It sits AFTER selection deliberately: "no drive attached" and "which drive is due"
    # must answer without sudo (those are the diagnostics you need when the elevated path
    # is what is broken), and a run that is about to abort should not prompt for a
    # password first.
    #
    # It must also sit BEFORE the lock. The lock lives in /run/lock, which only root can
    # create a file in, so taking it first made every run as a normal user die with exit 6
    # "cannot open lock file" before it could ever escalate -- defeating the gate for
    # exactly the users it exists for. --dry-run hid this, because dry-run skips the lock.
    ensure_root "$@"
    ensure_log_dir

    if [ "$MODE" = "run" ] || [ "$MODE" = "prune" ]; then
        mkdir -p "$(dirname "$LOCK_FILE")" 2>/dev/null || true
        exec 9>"$LOCK_FILE" || die 6 "cannot open lock file ${LOCK_FILE}"
        if ! flock -n 9; then die 6 "another v3 run holds ${LOCK_FILE}"; fi
        HAVE_LOCK=1
    fi

    mount_target
    detect_fs_caps
    if [ "$MODE" = "run" ]; then smart_gate; fi

    if [ "$MODE" = "prune" ]; then
        prune_paths "$PRUNE_APPLY" "${PRUNE_PATHS[@]}"
        FINAL_STATUS="PRUNED"
        FINAL_REASON="retroactive exclusion"
        FINAL_CODE=0
        write_summary
        exit 0
    fi

    local p
    for p in "$AI_STORAGE_SOURCE" "$MONOLITH_ROOT_SOURCE"; do
        if [ ! -d "$p" ]; then die 7 "source directory does not exist: ${p}"; fi
    done
    if ! mountpoint -q "$AI_STORAGE_SOURCE" 2>/dev/null; then
        log "WARN - ${AI_STORAGE_SOURCE} is not a mountpoint; the estimate may be of an empty directory"
    fi

    # ── confirm the log's claim against the device ───────────────────────────
    local log_snap log_ts note last_good newest
    log_snap="$(rec_field "$TARGET_LABEL" 3)"
    log_ts="$(rec_field "$TARGET_LABEL" 2)"
    note="$(rec_field "$TARGET_LABEL" 5)"
    if [ -n "$note" ]; then log "WARN - history note: ${note}"; fi

    last_good=""
    if [ -n "$log_snap" ]; then
        if [ -d "$log_snap" ]; then
            last_good="$log_ts"
            log "INFO - last successful backup for ${TARGET_LABEL} confirmed on device: ${log_snap}"
        else
            newest="$(complete_snapshots | sed -n '1p')"
            if [ -n "$newest" ]; then
                last_good="${newest#snapshot-}"
                last_good="${last_good//_/ }"
            fi
            log "WARN - history names ${log_snap} but it is not on this device"
            log "WARN - using the newest snapshot actually present: ${newest:-none}"
        fi
    else
        log "INFO - no successful backup on record for ${TARGET_LABEL}"
    fi

    FREE_BEFORE="$(df -B1 --output=avail "$BACKUP_MOUNT" | tail -1 | tr -d ' ')"
    log "INFO - drive ${TARGET_LABEL} (${TARGET_DEVICE}, ${TARGET_SIZE}, ${FS_TYPE}): $(hr "$FREE_BEFORE") free"
    if [ -n "$last_good" ]; then
        log "INFO - last good backup: ${last_good} ($(age_days "$last_good") days old)"
    else
        log "INFO - last good backup: never"
    fi
    TOTAL_SNAPSHOTS="$(count_snapshots)"

    if [ "$MODE" = "dry-run" ]; then
        dry_run_report "$last_good"
        FINAL_STATUS="DRYRUN"
        FINAL_REASON="estimate only, nothing written"
        FINAL_CODE=0
        write_summary
        exit 0
    fi

    run_backup "$last_good"
}

# Sourcing this file (tests/tt-ext-bak/test_backup_plan.sh) must define the functions
# without starting a backup.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    main "$@"
fi
