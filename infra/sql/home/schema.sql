/*-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  %
--  %ccm_git_repo: TermiteTowers %
--  %ccm_git_branch: dev1 %
--  %ccm_git_object_id: infra/sql/home/schema.sql@238 %
--  %ccm_git_author: mpegg %
--  %ccm_git_author_email: mpegg@hotmail.com %
--  %ccm_git_blob_sha: 02a2aa7e89c190441af1220af80a5f7f59fb1cb3 %
--  %ccm_git_commit_id: 6af7ed96aa21adb52861823be6d65ccf50118bb8 %
--  %ccm_git_commit_count: 238 %
--  %ccm_git_commit_date: 2026-12-03 19:55:29 -0500 %
--  %ccm_git_commit_author: mpegg %
--  %ccm_git_commit_email: mpegg@hotmail.com %
--  %ccm_git_commit_message: feat(home): archive Home Assistant binary sensor history into ttdb_dev1 %
--  %ccm_git_modify_date: 2026-12-03 19:55:30 %
--  %ccm_git_file_last_modified: 2026-12-03 19:36:22 %
--  %ccm_git_file_name: schema.sql %
--  %ccm_git_path: infra/sql/home/schema.sql %
--  %ccm_git_language_mode: sql %
--  %ccm_git_file_type: text/plain %
--  %ccm_git_file_encoding: us-ascii %
--  %ccm_git_file_eol: LF %
--  %ccm_git_exec: no %
--  %ccm_git_size: 10691 %
--  TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  %  */
--
-- home schema - permanent archive of Home Assistant house history.
--
-- WHY THIS SCHEMA EXISTS
--   Home Assistant's recorder is a rolling buffer, not an archive. Its SQLite
--   database is ~1.1 GB on a 31 GB disk, so it cannot be grown into one, and it
--   purges binary-sensor states after roughly ten days. Anything not lifted out
--   inside that window is gone permanently.
--
--   Numeric sensors carrying state_class are the exception: Home Assistant keeps
--   long-term statistics for them forever, hourly mean/min/max. Those can be
--   backfilled at any time. Binary sensors have no statistics at all, so they are
--   the only irreplaceable data in the estate and the only reason this schema
--   had to exist before the analysis it serves.
--
-- WHY A SCHEMA AND NOT A DATABASE
--   `monitoring` and `water_meter` already live in ttdb_dev1 as exactly this kind
--   of object: a TermiteTowers-owned rolling archive of an external source with a
--   run log. Home history is the same class of thing, so it goes beside them.
--   Note that ttdb_dev1 is owned by the postgres superuser and has no
--   ttdb_dev1_owner role; the per-database _owner/_app role pairs belong to
--   tthealth_dev1, ttphoto_dev1 and test_dev1 only. This schema is therefore
--   owned by whichever login creates it, which is how `monitoring` came to be
--   owned by mpegg-adm.
--
-- WHY HOUSE DATA IS NOT IN THE HEALTH DATABASE
--   Owner's constraint: house telemetry does not belong in tthealth_dev1. The
--   health side joins to this schema across databases instead of this schema
--   moving into it.
--
-- WRITE PATTERN
--   Only scripts/archive-home-history.sh writes state_event and statistic, plus
--   whatever derives night_event. Every write is an upsert on a natural key, so
--   re-running any part is idempotent and never duplicates.
--
--   state_event is stored raw and uncompressed. Compression is a derivation
--   problem, not an archive problem: once a row is dropped the evidence for
--   whatever judgement dropped it is gone too.
--
-- APPLY
--   psql -X -v ON_ERROR_STOP=1 -d ttdb_dev1 -f infra/sql/home/schema.sql
--
--   Safe to re-run: every object is IF NOT EXISTS and every seed is ON CONFLICT
--   DO NOTHING.
-- --- end of documentation ---

BEGIN;

-- Owned by the login that runs this file. That is deliberate and matches
-- `monitoring`: this database has no per-application owner role.
CREATE SCHEMA IF NOT EXISTS home;

COMMENT ON SCHEMA home IS
    'Permanent archive of Home Assistant house history. Recorder is a buffer; this outlives it.';

-- --- what to archive -------------------------------------------------------
-- The catalogue is data, not a loop over a name pattern. `mwave-bedroom` alone
-- exposes number.mwave_bedroom_temperature_calibration,
-- select.mwave_bedroom_temperature_unit and switch.mwave_bedroom_indicator next
-- to the two sensors worth having, so anything pattern-matching on "mwave" would
-- archive configuration knobs as if they were measurements.
CREATE TABLE IF NOT EXISTS home.sensor_allowlist (
    entity_id     text        PRIMARY KEY,
    kind          text        NOT NULL,
    device_class  text,
    unit          text,
    room          text,
    note          text,
    enabled       boolean     NOT NULL DEFAULT true,
    added_at      timestamptz NOT NULL DEFAULT now(),
    -- 'binary' is pulled from recorder history and has no statistics.
    -- 'gauge' is pulled from long-term statistics and can be backfilled.
    CONSTRAINT sensor_allowlist_kind_check CHECK (kind IN ('binary', 'gauge'))
);

COMMENT ON TABLE home.sensor_allowlist IS
    'Explicit catalogue of entities to archive. kind=binary has no statistics and must be captured forward; kind=gauge is backfillable from long-term statistics.';
COMMENT ON COLUMN home.sensor_allowlist.enabled IS
    'Retirement mechanism. Disabling a row stops future pulls without deleting the history already captured.';

-- --- raw binary state transitions -----------------------------------------
-- One row per state change as Home Assistant reported it, including
-- 'unknown' and 'unavailable'. Those are evidence, not noise: the derivation
-- needs to distinguish "the bathroom was empty" from "the sensor stopped
-- talking", and a schema that dropped them could not.
CREATE TABLE IF NOT EXISTS home.state_event (
    entity_id  text        NOT NULL,
    changed_at timestamptz NOT NULL,
    state      text        NOT NULL,
    pulled_at  timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (entity_id, changed_at)
);

COMMENT ON TABLE home.state_event IS
    'Raw binary-sensor transitions from recorder history. Stored uncompressed; derivation is where compression belongs. PK makes re-runs idempotent.';

CREATE INDEX IF NOT EXISTS state_event_recent_idx
    ON home.state_event (entity_id, changed_at DESC);

CREATE INDEX IF NOT EXISTS state_event_time_idx
    ON home.state_event (changed_at DESC);

-- --- long-term statistics --------------------------------------------------
-- Hourly (or daily) mean/min/max. This is the recoverable part: Home Assistant
-- keeps these forever, which is why a gauge gap can be filled years after the
-- recorder forgot the raw states.
--
-- accumulative sensors also carry `sum`, deliberately not modelled here yet:
-- nothing in the current allowlist is one, and guessing at sum/reset semantics
-- would be worse than adding the column when a real gauge needs it.
CREATE TABLE IF NOT EXISTS home.statistic (
    entity_id    text             NOT NULL,
    period       text             NOT NULL,
    bucket_start timestamptz      NOT NULL,
    mean         double precision,
    min          double precision,
    max          double precision,
    unit         text,
    pulled_at    timestamptz      NOT NULL DEFAULT now(),
    PRIMARY KEY (entity_id, period, bucket_start),
    CONSTRAINT statistic_period_check
        CHECK (period IN ('5minute', 'hour', 'day', 'week', 'month')),
    CONSTRAINT statistic_has_a_value
        CHECK (mean IS NOT NULL OR min IS NOT NULL OR max IS NOT NULL)
);

COMMENT ON TABLE home.statistic IS
    'Long-term statistics buckets. Backfillable from Home Assistant at any time, unlike state_event.';

CREATE INDEX IF NOT EXISTS statistic_time_idx
    ON home.statistic (period, bucket_start DESC);

-- --- night boundary --------------------------------------------------------
-- The window that "a night" means, as data rather than a literal in a query.
-- A wake at 21:40 and one at 23:10 are different nights by some definitions and
-- the same night by others; changing the answer must not require editing code.
CREATE TABLE IF NOT EXISTS home.night_boundary (
    effective_from date  PRIMARY KEY,
    starts_at      time  NOT NULL,
    ends_at        time  NOT NULL,
    tz             text  NOT NULL DEFAULT 'America/Toronto',
    note           text
);

COMMENT ON TABLE home.night_boundary IS
    'Versioned definition of a night. The latest effective_from on or before a date wins.';

INSERT INTO home.night_boundary (effective_from, starts_at, ends_at, tz, note)
VALUES ('2026-01-01', '22:00', '10:00', 'America/Toronto',
        'Initial window: late evening to mid-morning, wide enough to hold both ends of a disturbed night')
ON CONFLICT (effective_from) DO NOTHING;

-- --- derived night events --------------------------------------------------
-- The outcome variable. "Three times a night" is not a row anywhere in any
-- source system; it exists only once this table is derived from state_event.
CREATE TABLE IF NOT EXISTS home.night_event (
    night_date date        NOT NULL,
    kind       text        NOT NULL,
    started_at timestamptz NOT NULL,
    ended_at   timestamptz,
    duration_s integer,
    signals    jsonb       NOT NULL DEFAULT '{}'::jsonb,
    derived_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (night_date, kind, started_at),
    CONSTRAINT night_event_kind_check
        CHECK (kind IN ('wake', 'void', 'sleep', 'awake')),
    CONSTRAINT night_event_order
        CHECK (ended_at IS NULL OR ended_at >= started_at)
);

COMMENT ON TABLE home.night_event IS
    'Per-night derived events. Rebuildable from state_event, so it may be truncated and red-erived whenever the derivation rules change.';
COMMENT ON COLUMN home.night_event.signals IS
    'The observations that produced this event, so a disputed row can be explained without re-deriving it.';

CREATE INDEX IF NOT EXISTS night_event_night_idx
    ON home.night_event (night_date DESC, kind);

-- --- run heartbeat ---------------------------------------------------------
-- Same shape and same reason as monitoring.archive_run: without it a silently
-- dead timer looks identical to "nothing interesting happened", which is the
-- exact failure this archive exists to prevent.
--
-- rows_skipped is separate from rows_written so a healthy no-op re-run is
-- distinguishable from a broken pull that fetched nothing.
CREATE TABLE IF NOT EXISTS home.archive_run (
    run_at        timestamptz PRIMARY KEY DEFAULT now(),
    window_start  timestamptz NOT NULL,
    window_end    timestamptz NOT NULL,
    entities      integer     NOT NULL DEFAULT 0,
    rows_fetched  integer     NOT NULL DEFAULT 0,
    rows_written  integer     NOT NULL DEFAULT 0,
    rows_skipped  integer     NOT NULL DEFAULT 0,
    stale_entities text,
    duration_ms   integer,
    note          text
);

COMMENT ON TABLE home.archive_run IS
    'One row per archiver run. A stale max(run_at) means the timer is dead - alert on it.';

COMMIT;

-- --- read-only access for the health side ----------------------------------
-- Deliberately outside the transaction above and deliberately separate: creating
-- a role needs CREATEROLE, which the ordinary admin login here does not have.
-- Run this block as a superuser, once, when jah's views are actually built.
-- Until then the archive works fine without it.
--
--   CREATE ROLE home_ro LOGIN PASSWORD '...';
--   GRANT CONNECT ON DATABASE ttdb_dev1 TO home_ro;
--   GRANT USAGE  ON SCHEMA home        TO home_ro;
--   GRANT SELECT ON ALL TABLES IN SCHEMA home TO home_ro;
--   ALTER DEFAULT PRIVILEGES IN SCHEMA home GRANT SELECT ON TABLES TO home_ro;
--
-- The grant is SELECT only. This schema is written by TermiteTowers and read by
-- jah; nothing in the health side should ever be able to edit house history.
