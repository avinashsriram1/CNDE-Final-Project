-- =============================================================================
-- 07_reconciliation.sql  |  OLTP numbers per state for Part C to reconcile (PRO-06)
-- Part B2. Read-only: one SELECT on ev_oltp, safe on the shared Cloud SQL instance.
--
-- One row per state (all 51), so Part C can compare Silver/Gold to the OLTP store:
--   total_stations         every station in the state, any status or access
--   gap_universe_stations  available (status E) and public stations
--   public_l2_ports        ports at gap-universe stations, level L2
--   public_dcfc_ports      ports at gap-universe stations, level DCFC
--                          (both levels have counts_as_public_supply = TRUE; L1 does not)
--   plug_in_evs            registrations of fuel types with is_plug_in = TRUE, latest year
--   ev_year                that latest year (2025 for the 2026-12-06 snapshot)
--   com_price_12m_cents    average commercial (COM) price over COM's latest 12 months:
--                          the cost input of the main gap score
--   res_price_12m_cents    average residential (RES) price over RES's latest 12 months:
--                          the cost input of the sensitivity check
--   com_/res_price_from/_to  each sector's own window (same rule as Part C Gold:
--                          window ends at that sector's latest month)
--
-- Export for Part C: Docs/reconciliation_oltp_2026-12-06.csv (see Scripts/sql/README.md).
-- =============================================================================

USE ev_oltp;

WITH
latest_year AS (
  SELECT MAX(year) AS ev_year FROM vehicle_registration
),
price_window AS (                      -- one window per sector, not one shared MAX
  SELECT x.sector_code,
         DATE_SUB(MAX(e.period_month), INTERVAL 11 MONTH) AS price_from,
         MAX(e.period_month)                              AS price_to
  FROM electricity_price e
  JOIN energy_sector x ON x.sector_id = e.sector_id
  WHERE x.sector_code IN ('COM', 'RES')
  GROUP BY x.sector_code
),
stations AS (
  SELECT s.state_id,
         COUNT(*)                                                    AS total_stations,
         SUM(ss.status_code = 'E' AND a.access_code = 'public')     AS gap_universe_stations
  FROM station s
  JOIN station_status ss ON ss.status_id     = s.status_id
  JOIN access_type    a  ON a.access_type_id = s.access_type_id
  GROUP BY s.state_id
),
ports AS (
  SELECT s.state_id,
         SUM(CASE WHEN l.level_code = 'L2'   THEN p.port_count ELSE 0 END) AS public_l2_ports,
         SUM(CASE WHEN l.level_code = 'DCFC' THEN p.port_count ELSE 0 END) AS public_dcfc_ports
  FROM station s
  JOIN station_status ss ON ss.status_id     = s.status_id     AND ss.status_code = 'E'
  JOIN access_type    a  ON a.access_type_id = s.access_type_id AND a.access_code  = 'public'
  JOIN station_port   p  ON p.station_id     = s.station_id
  JOIN charging_level l  ON l.level_id       = p.level_id       AND l.counts_as_public_supply
  GROUP BY s.state_id
),
evs AS (
  SELECT v.state_id, SUM(v.vehicle_count) AS plug_in_evs
  FROM vehicle_registration v
  JOIN vehicle_fuel_type f ON f.fuel_type_id = v.fuel_type_id AND f.is_plug_in
  JOIN latest_year y       ON v.year = y.ev_year
  GROUP BY v.state_id
),
prices AS (
  SELECT e.state_id,
         ROUND(AVG(CASE WHEN x.sector_code = 'COM' THEN e.price_cents_kwh END), 4) AS com_price_12m_cents,
         ROUND(AVG(CASE WHEN x.sector_code = 'RES' THEN e.price_cents_kwh END), 4) AS res_price_12m_cents
  FROM electricity_price e
  JOIN energy_sector x ON x.sector_id = e.sector_id
  JOIN price_window w  ON w.sector_code = x.sector_code
                      AND e.period_month BETWEEN w.price_from AND w.price_to
  GROUP BY e.state_id
)
SELECT g.state_code,
       g.state_name,
       COALESCE(st.total_stations, 0)        AS total_stations,
       COALESCE(st.gap_universe_stations, 0) AS gap_universe_stations,
       COALESCE(pt.public_l2_ports, 0)       AS public_l2_ports,
       COALESCE(pt.public_dcfc_ports, 0)     AS public_dcfc_ports,
       COALESCE(ev.plug_in_evs, 0)           AS plug_in_evs,
       y.ev_year,
       pr.com_price_12m_cents,
       pr.res_price_12m_cents,
       wc.price_from AS com_price_from,
       wc.price_to   AS com_price_to,
       wr.price_from AS res_price_from,
       wr.price_to   AS res_price_to
FROM state g
CROSS JOIN latest_year  y
LEFT JOIN price_window wc ON wc.sector_code = 'COM'
LEFT JOIN price_window wr ON wr.sector_code = 'RES'
LEFT JOIN stations st ON st.state_id = g.state_id
LEFT JOIN ports    pt ON pt.state_id = g.state_id
LEFT JOIN evs      ev ON ev.state_id = g.state_id
LEFT JOIN prices   pr ON pr.state_id = g.state_id
ORDER BY g.state_code;
