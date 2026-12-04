/*-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  %
--  %ccm_git_repo: TermiteTowers %
--  %ccm_git_branch: dev1 %
--  %ccm_git_object_id: infra/sql/home/seed-allowlist.sql@238 %
--  %ccm_git_author: mpegg %
--  %ccm_git_author_email: mpegg@hotmail.com %
--  %ccm_git_blob_sha: c9a2c9f748a0dce0837217107a08490bd520ed3b %
--  %ccm_git_commit_id: 6af7ed96aa21adb52861823be6d65ccf50118bb8 %
--  %ccm_git_commit_count: 238 %
--  %ccm_git_commit_date: 2026-12-03 19:55:29 -0500 %
--  %ccm_git_commit_author: mpegg %
--  %ccm_git_commit_email: mpegg@hotmail.com %
--  %ccm_git_commit_message: feat(home): archive Home Assistant binary sensor history into ttdb_dev1 %
--  %ccm_git_modify_date: 2026-12-03 19:55:30 %
--  %ccm_git_file_last_modified: 2026-12-03 19:36:33 %
--  %ccm_git_file_name: seed-allowlist.sql %
--  %ccm_git_path: infra/sql/home/seed-allowlist.sql %
--  %ccm_git_language_mode: sql %
--  %ccm_git_file_type: text/plain %
--  %ccm_git_file_encoding: us-ascii %
--  %ccm_git_file_eol: LF %
--  %ccm_git_exec: no %
--  %ccm_git_size: 3926 %
--  TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  %  */
--
-- Initial sensor allowlist for the home archive - binary signals only.
--
-- WHY ONLY BINARY SIGNALS
--   These are the rows that cannot wait. Home Assistant stores no long-term
--   statistics for binary sensors, so their history lives only in the recorder's
--   rolling buffer and is deleted after roughly ten days. Measured on 2026-12-04,
--   the first retained transition for binary_sensor.bedroom_asleep was
--   2026-11-23 - eleven days of buffer, shrinking daily.
--
--   Ambient gauges (temperature, humidity) are deliberately absent: they carry
--   state_class, Home Assistant keeps their hourly statistics forever, and they
--   can be backfilled at leisure. They are added to this table when the backfill
--   job exists, not before, so that this table only ever describes what is
--   actually being archived.
--
-- WHEN EACH ENTITY WAS VERIFIED
--   All five entities and their device_class values were read live on 2026-12-04,
--   not copied from the design note. The design note named
--   binary_sensor.mwave_1stbath_presence and hinted at a _presence_confirmed
--   sibling; both exist and both are listed here, because the debounced variant is
--   the one that will not fire on a mmWave sensor's minute-by-minute flicker.
--
-- WHY PRESENCE NEEDS THE DEBOUNCED SIGNAL
--   Measured 2026-11-23 .. 2026-12-04: binary_sensor.mwave_1stbath_presence made
--   400 state changes in 11 days, 197 separate `on` periods at a mean of 61
--   seconds. Counting raw `on` edges would report about 18 bathroom trips a night
--   against the owner's account of three. Anything deriving wakes from this entity
--   has to bridge gaps within an episode; keeping the raw signal is what makes
--   that derivation possible after the fact.
--
-- APPLY
--   psql -X -v ON_ERROR_STOP=1 -d ttdb_dev1 -f infra/sql/home/seed-allowlist.sql
--
--   Safe to re-run. Inserts are ON CONFLICT DO NOTHING, so an entity that a later
--   edit has disabled or re-described is not silently reset.
-- --- end of documentation ---

BEGIN;

INSERT INTO home.sensor_allowlist
    (entity_id, kind, device_class, unit, room, note)
VALUES
    -- In-bed / out-of-bed. The anchor for the whole derivation: a qualifying wake
    -- is this entity going on -> off with bathroom presence confirmed after it.
    ('binary_sensor.bedroom_asleep', 'binary', 'occupancy', NULL, 'bedroom',
     'In-bed/out-of-bed. Primary anchor for night-wake derivation.'),

    -- Door state, so "left the room" can be separated from "got up in the room".
    ('binary_sensor.bedroom_door', 'binary', 'door', NULL, 'bedroom',
     'Bedroom door open/closed. Distinguishes leaving the room from stirring in it.'),

    -- The room the trips are to.
    ('binary_sensor.mwave_1stbath_presence', 'binary', 'occupancy', NULL, '1stbath',
     'mmWave presence. Flickers: 197 on-periods in 11 days, mean 61s. Bridge gaps before counting.'),

    ('binary_sensor.mwave_1stbath_presence_confirmed', 'binary', 'occupancy', NULL, '1stbath',
     'Debounced mmWave presence. Preferred over the raw signal where a stable occupancy answer is wanted.'),

    -- Bedroom occupancy corroborates the asleep sensor, which is the only signal
    -- that asserts a sleep state rather than mere presence.
    ('binary_sensor.mwave_bedroom_presence', 'binary', 'occupancy', NULL, 'bedroom',
     'mmWave occupancy. Corroborates bedroom_asleep rather than replacing it.')
ON CONFLICT (entity_id) DO NOTHING;

COMMIT;

-- Result should be five rows.
--   select entity_id, kind, device_class, room, enabled
--   from home.sensor_allowlist order by entity_id;
