# Part C — Databricks Medallion Validation Report

**Project:** CNDE EV Charging Infrastructure Gap Analysis — Group 3  
**Updated:** 2026-12-08 (US Central)

**Platform:** Databricks Free Edition, Unity Catalog / Delta Lake  
**Data lineage:** Stations use raw `2026-11-30` and the station-related CSVs in `clean/2026-12-06/` (station run `202612010004271`). Registrations retain raw `2026-11-24` (manifest run `20261124T231504Z`) and the November 26 clean reference. Electricity uses the December 6 EIA raw and clean snapshots (price run `202612070307492`).

**Scope:** Databricks Section H passed the exact Silver price comparison on December 7. The December 8 station run passed preflight, recorded all 15 Delta checkpoints, published the November 30 station snapshot, and passed the December 6 MySQL benchmark check for both Gold marts.

## 1. Raw → Bronze ingestion

The source files are staged in `/Volumes/workspace/cnde_bronze/raw_files/`. The station refresh uses `raw_2026-11-30_afdc_stations_stations.json.gz`. The earlier November manifest applies to the registration inputs. Electricity uses `eia_prices_retail_sales.json.gz` with a Bronze batch date of `2026-12-06`, sourced from `gs://cnde-ev-raw-group3/raw/2026-12-06/eia_prices/retail_sales.json.gz`. The station preflight verified the MySQL benchmark SHA-256. An audit of every staged source file remains unverified.

| Source / Bronze Delta table | Rows | Snapshot |
|---|---:|---|
| NREL/AFDC stations → `cnde_bronze.bronze_stations` | 92,166 | 2026-11-30 |
| AFDC registrations → `cnde_bronze.bronze_registrations` | 520 | 2026-11-24 |
| EIA prices → `cnde_bronze.bronze_prices` | 38,316 (19,158 COM + 19,158 RES) | 2026-12-06 |

The November manifest lists the original 2016–2025 registration HTML files. Bronze ingested the combined `registrations.csv`.

## 2. Bronze → Silver transformations

The December 8 station notebook updated six tables in each Silver schema. Original Silver loaded the December 6 clean station CSVs. Rebuilt Silver independently derived the same tables from the November 30 raw station file. Preflight checked row counts, unique non-null keys, referential integrity, and exact agreement across the six station tables.

| Rebuilt table | Rows | Primary / composite keys | Null keys | Result |
|---|---:|---|---:|---|
| `station` | 92,141 | 92,141 | 0 | PASS |
| `station_port` | 93,953 | 93,953 | 0 | PASS |
| `vehicle_registration` | 6,120 | 6,120 | 0 | PASS |
| `electricity_price` | 31,516 | 31,516 | 0 | PASS (counts, keys, and exact CSV comparison) |
| `station_connector` | 104,279 | 104,279 | 0 | PASS |
| `station_relation` | 1,088 | 1,088 | 0 | PASS |
| `ev_network` | 99 | 99 | 0 | PASS |
| `federal_agency` | 29 | 29 | 0 | PASS |
| **Total (eight tables)** | **329,225** | | | |

**Observed exclusion / transformation results:** Stations: 92,166 unique raw station IDs → 92,141 stations retained across 50 states and DC. Electricity prices: 38,316 raw → 31,516 retained (15,759 COM and 15,757 RES). Each sector has 51 jurisdictions, with all 12 months present per jurisdiction from October 2025 through September 2026. Registrations: 520 wide rows → 510 state-year rows after removing 10 United States aggregates → 6,120 long-grain registration rows (51 states × 10 years × 12 fuels). The United States annual totals matched sums of state values.

**Prior-snapshot business-field reconciliation:** `vehicle_registration` and the former RES-only `electricity_price` returned zero differences in both directions; `station_port` was likewise compared by all three fields with 0 differences; `station` was compared against the existing Silver snapshot across all 26 columns, with 0 differences. Network and federal-agency counts and station foreign-key IDs were verified; reference-ID mismatches = 0.

**Referential integrity:** All six tested anti-join counts were zero: orphan ports, orphan connectors, orphan relation sources, orphan relation targets, orphan network IDs, and orphan federal agency IDs. Every rebuilt table had expected unique composite keys and no null key values.


**Bridge-table reconciliation:** The reconstructed `station_connector` (103,852 rows) and `station_relation` (1,088 rows) tables were compared against Part A's dated clean CSV snapshot (`2026-11-26`) using bidirectional `exceptAll`. Both returned 0 differences in either direction. Full key-field reconciliation: PASS.


**Reference dimensions:** State (51 rows) and Vehicle Fuel Type (12 rows) were rebuilt directly from the November clean snapshot and passed uniqueness, null-key, and bidirectional reconciliation checks.

**Exact Silver-to-CSV reconciliation:** On December 7, 2026, Databricks section H of `05_validation.sql` confirmed that both `workspace.cnde_silver.electricity_price` and `workspace.cnde_silver_rebuilt.electricity_price` matched all 31,516 rows of the December 6 clean CSV. The bidirectional `EXCEPT ALL` comparison covered all five typed fields (`state_code`, `period_month`, `sector_id`, full-precision `price_cents_kwh`, and `loaded_run_id`).

| Difference direction | Original Silver | Rebuilt Silver |
|---|---:|---:|
| Silver only | 0 | 0 |
| CSV only | 0 | 0 |

## 3. Gold scoring and end-to-end agreement

- `workspace.cnde_gold.state_gap_score` uses original Silver facts and the existing Bronze state fixture. `workspace.cnde_gold.state_gap_score_rebuilt` uses rebuilt Silver facts and reference dimensions.
- Both score scenarios use `100 × (0.40 × pressure percentile + 0.25 × fast-gap percentile + 0.25 × growth percentile + 0.10 × (1 - cost percentile))`. Pressure uses public L2 + DCFC ports, fast gap uses DCFC ports, and growth uses 2022–2025 EV + PHEV registrations.
- COM provides the primary cost proxy and RES the sensitivity check, using separate average cents/kWh values and cost percentiles over the same trailing 12 months. The cost rank uses four-decimal average prices to preserve ties. Scores, ranks, and gates use unrounded percentiles. Both rankings use RANK(), with equal scores sharing the same rank. Gates are `BUILD NOW` at 75 or higher, `PILOT` at 50 or higher, and `DEPRIORITIZE` below 50. Missing inputs are flagged for review.
- `gap_score`, `cost_percentile`, `months_with_price`, and `decision_gate` expose the COM results. See the [handoff field contract](part_c_handoff.md#2-output-contract-for-part-d--tableau) for the scenario-specific fields.

**Observed December 8 publication:** Both Gold marts contained 51 rows with unique, non-null jurisdiction keys and complete COM and RES scores. The notebook captured pre-publication versions for all 15 targets, including Bronze stations at version 1, original Gold at version 3, and rebuilt Gold at version 6. Published-table validation passed after the writes.

| Comparison | Left only | Right only |
|---|---:|---:|
| Published original Gold vs December 6 MySQL CSV, all 14 exported fields | 0 | 0 |
| Published rebuilt Gold vs December 6 MySQL CSV, all 14 exported fields | 0 | 0 |
| Published original vs rebuilt Gold, full-row `EXCEPT ALL` | 0 | 0 |

The [December 6 MySQL benchmark](https://github.com/avinashsriram1/CNDE-Final-Project/blob/8c5e02a3c2cbddacce801b1a6519f337d92a059e/Docs/reconciliation_oltp_2026-12-06.csv) covers jurisdiction identity, station and port aggregates, 2025 plug-in EV totals and EV year, and both 12-month price averages and windows. The registration inputs remained on the earlier snapshot, and the exported 2025 totals and year matched in every jurisdiction. The full-row Gold comparison also covers growth, scores, and ranks.

| State | COM score | COM rank | RES score | RES rank | Top 5 in both |
|---|---:|---:|---:|---:|---|
| Florida | 82.7 | 1 | 82.5 | 1 | Yes |
| New Jersey | 81.4 | 2 | 81.4 | 2 | Yes |
| Texas | 79.1 | 3 | 74.1 | 6 | |
| Nevada | 79.0 | 4 | 78.4 | 4 | Yes |
| Louisiana | 76.2 | 5 | 79.0 | 3 | Yes |
| Colorado | 76.1 | 6 | 75.7 | 5 | |

**Historical comparison:** The prior November OLTP comparison against `Docs/reconciliation_oltp_2026-11-26.csv` returned zero mismatches across 255 aggregate checks. That RES-only Gold run reported 5 BUILD NOW, 22 PILOT, and 24 DEPRIORITIZE decisions. Its Top 10 were FL, NJ, LA, NV, CO, TX, AZ, DE, WA, and MI.

## 4. Outstanding validation

1. Verify fresh-workspace reproduction and complete the source-file SHA-256 audit.
2. Verify the Tableau connection or extract route under decision D-002.

## 5. Evidence locations and reproduction

- `Scripts/databricks/PartC_01_Bronze_Ingestion.py` — source file verification, manifest, raw parsing, Bronze table creation.
- `Scripts/databricks/PartC_02_Bronze_to_Silver.py` — raw-to-clean transformation, reconstructed Silver Delta tables, referential validation.
- `Scripts/databricks/03_gold_gap_score.sql` — original Gold calculation.
- `Scripts/databricks/04_gold_end_to_end_test.sql` — reconstructed Gold and scenario completeness checks.
- `Scripts/databricks/05_validation.sql` — compact, read-only repeatable checks accompanying this report.
- `Scripts/databricks/06_reference_dimensions.sql` — state and vehicle fuel type dimensions sourced from Part A clean CSVs.
- `Scripts/databricks/07_optional_gold_reconciliation.sql` — optional full-row comparison when both COM/RES Gold tables exist.
- `Scripts/databricks/PartC_08_Station_Supply_Refresh.py` — station refresh, pre-publication Delta checkpoint, and published MySQL and Gold reconciliation.
- The December 8 Databricks checkpoint and results screenshots record the 15 target versions, the three published comparisons, and the COM/RES shortlist. See the [station refresh handoff](part_c_handoff.md#november-30-station-only-refresh) for repeat-run instructions.

**Safety:** SQL using `CREATE OR REPLACE TABLE` can replace the named Gold output; do not run the original Gold creation script against a table with changes unless approved. Rebuilt outputs are intentionally in separate schema/table names.
