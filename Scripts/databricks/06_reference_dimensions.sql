
-- Part C: Silver reference dimensions
-- Requires the existing reference tables.
-- Source: Part A reference mappings / verified fixtures.

CREATE OR REPLACE TABLE
    workspace.cnde_silver_rebuilt.state
USING DELTA AS
SELECT state_code, state_name, division_code
FROM workspace.cnde_bronze.bronze_state;

CREATE OR REPLACE TABLE
    workspace.cnde_silver_rebuilt.vehicle_fuel_type
USING DELTA AS
SELECT fuel_type_id, fuel_name, is_plug_in
FROM workspace.cnde_silver.vehicle_fuel_type;

-- Validate record counts, unique keys and null keys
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
