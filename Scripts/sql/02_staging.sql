-- =============================================================================
-- 02_staging.sql  |  Landing tables for the clean CSVs in the GCS bucket
-- Run BEFORE every import: it empties ev_stage so imports never append twice.
--
-- Why staging: `gcloud sql import csv` loads columns by POSITION, imports the header
-- row as data, and turns empty fields into '' (not NULL). So every column here is
-- text, in exactly the order Scripts/common/cleaning.py writes it. 03_load.sql then
-- checks the header rows, casts types, maps codes to surrogate keys, and upserts.
-- =============================================================================

CREATE DATABASE IF NOT EXISTS ev_stage CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;
USE ev_stage;

DROP TABLE IF EXISTS stg_station_status, stg_access_type, stg_owner_type, stg_charging_level,
                     stg_connector_type, stg_vehicle_fuel_type, stg_energy_sector,
                     stg_census_division, stg_state, stg_ingestion_run, stg_ev_network,
                     stg_federal_agency, stg_station, stg_station_port, stg_station_connector,
                     stg_station_relation, stg_vehicle_registration, stg_electricity_price,
                     stg_exclusion_log;

-- Lookups
CREATE TABLE stg_station_status    (status_code VARCHAR(255), description VARCHAR(1000));
CREATE TABLE stg_access_type       (access_code VARCHAR(255), description VARCHAR(1000));
CREATE TABLE stg_owner_type        (owner_type_code VARCHAR(255), description VARCHAR(1000));
CREATE TABLE stg_charging_level    (level_code VARCHAR(255), description VARCHAR(1000),
                                    counts_as_public_supply VARCHAR(255));
CREATE TABLE stg_connector_type    (connector_code VARCHAR(255), description VARCHAR(1000));
CREATE TABLE stg_vehicle_fuel_type (fuel_type_id VARCHAR(255), fuel_name VARCHAR(1000),
                                    is_plug_in VARCHAR(255));
CREATE TABLE stg_energy_sector     (sector_code VARCHAR(255), sector_name VARCHAR(1000));  -- CSV header: sector_id
CREATE TABLE stg_census_division   (division_code VARCHAR(255), division_name VARCHAR(1000));
CREATE TABLE stg_state             (state_code VARCHAR(255), state_name VARCHAR(1000),
                                    division_code VARCHAR(255));

-- Lineage
CREATE TABLE stg_ingestion_run (run_id VARCHAR(255), source VARCHAR(255), snapshot_date VARCHAR(255),
                                file_uri VARCHAR(2000), file_hash VARCHAR(255), row_count VARCHAR(255),
                                started_at VARCHAR(255), finished_at VARCHAR(255), status VARCHAR(255));

-- Station side
CREATE TABLE stg_ev_network     (network_id VARCHAR(255), network_code VARCHAR(1000), network_web TEXT);
CREATE TABLE stg_federal_agency (agency_id VARCHAR(255), agency_code VARCHAR(1000), agency_name VARCHAR(1000));
CREATE TABLE stg_station (
  station_id VARCHAR(255), station_name VARCHAR(1000), fuel_type_code VARCHAR(255),
  status_code VARCHAR(255), access_code VARCHAR(255), owner_type_code VARCHAR(255),
  network_id VARCHAR(255), federal_agency_id VARCHAR(255), state_code VARCHAR(255),
  street_address VARCHAR(1000), city VARCHAR(1000), zip VARCHAR(255),
  latitude VARCHAR(255), longitude VARCHAR(255), facility_type VARCHAR(1000),
  maximum_vehicle_class VARCHAR(255), open_date VARCHAR(255), expected_date VARCHAR(255),
  date_last_confirmed VARCHAR(255), updated_at VARCHAR(255), unverified VARCHAR(255),
  restricted_access VARCHAR(255), ev_workplace_charging VARCHAR(255),
  access_days_time TEXT, ev_pricing TEXT, loaded_run_id VARCHAR(255)
);
CREATE TABLE stg_station_port      (station_id VARCHAR(255), level_code VARCHAR(255), port_count VARCHAR(255));
CREATE TABLE stg_station_connector (station_id VARCHAR(255), connector_code VARCHAR(255));
CREATE TABLE stg_station_relation  (station_id VARCHAR(255), related_station_id VARCHAR(255));

-- Demand and cost
CREATE TABLE stg_vehicle_registration (state_code VARCHAR(255), year VARCHAR(255), fuel_type_id VARCHAR(255),
                                       vehicle_count VARCHAR(255), loaded_run_id VARCHAR(255));
CREATE TABLE stg_electricity_price    (state_code VARCHAR(255), period_month VARCHAR(255),
                                       sector_code VARCHAR(255),   -- CSV header: sector_id
                                       price_cents_kwh VARCHAR(255), loaded_run_id VARCHAR(255));

-- Governance evidence from cleaning (rows each cleaning rule removed). Staging only:
-- it is not an ERD entity, but 03_load.sql reports it next to the load counts.
CREATE TABLE stg_exclusion_log (table_name VARCHAR(255), rule VARCHAR(1000), rows_excluded VARCHAR(255));  -- CSV header: table

-- Fails the running script with a readable message when a check is false.
-- Used by 03_load.sql and 04_assertions.sql so a bad load stops instead of half-loading.
DROP PROCEDURE IF EXISTS assert_true;
DELIMITER $$
CREATE PROCEDURE assert_true(IN ok BOOLEAN, IN msg VARCHAR(255))
BEGIN
  IF ok IS NULL OR NOT ok THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = msg;
  END IF;
END $$
DELIMITER ;
