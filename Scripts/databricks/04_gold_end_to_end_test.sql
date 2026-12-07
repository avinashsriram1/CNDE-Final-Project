-- Part C: Gold end-to-end test using the reconstructed Silver Delta tables.
-- Safe: creates/replaces ONLY state_gap_score_rebuilt, not the original Gold table.
-- State and plug-in fuel lookups come from rebuilt Silver reference dimensions.

-- COM is the primary score. RES measures sensitivity to the cost input.

CREATE OR REPLACE TABLE workspace.cnde_gold.state_gap_score_rebuilt
USING DELTA
AS

WITH supply AS (
    SELECT
        s.state_code,
        COUNT(DISTINCT s.station_id)
            AS operational_public_stations,
        SUM(CASE WHEN p.level_code IN ('L2', 'DCFC')
            THEN p.port_count ELSE 0 END) AS public_ports,
        SUM(CASE WHEN p.level_code = 'DCFC'
            THEN p.port_count ELSE 0 END) AS dcfc_ports
    FROM workspace.cnde_silver_rebuilt.station s
    LEFT JOIN workspace.cnde_silver_rebuilt.station_port p
        ON s.station_id = p.station_id
    WHERE s.status_code = 'E'
      AND s.access_code = 'public'
    GROUP BY s.state_code
),

annual_ev AS (
    SELECT
        vr.state_code,
        vr.year,
        SUM(vr.vehicle_count) AS plug_in_evs
    FROM workspace.cnde_silver_rebuilt.vehicle_registration vr
    -- Fuel IDs defined in Part A reference.py: 1=EV, 2=PHEV
    JOIN workspace.cnde_silver_rebuilt.vehicle_fuel_type ft
        ON vr.fuel_type_id = ft.fuel_type_id
    WHERE ft.is_plug_in = TRUE
      AND vr.year IN (2022, 2025)
    GROUP BY vr.state_code, vr.year
),

demand AS (
    SELECT
        state_code,
        MAX(CASE WHEN year = 2022
            THEN plug_in_evs END) AS evs_2022,
        MAX(CASE WHEN year = 2025
            THEN plug_in_evs END) AS evs_2025
    FROM annual_ev
    GROUP BY state_code
),

latest_month AS (
    SELECT MAX(period_month) AS last_month
    FROM workspace.cnde_silver_rebuilt.electricity_price
    WHERE sector_id IN ('COM', 'RES')
),

cost AS (
    SELECT
        p.state_code,
        AVG(p.price_cents_kwh) FILTER (WHERE p.sector_id = 'COM') AS com_price,
        AVG(p.price_cents_kwh) FILTER (WHERE p.sector_id = 'RES') AS res_price,
        COUNT(p.price_cents_kwh) FILTER (WHERE p.sector_id = 'COM') AS com_months_with_price,
        COUNT(p.price_cents_kwh) FILTER (WHERE p.sector_id = 'RES') AS res_months_with_price
    FROM workspace.cnde_silver_rebuilt.electricity_price p
    CROSS JOIN latest_month m
    WHERE p.sector_id IN ('COM', 'RES')
      AND p.period_month BETWEEN ADD_MONTHS(m.last_month, -11) AND m.last_month
    GROUP BY p.state_code
),

base AS (
    SELECT
        st.state_code,
        st.state_name,
        COALESCE(s.operational_public_stations, 0)
            AS operational_public_stations,
        COALESCE(s.public_ports, 0) AS public_ports,
        COALESCE(s.dcfc_ports, 0) AS dcfc_ports,
        d.evs_2022,
        d.evs_2025,
        d.evs_2025 * 1.0 /
            GREATEST(COALESCE(s.public_ports, 0), 1)
            AS pressure,
        d.evs_2025 * 1.0 /
            GREATEST(COALESCE(s.dcfc_ports, 0), 1)
            AS fast_gap,
        CASE WHEN d.evs_2022 > 0
            THEN POWER(
                d.evs_2025 * 1.0 / d.evs_2022,
                1.0 / 3.0
            ) - 1
        END AS growth_cagr,
        c.com_price,
        c.res_price,
        COALESCE(c.com_months_with_price, 0) AS com_months_with_price,
        COALESCE(c.res_months_with_price, 0) AS res_months_with_price
    FROM workspace.cnde_silver_rebuilt.state st
    LEFT JOIN supply s ON st.state_code = s.state_code
    LEFT JOIN demand d ON st.state_code = d.state_code
    LEFT JOIN cost c ON st.state_code = c.state_code
),

percentiles AS (
    SELECT *,
        PERCENT_RANK() OVER (ORDER BY pressure)
            AS pressure_pct,
        PERCENT_RANK() OVER (ORDER BY fast_gap)
            AS fast_gap_pct,
        PERCENT_RANK() OVER (ORDER BY growth_cagr)
            AS growth_pct,
        PERCENT_RANK() OVER (ORDER BY ROUND(com_price, 4)) AS com_cost_pct,
        PERCENT_RANK() OVER (ORDER BY ROUND(res_price, 4)) AS res_cost_pct
    FROM base
),

scores AS (
    SELECT *,
        CASE
            WHEN pressure IS NOT NULL AND fast_gap IS NOT NULL
             AND growth_cagr IS NOT NULL AND com_price IS NOT NULL
             AND com_months_with_price = 12
            THEN 100 * (
                0.40 * pressure_pct +
                0.25 * fast_gap_pct +
                0.25 * growth_pct +
                0.10 * (1 - com_cost_pct)
            )
        END AS score_com,
        CASE
            WHEN pressure IS NOT NULL AND fast_gap IS NOT NULL
             AND growth_cagr IS NOT NULL AND res_price IS NOT NULL
             AND res_months_with_price = 12
            THEN 100 * (
                0.40 * pressure_pct +
                0.25 * fast_gap_pct +
                0.25 * growth_pct +
                0.10 * (1 - res_cost_pct)
            )
        END AS score_res
    FROM percentiles
),

ranked AS (
    SELECT *,
        CASE WHEN score_com IS NOT NULL THEN
            RANK() OVER (ORDER BY score_com DESC NULLS LAST)
        END AS rank_com,
        CASE WHEN score_res IS NOT NULL THEN
            RANK() OVER (ORDER BY score_res DESC NULLS LAST)
        END AS rank_res
    FROM scores
)

SELECT
    state_code,
    state_name,
    evs_2022,
    evs_2025,
    operational_public_stations,
    public_ports,
    dcfc_ports,
    ROUND(pressure, 2) AS evs_per_public_port,
    ROUND(fast_gap, 2) AS evs_per_dcfc_port,
    ROUND(growth_cagr * 100, 2) AS growth_cagr_pct,
    ROUND(res_price, 4) AS res_price_12m_cents,
    com_months_with_price AS months_with_price,
    ROUND(pressure_pct, 4) AS pressure_percentile,
    ROUND(fast_gap_pct, 4) AS fast_gap_percentile,
    ROUND(growth_pct, 4) AS growth_percentile,
    ROUND(com_cost_pct, 4) AS cost_percentile,
    ROUND(score_com, 2) AS gap_score,
    CASE
        WHEN score_com IS NULL THEN 'REVIEW MISSING DATA'
        WHEN score_com >= 75 THEN 'BUILD NOW'
        WHEN score_com >= 50 THEN 'PILOT'
        ELSE 'DEPRIORITIZE'
    END AS decision_gate,
    ROUND(com_price, 4) AS com_price_12m_cents,
    com_months_with_price,
    res_months_with_price,
    ROUND(com_cost_pct, 4) AS com_cost_percentile,
    ROUND(res_cost_pct, 4) AS res_cost_percentile,
    ROUND(score_com, 2) AS gap_score_com,
    ROUND(score_res, 2) AS gap_score_res,
    rank_com,
    rank_res,
    rank_res - rank_com AS rank_change,
    COALESCE(rank_com <= 5 AND rank_res <= 5, FALSE) AS robust_top5,
    CASE
        WHEN score_res IS NULL THEN 'REVIEW MISSING DATA'
        WHEN score_res >= 75 THEN 'BUILD NOW'
        WHEN score_res >= 50 THEN 'PILOT'
        ELSE 'DEPRIORITIZE'
    END AS decision_gate_res
FROM ranked;


-- Validate 51 states, unique state codes, and complete scores for both sectors.
SELECT
    COUNT(*) AS total_states,
    COUNT(DISTINCT state_code) AS unique_states,
    COUNT(*) - COUNT(gap_score_com) AS missing_com_scores,
    COUNT(*) - COUNT(gap_score_res) AS missing_res_scores,
    COUNT_IF(NOT (gap_score <=> gap_score_com)) AS primary_score_mismatches,
    COUNT_IF(robust_top5) AS robust_top5_states
FROM workspace.cnde_gold.state_gap_score_rebuilt;

-- Optional benchmark reconciliation moved to 07_optional_gold_reconciliation.sql.
