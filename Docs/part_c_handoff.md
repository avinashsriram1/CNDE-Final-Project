# Part C Handoff — Databricks Lakehouse to Tableau / Part D

**Project:** CNDE EV Charging Infrastructure Gap Analysis — Group 3  
**Owner:** Zhehao (Jack) Zhang, Part C  
**Updated:** 2026-12-07 (US Central)

**Status:** Both COM/RES Gold tables agree for the mixed-version inputs. On December 7, 2026, Databricks section H confirmed that both Silver price tables matched the December 6 clean CSV across all 31,516 rows and all five typed fields. Full December 6 MySQL reconciliation remains pending.

## 1. What Part C has delivered

Part C uses a Delta Lake Medallion pipeline in Databricks Free Edition. Stations and registrations remain on raw `2026-11-24` (manifest run `20261124T231504Z`) and the existing `clean/2026-11-26/` references. Prices use raw `2026-12-06` and Part A's dated `clean/2026-12-06/electricity_price.csv`, whose rows all carry `loaded_run_id = 202612070307492`. Source files are staged manually in `/Volumes/workspace/cnde_bronze/raw_files/`.

| Layer | Table / location | Snapshot row count |
|---|---|---:|
| Bronze | `workspace.cnde_bronze.bronze_stations` | 91,776 |
| Bronze | `workspace.cnde_bronze.bronze_registrations` | 520 |
| Bronze | `workspace.cnde_bronze.bronze_prices` | 38,316 (19,158 COM + 19,158 RES) |
| Silver | `workspace.cnde_silver_rebuilt.station` | 91,750 |
| Silver | `workspace.cnde_silver_rebuilt.station_port` | 93,557 |
| Silver | `workspace.cnde_silver_rebuilt.vehicle_registration` | 6,120 |
| Silver | `workspace.cnde_silver_rebuilt.electricity_price` | 31,516 (15,759 COM + 15,757 RES) |
| Silver | `workspace.cnde_silver_rebuilt.station_connector` | 103,852 |
| Silver | `workspace.cnde_silver_rebuilt.station_relation` | 1,088 |
| Silver | `workspace.cnde_silver_rebuilt.ev_network` | 99 |
| Silver | `workspace.cnde_silver_rebuilt.federal_agency` | 29 |
| Gold | `workspace.cnde_gold.state_gap_score_rebuilt` | 51 states |

The original and rebuilt Gold marts returned zero differences in both directions using full-row `EXCEPT ALL`. The mixed-version run had 51 unique states, no missing COM or RES scores, no primary score mismatches, and four states in the Top 5 under both scenarios. COM ranked Florida (82.7), New Jersey (81.4), Texas (79.1), Nevada (79.0), and Louisiana (76.2) in that order. Florida, New Jersey, Nevada, and Louisiana also made the RES Top 5. Rankings describe this run. See the [validation report](part_c_validation_report.md) for historical evidence and outstanding checks.

## 2. Output contract for Part D / Tableau

**Grain:** one row per state in the fixed universe of the 50 US states plus DC (51 rows).  
**Recommended source for validating raw-to-Gold lineage:** `workspace.cnde_gold.state_gap_score_rebuilt`. The original `state_gap_score` produced the same rows for the mixed-version run.

Key columns:

| Column | Meaning |
|---|---|
| `state_code`, `state_name` | 51-state identity |
| `evs_2022`, `evs_2025` | plug-in registrations (EV + PHEV) |
| `operational_public_stations` | public stations marked operational/available |
| `public_ports`, `dcfc_ports` | public L2+DCFC ports, and DCFC ports separately |
| `evs_per_public_port`, `evs_per_dcfc_port` | demand-to-supply pressure indicators |
| `growth_cagr_pct` | 2022–2025 EV/PHEV CAGR, percent |
| `com_price_12m_cents`, `res_price_12m_cents` | commercial and residential average prices over the shared 12-month window |
| `com_months_with_price`, `res_months_with_price` | monthly observations per scenario |
| `com_cost_percentile`, `res_cost_percentile` | ascending percentiles of the four-decimal average prices, computed separately |
| `gap_score_com`, `gap_score_res` | 0–100 scores. COM is primary and RES measures sensitivity |
| `rank_com`, `rank_res` | descending ranks on unrounded scores, with equal scores sharing the same rank |
| `rank_change` | RES rank minus COM rank. A positive value indicates a better rank under COM |
| `robust_top5` | true when a state ranks in the Top 5 under both scenarios |
| `decision_gate`, `decision_gate_res` | COM and RES decisions. `BUILD NOW` at 75+, `PILOT` at 50+, `DEPRIORITIZE` below 50, or `REVIEW MISSING DATA` |
| `gap_score`, `cost_percentile`, `months_with_price`, `decision_gate` | existing field names now expose the COM outputs |

Both scores use the original weights of 40% charging pressure, 25% fast charging gap, 25% EV growth CAGR, and 10% electricity cost. Computation uses the underlying percentiles at full precision. The displayed scores round to two decimals.

Example Tableau extraction query:

```sql
SELECT
  state_code, state_name, evs_2025,
  operational_public_stations, public_ports, dcfc_ports,
  evs_per_public_port, evs_per_dcfc_port,
  growth_cagr_pct, com_price_12m_cents, res_price_12m_cents,
  gap_score, gap_score_res, rank_com, rank_res, robust_top5, decision_gate
FROM workspace.cnde_gold.state_gap_score_rebuilt
ORDER BY rank_com;
```

**Part D integration choice is open:** test the Databricks connector and verify its real result set; if Databricks Free Edition does not support the needed Tableau connection, export the 51-row result as CSV/Parquet and build a Tableau extract, provided the team/course accepts that path. Record the selected route, tested screenshots, data refresh procedure and any licensing/access constraints under [`decisions.md`](decisions.md) D-002. **Do not claim live Tableau connectivity or a working refresh schedule until tested.**

## 3. How to reproduce the Part C validations


For a full reproduction, follow the [architecture run order](part_c_architecture.md#reproduction-order--expected-checks). For the electricity-only update in an existing workspace:

1. Stage the December 6 EIA raw file as `eia_prices_retail_sales.json.gz` and the Part A clean `electricity_price.csv` as `clean_2026-12-06_electricity_price.csv` in the Bronze Volume.
2. Run `PartC_01_Bronze_Ingestion.py` with `prices_only=true` to replace `bronze_prices` in place.
3. Run `PartC_02_Bronze_to_Silver.py` with `price_refresh=rebuilt_prices_only` to refresh the rebuilt price table from Bronze. When refreshing the original Silver price table, use `price_refresh=original_prices_only` to load it independently from the dated clean CSV. The corresponding schema and rebuilt State reference must already exist as applicable.
4. Run `03_gold_gap_score.sql` and `04_gold_end_to_end_test.sql` to replace their respective Gold tables. Run `05_validation.sql`, including the exact price check in section H, and `07_optional_gold_reconciliation.sql` with both Gold tables available.

Each price-only write replaces the named Delta snapshot atomically. Full notebook runs use the default `prices_only=false` and `price_refresh=full`. A fresh-workspace run remains unverified.

## 4. Open issues and ownership

- **Part D:** select and test Tableau connection/extract route; deliver the final dashboard and document refresh procedure.
- **Part C follow-up:** Reconcile against the December 6 MySQL snapshot and verify a fresh-workspace run.
- **Part C review:** keep raw data and credentials out of GitHub; ensure the notebook code and SQL filenames match README links; inspect PR CI and address format/lint failures before merge.
- **Part D/reviewer:** validate presentation against actual field definitions; COM retail rates are a proxy for the operator's electricity cost. RES rates support the sensitivity analysis. Rankings guide state-level prioritization.

## 5. Key source files and documents

- `Scripts/databricks/PartC_01_Bronze_Ingestion.py`
- `Scripts/databricks/PartC_02_Bronze_to_Silver.py`
- `Scripts/databricks/03_gold_gap_score.sql`
- `Scripts/databricks/04_gold_end_to_end_test.sql`
- `Scripts/databricks/05_validation.sql`
- `Scripts/databricks/06_reference_dimensions.sql`
- `Scripts/databricks/07_optional_gold_reconciliation.sql`
- `Docs/part_c_architecture.md`
- `Docs/part_c_olap_model.md`
- `Docs/part_c_validation_report.md`
- `Docs/reconciliation_oltp_2026-11-26.csv`
