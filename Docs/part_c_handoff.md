# Part C Handoff — Databricks Lakehouse to Tableau / Part D

**Project:** CNDE EV Charging Infrastructure Gap Analysis — Group 3  
**Owner:** Zhehao (Jack) Zhang, Part C  
**Validated:** 2026-12-05 (US Central)  
**Status:** Core Bronze → rebuilt Silver → Gold computation validated; Tableau delivery route not yet verified.

## 1. What Part C has delivered

Part C implemented a state-level Medallion pipeline in Databricks Free Edition using Delta Lake. Its raw source snapshot is the dated GCS batch `raw/2026-11-24/`, identified in the manifest by `run_id=20261124T231504Z`. The notebooks ingest source objects manually staged in the Databricks Volume `/Volumes/workspace/cnde_bronze/raw_files/`. There is **no automated cross-cloud ingestion schedule**.

| Layer | Table / location | Verified row count |
|---|---|---:|
| Bronze | `workspace.cnde_bronze.bronze_stations` | 91,776 |
| Bronze | `workspace.cnde_bronze.bronze_registrations` | 520 |
| Bronze | `workspace.cnde_bronze.bronze_prices` | 19,158 |
| Silver | `workspace.cnde_silver_rebuilt.station` | 91,750 |
| Silver | `workspace.cnde_silver_rebuilt.station_port` | 93,557 |
| Silver | `workspace.cnde_silver_rebuilt.vehicle_registration` | 6,120 |
| Silver | `workspace.cnde_silver_rebuilt.electricity_price` | 15,757 |
| Silver | `workspace.cnde_silver_rebuilt.station_connector` | 103,852 |
| Silver | `workspace.cnde_silver_rebuilt.station_relation` | 1,088 |
| Silver | `workspace.cnde_silver_rebuilt.ev_network` | 99 |
| Silver | `workspace.cnde_silver_rebuilt.federal_agency` | 29 |
| Gold | `workspace.cnde_gold.state_gap_score_rebuilt` | 51 states |

The existing comparison mart is `workspace.cnde_gold.state_gap_score`. A bidirectional full-row `EXCEPT ALL` between it and `state_gap_score_rebuilt` returned **0 differences in either direction**. All eight rebuilt Silver tables passed expected-row-count, unique-key and null-key checks; the six tested referential-integrity anti-joins returned zero orphans. The Part B 51-state reconciliation CSV supplied an additional 255 verified aggregate comparisons (zero mismatches).

Primary evidence: [`part_c_validation_report.md`](part_c_validation_report.md) and screenshots under [`screenshots/`](screenshots/): `part_c_bronze_validation.png`, `part_c_silver_validation.png`, `part_c_gold_reconciliation.png`.

## 2. Output contract for Part D / Tableau

**Grain:** one row per state in the fixed universe of the 50 US states plus DC (51 rows).  
**Recommended source for validating raw-to-Gold lineage:** `workspace.cnde_gold.state_gap_score_rebuilt`. The original `state_gap_score` has identical validated output.

Key columns:

| Column | Meaning |
|---|---|
| `state_code`, `state_name` | 51-state identity |
| `evs_2022`, `evs_2025` | plug-in registrations (EV + PHEV) |
| `operational_public_stations` | public stations marked operational/available |
| `public_ports`, `dcfc_ports` | public L2+DCFC ports, and DCFC ports separately |
| `evs_per_public_port`, `evs_per_dcfc_port` | demand-to-supply pressure indicators |
| `growth_cagr_pct` | 2022–2025 EV/PHEV CAGR, percent |
| `res_price_12m_cents` | average of most recent 12 months' residential cents/kWh (cost proxy) |
| `gap_score` | 0–100 composite ranking score; descending is higher priority |
| `decision_gate` | `BUILD NOW` (score >= 75), `PILOT` (>= 50), or `DEPRIORITIZE` |

Example Tableau extraction query:

```sql
SELECT
  state_code, state_name, evs_2025,
  operational_public_stations, public_ports, dcfc_ports,
  evs_per_public_port, evs_per_dcfc_port,
  growth_cagr_pct, res_price_12m_cents,
  gap_score, decision_gate
FROM workspace.cnde_gold.state_gap_score_rebuilt
ORDER BY gap_score DESC;
```

**Part D integration choice is open:** test the Databricks connector and verify its real result set; if Databricks Free Edition does not support the needed Tableau connection, export the 51-row result as CSV/Parquet and build a Tableau extract, provided the team/course accepts that path. Record the selected route, tested screenshots, data refresh procedure and any licensing/access constraints under [`decisions.md`](decisions.md) D-002. **Do not claim live Tableau connectivity or a working refresh schedule until tested.**

## 3. How to reproduce the Part C validations


1. Prepare the Databricks schemas and Volume. Upload the three raw source files, manifest, and Part A clean reference CSVs to `/Volumes/workspace/cnde_bronze/raw_files/`.
2. Run `Scripts/databricks/PartC_01_Bronze_Ingestion.py` to create the three Bronze Delta tables.
3. Run `Scripts/databricks/PartC_02_Bronze_to_Silver.py` to rebuild and validate the eight core Silver tables.
4. Run `Scripts/databricks/06_reference_dimensions.sql` to create State (51 rows) and Vehicle Fuel Type (12 rows) directly from Part A's clean CSVs.
5. Run `Scripts/databricks/04_gold_end_to_end_test.sql` to recalculate the 51-state Gold Gap Score.
6. Run `Scripts/databricks/05_validation.sql` to verify the results.

**Validated results:** All key checks passed. The final bidirectional Gold reconciliation returned 0/0 differences.

**Remaining dependency:** The Gold comparison requires the existing original Gold table, and some Silver validation cells reference preexisting Silver tables. A completely fresh-workspace reproduction has not yet been tested.


To reproduce the **original** `Scripts/databricks/03_gold_gap_score.sql`, the separately loaded `workspace.cnde_silver` reference tables must already exist. Both Gold definitions currently use a 51-state `workspace.cnde_bronze.bronze_state` fixture; it is not yet a standalone Silver dimension. These dependencies mean the current pipeline is a validated implementation, **not a completely self-contained fresh-workspace bootstrap**.

Delta table writes use skip-if-exists snapshot initialization rather than incremental CDC/`MERGE`. Rebuilds after modifying source logic require explicit table versioning/replacement. Do not rerun scripts against shared original tables without reviewing their `CREATE OR REPLACE` targets.

## 4. Open issues and ownership

- **Part D:** select and test Tableau connection/extract route; deliver the final dashboard and document refresh procedure.
- **Part C follow-up:** All eight core Silver tables have passed their reconciliation checks, and the State/Fuel dimensions are sourced from Part A's clean CSVs. Remaining work is to verify a completely fresh-workspace execution and remove validation dependencies on preexisting reference tables.
- **Part C review:** keep raw data and credentials out of GitHub; ensure the notebook code and SQL filenames match README links; inspect PR CI and address format/lint failures before merge.
- **Part D/reviewer:** validate presentation against actual field definitions; residential electricity prices are a proxy, not commercial charging-station operating expenses. Rankings are state-level guidance, not site-level NPV optimization.

## 5. Key source files and documents

- `Scripts/databricks/PartC_01_Bronze_Ingestion.py`
- `Scripts/databricks/PartC_02_Bronze_to_Silver.py`
- `Scripts/databricks/03_gold_gap_score.sql`
- `Scripts/databricks/04_gold_end_to_end_test.sql`
- `Scripts/databricks/05_validation.sql`
- `Docs/part_c_architecture.md`
- `Docs/part_c_olap_model.md`
- `Docs/part_c_validation_report.md`
- `Docs/reconciliation_oltp_2026-11-26.csv`
