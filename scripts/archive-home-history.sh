#!/usr/bin/env bash
# TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  %
#  %ccm_git_repo: TermiteTowers %
#  %ccm_git_branch: dev1 %
#  %ccm_git_object_id: scripts/archive-home-history.sh@238 %
#  %ccm_git_author: mpegg %
#  %ccm_git_author_email: mpegg@hotmail.com %
#  %ccm_git_blob_sha: 00e0f6044312b089c1577dad80bf79f753f3fcdd %
#  %ccm_git_commit_id: 6af7ed96aa21adb52861823be6d65ccf50118bb8 %
#  %ccm_git_commit_count: 238 %
#  %ccm_git_commit_date: 2026-12-03 19:55:29 -0500 %
#  %ccm_git_commit_author: mpegg %
#  %ccm_git_commit_email: mpegg@hotmail.com %
#  %ccm_git_commit_message: feat(home): archive Home Assistant binary sensor history into ttdb_dev1 %
#  %ccm_git_modify_date: 2026-12-03 19:55:30 %
#  %ccm_git_file_last_modified: 2026-12-03 19:43:09 %
#  %ccm_git_file_name: archive-home-history.sh %
#  %ccm_git_path: scripts/archive-home-history.sh %
#  %ccm_git_language_mode: shellscript %
#  %ccm_git_file_type: text/x-shellscript %
#  %ccm_git_file_encoding: us-ascii %
#  %ccm_git_file_eol: LF %
#  %ccm_git_exec: yes %
#  %ccm_git_size: 17488 %
#  TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  %  
# TermiteTowers - archive Home Assistant binary sensor history into home.state_event.
#
# WHY THIS JOB EXISTS AND WHY IT RUNS FIRST
#   Home Assistant keeps long-term statistics permanently for any sensor with a
#   state_class. Binary sensors have no statistics at all, so their state history
#   exists only in the recorder's rolling buffer and is deleted after roughly ten
#   days. Measured 2026-12-04: the earliest retained transition for
#   binary_sensor.bedroom_asleep was 2026-11-23. Eleven days of buffer, and it
#   shrinks every night whether or not anyone is working on this.
#
#   That makes this the only part of the home archive that is urgent. Ambient
#   temperature and humidity can be backfilled from statistics at any time; the
#   wake signals cannot be recovered at all once the recorder drops them.
#
# THE TRAP THAT COST TWO LIVE RUNS - end_time IS MANDATORY
#   /api/history/period/<start> does NOT default its end to "now". Leave end_time
#   off and Home Assistant quietly returns about ONE DAY starting at <start>.
#   Measured 2026-12-04 on binary_sensor.bedroom_asleep, asking for 12 days:
#
#     start 2026-11-22T11:00Z, no end_time  ->   2 rows, all inside 24h
#     start 2026-11-20T00:00Z, end_time=now ->  89 rows, 2026-11-23 .. 2026-12-03
#
#   The first version of this script omitted end_time and archived a tenth of the
#   available history while reporting success. Worse, the symptom is easy to
#   misread as retention: a start older than the buffer returns zero rows, because
#   the implied one-day window falls entirely before the oldest retained state.
#
#   So end_time is passed explicitly and always. There is a comment at the call
#   site saying so, because this is the single easiest way to silently break this
#   job.
#
# WHY IT PULLS A WHOLE WINDOW EVERY RUN INSTEAD OF A RESUME POINT
#   Re-fetching a fixed window and relying on the primary key makes every run
#   idempotent by construction. There is no cursor to fall out of sync, no
#   "last run failed halfway" state, and a missed run self-heals on the next one
#   as long as it is missed by less than the buffer. rows_skipped in the run log
#   records how much of the window was already known, so a healthy no-op and a
#   broken pull look different in the data.
#
#   The default lookback of 14 days is deliberately wider than the ~10-day buffer:
#   Home Assistant returns whatever exists inside the window and ignores the rest,
#   so the recorder's floor - not this script's arithmetic - is what decides how
#   far back capture reaches.
#
# WHAT IT WRITES
#   home.state_event   one row per state transition, including 'unknown' and
#                      'unavailable'. Those are evidence, not noise: a derivation
#                      that cannot tell "the bathroom was empty" from "the sensor
#                      stopped talking" will invent wakes out of dropouts.
#   home.archive_run   one heartbeat row per run, same shape and same purpose as
#                      monitoring.archive_run. A stale max(run_at) means the timer
#                      is dead.
#
# WHAT IT DOES NOT DO
#   It does not compress or interpret. Rows are stored exactly as Home Assistant
#   reported them. Compressing away repeated states is a derivation decision, and
#   dropping a row at capture time would also drop the evidence for the judgement.
#   It does not touch gauges; the statistics backfill is a separate job.
#
# THE ALLOWLIST IS DATA
#   Entities come from home.sensor_allowlist where kind = 'binary' and enabled.
#   Nothing is matched by name pattern: mwave-bedroom alone also exposes
#   number.*_calibration, select.*_unit and switch.*_indicator next to the real
#   sensors, and a pattern match would archive configuration knobs as data.
#   Disabling a row is how an entity is retired without deleting its history.
#
# USAGE
#   scripts/archive-home-history.sh                 # pull the default window, load
#   scripts/archive-home-history.sh --dry-run       # fetch, report, write nothing
#   scripts/archive-home-history.sh --days 30       # wider lookback
#   scripts/archive-home-history.sh --entities a,b  # override the allowlist
#
# ENVIRONMENT
#   PGDATABASE        default ttdb_dev1
#   HA_URL            taken from HA_URL, then HOMEASSISTANT_URL in HA_TOKEN_FILE,
#                     then http://192.168.4.85:8123
#   HA_TOKEN          taken from HA_TOKEN_FILE when unset
#   HA_TOKEN_FILE     default /etc/tt-secrets/dev1/env/ha-mcp.env
#   HOME_DAYS         default lookback in days, 14
#   KEEP_RUNS         archive_run rows to keep, default 365
#
# THE CREDENTIAL IS NOT CALLED HA_TOKEN ON THIS HOST
#   The dev1 host already holds a Home Assistant credential in
#   /etc/tt-secrets/dev1/env/ha-mcp.env, but it is named HOMEASSISTANT_TOKEN
#   beside HOMEASSISTANT_URL, not HA_TOKEN. Both spellings are accepted here and
#   the URL is read from the same file, so the default path works as found rather
#   than requiring a duplicate secret under a prettier name.
#
# EXIT CODES
#   0 ok | 2 missing tool or credential | 3 bad configuration or empty pull
#   4 Home Assistant unreachable or rejected the token | 5 database write failed
# --- end of documentation ---
set -Eeuo pipefail

PGDATABASE="${PGDATABASE:-ttdb_dev1}"
HA_URL="${HA_URL:-}"
HA_TOKEN="${HA_TOKEN:-}"
HA_TOKEN_FILE="${HA_TOKEN_FILE:-/etc/tt-secrets/dev1/env/ha-mcp.env}"
HOME_DAYS="${HOME_DAYS:-14}"
KEEP_RUNS="${KEEP_RUNS:-365}"

DRY_RUN=0
DAYS=""
ENTITIES=""

while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run)      DRY_RUN=1; shift ;;
        --days)         DAYS="${2:?--days needs a number}"; shift 2 ;;
        --days=*)       DAYS="${1#*=}"; shift ;;
        --entities)     ENTITIES="${2:?--entities needs a comma separated list}"; shift 2 ;;
        --entities=*)   ENTITIES="${1#*=}"; shift ;;
        -h|--help)
            awk 'NR==1 { next }
                 /^# --- end of documentation ---$/ { exit }
                 { sub(/^# ?/, ""); print }' "${BASH_SOURCE[0]}"
            exit 0 ;;
        *) printf 'unknown argument: %s (try --help)\n' "$1" >&2; exit 3 ;;
    esac
done

[ -n "$DAYS" ] || DAYS="$HOME_DAYS"

case "$DAYS" in
    ''|*[!0-9]*) printf -- '--days must be a positive integer, got: %s\n' "$DAYS" >&2; exit 3 ;;
esac
case "$KEEP_RUNS" in
    ''|*[!0-9]*) printf 'KEEP_RUNS must be a positive integer, got: %s\n' "$KEEP_RUNS" >&2; exit 3 ;;
esac
[ "$DAYS" -ge 1 ] || { printf -- '--days must be at least 1\n' >&2; exit 3; }

# Errors go to stderr and everything else to stdout, so a caller can capture the
# failure reason without parsing the progress log.
log() {
    local level="$1"
    shift
    local line
    line="$(printf '[%s] [%-5s] %s' "$(date '+%Y-%m-%d %H:%M:%S')" "$level" "$*")"
    if [ "$level" = "ERROR" ]; then
        printf '%s\n' "$line" >&2
    else
        printf '%s\n' "$line"
    fi
}
die() { local rc="$1"; shift; log ERROR "$*"; exit "$rc"; }

for tool in psql python3 date mktemp; do
    command -v "$tool" >/dev/null 2>&1 || die 2 "required tool not found: $tool"
done

# The token is a credential: never a bare argument, never printed.
# Both HA_TOKEN and HOMEASSISTANT_TOKEN are accepted: the latter is the name the
# existing ha-mcp.env on this host actually uses.
if [ -z "$HA_TOKEN" ] && [ -r "$HA_TOKEN_FILE" ]; then
    HA_TOKEN="$(sed -n -e 's/^[[:space:]]*HA_TOKEN[[:space:]]*=[[:space:]]*//p' \
                      -e 's/^[[:space:]]*HOMEASSISTANT_TOKEN[[:space:]]*=[[:space:]]*//p' \
                      "$HA_TOKEN_FILE" | head -n1 | tr -d "\"'\r")"
fi
[ -n "$HA_TOKEN" ] || die 2 "no HA token (set HA_TOKEN, or provide HA_TOKEN or HOMEASSISTANT_TOKEN in HA_TOKEN_FILE=${HA_TOKEN_FILE})"

if [ -z "$HA_URL" ] && [ -r "$HA_TOKEN_FILE" ]; then
    HA_URL="$(sed -n 's/^[[:space:]]*HOMEASSISTANT_URL[[:space:]]*=[[:space:]]*//p' "$HA_TOKEN_FILE" | head -n1 | tr -d "\"'\r")"
fi
HA_URL="${HA_URL:-http://192.168.4.85:8123}"
HA_URL="${HA_URL%/}"

START_MS="$(date +%s%3N)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/tt-home-archive.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

log INFO "archiving Home Assistant binary history from ${HA_URL} into ${PGDATABASE}"
if [ "$DRY_RUN" -eq 1 ]; then
    log INFO "DRY RUN - nothing will be written"
fi

# --- resolve the allowlist ---------------------------------------------------
# The allowlist lives in the database, so the archive and its catalogue cannot
# disagree about what is being captured.
if [ -z "$ENTITIES" ]; then
    ENTITIES="$(psql -X -q -t -A -v ON_ERROR_STOP=1 -d "$PGDATABASE" -c \
        "select entity_id from home.sensor_allowlist
          where kind = 'binary' and enabled
          order by entity_id" 2>&1)" \
        || die 3 "cannot read home.sensor_allowlist from ${PGDATABASE} - has infra/sql/home/schema.sql been applied? ${ENTITIES}"
    ENTITIES="$(printf '%s' "$ENTITIES" | paste -sd, -)"
fi
[ -n "$ENTITIES" ] || die 3 "no enabled binary entities in home.sensor_allowlist; nothing to archive"

ENTITY_COUNT="$(printf '%s' "$ENTITIES" | tr ',' '\n' | grep -c . || true)"
[ "$ENTITY_COUNT" -ge 1 ] || die 3 "entity list is empty after parsing: ${ENTITIES}"

# --- window ------------------------------------------------------------------
# Formatted as ...Z rather than an offset so the '+' in '+00:00' never has to be
# escaped inside the request path.
WINDOW_START="$(date -u -d "-${DAYS} days" '+%Y-%m-%dT%H:%M:%SZ')"
WINDOW_END="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"

log INFO "window ${WINDOW_START} .. ${WINDOW_END} (${DAYS}d) for ${ENTITY_COUNT} entities"

# --- fetch -------------------------------------------------------------------
# Embedded Python because the history API returns a list of per-entity lists and
# needs real timestamp parsing; awk would be unreadable here.
STATES_TSV="$WORK/states.tsv"
: > "$STATES_TSV"

export HA_URL HA_TOKEN WINDOW_START WINDOW_END ENTITIES

python3 - "$STATES_TSV" <<'PY' || exit $?
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

HA_URL = os.environ["HA_URL"]
HA_TOKEN = os.environ["HA_TOKEN"]
WINDOW_START = os.environ["WINDOW_START"]
WINDOW_END = os.environ["WINDOW_END"]
ENTITIES = [e for e in os.environ["ENTITIES"].split(",") if e]
STATES_PATH = sys.argv[1]

TIMEOUT = 180


def fail(rc, message):
    sys.stderr.write(f"[ERROR] {message}\n")
    sys.exit(rc)


def fetch(entity):
    """Return the raw history payload for one entity over the whole window.

    end_time IS NOT OPTIONAL. Without it Home Assistant returns roughly one day
    starting at the requested start instead of everything up to now, which made an
    earlier version of this script archive a tenth of the available history and
    report success. It is passed explicitly below and must stay that way.

    no_attributes keeps the payload to state and timestamps. minimal_response is
    deliberately NOT used: it abbreviates the keys of intermediate states, which
    is the kind of implicit contract that breaks on an upgrade.

    significant_changes_only=false keeps unknown/unavailable transitions. Dropouts
    are the point: without them a sensor dying looks like a quiet room.
    """
    query = urllib.parse.urlencode({
        "filter_entity_id": entity,
        "end_time": WINDOW_END,
        "no_attributes": "true",
        "significant_changes_only": "false",
    })
    # Colons are left unescaped in the timestamp so the path stays readable in a
    # proxy log; only characters that would break the path are encoded.
    url = f"{HA_URL}/api/history/period/{urllib.parse.quote(WINDOW_START, safe=':')}?{query}"
    req = urllib.request.Request(url, headers={"Authorization": f"Bearer {HA_TOKEN}"})
    try:
        with urllib.request.urlopen(req, timeout=TIMEOUT) as resp:
            return json.loads(resp.read().decode("utf-8", "replace"))
    except urllib.error.HTTPError as exc:
        if exc.code in (401, 403):
            fail(4, f"Home Assistant rejected the token ({exc.code}) fetching {entity}")
        fail(4, f"Home Assistant returned HTTP {exc.code} fetching {entity}")
    except urllib.error.URLError as exc:
        fail(4, f"cannot reach Home Assistant at {HA_URL} for {entity}: {exc.reason}")


def states_of(payload):
    """Flatten a filtered history response into a list of state objects.

    A filtered request returns a list holding one list per entity; an entity with
    nothing in the window returns an empty list. Both shapes are tolerated so a
    single dict cannot crash the run.
    """
    states = []
    if isinstance(payload, list):
        for group in payload:
            if isinstance(group, list):
                states.extend(group)
            elif isinstance(group, dict):
                states.append(group)
    return states


rows = []
counts = []
empty = []
for entity in ENTITIES:
    states = states_of(fetch(entity))

    seen = 0
    for state in states:
        if not isinstance(state, dict):
            continue
        changed_at = state.get("last_changed") or state.get("lc")
        value = state.get("state", state.get("s"))
        if changed_at is None or value is None:
            continue
        # Timestamp is already ISO 8601 with an offset; Postgres parses it as
        # timestamptz directly, so it is passed through verbatim.
        rows.append((entity, changed_at, value))
        seen += 1
    counts.append((entity, seen))
    if seen == 0:
        empty.append(entity)

with open(STATES_PATH, "w", encoding="utf-8") as handle:
    for entity, changed_at, value in rows:
        handle.write(f"{entity}\t{changed_at}\t{value}\n")

for entity, seen in counts:
    print(f"  {entity}: {seen} states")

# An entity that returns nothing is almost never "a quiet couple of weeks" - even
# an unchanged sensor returns its opening state. It is a typo, a removed entity, or
# a window that falls entirely before the recorder's retention floor, and all three
# need a loud failure rather than a cheerful empty archive.
if empty:
    fail(3, f"no states returned for: {', '.join(empty)} - entity missing, renamed, "
            f"or the whole {WINDOW_START}..{WINDOW_END} window is before retention")
if not rows:
    fail(3, "history returned no rows for any entity")
PY

FETCHED="$(wc -l < "$STATES_TSV" | tr -d ' ')"
[ "$FETCHED" -gt 0 ] || die 3 "no states fetched; nothing written"

log INFO "fetched ${FETCHED} state transitions across ${ENTITY_COUNT} entities"

if [ "$DRY_RUN" -eq 1 ]; then
    log INFO "dry run - states per entity:"
    awk -F'\t' '{ c[$1]++ } END { for (e in c) printf "    %-55s %d\n", e, c[e] }' "$STATES_TSV"
    exit 0
fi

# --- write -------------------------------------------------------------------
# The upsert and the run log are written in one statement, so rows_written can
# never disagree with what was actually inserted and a crash cannot leave a
# heartbeat for data that did not land.
DURATION_MS=$(( $(date +%s%3N) - START_MS ))
NOTE="source=ha recorder entities=${ENTITY_COUNT} days=${DAYS} window=${WINDOW_START}..${WINDOW_END}"

cat > "$WORK/load.sql" <<SQL
BEGIN;

CREATE TEMP TABLE _stage (
    entity_id  text,
    changed_at timestamptz,
    state      text
) ON COMMIT DROP;

\copy _stage FROM '${STATES_TSV}' WITH (FORMAT text, DELIMITER E'\t')

WITH upsert AS (
    INSERT INTO home.state_event (entity_id, changed_at, state)
    SELECT entity_id, changed_at, state FROM _stage
    ON CONFLICT (entity_id, changed_at) DO NOTHING
    RETURNING 1
), written AS (
    SELECT count(*) AS n FROM upsert
)
INSERT INTO home.archive_run
    (window_start, window_end, entities, rows_fetched, rows_written,
     rows_skipped, duration_ms, note)
SELECT :'window_start'::timestamptz,
       :'window_end'::timestamptz,
       :entities::int,
       (SELECT count(*) FROM _stage),
       (SELECT n FROM written),
       (SELECT count(*) FROM _stage) - (SELECT n FROM written),
       :duration_ms::int,
       :'note';

DELETE FROM home.archive_run
WHERE run_at NOT IN (
    SELECT run_at FROM home.archive_run ORDER BY run_at DESC LIMIT :keep
);

COMMIT;
SQL

psql -X -q -v ON_ERROR_STOP=1 \
    -d "$PGDATABASE" \
    -v window_start="$WINDOW_START" \
    -v window_end="$WINDOW_END" \
    -v entities="$ENTITY_COUNT" \
    -v duration_ms="$DURATION_MS" \
    -v note="$NOTE" \
    -v keep="$KEEP_RUNS" \
    -f "$WORK/load.sql" || die 5 "database write failed for ${PGDATABASE}"

DURATION_MS=$(( $(date +%s%3N) - START_MS ))

# Report from the database rather than from arithmetic, so the numbers quoted in
# the log are the numbers committed.
read -r ROWS_WRITTEN ROWS_SKIPPED TOTAL < <(
    psql -X -q -t -A -F' ' -v ON_ERROR_STOP=1 -d "$PGDATABASE" -c \
        "select rows_written, rows_skipped,
                (select count(*) from home.state_event)
           from home.archive_run order by run_at desc limit 1"
) || true

log INFO "done in ${DURATION_MS}ms - ${ROWS_WRITTEN} written, ${ROWS_SKIPPED} already known, ${TOTAL} rows archived"
