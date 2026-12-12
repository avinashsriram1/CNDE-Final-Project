-- =============================================================================
-- 03_load.sql  |  ev_stage (raw text from GCS) -> ev_oltp (typed, 3NF, keyed)
-- Order: 01_ddl.sql (once) -> 02_staging.sql -> import script -> THIS -> 04.
--
-- Idempotent: every insert is an upsert (INSERT ... ON DUPLICATE KEY UPDATE), so
-- running it twice changes nothing. Upsert-only: rows that disappear from a newer
-- snapshot are not deleted (for a clean rebuild, rerun 01_ddl.sql first).
-- One transaction: if any statement fails, run ROLLBACK; and fix the cause.
-- In Workbench: if a long statement drops the connection, raise
--   Edit > Preferences > SQL Editor > DBMS connection read timeout (e.g. 600 s).
-- =============================================================================

USE ev_oltp;
SET SESSION sql_safe_updates = 0;   -- Workbench Safe Updates blocks the header DELETEs

-- -----------------------------------------------------------------------------
-- 1. Schema check. The import loads columns by position and keeps the header row,
--    so each staging table must contain exactly one row equal to the expected
--    header. 0 means the CSV's column order (or line endings) changed upstream.
-- -----------------------------------------------------------------------------
DROP TEMPORARY TABLE IF EXISTS tmp_headers;
CREATE TEMPORARY TABLE tmp_headers AS
  SELECT 'stg_station_status' AS staging_table, COALESCE(SUM(status_code='status_code' AND description='description'), 0) AS header_rows FROM ev_stage.stg_station_status
  UNION ALL SELECT 'stg_access_type', COALESCE(SUM(access_code='access_code' AND description='description'), 0) FROM ev_stage.stg_access_type
  UNION ALL SELECT 'stg_owner_type', COALESCE(SUM(owner_type_code='owner_type_code' AND description='description'), 0) FROM ev_stage.stg_owner_type
  UNION ALL SELECT 'stg_charging_level', COALESCE(SUM(level_code='level_code' AND description='description' AND counts_as_public_supply='counts_as_public_supply'), 0) FROM ev_stage.stg_charging_level
  UNION ALL SELECT 'stg_connector_type', COALESCE(SUM(connector_code='connector_code' AND description='description'), 0) FROM ev_stage.stg_connector_type
  UNION ALL SELECT 'stg_vehicle_fuel_type', COALESCE(SUM(fuel_type_id='fuel_type_id' AND fuel_name='fuel_name' AND is_plug_in='is_plug_in'), 0) FROM ev_stage.stg_vehicle_fuel_type
  UNION ALL SELECT 'stg_energy_sector', COALESCE(SUM(sector_code='sector_id' AND sector_name='sector_name'), 0) FROM ev_stage.stg_energy_sector
  UNION ALL SELECT 'stg_census_division', COALESCE(SUM(division_code='division_code' AND division_name='division_name'), 0) FROM ev_stage.stg_census_division
  UNION ALL SELECT 'stg_state', COALESCE(SUM(state_code='state_code' AND state_name='state_name' AND division_code='division_code'), 0) FROM ev_stage.stg_state
  UNION ALL SELECT 'stg_ingestion_run', COALESCE(SUM(run_id='run_id' AND source='source' AND snapshot_date='snapshot_date' AND file_uri='file_uri' AND file_hash='file_hash' AND row_count='row_count' AND started_at='started_at' AND finished_at='finished_at' AND status='status'), 0) FROM ev_stage.stg_ingestion_run
  UNION ALL SELECT 'stg_ev_network', COALESCE(SUM(network_id='network_id' AND network_code='network_code' AND network_web='network_web'), 0) FROM ev_stage.stg_ev_network
  UNION ALL SELECT 'stg_federal_agency', COALESCE(SUM(agency_id='agency_id' AND agency_code='agency_code' AND agency_name='agency_name'), 0) FROM ev_stage.stg_federal_agency
  UNION ALL SELECT 'stg_station', COALESCE(SUM(station_id='station_id' AND station_name='station_name' AND fuel_type_code='fuel_type_code' AND status_code='status_code' AND access_code='access_code' AND owner_type_code='owner_type_code' AND network_id='network_id' AND federal_agency_id='federal_agency_id' AND state_code='state_code' AND street_address='street_address' AND city='city' AND zip='zip' AND latitude='latitude' AND longitude='longitude' AND facility_type='facility_type' AND maximum_vehicle_class='maximum_vehicle_class' AND open_date='open_date' AND expected_date='expected_date' AND date_last_confirmed='date_last_confirmed' AND updated_at='updated_at' AND unverified='unverified' AND restricted_access='restricted_access' AND ev_workplace_charging='ev_workplace_charging' AND access_days_time='access_days_time' AND ev_pricing='ev_pricing' AND loaded_run_id='loaded_run_id'), 0) FROM ev_stage.stg_station
  UNION ALL SELECT 'stg_station_port', COALESCE(SUM(station_id='station_id' AND level_code='level_code' AND port_count='port_count'), 0) FROM ev_stage.stg_station_port
  UNION ALL SELECT 'stg_station_connector', COALESCE(SUM(station_id='station_id' AND connector_code='connector_code'), 0) FROM ev_stage.stg_station_connector
  UNION ALL SELECT 'stg_station_relation', COALESCE(SUM(station_id='station_id' AND related_station_id='related_station_id'), 0) FROM ev_stage.stg_station_relation
  UNION ALL SELECT 'stg_vehicle_registration', COALESCE(SUM(state_code='state_code' AND year='year' AND fuel_type_id='fuel_type_id' AND vehicle_count='vehicle_count' AND loaded_run_id='loaded_run_id'), 0) FROM ev_stage.stg_vehicle_registration
  UNION ALL SELECT 'stg_electricity_price', COALESCE(SUM(state_code='state_code' AND period_month='period_month' AND sector_code='sector_id' AND price_cents_kwh='price_cents_kwh' AND loaded_run_id='loaded_run_id'), 0) FROM ev_stage.stg_electricity_price
  UNION ALL SELECT 'stg_exclusion_log', COALESCE(SUM(table_name='table' AND rule='rule' AND rows_excluded='rows_excluded'), 0) FROM ev_stage.stg_exclusion_log;

SELECT staging_table, header_rows,
       IF(header_rows = 1, 'OK', 'MISMATCH: compare the CSV header with 02_staging.sql') AS result
FROM tmp_headers
ORDER BY result DESC, staging_table;

CALL ev_stage.assert_true((SELECT COUNT(*) FROM tmp_headers WHERE header_rows <> 1) = 0,
  'Header check failed (column order, missing file, or CRLF line endings): see the result grid above');
CALL ev_stage.assert_true((SELECT COUNT(*) FROM ev_stage.stg_station) > 1,
  'stg_station has no data rows: run the import script before 03_load.sql');
DROP TEMPORARY TABLE tmp_headers;

-- Header rows have done their job; remove them before typing the data.
DELETE FROM ev_stage.stg_station_status       WHERE status_code     = 'status_code';
DELETE FROM ev_stage.stg_access_type          WHERE access_code     = 'access_code';
DELETE FROM ev_stage.stg_owner_type           WHERE owner_type_code = 'owner_type_code';
DELETE FROM ev_stage.stg_charging_level       WHERE level_code      = 'level_code';
DELETE FROM ev_stage.stg_connector_type       WHERE connector_code  = 'connector_code';
DELETE FROM ev_stage.stg_vehicle_fuel_type    WHERE fuel_type_id    = 'fuel_type_id';
DELETE FROM ev_stage.stg_energy_sector        WHERE sector_code     = 'sector_id';
DELETE FROM ev_stage.stg_census_division      WHERE division_code   = 'division_code';
DELETE FROM ev_stage.stg_state                WHERE state_code      = 'state_code';
DELETE FROM ev_stage.stg_ingestion_run        WHERE run_id          = 'run_id';
DELETE FROM ev_stage.stg_ev_network           WHERE network_id      = 'network_id';
DELETE FROM ev_stage.stg_federal_agency       WHERE agency_id       = 'agency_id';
DELETE FROM ev_stage.stg_station              WHERE station_id      = 'station_id';
DELETE FROM ev_stage.stg_station_port         WHERE station_id      = 'station_id';
DELETE FROM ev_stage.stg_station_connector    WHERE station_id      = 'station_id';
DELETE FROM ev_stage.stg_station_relation     WHERE station_id      = 'station_id';
DELETE FROM ev_stage.stg_vehicle_registration WHERE state_code      = 'state_code';
DELETE FROM ev_stage.stg_electricity_price    WHERE state_code      = 'state_code';
DELETE FROM ev_stage.stg_exclusion_log        WHERE table_name      = 'table';

START TRANSACTION;

-- -----------------------------------------------------------------------------
-- 2. Lookups (codes are the business keys; surrogate ids are assigned here once
--    and stay stable across reloads because upserts match on the UNIQUE code).
-- -----------------------------------------------------------------------------
INSERT INTO station_status (status_code, description)
SELECT * FROM (SELECT status_code, description FROM ev_stage.stg_station_status) AS src
ON DUPLICATE KEY UPDATE description = src.description;

INSERT INTO access_type (access_code, description)
SELECT * FROM (SELECT access_code, description FROM ev_stage.stg_access_type) AS src
ON DUPLICATE KEY UPDATE description = src.description;

INSERT INTO owner_type (owner_type_code, description)
SELECT * FROM (SELECT owner_type_code, description FROM ev_stage.stg_owner_type) AS src
ON DUPLICATE KEY UPDATE description = src.description;

INSERT INTO charging_level (level_code, description, counts_as_public_supply)
SELECT * FROM (
  SELECT level_code, description,
         CASE LOWER(counts_as_public_supply) WHEN 'true' THEN 1 WHEN 'false' THEN 0 END AS counts_as_public_supply
  FROM ev_stage.stg_charging_level) AS src
ON DUPLICATE KEY UPDATE description = src.description, counts_as_public_supply = src.counts_as_public_supply;

INSERT INTO connector_type (connector_code, description)
SELECT * FROM (SELECT connector_code, NULLIF(description, '') AS description FROM ev_stage.stg_connector_type) AS src
ON DUPLICATE KEY UPDATE description = src.description;

-- Fuel ids are fixed constants in Scripts/common/reference.py, so keep them.
INSERT INTO vehicle_fuel_type (fuel_type_id, fuel_name, is_plug_in)
SELECT * FROM (
  SELECT CAST(fuel_type_id AS UNSIGNED) AS fuel_type_id, fuel_name,
         CASE LOWER(is_plug_in) WHEN 'true' THEN 1 WHEN 'false' THEN 0 END AS is_plug_in
  FROM ev_stage.stg_vehicle_fuel_type) AS src
ON DUPLICATE KEY UPDATE fuel_name = src.fuel_name, is_plug_in = src.is_plug_in;

INSERT INTO energy_sector (sector_code, sector_name)
SELECT * FROM (SELECT sector_code, sector_name FROM ev_stage.stg_energy_sector) AS src
ON DUPLICATE KEY UPDATE sector_name = src.sector_name;

INSERT INTO census_division (division_code, division_name)
SELECT * FROM (SELECT division_code, division_name FROM ev_stage.stg_census_division) AS src
ON DUPLICATE KEY UPDATE division_name = src.division_name;

INSERT INTO state (state_code, state_name, division_id)
SELECT * FROM (
  SELECT s.state_code, s.state_name, d.division_id
  FROM ev_stage.stg_state s
  LEFT JOIN census_division d ON d.division_code = s.division_code) AS src
ON DUPLICATE KEY UPDATE state_name = src.state_name, division_id = src.division_id;

-- -----------------------------------------------------------------------------
-- 3. Lineage, networks, agencies
-- -----------------------------------------------------------------------------
INSERT INTO ingestion_run (run_id, source, snapshot_date, file_uri, file_hash, row_count,
                           started_at, finished_at, status)
SELECT * FROM (
  SELECT CAST(run_id AS UNSIGNED)                                   AS run_id,
         source,
         STR_TO_DATE(snapshot_date, '%Y-%m-%d')                     AS snapshot_date,
         file_uri,
         NULLIF(file_hash, '')                                      AS file_hash,
         CAST(ROUND(NULLIF(row_count, '')) AS UNSIGNED)             AS row_count,   -- may arrive as '123.0'
         STR_TO_DATE(LEFT(REPLACE(NULLIF(started_at, ''),  'T', ' '), 19), '%Y-%m-%d %H:%i:%s') AS started_at,
         STR_TO_DATE(LEFT(REPLACE(NULLIF(finished_at, ''), 'T', ' '), 19), '%Y-%m-%d %H:%i:%s') AS finished_at,
         status
  FROM ev_stage.stg_ingestion_run) AS src
ON DUPLICATE KEY UPDATE source = src.source, snapshot_date = src.snapshot_date,
  file_uri = src.file_uri, file_hash = src.file_hash, row_count = src.row_count,
  started_at = src.started_at, finished_at = src.finished_at, status = src.status;

-- Network ids in the CSV are renumbered on every cleaning run, so match on the code
-- and let ev_oltp keep its own stable ids.
INSERT INTO ev_network (network_code, network_web)
SELECT * FROM (SELECT network_code, NULLIF(network_web, '') AS network_web FROM ev_stage.stg_ev_network) AS src
ON DUPLICATE KEY UPDATE network_web = src.network_web;

INSERT INTO federal_agency (agency_id, agency_code, agency_name)
SELECT * FROM (
  SELECT CAST(agency_id AS UNSIGNED) AS agency_id, NULLIF(agency_code, '') AS agency_code,
         NULLIF(agency_name, '') AS agency_name
  FROM ev_stage.stg_federal_agency) AS src
ON DUPLICATE KEY UPDATE agency_code = src.agency_code, agency_name = src.agency_name;

-- -----------------------------------------------------------------------------
-- 4. Every code in the data must map to a lookup row. Shows the offenders, then
--    stops the load if there are any (nothing is dropped silently).
-- -----------------------------------------------------------------------------
CREATE TEMPORARY TABLE tmp_unmapped AS
          SELECT 'station.status_code' AS field, s.status_code AS value, COUNT(*) AS n_rows
            FROM ev_stage.stg_station s LEFT JOIN station_status x ON x.status_code = s.status_code
           WHERE x.status_id IS NULL GROUP BY s.status_code
UNION ALL SELECT 'station.access_code', s.access_code, COUNT(*)
            FROM ev_stage.stg_station s LEFT JOIN access_type x ON x.access_code = s.access_code
           WHERE x.access_type_id IS NULL GROUP BY s.access_code
UNION ALL SELECT 'station.owner_type_code', s.owner_type_code, COUNT(*)
            FROM ev_stage.stg_station s LEFT JOIN owner_type x ON x.owner_type_code = s.owner_type_code
           WHERE s.owner_type_code <> '' AND x.owner_type_id IS NULL GROUP BY s.owner_type_code
UNION ALL SELECT 'station.state_code', s.state_code, COUNT(*)
            FROM ev_stage.stg_station s LEFT JOIN state x ON x.state_code = s.state_code
           WHERE x.state_id IS NULL GROUP BY s.state_code
UNION ALL SELECT 'station.network_id', s.network_id, COUNT(*)
            FROM ev_stage.stg_station s
            LEFT JOIN ev_stage.stg_ev_network sn ON sn.network_id = s.network_id
            LEFT JOIN ev_network x ON x.network_code = sn.network_code
           WHERE s.network_id <> '' AND x.network_id IS NULL GROUP BY s.network_id
UNION ALL SELECT 'station_port.level_code', p.level_code, COUNT(*)
            FROM ev_stage.stg_station_port p LEFT JOIN charging_level x ON x.level_code = p.level_code
           WHERE x.level_id IS NULL GROUP BY p.level_code
UNION ALL SELECT 'station_connector.connector_code', c.connector_code, COUNT(*)
            FROM ev_stage.stg_station_connector c LEFT JOIN connector_type x ON x.connector_code = c.connector_code
           WHERE x.connector_type_id IS NULL GROUP BY c.connector_code
UNION ALL SELECT 'vehicle_registration.state_code', r.state_code, COUNT(*)
            FROM ev_stage.stg_vehicle_registration r LEFT JOIN state x ON x.state_code = r.state_code
           WHERE x.state_id IS NULL GROUP BY r.state_code
UNION ALL SELECT 'electricity_price.state_code', e.state_code, COUNT(*)
            FROM ev_stage.stg_electricity_price e LEFT JOIN state x ON x.state_code = e.state_code
           WHERE x.state_id IS NULL GROUP BY e.state_code
UNION ALL SELECT 'electricity_price.sector_code', e.sector_code, COUNT(*)
            FROM ev_stage.stg_electricity_price e LEFT JOIN energy_sector x ON x.sector_code = e.sector_code
           WHERE x.sector_id IS NULL GROUP BY e.sector_code
UNION ALL SELECT 'state.division_code', s.division_code, COUNT(*)
            FROM ev_stage.stg_state s LEFT JOIN census_division x ON x.division_code = s.division_code
           WHERE x.division_id IS NULL GROUP BY s.division_code;

SELECT * FROM tmp_unmapped;   -- empty result = every code maps
CALL ev_stage.assert_true((SELECT COUNT(*) FROM tmp_unmapped) = 0,
  'Unmapped codes found: see the result grid above (add them to reference.py / the lookup CSV)');
DROP TEMPORARY TABLE tmp_unmapped;

-- -----------------------------------------------------------------------------
-- 5. Stations and their children
-- -----------------------------------------------------------------------------
INSERT INTO station (station_id, station_name, fuel_type_code, status_id, access_type_id,
                     owner_type_id, network_id, federal_agency_id, state_id, street_address,
                     city, zip, latitude, longitude, facility_type, maximum_vehicle_class,
                     open_date, expected_date, date_last_confirmed, updated_at, unverified,
                     restricted_access, ev_workplace_charging, access_days_time, ev_pricing,
                     loaded_run_id)
SELECT * FROM (
  SELECT CAST(s.station_id AS UNSIGNED)                        AS station_id,
         s.station_name,
         s.fuel_type_code,
         st.status_id,
         a.access_type_id,
         o.owner_type_id,
         n.network_id,
         CAST(NULLIF(s.federal_agency_id, '') AS UNSIGNED)     AS federal_agency_id,
         g.state_id,
         NULLIF(s.street_address, '')                          AS street_address,
         NULLIF(s.city, '')                                    AS city,
         NULLIF(s.zip, '')                                     AS zip,
         CAST(NULLIF(s.latitude, '')  AS DECIMAL(9,6))         AS latitude,
         CAST(NULLIF(s.longitude, '') AS DECIMAL(9,6))         AS longitude,
         NULLIF(s.facility_type, '')                           AS facility_type,
         NULLIF(s.maximum_vehicle_class, '')                   AS maximum_vehicle_class,
         -- Dates use STR_TO_DATE: CAST(NULLIF(x, '') AS DATE) evaluates NULLIF in an
         -- integer context in MySQL and returns NULL for valid dates.
         STR_TO_DATE(NULLIF(s.open_date, ''),           '%Y-%m-%d') AS open_date,
         STR_TO_DATE(NULLIF(s.expected_date, ''),       '%Y-%m-%d') AS expected_date,
         STR_TO_DATE(NULLIF(s.date_last_confirmed, ''), '%Y-%m-%d') AS date_last_confirmed,
         STR_TO_DATE(LEFT(REPLACE(NULLIF(s.updated_at, ''), 'T', ' '), 19), '%Y-%m-%d %H:%i:%s') AS updated_at,
         CASE LOWER(s.unverified)            WHEN 'true' THEN 1 WHEN 'false' THEN 0 END AS unverified,
         CASE LOWER(s.restricted_access)     WHEN 'true' THEN 1 WHEN 'false' THEN 0 END AS restricted_access,
         CASE LOWER(s.ev_workplace_charging) WHEN 'true' THEN 1 WHEN 'false' THEN 0 END AS ev_workplace_charging,
         NULLIF(s.access_days_time, '')                        AS access_days_time,
         NULLIF(s.ev_pricing, '')                              AS ev_pricing,
         CAST(s.loaded_run_id AS UNSIGNED)                     AS loaded_run_id
  FROM ev_stage.stg_station s
  LEFT JOIN station_status st         ON st.status_code     = s.status_code
  LEFT JOIN access_type a             ON a.access_code      = s.access_code
  LEFT JOIN owner_type o              ON o.owner_type_code  = s.owner_type_code
  LEFT JOIN ev_stage.stg_ev_network sn ON sn.network_id     = s.network_id
  LEFT JOIN ev_network n              ON n.network_code     = sn.network_code
  LEFT JOIN state g                   ON g.state_code       = s.state_code
) AS src
ON DUPLICATE KEY UPDATE
  station_name = src.station_name, fuel_type_code = src.fuel_type_code,
  status_id = src.status_id, access_type_id = src.access_type_id,
  owner_type_id = src.owner_type_id, network_id = src.network_id,
  federal_agency_id = src.federal_agency_id, state_id = src.state_id,
  street_address = src.street_address, city = src.city, zip = src.zip,
  latitude = src.latitude, longitude = src.longitude, facility_type = src.facility_type,
  maximum_vehicle_class = src.maximum_vehicle_class, open_date = src.open_date,
  expected_date = src.expected_date, date_last_confirmed = src.date_last_confirmed,
  updated_at = src.updated_at, unverified = src.unverified,
  restricted_access = src.restricted_access, ev_workplace_charging = src.ev_workplace_charging,
  access_days_time = src.access_days_time, ev_pricing = src.ev_pricing,
  loaded_run_id = src.loaded_run_id;

INSERT INTO station_port (station_id, level_id, port_count)
SELECT * FROM (
  SELECT CAST(p.station_id AS UNSIGNED) AS station_id, l.level_id,
         CAST(p.port_count AS UNSIGNED) AS port_count
  FROM ev_stage.stg_station_port p
  LEFT JOIN charging_level l ON l.level_code = p.level_code) AS src
ON DUPLICATE KEY UPDATE port_count = src.port_count;

INSERT INTO station_connector (station_id, connector_type_id)
SELECT * FROM (
  SELECT CAST(c.station_id AS UNSIGNED) AS station_id, t.connector_type_id
  FROM ev_stage.stg_station_connector c
  LEFT JOIN connector_type t ON t.connector_code = c.connector_code) AS src
ON DUPLICATE KEY UPDATE connector_type_id = src.connector_type_id;   -- no-op: row already exists

INSERT INTO station_relation (station_id, related_station_id)
SELECT * FROM (
  SELECT CAST(station_id AS UNSIGNED) AS station_id,
         CAST(related_station_id AS UNSIGNED) AS related_station_id
  FROM ev_stage.stg_station_relation) AS src
ON DUPLICATE KEY UPDATE related_station_id = src.related_station_id;  -- no-op

-- -----------------------------------------------------------------------------
-- 6. Demand and cost
-- -----------------------------------------------------------------------------
INSERT INTO vehicle_registration (state_id, year, fuel_type_id, vehicle_count, loaded_run_id)
SELECT * FROM (
  SELECT g.state_id, CAST(r.year AS UNSIGNED) AS year, CAST(r.fuel_type_id AS UNSIGNED) AS fuel_type_id,
         CAST(r.vehicle_count AS UNSIGNED) AS vehicle_count, CAST(r.loaded_run_id AS UNSIGNED) AS loaded_run_id
  FROM ev_stage.stg_vehicle_registration r
  LEFT JOIN state g ON g.state_code = r.state_code) AS src
ON DUPLICATE KEY UPDATE vehicle_count = src.vehicle_count, loaded_run_id = src.loaded_run_id;

INSERT INTO electricity_price (state_id, period_month, sector_id, price_cents_kwh, loaded_run_id)
SELECT * FROM (
  SELECT g.state_id, STR_TO_DATE(e.period_month, '%Y-%m-%d') AS period_month, x.sector_id,
         CAST(e.price_cents_kwh AS DECIMAL(6,2)) AS price_cents_kwh,
         CAST(e.loaded_run_id AS UNSIGNED) AS loaded_run_id
  FROM ev_stage.stg_electricity_price e
  LEFT JOIN state g         ON g.state_code  = e.state_code
  LEFT JOIN energy_sector x ON x.sector_code = e.sector_code) AS src
ON DUPLICATE KEY UPDATE price_cents_kwh = src.price_cents_kwh, loaded_run_id = src.loaded_run_id;

COMMIT;

-- -----------------------------------------------------------------------------
-- 7. Load report: staged rows vs rows now in ev_oltp, and the cleaning exclusion log.
-- -----------------------------------------------------------------------------
SELECT 'station_status' AS oltp_table, (SELECT COUNT(*) FROM ev_stage.stg_station_status) AS staged_rows, (SELECT COUNT(*) FROM station_status) AS oltp_rows
UNION ALL SELECT 'access_type',          (SELECT COUNT(*) FROM ev_stage.stg_access_type),          (SELECT COUNT(*) FROM access_type)
UNION ALL SELECT 'owner_type',           (SELECT COUNT(*) FROM ev_stage.stg_owner_type),           (SELECT COUNT(*) FROM owner_type)
UNION ALL SELECT 'charging_level',       (SELECT COUNT(*) FROM ev_stage.stg_charging_level),       (SELECT COUNT(*) FROM charging_level)
UNION ALL SELECT 'connector_type',       (SELECT COUNT(*) FROM ev_stage.stg_connector_type),       (SELECT COUNT(*) FROM connector_type)
UNION ALL SELECT 'vehicle_fuel_type',    (SELECT COUNT(*) FROM ev_stage.stg_vehicle_fuel_type),    (SELECT COUNT(*) FROM vehicle_fuel_type)
UNION ALL SELECT 'energy_sector',        (SELECT COUNT(*) FROM ev_stage.stg_energy_sector),        (SELECT COUNT(*) FROM energy_sector)
UNION ALL SELECT 'census_division',      (SELECT COUNT(*) FROM ev_stage.stg_census_division),      (SELECT COUNT(*) FROM census_division)
UNION ALL SELECT 'state',                (SELECT COUNT(*) FROM ev_stage.stg_state),                (SELECT COUNT(*) FROM state)
UNION ALL SELECT 'ingestion_run',        (SELECT COUNT(*) FROM ev_stage.stg_ingestion_run),        (SELECT COUNT(*) FROM ingestion_run)
UNION ALL SELECT 'ev_network',           (SELECT COUNT(*) FROM ev_stage.stg_ev_network),           (SELECT COUNT(*) FROM ev_network)
UNION ALL SELECT 'federal_agency',       (SELECT COUNT(*) FROM ev_stage.stg_federal_agency),       (SELECT COUNT(*) FROM federal_agency)
UNION ALL SELECT 'station',              (SELECT COUNT(*) FROM ev_stage.stg_station),              (SELECT COUNT(*) FROM station)
UNION ALL SELECT 'station_port',         (SELECT COUNT(*) FROM ev_stage.stg_station_port),         (SELECT COUNT(*) FROM station_port)
UNION ALL SELECT 'station_connector',    (SELECT COUNT(*) FROM ev_stage.stg_station_connector),    (SELECT COUNT(*) FROM station_connector)
UNION ALL SELECT 'station_relation',     (SELECT COUNT(*) FROM ev_stage.stg_station_relation),     (SELECT COUNT(*) FROM station_relation)
UNION ALL SELECT 'vehicle_registration', (SELECT COUNT(*) FROM ev_stage.stg_vehicle_registration), (SELECT COUNT(*) FROM vehicle_registration)
UNION ALL SELECT 'electricity_price',    (SELECT COUNT(*) FROM ev_stage.stg_electricity_price),    (SELECT COUNT(*) FROM electricity_price);

SELECT table_name AS cleaned_table, rule, CAST(rows_excluded AS UNSIGNED) AS rows_excluded
FROM ev_stage.stg_exclusion_log
ORDER BY cleaned_table, rows_excluded DESC;
