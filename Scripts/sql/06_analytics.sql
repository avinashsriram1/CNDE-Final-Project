-- =============================================================================
-- 06_analytics.sql | Part B1/B3 | EV Charging Gap Analysis (OLTP cross-check)
-- Target: MySQL 8.4 / ev_oltp. SELECT-only (safe on shared Cloud SQL).
-- Source: Scripts/sql/01_ddl.sql. Gap score v0 per Docs/part_b_handoff.md.
-- IMPORTANT: Part C's Gold layer is the source of truth for published gap scores.
-- This script is the OLTP reference implementation for cross-reconciliation.
-- =============================================================================
USE ev_oltp;

-- Q1: Which years and how many plug-in EVs (EV+PHEV) did each state register,
--     and what was the year-over-year change? Uses LAG().
-- Interpret with caution: source counts are rounded to nearest 100.
WITH annual_ev AS (
  SELECT st.state_code, st.state_name, vr.year,
         SUM(vr.vehicle_count) AS plugin_evs
  FROM ev_oltp.vehicle_registration AS vr
  JOIN ev_oltp.state AS st ON st.state_id = vr.state_id
  JOIN ev_oltp.vehicle_fuel_type AS ft ON ft.fuel_type_id = vr.fuel_type_id
  WHERE ft.is_plug_in = TRUE
  GROUP BY st.state_code, st.state_name, vr.year
),
with_lag AS (
  SELECT state_code, state_name, year, plugin_evs,
         LAG(plugin_evs) OVER (PARTITION BY state_code ORDER BY year) AS prior_year_evs
  FROM annual_ev
)
SELECT state_code, state_name, year, plugin_evs, prior_year_evs,
       ROUND(100.0 * (plugin_evs - prior_year_evs) /
             NULLIF(prior_year_evs, 0), 2) AS yoy_growth_pct
FROM with_lag
WHERE year BETWEEN 2022 AND 2025
ORDER BY state_code, year;

-- Q2: Which states have the highest plug-in EVs per public L2/DCFC port in
--     2025? Uses RANK(). Supply includes only E-status public sites; no L1.
-- Separate state-grain aggregations avoid fanout between ports & registrations.
WITH public_supply AS (
  SELECT st.state_id,
         SUM(CASE WHEN cl.counts_as_public_supply = TRUE
                  THEN sp.port_count ELSE 0 END) AS public_ports,
         SUM(CASE WHEN cl.level_code = 'DCFC'
                  THEN sp.port_count ELSE 0 END) AS dcfc_ports
  FROM ev_oltp.station AS st
  JOIN ev_oltp.station_status AS ss ON ss.status_id = st.status_id
  JOIN ev_oltp.access_type AS ac ON ac.access_type_id = st.access_type_id
  LEFT JOIN ev_oltp.station_port AS sp ON sp.station_id = st.station_id
  LEFT JOIN ev_oltp.charging_level AS cl ON cl.level_id = sp.level_id
  WHERE ss.status_code = 'E' AND ac.access_code = 'public'
  GROUP BY st.state_id
),
plugin_2025 AS (
  SELECT vr.state_id, SUM(vr.vehicle_count) AS plugin_evs_2025
  FROM ev_oltp.vehicle_registration AS vr
  JOIN ev_oltp.vehicle_fuel_type AS ft ON ft.fuel_type_id = vr.fuel_type_id
  WHERE ft.is_plug_in = TRUE AND vr.year = 2025
  GROUP BY vr.state_id
),
state_pressure AS (
  SELECT st.state_code, st.state_name,
         COALESCE(ev.plugin_evs_2025, 0) AS plugin_evs_2025,
         COALESCE(ps.public_ports, 0) AS public_ports,
         COALESCE(ps.dcfc_ports, 0) AS dcfc_ports,
         COALESCE(ev.plugin_evs_2025, 0) /
           GREATEST(COALESCE(ps.public_ports, 0), 1) AS evs_per_public_port
  FROM ev_oltp.state AS st
  LEFT JOIN public_supply AS ps ON ps.state_id = st.state_id
  LEFT JOIN plugin_2025 AS ev ON ev.state_id = st.state_id
)
SELECT RANK() OVER (ORDER BY evs_per_public_port DESC) AS pressure_rank,
       state_code, state_name, plugin_evs_2025,
       public_ports, dcfc_ports,
       ROUND(evs_per_public_port, 2) AS evs_per_public_port
FROM state_pressure
ORDER BY pressure_rank, state_code
LIMIT 51;

-- Q3: For Illinois, how many currently surviving operational/public L2/DCFC
--     ports were associated with sites opened each year, and what is the
--     cumulative snapshot total? Uses cumulative SUM().
-- CAUTION: NOT a historical build-out census. Closed/missing stations are absent
-- from today's snapshot (survivorship bias); open_date may be missing/inaccurate.
WITH annual_surviving_ports AS (
  SELECT YEAR(st.open_date) AS open_year,
         SUM(sp.port_count) AS ports_on_surviving_sites
  FROM ev_oltp.station AS st
  JOIN ev_oltp.state AS s ON s.state_id = st.state_id
  JOIN ev_oltp.station_status AS ss ON ss.status_id = st.status_id
  JOIN ev_oltp.access_type AS ac ON ac.access_type_id = st.access_type_id
  JOIN ev_oltp.station_port AS sp ON sp.station_id = st.station_id
  JOIN ev_oltp.charging_level AS cl ON cl.level_id = sp.level_id
  WHERE s.state_code = 'IL' AND ss.status_code = 'E'
    AND ac.access_code = 'public' AND cl.counts_as_public_supply = TRUE
    AND st.open_date IS NOT NULL
  GROUP BY YEAR(st.open_date)
)
SELECT open_year, ports_on_surviving_sites,
       SUM(ports_on_surviving_sites) OVER (
         ORDER BY open_year ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
       ) AS cumulative_surviving_ports
FROM annual_surviving_ports
ORDER BY open_year;

-- Q4: How is public charging supply distributed by U.S. census division?
--     Uses state-level grouping first, then division-level GROUP BY.
WITH supply_by_state AS (
  SELECT st.state_id,
         SUM(CASE WHEN cl.counts_as_public_supply = TRUE
                  THEN sp.port_count ELSE 0 END) AS public_ports,
         SUM(CASE WHEN cl.level_code = 'DCFC'
                  THEN sp.port_count ELSE 0 END) AS dcfc_ports
  FROM ev_oltp.station AS st
  JOIN ev_oltp.station_status AS ss ON ss.status_id = st.status_id
  JOIN ev_oltp.access_type AS ac ON ac.access_type_id = st.access_type_id
  LEFT JOIN ev_oltp.station_port AS sp ON sp.station_id = st.station_id
  LEFT JOIN ev_oltp.charging_level AS cl ON cl.level_id = sp.level_id
  WHERE ss.status_code = 'E' AND ac.access_code = 'public'
  GROUP BY st.state_id
)
SELECT cd.division_code, cd.division_name,
       COUNT(st.state_id) AS state_count,
       SUM(COALESCE(sb.public_ports, 0)) AS public_ports,
       SUM(COALESCE(sb.dcfc_ports, 0)) AS dcfc_ports
FROM ev_oltp.census_division AS cd
JOIN ev_oltp.state AS st ON st.division_id = cd.division_id
LEFT JOIN supply_by_state AS sb ON sb.state_id = st.state_id
GROUP BY cd.division_code, cd.division_name
ORDER BY public_ports DESC, cd.division_code;

-- Q5: Where should we build EV charging infrastructure next according to
--     gap-score v0? Uses PERCENT_RANK() across 51 states, then decision gates.
-- Supply: available E-status public L2+DCFC ports; fast supply: DCFC ports.
-- Demand: plug-in EVs for 2025; 3-year CAGR: 2022->2025.
-- Cost: mean cents/kWh over each sector's latest 12 months in the data.
--   Main score  = COMMERCIAL (COM) price: closest proxy to what an operator pays.
--   Check score = RESIDENTIAL (RES) price: same formula, only the cost input swaps.
--   States in the top 5 under both (robust_top5, same name as Part C Gold) are the
--   most robust recommendations.
-- Percentile ranks ASCEND with each metric: high pressure/fast gap/growth
-- = high priority; HIGH electricity price = low priority.
-- Formula: 100*(.40 pressure_pct + .25 fast_gap_pct + .25 growth_pct
--               + .10*(1-cost_pct)).
-- Caveats: when denominators are zero, GREATEST(ports,1) follows team's v0
--          definition; a zero-supply state needs separate review.
--          COM is an EIA state average across all commercial customers, not a
--          negotiated charging tariff (demand charges are not included).
WITH public_supply AS (
  SELECT st.state_id,
         COUNT(DISTINCT st.station_id) AS operational_public_stations,
         SUM(CASE WHEN cl.counts_as_public_supply = TRUE
                  THEN sp.port_count ELSE 0 END) AS public_ports,
         SUM(CASE WHEN cl.level_code = 'DCFC'
                  THEN sp.port_count ELSE 0 END) AS dcfc_ports
  FROM ev_oltp.station AS st
  JOIN ev_oltp.station_status AS ss ON ss.status_id = st.status_id
  JOIN ev_oltp.access_type AS ac ON ac.access_type_id = st.access_type_id
  LEFT JOIN ev_oltp.station_port AS sp ON sp.station_id = st.station_id
  LEFT JOIN ev_oltp.charging_level AS cl ON cl.level_id = sp.level_id
  WHERE ss.status_code = 'E' AND ac.access_code = 'public'
  GROUP BY st.state_id
),
plugin_ev_by_year AS (
  SELECT vr.state_id, vr.year, SUM(vr.vehicle_count) AS plugin_evs
  FROM ev_oltp.vehicle_registration AS vr
  JOIN ev_oltp.vehicle_fuel_type AS ft ON ft.fuel_type_id = vr.fuel_type_id
  WHERE ft.is_plug_in = TRUE AND vr.year IN (2022, 2025)
  GROUP BY vr.state_id, vr.year
),
plugin_ev_by_state AS (
  SELECT state_id,
         SUM(CASE WHEN year = 2022 THEN plugin_evs ELSE 0 END) AS evs_2022,
         SUM(CASE WHEN year = 2025 THEN plugin_evs ELSE 0 END) AS evs_2025
  FROM plugin_ev_by_year
  GROUP BY state_id
),
latest_price_period AS (            -- per sector, like Part C Gold
  SELECT es.sector_code, MAX(ep.period_month) AS last_month
  FROM ev_oltp.electricity_price AS ep
  JOIN ev_oltp.energy_sector AS es ON es.sector_id = ep.sector_id
  WHERE es.sector_code IN ('COM', 'RES')
  GROUP BY es.sector_code
),
price_cost AS (
  SELECT ep.state_id,
         AVG(CASE WHEN es.sector_code = 'COM' THEN ep.price_cents_kwh END) AS com_price_12m_cents,
         AVG(CASE WHEN es.sector_code = 'RES' THEN ep.price_cents_kwh END) AS res_price_12m_cents,
         SUM(es.sector_code = 'COM') AS com_months_with_price,
         SUM(es.sector_code = 'RES') AS res_months_with_price
  FROM ev_oltp.electricity_price AS ep
  JOIN ev_oltp.energy_sector AS es ON es.sector_id = ep.sector_id
  JOIN latest_price_period AS lp ON lp.sector_code = es.sector_code
  WHERE ep.period_month BETWEEN DATE_SUB(lp.last_month, INTERVAL 11 MONTH)
                            AND lp.last_month
  GROUP BY ep.state_id
),
base_metrics AS (
  SELECT st.state_code, st.state_name,
         COALESCE(ps.operational_public_stations, 0) AS operational_public_stations,
         COALESCE(ps.public_ports, 0) AS public_ports,
         COALESCE(ps.dcfc_ports, 0) AS dcfc_ports,
         ev.evs_2022, ev.evs_2025,
         ev.evs_2025 / GREATEST(COALESCE(ps.public_ports, 0), 1) AS pressure,
         ev.evs_2025 / GREATEST(COALESCE(ps.dcfc_ports, 0), 1) AS fast_gap,
         CASE WHEN ev.evs_2022 > 0 AND ev.evs_2025 IS NOT NULL
              THEN POW(ev.evs_2025 / ev.evs_2022, 1.0 / 3.0) - 1
              ELSE NULL END AS growth_cagr,
         pc.com_price_12m_cents, pc.res_price_12m_cents,
         pc.com_months_with_price, pc.res_months_with_price
  FROM ev_oltp.state AS st
  LEFT JOIN public_supply AS ps ON ps.state_id = st.state_id
  LEFT JOIN plugin_ev_by_state AS ev ON ev.state_id = st.state_id
  LEFT JOIN price_cost AS pc ON pc.state_id = st.state_id
),
component_ranks AS (
  SELECT bm.*,
         PERCENT_RANK() OVER (ORDER BY bm.pressure ASC) AS pressure_pct,
         PERCENT_RANK() OVER (ORDER BY bm.fast_gap ASC) AS fast_gap_pct,
         PERCENT_RANK() OVER (ORDER BY bm.growth_cagr ASC) AS growth_pct,
         -- ROUND(.., 4) so price ties rank the same way as Part C Gold
         PERCENT_RANK() OVER (ORDER BY ROUND(bm.com_price_12m_cents, 4) ASC) AS com_cost_pct,
         PERCENT_RANK() OVER (ORDER BY ROUND(bm.res_price_12m_cents, 4) ASC) AS res_cost_pct
  FROM base_metrics AS bm
),
scored AS (
  SELECT cr.*,
         CASE WHEN cr.pressure IS NOT NULL AND cr.fast_gap IS NOT NULL
                    AND cr.growth_cagr IS NOT NULL
                    AND cr.com_price_12m_cents IS NOT NULL
              THEN 100.0 * (0.40 * cr.pressure_pct + 0.25 * cr.fast_gap_pct
                           + 0.25 * cr.growth_pct + 0.10 * (1.0 - cr.com_cost_pct))
              ELSE NULL END AS gap_score,
         CASE WHEN cr.pressure IS NOT NULL AND cr.fast_gap IS NOT NULL
                    AND cr.growth_cagr IS NOT NULL
                    AND cr.res_price_12m_cents IS NOT NULL
              THEN 100.0 * (0.40 * cr.pressure_pct + 0.25 * cr.fast_gap_pct
                           + 0.25 * cr.growth_pct + 0.10 * (1.0 - cr.res_cost_pct))
              ELSE NULL END AS gap_score_res
  FROM component_ranks AS cr
),
ranked AS (
  SELECT sc.*,
         RANK() OVER (ORDER BY sc.gap_score DESC)     AS rank_com,
         RANK() OVER (ORDER BY sc.gap_score_res DESC) AS rank_res
  FROM scored AS sc
)
SELECT state_code, state_name, evs_2025, public_ports, dcfc_ports,
       operational_public_stations,
       ROUND(pressure, 2) AS evs_per_public_port,
       ROUND(fast_gap, 2) AS evs_per_dcfc_port,
       ROUND(100.0 * growth_cagr, 2) AS growth_cagr_pct,
       ROUND(com_price_12m_cents, 2) AS com_price_12m_cents,
       ROUND(res_price_12m_cents, 2) AS res_price_12m_cents,
       com_months_with_price, res_months_with_price,
       ROUND(pressure_pct, 4) AS pressure_percentile,
       ROUND(fast_gap_pct, 4) AS fast_gap_percentile,
       ROUND(growth_pct, 4) AS growth_percentile,
       ROUND(com_cost_pct, 4) AS com_cost_percentile,
       ROUND(res_cost_pct, 4) AS res_cost_percentile,
       ROUND(gap_score, 2) AS gap_score,
       CASE WHEN gap_score >= 75 THEN 'BUILD NOW'
            WHEN gap_score >= 50 THEN 'PILOT'
            WHEN gap_score IS NULL THEN 'REVIEW MISSING DATA'
            ELSE 'DEPRIORITIZE' END AS decision_gate,
       ROUND(gap_score_res, 2) AS gap_score_res,
       CASE WHEN gap_score_res >= 75 THEN 'BUILD NOW'
            WHEN gap_score_res >= 50 THEN 'PILOT'
            WHEN gap_score_res IS NULL THEN 'REVIEW MISSING DATA'
            ELSE 'DEPRIORITIZE' END AS decision_gate_res,
       rank_com, rank_res,
       (rank_com <= 5 AND rank_res <= 5) AS robust_top5
FROM ranked
ORDER BY gap_score DESC, state_code
LIMIT 10;
-- For a full 51-state reconciliation, remove LIMIT 10 and export the result.
-- Check cost completeness: com_/res_months_with_price are expected to be 12
-- where prices are available for each sector's whole trailing-12-month window.
