
-- Part C: Reference Dimensions from Part A Clean Snapshot
-- Source: clean/2026-11-26/
-- Prerequisite: CSV files uploaded to Bronze raw_files Volume

CREATE OR REPLACE TABLE workspace.cnde_silver_rebuilt.state
USING DELTA AS
SELECT
    CAST(state_code AS STRING) AS state_code,
    CAST(state_name AS STRING) AS state_name,
    CAST(division_code AS STRING) AS division_code
FROM read_files(
    '/Volumes/workspace/cnde_bronze/raw_files/state.csv',
    format => 'csv',
    header => true
);

CREATE OR REPLACE TABLE workspace.cnde_silver_rebuilt.vehicle_fuel_type
USING DELTA AS
SELECT
    CAST(fuel_type_id AS BIGINT) AS fuel_type_id,
    CAST(fuel_name AS STRING) AS fuel_name,
    CAST(is_plug_in AS BOOLEAN) AS is_plug_in
FROM read_files(
    '/Volumes/workspace/cnde_bronze/raw_files/vehicle_fuel_type.csv',
    format => 'csv',
    header => true
);

SELECT
    'state' AS table_name,
    COUNT(*) AS total_rows,
    COUNT(DISTINCT state_code) AS unique_keys,
    COUNT(*) - COUNT(state_code) AS null_keys
FROM workspace.cnde_silver_rebuilt.state

UNION ALL

SELECT
    'vehicle_fuel_type',
    COUNT(*),
    COUNT(DISTINCT fuel_type_id),
    COUNT(*) - COUNT(fuel_type_id)
FROM workspace.cnde_silver_rebuilt.vehicle_fuel_type;
