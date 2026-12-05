-- =============================================================================
-- 05_dml_demo.sql | Part B1/B3 | DML and referential-integrity demonstration
-- Target: MySQL 8.4 / ev_oltp. DDL source: Scripts/sql/01_ddl.sql (2026-12-02)
-- SAFE DEFAULT: single transaction, demo-only station_id, final ROLLBACK.
-- NEVER execute 01_ddl.sql (it drops all loaded tables) on shared Cloud SQL.
-- =============================================================================
USE ev_oltp;

-- Q: Can a station be created, updated, upserted, and removed together with
--    its dependent ports and connectors without leaving any permanent changes?
-- Preliminary checks (both should return valid IDs / count 0).
SELECT COUNT(*) AS existing_demo_station_count
FROM ev_oltp.station WHERE station_id = 999000001;

-- Set required reference IDs from lookup tables already in the loaded database.
-- Do not replace the public/operational lookups with guessed integer IDs.
SET @demo_station_id = 999000001;
SET @demo_state_id = (SELECT state_id FROM ev_oltp.state WHERE state_code = 'IL' LIMIT 1);
SET @demo_status_id = (SELECT status_id FROM ev_oltp.station_status WHERE status_code = 'E' LIMIT 1);
SET @demo_access_id = (SELECT access_type_id FROM ev_oltp.access_type WHERE access_code = 'public' LIMIT 1);
SET @demo_run_id = (SELECT run_id FROM ev_oltp.ingestion_run
                    WHERE source = 'afdc_stations' AND status = 'success'
                    ORDER BY run_id DESC LIMIT 1);
SET @demo_l2_id = (SELECT level_id FROM ev_oltp.charging_level WHERE level_code = 'L2' LIMIT 1);
SET @demo_connector_id = (SELECT connector_type_id FROM ev_oltp.connector_type
                          WHERE connector_code = 'J1772' LIMIT 1);

SELECT @demo_state_id AS state_id, @demo_status_id AS status_id,
       @demo_access_id AS access_type_id, @demo_run_id AS loaded_run_id,
       @demo_l2_id AS level_id, @demo_connector_id AS connector_type_id;
-- STOP if any value above is NULL, or if the demo station already exists.

-- Capture counts outside transaction for before/after comparison.
SELECT COUNT(*) AS stations_before FROM ev_oltp.station;
SELECT COUNT(*) AS ports_before FROM ev_oltp.station_port;
SELECT COUNT(*) AS connectors_before FROM ev_oltp.station_connector;

START TRANSACTION;

-- (1) INSERT: fake station with existing foreign keys, plus two dependent rows.
INSERT INTO ev_oltp.station
    (station_id, station_name, fuel_type_code, status_id, access_type_id,
     state_id, city, unverified, loaded_run_id)
VALUES
    (@demo_station_id, 'DEMO ONLY - INSERT', 'ELEC', @demo_status_id,
     @demo_access_id, @demo_state_id, 'Chicago', 0, @demo_run_id);

INSERT INTO ev_oltp.station_port (station_id, level_id, port_count)
VALUES (@demo_station_id, @demo_l2_id, 2);

INSERT INTO ev_oltp.station_connector (station_id, connector_type_id)
VALUES (@demo_station_id, @demo_connector_id);

SELECT station_id, station_name, city FROM ev_oltp.station
WHERE station_id = @demo_station_id;
SELECT COUNT(*) AS demo_port_rows FROM ev_oltp.station_port
WHERE station_id = @demo_station_id;
SELECT COUNT(*) AS demo_connector_rows FROM ev_oltp.station_connector
WHERE station_id = @demo_station_id;

-- (2) UPDATE: update only the clearly fake station.
UPDATE ev_oltp.station
SET station_name = 'DEMO ONLY - UPDATED'
WHERE station_id = @demo_station_id;
SELECT station_id, station_name FROM ev_oltp.station
WHERE station_id = @demo_station_id;

-- (3) UPSERT: same station_id causes ON DUPLICATE KEY UPDATE, not a second row.
INSERT INTO ev_oltp.station
    (station_id, station_name, fuel_type_code, status_id, access_type_id,
     state_id, city, unverified, loaded_run_id)
VALUES
    (@demo_station_id, 'DEMO ONLY - UPSERT INPUT', 'ELEC', @demo_status_id,
     @demo_access_id, @demo_state_id, 'Chicago', 0, @demo_run_id)
ON DUPLICATE KEY UPDATE
    station_name = 'DEMO ONLY - UPSERT RESULT';

SELECT station_id, station_name FROM ev_oltp.station
WHERE station_id = @demo_station_id;

-- (4) DELETE + CASCADE: deleting parent removes station_port and
--     station_connector automatically via ON DELETE CASCADE.
DELETE FROM ev_oltp.station WHERE station_id = @demo_station_id;

SELECT COUNT(*) AS remaining_demo_station_rows FROM ev_oltp.station
WHERE station_id = @demo_station_id;
SELECT COUNT(*) AS remaining_demo_port_rows FROM ev_oltp.station_port
WHERE station_id = @demo_station_id;
SELECT COUNT(*) AS remaining_demo_connector_rows FROM ev_oltp.station_connector
WHERE station_id = @demo_station_id;
-- All three counts must be 0.

-- (5) Crucial safety step: never commit demo activity to shared ev_oltp.
ROLLBACK;

SELECT COUNT(*) AS stations_after FROM ev_oltp.station;
SELECT COUNT(*) AS ports_after FROM ev_oltp.station_port;
SELECT COUNT(*) AS connectors_after FROM ev_oltp.station_connector;
-- Compare before vs. after counts: each pair must match exactly.

-- =============================================================================
-- DELIBERATELY FAILING CONSTRAINT DEMOS (commented out, opt-in only).
-- Do NOT execute these lines as part of the full script. In Workbench, select
-- EXACTLY ONE statement and use Execute Selection. Each statement should FAIL.
-- These are INSERT-only attempts against invalid data: they should make no
-- persistent changes and do not need to touch any real loaded record.
-- If an invalid statement unexpectedly succeeds, immediately investigate;
-- do not continue. Run the tests only with instructor/team approval.
-- =============================================================================

-- A. CHECK constraint ck_port_count: port_count must be positive.
--    Finds a valid parent station/level combination with no existing port row,
--    preventing a duplicate PK error from masking the CHECK violation.
-- INSERT INTO ev_oltp.station_port (station_id, level_id, port_count)
-- SELECT st.station_id, cl.level_id, 0
-- FROM ev_oltp.station AS st
-- CROSS JOIN ev_oltp.charging_level AS cl
-- WHERE NOT EXISTS (
--   SELECT 1 FROM ev_oltp.station_port AS sp
--   WHERE sp.station_id = st.station_id AND sp.level_id = cl.level_id
-- )
-- LIMIT 1;
-- Expected: ERROR 3819 (check constraint 'ck_port_count' violated).

-- B. FOREIGN KEY constraint fk_station_state: state_id must exist in state.
--    Assumes no state_id=255 (there are 51 states, assigned 1..51).
-- INSERT INTO ev_oltp.station
--   (station_id, station_name, fuel_type_code, status_id, access_type_id,
--    state_id, unverified, loaded_run_id)
-- VALUES (999000002, 'DEMO ONLY - INVALID STATE', 'ELEC',
--         @demo_status_id, @demo_access_id, 255, 0, @demo_run_id);
-- Expected: ERROR 1452 (foreign key constraint fails).

-- C. UNIQUE constraint uq_station_status_code: duplicate natural code.
-- INSERT INTO ev_oltp.station_status (status_code, description)
-- SELECT status_code, 'DEMO ONLY - DUPLICATE CODE'
-- FROM ev_oltp.station_status WHERE status_code = 'E';
-- Expected: ERROR 1062 (duplicate entry for key uq_station_status_code).