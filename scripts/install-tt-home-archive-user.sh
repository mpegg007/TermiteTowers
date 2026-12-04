#!/usr/bin/env bash
# TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  %
#  %ccm_git_repo: TermiteTowers %
#  %ccm_git_branch: dev1 %
#  %ccm_git_object_id: scripts/install-tt-home-archive-user.sh@238 %
#  %ccm_git_author: mpegg %
#  %ccm_git_author_email: mpegg@hotmail.com %
#  %ccm_git_blob_sha: bf1d76d0e614190c04c0476f9624442675bb5f69 %
#  %ccm_git_commit_id: 6af7ed96aa21adb52861823be6d65ccf50118bb8 %
#  %ccm_git_commit_count: 238 %
#  %ccm_git_commit_date: 2026-12-03 19:55:29 -0500 %
#  %ccm_git_commit_author: mpegg %
#  %ccm_git_commit_email: mpegg@hotmail.com %
#  %ccm_git_commit_message: feat(home): archive Home Assistant binary sensor history into ttdb_dev1 %
#  %ccm_git_modify_date: 2026-12-03 19:55:30 %
#  %ccm_git_file_last_modified: 2026-12-03 19:49:32 %
#  %ccm_git_file_name: install-tt-home-archive-user.sh %
#  %ccm_git_path: scripts/install-tt-home-archive-user.sh %
#  %ccm_git_language_mode: shellscript %
#  %ccm_git_file_type: text/x-shellscript %
#  %ccm_git_file_encoding: us-ascii %
#  %ccm_git_file_eol: LF %
#  %ccm_git_exec: yes %
#  %ccm_git_size: 5956 %
#  TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  %  
# ---------------------------------------------------------------------------
# Install the Home Assistant house history archive as a systemd USER timer.
#
# RUN AS YOURSELF - no sudo anywhere:
#
#     scripts/install-tt-home-archive-user.sh
#
# A user timer, exactly like the Thunderbird mail archive, because the job needs
# nothing elevated: psql connects over the local unix socket as this user, the
# home schema is owned by this user because it created it, and the Home Assistant
# token is read from the per-tier secrets file this user already owns. There is no
# service account and no grant to arrange.
#
# What it does:
#   1. refuses to run as root - a user timer owned by root cannot work
#   2. checks that schema home exists, and says how to create it if not
#   3. installs tt-home-archive.{service,timer} into ~/.config/systemd/user/
#      with @REPO_DIR@ resolved to this checkout
#   4. systemctl --user daemon-reload + enable --now the timer
#   5. runs the service once so collection starts immediately rather than at the
#      next six-hour boundary
#
# Idempotent: safe to re-run, and it is also the deploy path after edits.
# ---------------------------------------------------------------------------
set -Eeuo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PGDATABASE="${PGDATABASE:-ttdb_dev1}"
UNIT_SRC="$REPO_DIR/infra/systemd/user"
UNIT_DST="$HOME/.config/systemd/user"
UNITS=(tt-home-archive.service tt-home-archive.timer)

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
step() { printf '\n== %s\n' "$*"; }
run() { printf '   + %s\n' "$*"; "$@"; }

if [ "$(id -u)" -eq 0 ]; then
    die "run as your own account, not root - user timers must be owned by you"
fi

if [ ! -x "$REPO_DIR/scripts/archive-home-history.sh" ]; then
    die "missing or not executable: $REPO_DIR/scripts/archive-home-history.sh"
fi

# --- 1. the schema must already exist --------------------------------------
# Enabling a timer whose every run will fail is worse than not enabling it: the
# timer looks healthy while the recorder buffer quietly rolls past.
step "1. schema home in ${PGDATABASE}"
present="$(psql -X -q -t -A -d "$PGDATABASE" -c \
    "select to_regclass('home.state_event') is not null" 2>&1)" \
    || die "cannot query ${PGDATABASE}: ${present}"
if [ "$present" != "t" ]; then
    die "schema home is missing in ${PGDATABASE}; apply it first:
       psql -X -v ON_ERROR_STOP=1 -d ${PGDATABASE} -f ${REPO_DIR}/infra/sql/home/schema.sql
       psql -X -v ON_ERROR_STOP=1 -d ${PGDATABASE} -f ${REPO_DIR}/infra/sql/home/seed-allowlist.sql"
fi
printf '   schema home present\n'

# --- 2. units ---------------------------------------------------------------
step "2. systemd user units -> $UNIT_DST"
run mkdir -p "$UNIT_DST"
for unit in "${UNITS[@]}"; do
    [ -f "$UNIT_SRC/$unit" ] || die "missing $UNIT_SRC/$unit"
    sed "s|@REPO_DIR@|$REPO_DIR|g" "$UNIT_SRC/$unit" > "$UNIT_DST/$unit"
    run chmod 0644 "$UNIT_DST/$unit"
done

step "3. reload and enable the timer"
run systemctl --user daemon-reload
run systemctl --user enable --now "${UNITS[1]}"
systemctl --user list-timers --all --no-pager 2>/dev/null | grep -E 'tt-home-archive|NEXT' || true

# --- 3. prove it runs under systemd, not just by hand ----------------------
# A unit that has never been started is unverified: the interactively-run script
# and the service inherit different environments, most often a different PATH.
step "4. first run under systemd"
if run systemctl --user start "${UNITS[0]}"; then
    printf '   service exited cleanly\n'
else
    printf '   WARNING: the service failed - inspect with:\n'
    printf '     journalctl --user -u %s -n 50 --no-pager\n' "${UNITS[0]}"
fi

printf '\n   last archive_run heartbeat:\n'
psql -X -q -d "$PGDATABASE" -c \
    "select run_at, entities, rows_fetched, rows_written, rows_skipped, duration_ms
       from home.archive_run order by run_at desc limit 3;" || true

printf '\n   rows archived per entity:\n'
psql -X -q -d "$PGDATABASE" -c \
    "select entity_id, count(*) as rows, min(changed_at) as earliest, max(changed_at) as latest
       from home.state_event group by 1 order by 1;" || true

cat <<NEXT

---------------------------------------------------------------------------
INSTALLED. Collection is now on a timer and does not depend on anyone remembering.

The buffer is about ten days, so what matters is that this never lapses. Two
signals to watch, both already in the data:

  * staleness - max(run_at) older than a few hours means the timer is dead
        psql -d ${PGDATABASE} -c "select max(run_at) from home.archive_run;"

  * a silently dead sensor - an entity whose latest row stops advancing while
    others continue. sensor.mwave_bedroom_battery already reads 30 percent.

Verify the schedule:
     systemctl --user list-timers tt-home-archive.timer
     systemctl --user status tt-home-archive.service
     journalctl --user -u tt-home-archive.service -n 30 --no-pager

Run it by hand any time (always safe, it upserts):
     ${REPO_DIR}/scripts/archive-home-history.sh --dry-run
     ${REPO_DIR}/scripts/archive-home-history.sh

Extending to more devices is a data change, not a code change - insert rows into
home.sensor_allowlist with kind='binary'. Nothing is matched by name pattern, on
purpose.
---------------------------------------------------------------------------
NEXT
