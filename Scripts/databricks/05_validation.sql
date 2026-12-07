-- CNDE Part C - Read-only validation suite
-- Target: Databricks SQL Editor / serverless SQL warehouse
-- Prerequisites: Bronze prices, rebuilt Gold and eight rebuilt Silver tables.
-- Section H also requires original Silver prices and the staged December 6 clean CSV.

-- A. Expected Silver row counts for the pinned mixed-version inputs
SELECT 'station' AS table_name, COUNT(*) AS actual, 91750 AS expected
FROM workspace.cnde_silver_rebuilt.station
UNION ALL
SELECT 'station_port', COUNT(*), 93557
FROM workspace.cnde_silver_rebuilt.station_port
UNION ALL
SELECT 'vehicle_registration', COUNT(*), 6120
FROM workspace.cnde_silver_rebuilt.vehicle_registration
UNION ALL
SELECT 'electricity_price', COUNT(*), 31516
FROM workspace.cnde_silver_rebuilt.electricity_price
UNION ALL
SELECT 'station_connector', COUNT(*), 103852
FROM workspace.cnde_silver_rebuilt.station_connector
UNION ALL
SELECT 'station_relation', COUNT(*), 1088
FROM workspace.cnde_silver_rebuilt.station_relation
UNION ALL
SELECT 'ev_network', COUNT(*), 99
FROM workspace.cnde_silver_rebuilt.ev_network
UNION ALL
SELECT 'federal_agency', COUNT(*), 29
FROM workspace.cnde_silver_rebuilt.federal_agency;

-- B. 51-state completeness, compatibility aliases, and scenario results
SELECT
  COUNT(*) AS total_states,
  COUNT(DISTINCT state_code) AS unique_states,
  COUNT(*) - COUNT(gap_score_com) AS missing_com_scores,
  COUNT(*) - COUNT(gap_score_res) AS missing_res_scores,
  COUNT_IF(NOT (gap_score <=> gap_score_com)) AS primary_score_mismatches,
  COUNT_IF(NOT (cost_percentile <=> com_cost_percentile)
        OR NOT (months_with_price <=> com_months_with_price)) AS primary_cost_mismatches,
  COUNT_IF(NOT (com_months_with_price <=> 12)
        OR NOT (res_months_with_price <=> 12)) AS incomplete_price_windows,
  COUNT_IF(robust_top5) AS robust_top5_states,
  SUM(CASE WHEN decision_gate = 'BUILD NOW' THEN 1 ELSE 0 END) AS build_now,
  SUM(CASE WHEN decision_gate = 'PILOT' THEN 1 ELSE 0 END) AS pilot,
  SUM(CASE WHEN decision_gate = 'DEPRIORITIZE' THEN 1 ELSE 0 END) AS deprioritize
FROM workspace.cnde_gold.state_gap_score_rebuilt;

-- Report the current shortlist and scenario overlap without fixing future rankings.
SELECT state_code, state_name, gap_score_com, gap_score_res,
       rank_com, rank_res, rank_change, robust_top5, decision_gate, decision_gate_res
FROM workspace.cnde_gold.state_gap_score_rebuilt
WHERE rank_com <= 5 OR rank_res <= 5
ORDER BY rank_com;

-- C. Primary key uniqueness (return 0 rows if all primary keys are unique)
SELECT station_id, COUNT(*) AS n
FROM workspace.cnde_silver_rebuilt.station
GROUP BY station_id HAVING COUNT(*) > 1;

SELECT station_id, level_code, COUNT(*) AS n
FROM workspace.cnde_silver_rebuilt.station_port
GROUP BY station_id, level_code HAVING COUNT(*) > 1;

SELECT state_code, period_month, sector_id, COUNT(*) AS n
FROM workspace.cnde_silver_rebuilt.electricity_price
GROUP BY state_code, period_month, sector_id HAVING COUNT(*) > 1;

-- D. Orphan station-port references (expected 0)
SELECT COUNT(*) AS orphan_ports
FROM workspace.cnde_silver_rebuilt.station_port p
LEFT ANTI JOIN workspace.cnde_silver_rebuilt.station s
  ON p.station_id = s.station_id;

-- E. Optional benchmark Gold reconciliation is in 07_optional_gold_reconciliation.sql.

-- F. Full bridge/lookup reference reconciliation is documented in the validation report.
-- These comparisons use Part A clean CSV snapshots staged in the Volume.

-- G. Electricity snapshot lineage and sector counts.
-- December 6 Bronze: 19,158 rows per sector. Silver: COM 15,759 and RES 15,757.
SELECT sectorid AS sector_id, COUNT(*) AS row_count
FROM workspace.cnde_bronze.bronze_prices
GROUP BY sectorid
ORDER BY sector_id;

SELECT loaded_run_id, sector_id, COUNT(*) AS row_count,
       COUNT(DISTINCT state_code) AS jurisdictions
FROM workspace.cnde_silver_rebuilt.electricity_price
GROUP BY loaded_run_id, sector_id
ORDER BY sector_id;

-- H. Exact Silver-to-CSV check. Stage the dated Part A electricity_price.csv at
-- the path below. Both directions must be zero for each Silver table.
-- Compare all five typed fields at full price precision, including loaded_run_id.
WITH csv_prices AS (
    SELECT state_code, CAST(period_month AS DATE) AS period_month, sector_id,
           CAST(price_cents_kwh AS DOUBLE) AS price_cents_kwh,
           CAST(loaded_run_id AS BIGINT) AS loaded_run_id
    FROM read_files(
        '/Volumes/workspace/cnde_bronze/raw_files/clean_2026-12-06_electricity_price.csv',
        format => 'csv',
        header => true
    )
), expected_prices AS (
    SELECT v.silver_version, c.*
    FROM csv_prices c
    CROSS JOIN (VALUES ('original'), ('rebuilt')) AS v(silver_version)
), actual_prices AS (
    SELECT 'original' AS silver_version, state_code, CAST(period_month AS DATE) AS period_month,
           sector_id, CAST(price_cents_kwh AS DOUBLE) AS price_cents_kwh,
           CAST(loaded_run_id AS BIGINT) AS loaded_run_id
    FROM workspace.cnde_silver.electricity_price
    UNION ALL
    SELECT 'rebuilt', state_code, CAST(period_month AS DATE), sector_id,
           CAST(price_cents_kwh AS DOUBLE), CAST(loaded_run_id AS BIGINT)
    FROM workspace.cnde_silver_rebuilt.electricity_price
), silver_only AS (
    SELECT * FROM actual_prices
    EXCEPT ALL
    SELECT * FROM expected_prices
), csv_only AS (
    SELECT * FROM expected_prices
    EXCEPT ALL
    SELECT * FROM actual_prices
)
SELECT 'Silver only' AS difference_type,
       COUNT_IF(silver_version = 'original') AS original_differences,
       COUNT_IF(silver_version = 'rebuilt') AS rebuilt_differences
FROM silver_only
UNION ALL
SELECT 'CSV only', COUNT_IF(silver_version = 'original'), COUNT_IF(silver_version = 'rebuilt')
FROM csv_only;
