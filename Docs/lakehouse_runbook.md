# Lakehouse runbook: reproducing the Databricks layers

How to rebuild the Bronze, Silver and Gold tables in Databricks Free Edition and repeat the validation. Design: [`lakehouse_design.md`](lakehouse_design.md). Expected results: [`lakehouse_validation.md`](lakehouse_validation.md).

## 1. Set up the workspace

1. In **Workspace → Create → Git folder**, add `https://github.com/avinashsriram1/CNDE-Final-Project.git` on the `main` branch. If Databricks asks for Git credentials, add one under **Settings → Linked accounts**.
2. Create the Unity Catalog schemas `workspace.cnde_bronze`, `workspace.cnde_silver`, `workspace.cnde_silver_rebuilt` and `workspace.cnde_gold`, and the volume `workspace.cnde_bronze.raw_files`.
3. Attach **Serverless** compute with **Standard environment 5**, which includes pandas and the Spark Connect client. No extra packages are needed. The notebooks import `Scripts/common/cleaning.py` and `reference.py` from the Git folder.

## 2. Stage the input files

Upload the raw files from `gs://cnde-ev-raw-group3/raw/`, the clean CSVs from `clean/2026-12-06/`, and the MySQL export [`Docs/reconciliation_oltp_2026-12-06.csv`](reconciliation_oltp_2026-12-06.csv) to `/Volumes/workspace/cnde_bronze/raw_files/`.

Files are named `raw_<date>_<source>_<file>` (for example `raw_2026-11-30_afdc_stations_stations.json.gz`) and `clean_<date>_<table>.csv`. The exact filename each notebook expects is declared in its first cells.

## 3. Run order

| Step | Notebook or script | Produces |
|---:|---|---|
| 1 | [`PartC_01_Bronze_Ingestion.py`](../Scripts/databricks/PartC_01_Bronze_Ingestion.py) | Bronze stations, registrations and prices |
| 2 | [`06_reference_dimensions.sql`](../Scripts/databricks/06_reference_dimensions.sql) | `state` (51) and `vehicle_fuel_type` (12) |
| 3 | [`PartC_02_Bronze_to_Silver.py`](../Scripts/databricks/PartC_02_Bronze_to_Silver.py) | Rebuilt Silver tables, with key and referential checks |
| 4 | [`03_gold_gap_score.sql`](../Scripts/databricks/03_gold_gap_score.sql) and [`04_gold_end_to_end_test.sql`](../Scripts/databricks/04_gold_end_to_end_test.sql) | Original and rebuilt Gold marts |
| 5 | [`05_validation.sql`](../Scripts/databricks/05_validation.sql) | Read-only validation suite |
| 6 | [`07_optional_gold_reconciliation.sql`](../Scripts/databricks/07_optional_gold_reconciliation.sql) | Full-row Gold-to-Gold comparison |
| 7 | [`PartC_08_Station_Supply_Refresh.py`](../Scripts/databricks/PartC_08_Station_Supply_Refresh.py) | Brings stations to the 2026-11-30 snapshot and reconciles both Gold marts with the MySQL export |

**Targeted refreshes.**

- **Prices only:** run step 1 with `prices_only=true`, then step 3 with `price_refresh=rebuilt_prices_only`, or `original_prices_only` for the clean-CSV path. Then rerun steps 4–6.
- **Stations only:** run step 7 alone.

## 4. Station refresh (step 7) in detail

1. **Run the configuration cell.** This creates the widgets. If the notebook cannot find the repository root, set `repo_root` to the Git folder's full path (right-click the folder → **Copy URL/path → Full path**).
2. **Preview with `publish=false`** (the default) and **Run all**. This read-only preflight builds both Gold previews and compares them with the MySQL export on all 14 fields for all 51 states. Any mismatch prints the state, field and both values, then stops.
3. **Publish with `publish=true`** and **Run all** from the top. After preflight passes, the notebook prints the current Delta version of all 15 target tables, then writes Bronze and Silver in place and replaces Gold. The published tables must pass the same MySQL check and match each other.

Permissions needed: `USE CATALOG`, `USE SCHEMA`, `READ VOLUME` on the volume, and `SELECT` on the inputs. Publishing also needs `MODIFY` on the station tables, plus `CREATE TABLE` and `MANAGE` on the Gold tables.

## 5. Recovering from a failed publication

1. **Keep the evidence.** Save the printed Delta checkpoint and the `Publishing …` lines from the failed run. If no checkpoint printed, nothing was written.
2. **Recoverable failure.** Fix the cause and **Run all** again with `publish=true`. Preflight reruns, and a new checkpoint is taken.
3. **Restore the prior state.** Compare the checkpoint with `DESCRIBE HISTORY <table> LIMIT 5`, then restore each changed table. Start with Gold, then Silver, then Bronze:

   ```sql
   RESTORE TABLE <fully_qualified_table> TO VERSION AS OF <checkpoint_version>;
   ```

   A `null` checkpoint means the table did not exist before the run. Drop it only if this run created it. Verify each restored table with time travel before rerunning anything downstream.

## 6. Connect Tableau

In Tableau Cloud, connect to Databricks with the SQL warehouse host and HTTP path, choose catalog `workspace`, database `cnde_gold`, table `state_gap_score_rebuilt`, and keep the connection **Live**.
