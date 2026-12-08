-- =============================================================================
-- 04_assertions.sql  |  Data-quality and integrity checks on ev_oltp (PRO-05)
-- Run after 03_load.sql. Same file runs in CI against the mysql:8.4 container.
--   severity = error : integrity rule; the script stops (SIGNAL) if any fails
--   severity = warn  : data fact to explain in the deck, never blocks the load
-- PK, FK, NOT NULL and CHECK constraints already guarantee key integrity; these
-- checks cover the rules the schema cannot express.
-- =============================================================================

USE ev_oltp;

DROP TEMPORARY TABLE IF EXISTS tmp_checks;
CREATE TEMPORARY TABLE tmp_checks (
  severity  VARCHAR(5)   NOT NULL,
  check_name VARCHAR(100) NOT NULL,
  expected  VARCHAR(60)  NOT NULL,
  actual    VARCHAR(60)  NOT NULL,
  passed    BOOLEAN      NOT NULL
);

-- Grain and coverage --------------------------------------------------------------
INSERT INTO tmp_checks
SELECT 'error', 'state: 50 states + DC', '51', COUNT(*), COUNT(*) = 51 FROM state;

INSERT INTO tmp_checks
SELECT 'error', 'census_division rows (EIA divisions)', '10', COUNT(*), COUNT(*) = 10 FROM census_division;

INSERT INTO tmp_checks
SELECT 'error', 'registrations: years with != 51 states x 12 fuels', '0', COUNT(*), COUNT(*) = 0
FROM (SELECT year FROM vehicle_registration GROUP BY year HAVING COUNT(*) <> 51 * 12) AS y;

INSERT INTO tmp_checks
SELECT 'error', 'registrations: year range', '2016..current year',
       CONCAT(MIN(year), '..', MAX(year)), MIN(year) >= 2016 AND MAX(year) <= YEAR(CURDATE())
FROM vehicle_registration;

INSERT INTO tmp_checks
SELECT 'warn', 'prices: state-months missing for a sector', '0', COUNT(*), COUNT(*) = 0
FROM (SELECT period_month, sector_id FROM electricity_price
      GROUP BY period_month, sector_id HAVING COUNT(*) <> 51) AS m;

-- Business rules the schema cannot express -----------------------------------------
INSERT INTO tmp_checks
SELECT 'error', 'expected_date only on planned (P) or temporarily unavailable (T)', '0',
       COUNT(*), COUNT(*) = 0
FROM station s JOIN station_status st ON st.status_id = s.status_id
WHERE s.expected_date IS NOT NULL AND st.status_code NOT IN ('P', 'T');

INSERT INTO tmp_checks
SELECT 'error', 'lineage: fact rows point at a run of the right source', '0', COUNT(*), COUNT(*) = 0
FROM (
  SELECT r.source FROM station s JOIN ingestion_run r ON r.run_id = s.loaded_run_id
   WHERE r.source <> 'afdc_stations'
  UNION ALL
  SELECT r.source FROM vehicle_registration v JOIN ingestion_run r ON r.run_id = v.loaded_run_id
   WHERE r.source <> 'afdc_registrations'
  UNION ALL
  SELECT r.source FROM electricity_price e JOIN ingestion_run r ON r.run_id = e.loaded_run_id
   WHERE r.source <> 'eia_prices'
) AS bad;

INSERT INTO tmp_checks
SELECT 'error', 'station_relation pairs both exist (no dangling ids)', '0', COUNT(*), COUNT(*) = 0
FROM station_relation r LEFT JOIN station s ON s.station_id = r.related_station_id
WHERE s.station_id IS NULL;

-- Data facts (thresholds are starting values; tune with the team) -----------------
INSERT INTO tmp_checks
SELECT 'warn', 'stations missing coordinates (share)', '< 1%',
       CONCAT(ROUND(100 * AVG(latitude IS NULL OR longitude IS NULL), 2), '%'),
       AVG(latitude IS NULL OR longitude IS NULL) < 0.01
FROM station;

INSERT INTO tmp_checks
SELECT 'warn', 'stations with no port counts (kept, logged by Part A)', '0', COUNT(*), COUNT(*) = 0
FROM station s LEFT JOIN station_port p ON p.station_id = s.station_id
WHERE p.station_id IS NULL;

INSERT INTO tmp_checks
SELECT 'warn', 'states with zero public L2/DCFC ports at available stations', '0', COUNT(*), COUNT(*) = 0
FROM state g
WHERE NOT EXISTS (
  SELECT 1 FROM station s
  JOIN station_status st ON st.status_id = s.status_id AND st.status_code = 'E'
  JOIN access_type a     ON a.access_type_id = s.access_type_id AND a.access_code = 'public'
  JOIN station_port p    ON p.station_id = s.station_id
  JOIN charging_level l  ON l.level_id = p.level_id AND l.counts_as_public_supply
  WHERE s.state_id = g.state_id);

INSERT INTO tmp_checks
SELECT 'warn', 'states with 0 plug-in EVs in the latest year (rounding to 100)', '0', COUNT(*), COUNT(*) = 0
FROM (
  SELECT v.state_id FROM vehicle_registration v
  JOIN vehicle_fuel_type f ON f.fuel_type_id = v.fuel_type_id AND f.is_plug_in
  WHERE v.year = (SELECT MAX(year) FROM vehicle_registration)
  GROUP BY v.state_id HAVING SUM(v.vehicle_count) = 0) AS z;

INSERT INTO tmp_checks
SELECT 'warn', 'residential price outside 5-60 cents/kWh', '0', COUNT(*), COUNT(*) = 0
FROM electricity_price e JOIN energy_sector x ON x.sector_id = e.sector_id AND x.sector_code = 'RES'
WHERE e.price_cents_kwh NOT BETWEEN 5 AND 60;

INSERT INTO tmp_checks
SELECT 'warn', 'commercial price outside 5-60 cents/kWh', '0', COUNT(*), COUNT(*) = 0
FROM electricity_price e JOIN energy_sector x ON x.sector_id = e.sector_id AND x.sector_code = 'COM'
WHERE e.price_cents_kwh NOT BETWEEN 5 AND 60;

-- Both sectors drive the gap score (COM main, RES check): every state needs 12 months of each.
INSERT INTO tmp_checks
SELECT 'warn', 'states missing COM or RES months in their sector''s latest 12', '0', COUNT(*), COUNT(*) = 0
FROM state g
WHERE (SELECT COUNT(*) FROM electricity_price e JOIN energy_sector x ON x.sector_id = e.sector_id
        WHERE e.state_id = g.state_id AND x.sector_code = 'COM'
          AND e.period_month > (SELECT DATE_SUB(MAX(e2.period_month), INTERVAL 12 MONTH)
                                  FROM electricity_price e2 JOIN energy_sector x2 ON x2.sector_id = e2.sector_id
                                 WHERE x2.sector_code = 'COM')) < 12
   OR (SELECT COUNT(*) FROM electricity_price e JOIN energy_sector x ON x.sector_id = e.sector_id
        WHERE e.state_id = g.state_id AND x.sector_code = 'RES'
          AND e.period_month > (SELECT DATE_SUB(MAX(e2.period_month), INTERVAL 12 MONTH)
                                  FROM electricity_price e2 JOIN energy_sector x2 ON x2.sector_id = e2.sector_id
                                 WHERE x2.sector_code = 'RES')) < 12;

-- Report, then stop on any error ----------------------------------------------------
SELECT severity, check_name, expected, actual, IF(passed, 'PASS', 'FAIL') AS result
FROM tmp_checks ORDER BY passed, severity, check_name;

CALL ev_stage.assert_true(
  (SELECT COUNT(*) FROM tmp_checks WHERE severity = 'error' AND NOT passed) = 0,
  'One or more error-level checks failed: see the result grid above');
DROP TEMPORARY TABLE tmp_checks;
