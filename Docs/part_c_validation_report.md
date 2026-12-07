# Part C — Databricks Medallion Validation Report

**Project:** CNDE EV Charging Infrastructure Gap Analysis — Group 3  
**Updated:** 2026-12-07 (US Central)

**Platform:** Databricks Free Edition, Unity Catalog / Delta Lake  
**Data lineage:** Stations and registrations remain on raw `2026-11-24` (manifest run `20261124T231504Z`) and their existing `clean/2026-11-26/` references. Electricity alone uses the `2026-12-06` EIA raw snapshot and matching Part A clean CSV. Every row in the dated clean electricity CSV carries `loaded_run_id = 202612070307492`.

**Scope:** Databricks observations below apply to these mixed-version inputs. Exact Silver price reconciliation to the December 6 clean CSV passed on December 7, 2026. Full reconciliation against the December 6 MySQL snapshot remains pending.

## 1. Raw → Bronze ingestion

The source files are staged in `/Volumes/workspace/cnde_bronze/raw_files/`. The existing November manifest applies to the station and registration inputs. The updated prices use `eia_prices_retail_sales.json.gz` with a Bronze batch date of `2026-12-06`, sourced from `gs://cnde-ev-raw-group3/raw/2026-12-06/eia_prices/retail_sales.json.gz`. A file-by-file SHA-256 audit remains pending.

| Source / Bronze Delta table | Rows | Snapshot |
|---|---:|---|
| NREL/AFDC stations → `cnde_bronze.bronze_stations` | 91,776 | 2026-11-24 |
| AFDC registrations → `cnde_bronze.bronze_registrations` | 520 | 2026-11-24 |
| EIA prices → `cnde_bronze.bronze_prices` | 38,316 (19,158 COM + 19,158 RES) | 2026-12-06 |

The November manifest lists the original 2016–2025 registration HTML files. Bronze ingested the combined `registrations.csv`.

## 2. Bronze → Silver transformations

The `PartC_02_Bronze_to_Silver.py` notebook writes Bronze-derived facts to `workspace.cnde_silver_rebuilt`. Its separate original-price refresh reads the dated Part A clean CSV into `workspace.cnde_silver.electricity_price`.

| Rebuilt table | Rows | Primary / composite keys | Null keys | Result |
|---|---:|---|---:|---|
| `station` | 91,750 | 91,750 | 0 | PASS |
| `station_port` | 93,557 | 93,557 | 0 | PASS |
| `vehicle_registration` | 6,120 | 6,120 | 0 | PASS |
| `electricity_price` | 31,516 | 31,516 | 0 | PASS (counts, keys, and exact CSV comparison) |
| `station_connector` | 103,852 | 103,852 | 0 | PASS |
| `station_relation` | 1,088 | 1,088 | 0 | PASS |
| `ev_network` | 99 | 99 | 0 | PASS |
| `federal_agency` | 29 | 29 | 0 | PASS |
| **Total (eight tables)** | **328,011** | | | |

**Observed exclusion / transformation results:** Stations: 91,776 raw → 91,750 retained; 0 duplicate station IDs removed and 26 non-51-state stations excluded. Electricity prices: 38,316 raw → 31,516 retained (15,759 COM and 15,757 RES). Each sector has 51 jurisdictions, with all 12 months present per jurisdiction from October 2025 through September 2026. Registrations: 520 wide rows → 510 state-year rows after removing 10 United States aggregates → 6,120 long-grain registration rows (51 states × 10 years × 12 fuels). The United States annual totals matched sums of state values.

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

**Observed Databricks results for the mixed-version inputs:** 51 rows and 51 distinct state codes, no missing COM or RES scores, zero primary score mismatches, and four states in the Top 5 under both scenarios. Full-row `EXCEPT ALL` across the two Gold tables returned zero differences in each direction.

| COM rank | State | COM score | Top 5 under both scenarios |
|---:|---|---:|---|
| 1 | Florida | 82.7 | Yes |
| 2 | New Jersey | 81.4 | Yes |
| 3 | Texas | 79.1 | |
| 4 | Nevada | 79.0 | Yes |
| 5 | Louisiana | 76.2 | Yes |

These rankings and counts describe the observed run and can change with future inputs. The prior November OLTP comparison against `Docs/reconciliation_oltp_2026-11-26.csv` returned zero mismatches across 255 aggregate checks. That RES-only Gold run reported 5 BUILD NOW, 22 PILOT, and 24 DEPRIORITIZE decisions. Its Top 10 were FL, NJ, LA, NV, CO, TX, AZ, DE, WA, and MI.

## 4. Outstanding validation

1. Complete reconciliation against the December 6 MySQL snapshot. Its newer station and registration inputs must be accounted for when comparing supply, demand, growth, cost, and the resulting scores.
2. Verify a fresh-workspace run and the manually staged source files. Historical screenshots and CSV exports remain evidence for their captured runs.
3. Verify the Tableau connection or extract route under decision D-002. The score prioritizes states using average retail rates as a proxy for charging-site tariffs.

## 5. Evidence locations and reproduction

- `Scripts/databricks/PartC_01_Bronze_Ingestion.py` — source file verification, manifest, raw parsing, Bronze table creation.
- `Scripts/databricks/PartC_02_Bronze_to_Silver.py` — raw-to-clean transformation, reconstructed Silver Delta tables, referential validation.
- `Scripts/databricks/03_gold_gap_score.sql` — original Gold calculation.
- `Scripts/databricks/04_gold_end_to_end_test.sql` — reconstructed Gold and scenario completeness checks.
- `Scripts/databricks/05_validation.sql` — compact, read-only repeatable checks accompanying this report.
- `Scripts/databricks/06_reference_dimensions.sql` — state and vehicle fuel type dimensions sourced from Part A clean CSVs.
- `Scripts/databricks/07_optional_gold_reconciliation.sql` — optional full-row comparison when both COM/RES Gold tables exist.

**Safety:** SQL using `CREATE OR REPLACE TABLE` can replace the named Gold output; do not run the original Gold creation script against a table with changes unless approved. Rebuilt outputs are intentionally in separate schema/table names.
