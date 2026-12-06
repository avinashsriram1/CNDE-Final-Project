# Part C — Databricks Medallion Validation Report

**Project:** CNDE EV Charging Infrastructure Gap Analysis — Group 3  
**Date recorded:** 2026-12-05 (US Central)  
**Platform:** Databricks Free Edition, Unity Catalog / Delta Lake  
**Data lineage:** GCS raw batch `2026-11-24` (`run_id = 20261124T231504Z`); operational comparison is the Part A clean snapshot dated `2026-11-26`, loaded into Cloud SQL MySQL 8.4 for Part B.  
**Scope:** Evidence reported from actual Databricks Notebook/SQL outputs and a 51-state cross-check against `Docs/reconciliation_oltp_2026-11-26.csv`. No unobserved runs are claimed.

## 1. Raw → Bronze ingestion

Source files were downloaded from `gs://cnde-ev-raw-group3/raw/2026-11-24/`, uploaded unchanged to the Databricks managed Volume `/Volumes/workspace/cnde_bronze/raw_files/`, and read using Spark. The manifest identifies three successful sources and their row counts. The original compressed files remain in the Volume; a file-by-file SHA-256 audit has **not** been performed.

| Source / Bronze Delta table | Raw / persisted rows | Manifest rows | Status |
|---|---:|---:|---|
| NREL/AFDC stations → `cnde_bronze.bronze_stations` | 91,776 | 91,776 | PASS |
| AFDC registrations → `cnde_bronze.bronze_registrations` | 520 | 520 | PASS |
| EIA prices → `cnde_bronze.bronze_prices` | 19,158 | 19,158 | PASS |

The original 2016–2025 registration HTML source files are listed in the GCS manifest; the combined `registrations.csv` was used as the Bronze analysis input.

## 2. Bronze → Silver transformations

The reproducible `PartC_02_Bronze_to_Silver.py` Notebook implements Spark transformations and writes rebuilt tables to the separate schema `workspace.cnde_silver_rebuilt` rather than overwriting the verified `workspace.cnde_silver` snapshot.

| Rebuilt table | Rows | Primary / composite keys | Null keys | Result |
|---|---:|---|---:|---|
| `station` | 91,750 | 91,750 | 0 | PASS |
| `station_port` | 93,557 | 93,557 | 0 | PASS |
| `vehicle_registration` | 6,120 | 6,120 | 0 | PASS |
| `electricity_price` | 15,757 | 15,757 | 0 | PASS |
| `station_connector` | 103,852 | 103,852 | 0 | PASS |
| `station_relation` | 1,088 | 1,088 | 0 | PASS |
| `ev_network` | 99 | 99 | 0 | PASS |
| `federal_agency` | 29 | 29 | 0 | PASS |
| **Total (eight tables)** | **312,252** | | | |

**Observed exclusion / transformation results:** Stations: 91,776 raw → 91,750 retained; 0 duplicate station IDs removed and 26 non-51-state stations excluded. Electricity prices: 19,158 raw → 15,757 retained, with 3,399 non-state/regional rows and 2 invalid price rows excluded, 0 duplicate compound keys. Registrations: 520 wide rows → 510 state-year rows after removing 10 United States aggregates → 6,120 long-grain registration rows (51 states × 10 years × 12 fuels). The United States annual totals matched sums of state values.

**Business-field reconciliation:** `vehicle_registration` and `electricity_price` were checked using bidirectional `exceptAll`: 0 rows different in either direction; `station_port` was likewise compared by all three fields with 0 differences; `station` was compared against the existing Silver snapshot across all 26 columns, with 0 differences. Network and federal-agency counts and station foreign-key IDs were verified; reference-ID mismatches = 0.

**Referential integrity:** All six tested anti-join counts were zero: orphan ports, orphan connectors, orphan relation sources, orphan relation targets, orphan network IDs, and orphan federal agency IDs. Every rebuilt table had expected unique composite keys and no null key values.


**Bridge-table reconciliation:** The reconstructed `station_connector` (103,852 rows) and `station_relation` (1,088 rows) tables were compared against Part A's dated clean CSV snapshot (`2026-11-26`) using bidirectional `exceptAll`. Both returned 0 differences in either direction. Full key-field reconciliation: PASS.


**Final Silver reconciliation:** All eight core Silver tables have been validated. Station, ports, registrations, prices, connectors, relations, EV networks, and federal agencies matched their reference datasets, with 0 differences in the tested fields.

**Reference dimensions:** State (51 rows) and Vehicle Fuel Type (12 rows) were rebuilt directly from Part A's clean CSV snapshot. Both passed uniqueness, null-key, and bidirectional reconciliation checks.

**Final Gold validation:** Recalculated the 51-state Gold table using the rebuilt Silver dimensions. Bidirectional EXCEPT ALL returned 0/0 differences.

**Remaining limitation:** A full fresh-workspace reproduction still needs testing. The validation notebooks use preexisting reference tables for some comparisons, and the Gold reconciliation requires the original reference Gold table. Tableau integration remains with Part D.



## 3. Gold scoring and end-to-end agreement

- Original Gold: `workspace.cnde_gold.state_gap_score` (51 states, 51 distinct state codes, no missing scores).
- Recalculated Gold: `workspace.cnde_gold.state_gap_score_rebuilt`, sourcing rebuilt Silver station, ports, registrations, and electricity prices.
- Score formula: `100 × (0.40 × pressure percentile + 0.25 × fast-gap percentile + 0.25 × growth percentile + 0.10 × (1 - cost percentile))` using 51-state ascending `PERCENT_RANK` windows.
- Demand = EV + PHEV in 2025; growth = 2022→2025 CAGR; supply = available (`E`), publicly accessible L2 + DCFC ports; cost proxy = average of the most recent 12 monthly residential electricity prices (cents/kWh).
- To ensure price ties reproduce the Part B result, the cost percentile sorts by `ROUND(price_cents_kwh_12m, 4)` rather than the unrounded floating-point mean. Michigan's final score is 67.3.
- Decision gates: `BUILD NOW` for score ≥75, `PILOT` for ≥50, otherwise `DEPRIORITIZE` (null inputs are flagged for review).

**Observed full-row, bidirectional Gold `EXCEPT ALL` results:** `Rebuilt only = 0`; `Original only = 0`. The full set of reported Gold output columns therefore agrees between the original and rebuilt Gold tables in this test. Decision-gate distribution: 5 BUILD NOW, 22 PILOT, 24 DEPRIORITIZE.

**Observed OLTP comparison:** Across the 51 state reference rows from `Docs/reconciliation_oltp_2026-11-26.csv`, all 255 checks agreed (operational public station count, public L2+DCFC ports, DCFC ports, 2025 plug-in EVs, and four-decimal trailing-12-month residential cost); 0 mismatches. The exported Top 10 Gold ranking agreed with the saved Part B result: FL, NJ, LA, NV, CO, TX, AZ, DE, WA, MI.

## 4. Design limitations and outstanding actions


1. **Reference dimensions:** The `state` (51 rows) and `vehicle_fuel_type` (12 rows) dimensions are now created directly from Part A's dated clean CSV snapshot using `06_reference_dimensions.sql`. Gold uses both rebuilt Silver dimensions. Final bidirectional Gold reconciliation returned 0/0 differences.
2. **Reproducibility limitation:** The Bronze and Silver pipelines have been validated, but a completely fresh-workspace execution has not yet been tested. Raw and reference CSV files currently require manual staging in the Databricks Volume. Some Silver validation steps also depend on existing reference tables.
3. Databricks Free Edition → Tableau connectivity remains **unverified**; Part D must decide between a live connector and an exported Gold extract, and record the outcome under `Docs/decisions.md` D-002.
4. The final PR should include real screenshots of the bronze counts, silver quality checks, and zero-difference Gold reconciliation, as well as the Notebook run order and required GCS file paths.
5. A residential retail electricity price is a **cost proxy**, not commercial charging-site operating cost. The score is an explainable state-level prioritization heuristic, not a financial NPV or city/site optimization model.

## 5. Evidence locations and reproduction

- `Scripts/databricks/PartC_01_Bronze_Ingestion.py` — source file verification, manifest, raw parsing, Bronze table creation.
- `Scripts/databricks/PartC_02_Bronze_to_Silver.py` — raw-to-clean transformation, reconstructed Silver Delta tables, referential validation.
- `Scripts/databricks/03_gold_gap_score.sql` — original Gold calculation.
- `Scripts/databricks/04_gold_end_to_end_test.sql` — reconstructed Gold plus full bidirectional `EXCEPT ALL` comparison.
- `Scripts/databricks/05_validation.sql` — compact, read-only repeatable checks accompanying this report.
- `Scripts/databricks/06_reference_dimensions.sql` — state and vehicle fuel type dimensions sourced from Part A clean CSVs.
- `Scripts/databricks/07_optional_gold_reconciliation.sql` — optional historical benchmark comparison when the original Gold exists.

**Safety:** SQL using `CREATE OR REPLACE TABLE` can replace the named Gold output; do not run the original Gold creation script against a table with changes unless approved. Rebuilt outputs are intentionally in separate schema/table names.
