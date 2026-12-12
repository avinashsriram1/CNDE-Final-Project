# Lakehouse design: Databricks Medallion on Delta Lake

The analytical layer turns the cleaned operational data into one state-level decision table, `state_gap_score`, which feeds the Tableau dashboard. It runs on Databricks Free Edition with Unity Catalog and Delta Lake. The trade-offs behind this design are in [`architecture_tradeoffs.md`](architecture_tradeoffs.md); the run order is in [`lakehouse_runbook.md`](lakehouse_runbook.md).

## 1. Data flow

```mermaid
flowchart LR
    G[GCS dated raw files] --> V[Unity Catalog volume<br/>cnde_bronze.raw_files]
    C[GCS dated clean CSVs] --> V
    V --> B[Bronze Delta<br/>stations · registrations · prices]
    B --> SR[Silver, rebuilt from raw<br/>cnde_silver_rebuilt]
    V --> SO[Silver, from clean CSVs<br/>cnde_silver]
    SR --> GR[Gold<br/>state_gap_score_rebuilt]
    SO --> GO[Gold<br/>state_gap_score]
    M[MySQL export<br/>reconciliation_oltp_2026-12-06.csv] -. compared .-> GR
    M -. compared .-> GO
    GR -. compared .- GO
    GR --> T[Tableau Cloud<br/>live connection]
```

Both Silver paths start from the same dated snapshot: stations downloaded 2026-11-30, EIA prices 2026-12-06, and registrations whose 2025 values match the MySQL export in every state.

## 2. Layers and grains

| Layer | Table | Grain | Key | Rows |
|---|---|---|---|---:|
| Bronze | `cnde_bronze.bronze_stations` | One raw station record, plus source file, batch date and ingestion time | source station id | 92,166 |
| Bronze | `cnde_bronze.bronze_registrations` | One state or US total × year, wide by fuel | state, year | 520 |
| Bronze | `cnde_bronze.bronze_prices` | One state or region × month × sector | source fields | 38,316 |
| Silver | `station` | One retained station | `station_id` | 92,141 |
| Silver | `station_port` | Station × charging level | `station_id`, `level_code` | 93,953 |
| Silver | `station_connector` | Station × connector type | `station_id`, `connector_code` | 104,279 |
| Silver | `station_relation` | Station × related station | `station_id`, `related_station_id` | 1,088 |
| Silver | `vehicle_registration` | State × year × fuel | `state_code`, `year`, `fuel_type_id` | 6,120 |
| Silver | `electricity_price` | State × month × sector | `state_code`, `period_month`, `sector_id` | 31,516 |
| Silver | `ev_network`, `federal_agency` | One network / agency | id | 99 / 29 |
| Silver | `state`, `vehicle_fuel_type` (reference) | One state / fuel type | code / id | 51 / 12 |
| Gold | `cnde_gold.state_gap_score` and `state_gap_score_rebuilt` | One state | `state_code` | 51 each |

### Bronze to Silver transformations

- **Stations:** flatten nested JSON, cast types, deduplicate on station id, keep the 50 states and DC, pad ZIP codes. Empty port counts become zero. Ports are unpivoted into one row per charging level, and connector arrays are exploded into a bridge table.
- **Registrations:** trim header whitespace, check that the states sum to the US total, drop that total, and unpivot wide fuel columns into long rows.
- **Prices:** drop the US total and regional codes, convert `YYYY-MM` periods to month-start dates, and cast prices. Empty prices are excluded with a logged count.
- **Quality checks:** row counts, unique non-null keys and six referential anti-joins (orphan ports, connectors, both ends of relations, networks, agencies) must all pass.

## 3. Gold: the gap-score mart

The Gold SQL ([`03_gold_gap_score.sql`](../Scripts/databricks/03_gold_gap_score.sql), and [`04_gold_end_to_end_test.sql`](../Scripts/databricks/04_gold_end_to_end_test.sql) for the rebuilt path) aggregates each domain to state level before joining:

1. **Supply:** public Level 2 + DC fast ports, and DC fast ports alone, at operational public stations.
2. **Demand:** EV + PHEV registrations in 2022 and 2025.
3. **Price:** the average commercial and residential price over the latest 12 months (October 2025 to September 2026), with 12 months required per state and sector.

It then computes pressure, fast-charging gap, growth and cost, takes a `PERCENT_RANK` of each across the 51 states, and combines them:

```
gap_score = 100 × (0.40 × pressure + 0.25 × fast gap + 0.25 × growth + 0.10 × (1 − cost))
```

This is done once with commercial prices (the primary score) and once with residential prices (the sensitivity check).

- Cost percentiles rank prices rounded to four decimals, so ties rank consistently.
- Scores use the unrounded percentiles.
- Ranks use `RANK()`, so equal scores share a rank.
- Gates: `BUILD NOW` at 75 or more, `PILOT` at 50 or more, `DEPRIORITIZE` below 50. A state missing any input is flagged `REVIEW MISSING DATA`. None were.

### Output fields (the dashboard contract)

| Field | Meaning |
|---|---|
| `state_code`, `state_name` | State identity (50 states + DC) |
| `evs_2022`, `evs_2025` | Plug-in registrations (EV + PHEV) |
| `operational_public_stations` | Public stations with status available |
| `public_ports`, `dcfc_ports` | Public Level 2 + DC fast ports, and DC fast ports alone |
| `evs_per_public_port`, `evs_per_dcfc_port` | Pressure and fast-charging gap |
| `growth_cagr_pct` | 2022–2025 compound annual growth, percent |
| `com_price_12m_cents`, `res_price_12m_cents` | 12-month average commercial and residential price, cents/kWh |
| `com_months_with_price`, `res_months_with_price` | Months of price data per scenario (12 expected) |
| `pressure_percentile`, `fast_gap_percentile`, `growth_percentile` | Component percentiles |
| `com_cost_percentile`, `res_cost_percentile` | Cost percentiles per scenario |
| `gap_score_com` (also `gap_score`), `gap_score_res` | 0–100 scores |
| `rank_com`, `rank_res`, `rank_change` | Ranks and the residential-minus-commercial rank change |
| `decision_gate`, `decision_gate_res` | Gate under each scenario |
| `robust_top5` | True when a state is in the top five under both scenarios |

Example query:

```sql
SELECT state_code, state_name, evs_2025, public_ports, dcfc_ports,
       evs_per_public_port, evs_per_dcfc_port, growth_cagr_pct,
       com_price_12m_cents, res_price_12m_cents,
       gap_score, gap_score_res, rank_com, rank_res, robust_top5, decision_gate
FROM workspace.cnde_gold.state_gap_score_rebuilt
ORDER BY rank_com;
```

## 4. Why Delta Lake

- **Atomic replacement.** Each refresh rewrites a table in one transaction, so readers never see a half-written table.
- **Version history.** `DESCRIBE HISTORY` lists every version, and `RESTORE TABLE … TO VERSION AS OF n` rolls back. The station refresh notebook records every target's version before it writes anything.
- **Schema enforcement.** Writes with the wrong columns or types fail instead of corrupting a table.
- **Keys are informational.** Delta does not enforce primary or foreign keys, so uniqueness and orphan checks run as assertions in the notebooks and in [`05_validation.sql`](../Scripts/databricks/05_validation.sql).
