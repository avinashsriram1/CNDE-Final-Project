# Part C Handoff — Databricks Lakehouse to Tableau / Part D

**Project:** CNDE EV Charging Infrastructure Gap Analysis — Group 3  
**Owner:** Zhehao (Jack) Zhang, Part C  
**Updated:** 2026-12-08 (US Central)

**Status:** On December 8, 2026, Databricks passed station preflight, recorded all 15 Delta checkpoints, and published the November 30 station snapshot. Both published Gold tables matched each other and all 14 exported fields of the December 6 MySQL benchmark. Fresh-workspace reproduction and Tableau integration remain unverified.

## 1. What Part C has delivered

Stations use raw `2026-11-30` and station-related clean tables from `clean/2026-12-06/` (station run `202612010004271`). Registrations use raw `2026-11-24` and the existing November 26 clean reference. The 2025 plug-in EV totals and EV year from those registrations matched the December 6 benchmark across all 51 jurisdictions. Electricity uses raw and clean `2026-12-06` (price run `202612070307492`). The eight station-refresh inputs are staged in `/Volumes/workspace/cnde_bronze/raw_files/`.

| Layer | Table / location | Snapshot row count |
|---|---|---:|
| Bronze | `workspace.cnde_bronze.bronze_stations` | 92,166 |
| Bronze | `workspace.cnde_bronze.bronze_registrations` | 520 |
| Bronze | `workspace.cnde_bronze.bronze_prices` | 38,316 (19,158 COM + 19,158 RES) |
| Silver | `workspace.cnde_silver_rebuilt.station` | 92,141 |
| Silver | `workspace.cnde_silver_rebuilt.station_port` | 93,953 |
| Silver | `workspace.cnde_silver_rebuilt.vehicle_registration` | 6,120 |
| Silver | `workspace.cnde_silver_rebuilt.electricity_price` | 31,516 (15,759 COM + 15,757 RES) |
| Silver | `workspace.cnde_silver_rebuilt.station_connector` | 104,279 |
| Silver | `workspace.cnde_silver_rebuilt.station_relation` | 1,088 |
| Silver | `workspace.cnde_silver_rebuilt.ev_network` | 99 |
| Silver | `workspace.cnde_silver_rebuilt.federal_agency` | 29 |
| Gold | `workspace.cnde_gold.state_gap_score` and `workspace.cnde_gold.state_gap_score_rebuilt` | 51 unique jurisdictions each |

The published Gold marts returned zero differences in both directions using full-row `EXCEPT ALL`. Florida (82.7), New Jersey (81.4), Texas (79.1), Nevada (79.0), and Louisiana (76.2) were the COM Top 5 on December 8. Florida, New Jersey, Nevada, and Louisiana also placed in the RES Top 5. On December 7, Section H matched all 31,516 rows and all five typed fields of each Silver price table against the December 6 clean CSV. See the [validation report](part_c_validation_report.md) for the checkpoint and reconciliation results.

## 2. Output contract for Part D / Tableau

**Grain:** one row per state in the fixed universe of the 50 US states plus DC (51 rows).  
**Recommended source for validating raw-to-Gold lineage:** `workspace.cnde_gold.state_gap_score_rebuilt`. The published original `state_gap_score` produced the same rows.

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


For a full reproduction, follow the [architecture run order](part_c_architecture.md#baseline-initialization-and-station-refresh). For the electricity-only update in an existing workspace:

1. Stage the December 6 EIA raw file as `eia_prices_retail_sales.json.gz` and the Part A clean `electricity_price.csv` as `clean_2026-12-06_electricity_price.csv` in the Bronze Volume.
2. Run `PartC_01_Bronze_Ingestion.py` with `prices_only=true` to replace `bronze_prices` in place.
3. Run `PartC_02_Bronze_to_Silver.py` with `price_refresh=rebuilt_prices_only` to refresh the rebuilt price table from Bronze. When refreshing the original Silver price table, use `price_refresh=original_prices_only` to load it independently from the dated clean CSV. The corresponding schema and rebuilt State reference must already exist as applicable.
4. Run `03_gold_gap_score.sql` and `04_gold_end_to_end_test.sql` to replace their respective Gold tables. Run `05_validation.sql`, including the exact price check in section H, and `07_optional_gold_reconciliation.sql` with both Gold tables available.

Each price-only write replaces the named Delta snapshot atomically. Full notebook runs use the default `prices_only=false` and `price_refresh=full`. A fresh-workspace run remains unverified.

### November 30 station-only refresh

The [station refresh notebook](../Scripts/databricks/PartC_08_Station_Supply_Refresh.py) uses November 30 raw stations, six December 6 clean station CSVs, and the December 6 MySQL export from [`b/commercial-prices` at `8c5e02a`](https://github.com/avinashsriram1/CNDE-Final-Project/blob/8c5e02a3c2cbddacce801b1a6519f337d92a059e/Docs/reconciliation_oltp_2026-12-06.csv). The eight exact filenames are in the notebook. The station run ID is `202612010004271`.

#### Deploy and run on Databricks Free Edition

1. In **Workspace**, open the existing CNDE-Final-Project Git folder. If it has not been configured, use **Workspace → Create → Git folder** with `https://github.com/avinashsriram1/CNDE-Final-Project.git`. In the Git dialog, select the existing `c/fix-com` branch and open the station notebook already applied to that branch. If the Git folder is still at baseline `3cbfb2e`, import the station notebook as described below. If Databricks prompts for Git credentials, use **Settings → Linked accounts → Add Git credential**. [Databricks Git folders](https://docs.databricks.com/aws/en/repos/git-operations-with-repos)
2. If the notebook needs importing, right-click the Git folder's `Scripts/databricks` directory, select **Import**, and choose `PartC_08_Station_Supply_Refresh.py`. Open the Python source notebook and attach **Serverless** compute and select **Standard environment 5** in the **Environment** side panel. This environment includes pandas 2.2.3 and the Spark Connect client. The imports use the existing workspace files `Scripts/common/cleaning.py` and `Scripts/common/reference.py`. The notebook reads the existing `03_gold_gap_score.sql` and `04_gold_end_to_end_test.sql` from the same Git folder on the driver. No extra package installation is needed in environment 5. [Notebook import](https://docs.databricks.com/aws/en/notebooks/notebook-export-import) · [Environment 5](https://docs.databricks.com/aws/en/release-notes/serverless/environment-version/five)
3. Run the configuration cell to initialize the widgets. The notebook finds the absolute repository root on Python's import path. If it cannot, right-click the Git folder, select **Copy URL/path → Full path**, and set `repo_root` to that absolute path, for example `/Workspace/Users/you@example.com/CNDE-Final-Project`. Set the widget execution behavior to **Do Nothing** to make **Run all** the execution control. [Workspace modules](https://docs.databricks.com/aws/en/files/workspace-modules) · [Widget settings](https://docs.databricks.com/aws/en/notebooks/widgets)
4. Use an identity with `USE CATALOG`, `USE SCHEMA`, `READ VOLUME` for `workspace.cnde_bronze.raw_files`, and `SELECT` on the existing Part C inputs and output tables. Publishing also needs `MODIFY` for station table overwrites, `CREATE TABLE` in schemas where targets must be created, and `MANAGE` on the existing Gold tables plus `CREATE TABLE` in `cnde_gold` for the existing Gold replacement statements. Python reads the raw gzip and benchmark under `/Volumes`. Spark reads the staged files and uses explicitly typed DataFrames and session temporary views. [Volume access](https://docs.databricks.com/aws/en/volumes/volume-files) · [Volume privileges](https://docs.databricks.com/aws/en/volumes/privileges) · [Table permissions](https://docs.databricks.com/aws/en/tables/tables-concepts)
5. The notebook source defaults to `publish=false`. Use that value and choose **Run all** for read-only preflight. Both Gold previews must match all 14 typed export fields for all 51 jurisdictions. Any mismatch prints the state code, field, and both values, then raises an error. Resolve the source or mapping discrepancy before publishing.
6. Set `publish=true` and choose **Run all** from the beginning. Keep the staged files and tables free of concurrent changes during the run. After all preflight checks pass, the notebook prints the current Delta version of each of its 15 targets before the first write. Existing Bronze and Silver targets use `INSERT OVERWRITE` in place. Gold uses the existing `CREATE OR REPLACE TABLE` statements, which preserve Delta history. Save the checkpoint and run output. The published marts must pass the same strict MySQL check and match each other. [Serverless limitations](https://docs.databricks.com/aws/en/compute/serverless/limitations) · [Delta replacement](https://docs.databricks.com/aws/en/delta/drop-table)

#### December 8 results and repeat-run checks

| Check | Observed for these inputs |
|---|---|
| Bronze stations | 92,166 unique station IDs |
| Each Silver station snapshot | 92,141 stations, 93,953 port rows, 104,279 connector rows, 1,088 relations, 99 networks, 29 agencies |
| Raw-derived Silver vs clean Silver | Zero differences each way across all six tables and zero orphan references |
| Each Gold preview and published mart vs the MySQL CSV | 51 unique jurisdictions, zero differences each way across all 14 exported fields |
| Original vs rebuilt Gold | Zero differences each way, with complete COM and RES scores and 12 months per sector |

The benchmark covers the 2025 plug-in EV aggregate, EV year, COM/RES price averages and dates, and the published supply aggregates. Gold-to-Gold comparison covers the full marts, including growth, scores, and ranks. These results describe the December 8 publication. A fresh-workspace run remains unverified.

#### Recover from a failed publication

1. Preserve the first failed run's **Pre-publication Delta checkpoint** and the `Publishing ...` lines before rerunning. If the checkpoint never printed, the notebook had not reached a production write.
2. If the failure is recoverable and the staged inputs remain valid, resolve the cause and use **Run all** with `publish=true`. The retry reruns preflight and replaces the same snapshots. Keep the original checkpoint until the refreshed tables pass, since the retry takes a new checkpoint.
3. If the prior state must be restored, compare the checkpoint with `DESCRIBE HISTORY <table> LIMIT 5`. With writers paused, verify which tables this run changed. If unrelated writes appear after the checkpoint, resolve them with the table owner before restoring. For each affected existing table restore its recorded version, starting with affected Gold tables and then reversing the Silver/Bronze write order.

   ```sql
   RESTORE TABLE <fully_qualified_table> TO VERSION AS OF <checkpoint_version>;
   ```

   A `null` checkpoint means the table was absent. If the failed run created it and a rollback must restore that absence, have the table owner drop only that confirmed new table. Leave untouched tables alone. A restore creates a new Delta version and requires the checkpoint files to still be retained. Verify each restored table against the checkpoint snapshot with time travel before resuming dependent jobs. [Delta history](https://docs.databricks.com/aws/en/tables/history) · [RESTORE syntax](https://docs.databricks.com/aws/en/sql/language-manual/delta-restore)

## 4. Open issues and ownership

- **Part D:** select and test Tableau connection/extract route; deliver the final dashboard and document refresh procedure.
- **Part C follow-up:** Retain the December 8 Databricks reconciliation output and verify fresh-workspace reproduction.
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
- `Scripts/databricks/PartC_08_Station_Supply_Refresh.py`
- `Docs/part_c_architecture.md`
- `Docs/part_c_olap_model.md`
- `Docs/part_c_validation_report.md`
- `Docs/reconciliation_oltp_2026-11-26.csv`
