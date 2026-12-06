-- CNDE Part C - Read-only validation suite
-- Target: Databricks SQL Editor / serverless SQL warehouse
-- Prerequisites: both Gold tables and the eight cnde_silver_rebuilt tables exist.

-- A. Expected Delta table row counts: eight Silver tables
SELECT 'station' AS table_name, COUNT(*) AS actual, 91750 AS expected
FROM workspace.cnde_silver_rebuilt.station
UNION ALL
SELECT 'station_port', COUNT(*), 93557
FROM workspace.cnde_silver_rebuilt.station_port
UNION ALL
SELECT 'vehicle_registration', COUNT(*), 6120
FROM workspace.cnde_silver_rebuilt.vehicle_registration
UNION ALL
SELECT 'electricity_price', COUNT(*), 15757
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

-- B. 51-state completeness and decision-gate totals
SELECT
  COUNT(*) AS total_states,
  COUNT(DISTINCT state_code) AS unique_states,
  COUNT(*) - COUNT(gap_score) AS missing_scores,
  SUM(CASE WHEN decision_gate = 'BUILD NOW' THEN 1 ELSE 0 END) AS build_now,
  SUM(CASE WHEN decision_gate = 'PILOT' THEN 1 ELSE 0 END) AS pilot,
  SUM(CASE WHEN decision_gate = 'DEPRIORITIZE' THEN 1 ELSE 0 END) AS deprioritize
FROM workspace.cnde_gold.state_gap_score_rebuilt;

-- C. Primary key uniqueness (return 0 rows if all primary keys are unique)
SELECT station_id, COUNT(*) AS n
FROM workspace.cnde_silver_rebuilt.station
GROUP BY station_id HAVING COUNT(*) > 1;

SELECT station_id, level_code, COUNT(*) AS n
FROM workspace.cnde_silver_rebuilt.station_port
GROUP BY station_id, level_code HAVING COUNT(*) > 1;

-- D. Orphan station-port references (expected 0)
SELECT COUNT(*) AS orphan_ports
FROM workspace.cnde_silver_rebuilt.station_port p
LEFT ANTI JOIN workspace.cnde_silver_rebuilt.station s
  ON p.station_id = s.station_id;

-- E. Full row-level Gold agreement; 0 / 0 expected
WITH rebuilt_only AS (
  SELECT * FROM workspace.cnde_gold.state_gap_score_rebuilt
  EXCEPT ALL
  SELECT * FROM workspace.cnde_gold.state_gap_score
), original_only AS (
  SELECT * FROM workspace.cnde_gold.state_gap_score
  EXCEPT ALL
  SELECT * FROM workspace.cnde_gold.state_gap_score_rebuilt
)
SELECT 'Rebuilt only' AS difference_type, COUNT(*) AS differences
FROM rebuilt_only
UNION ALL
SELECT 'Original only', COUNT(*)
FROM original_only;

-- F. Important limitation: matching bridge-table row counts does not establish
-- complete content equality. For a field-by-field reconciliation, load the
-- Part A clean CSV for station_connector and station_relation to a separate
-- Databricks reference schema and run bidirectional EXCEPT ALL on their keys.
