# Lakehouse validation report

Evidence that the Databricks Bronze, Silver and Gold tables are complete, internally consistent, and identical to the MySQL operational store. Design: [`lakehouse_design.md`](lakehouse_design.md). Reproduction: [`lakehouse_runbook.md`](lakehouse_runbook.md). Screenshots: [`screenshots/`](screenshots/SCREENSHOT_INDEX.md).

**Inputs.**

| Data | Source files | Run |
|---|---|---|
| Stations | Raw download of 2026-11-30, with the station tables from `clean/2026-12-06/` | `202612010004271` |
| Electricity prices | Raw and clean, 2026-12-06 | `202612070307492` |
| Registrations | Registration file whose 2025 values match the MySQL export in every state | |

## 1. Raw to Bronze

| Bronze table | Rows |
|---|---:|
| `cnde_bronze.bronze_stations` | 92,166 |
| `cnde_bronze.bronze_registrations` | 520 |
| `cnde_bronze.bronze_prices` | 38,316 (19,158 commercial + 19,158 residential) |

The station refresh verifies the SHA-256 hash of the MySQL benchmark file before using it.

## 2. Bronze to Silver

Silver is built twice:

- **Original Silver** loads the dated clean CSVs.
- **Rebuilt Silver** derives the same tables independently from the raw Bronze records.

| Table | Rows | Unique keys | Null keys | Result |
|---|---:|---:|---:|---|
| `station` | 92,141 | 92,141 | 0 | Pass |
| `station_port` | 93,953 | 93,953 | 0 | Pass |
| `station_connector` | 104,279 | 104,279 | 0 | Pass |
| `station_relation` | 1,088 | 1,088 | 0 | Pass |
| `vehicle_registration` | 6,120 | 6,120 | 0 | Pass |
| `electricity_price` | 31,516 | 31,516 | 0 | Pass |
| `ev_network` | 99 | 99 | 0 | Pass |
| `federal_agency` | 29 | 29 | 0 | Pass |
| **Total** | **329,225** | | | |

**Transformations observed.**

- **Stations:** 92,166 raw → 92,141 retained (25 outside the 50 states and DC).
- **Prices:** 38,316 raw → 31,516 retained: 15,759 commercial and 15,757 residential. Each sector covers all 51 states with all 12 months from October 2025 to September 2026.
- **Registrations:** 520 wide rows → 510 state-year rows after removing the 10 US totals, which matched the sums of the states → 6,120 long rows (51 states × 10 years × 12 fuels).

**Agreement between the two Silver paths.**

- All six station tables match exactly between rebuilt and original Silver.
- Both electricity-price tables match all 31,516 rows of the clean CSV on all five typed fields, with zero differences in either direction (`05_validation.sql`, section H).

**Referential integrity.** All six anti-join checks return zero: orphan ports, orphan connectors, orphan relation sources, orphan relation targets, orphan networks and orphan agencies. The state and fuel-type reference tables pass uniqueness, null-key and bidirectional reconciliation checks.

## 3. Gold

Both Gold marts contain 51 rows with unique, non-null state keys and complete commercial and residential scores. Before publishing, the station refresh records the Delta version of all 15 target tables. Validation runs again after the writes.

| Comparison (bidirectional `EXCEPT ALL`) | Left only | Right only |
|---|---:|---:|
| Original Gold vs MySQL export, all 14 exported fields | 0 | 0 |
| Rebuilt Gold vs MySQL export, all 14 exported fields | 0 | 0 |
| Original Gold vs rebuilt Gold, full row | 0 | 0 |

The MySQL export ([`reconciliation_oltp_2026-12-06.csv`](reconciliation_oltp_2026-12-06.csv)) covers state identity, station and port counts, 2025 plug-in EVs and their year, and both 12-month prices with their windows. The Gold-to-Gold comparison also covers growth, scores and ranks.

**Published shortlist.**

| State | Commercial score | Rank | Residential score | Rank | Top 5 in both |
|---|---:|---:|---:|---:|:---:|
| Florida | 82.7 | 1 | 82.5 | 1 | Yes |
| New Jersey | 81.4 | 2 | 81.4 | 2 | Yes |
| Texas | 79.1 | 3 | 74.1 | 6 | |
| Nevada | 79.0 | 4 | 78.4 | 4 | Yes |
| Louisiana | 76.2 | 5 | 79.0 | 3 | Yes |
| Colorado | 76.1 | 6 | 75.7 | 5 | |

The same scores are produced independently by `Scripts/sql/06_analytics.sql` in MySQL.

## 4. Scope of the evidence

- The notebooks were run and validated in the team's Databricks workspace. A run in a brand-new workspace was not repeated end to end.
- The SHA-256 hash was verified for the MySQL benchmark file. The other staged source files were not hash-checked inside Databricks; their hashes are recorded in the ingestion manifests.

## 5. Where the checks live

| File | Checks |
|---|---|
| [`PartC_01_Bronze_Ingestion.py`](../Scripts/databricks/PartC_01_Bronze_Ingestion.py) | Source file checks, manifest, raw parsing, Bronze row counts |
| [`PartC_02_Bronze_to_Silver.py`](../Scripts/databricks/PartC_02_Bronze_to_Silver.py) | Raw-to-Silver rules, keys, referential integrity |
| [`06_reference_dimensions.sql`](../Scripts/databricks/06_reference_dimensions.sql) | State and fuel-type reference tables |
| [`03_gold_gap_score.sql`](../Scripts/databricks/03_gold_gap_score.sql), [`04_gold_end_to_end_test.sql`](../Scripts/databricks/04_gold_end_to_end_test.sql) | Gold marts and scenario completeness |
| [`05_validation.sql`](../Scripts/databricks/05_validation.sql) | Read-only, repeatable validation suite (including the exact price check, section H) |
| [`07_optional_gold_reconciliation.sql`](../Scripts/databricks/07_optional_gold_reconciliation.sql) | Full-row comparison of the two Gold marts |
| [`PartC_08_Station_Supply_Refresh.py`](../Scripts/databricks/PartC_08_Station_Supply_Refresh.py) | Station refresh, Delta checkpoint, MySQL and Gold reconciliation |
