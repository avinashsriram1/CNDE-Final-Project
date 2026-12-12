# Evidence screenshots

Screenshots of the actual runs behind the reports in `Docs/`. Images of earlier runs show the counts of the snapshot loaded at that time. The final counts are in the [OLTP load report](../oltp_load_report.md) and the [lakehouse validation report](../lakehouse_validation.md).

## Operational store (MySQL Workbench)

| File | Shows | Report |
|---|---|---|
| `05_dml_validation.png` | DML baseline, cascading DELETE and post-ROLLBACK result grids | [SQL evidence](../validation_results.md) |
| `05_constraint_validation.png` | The three rejected inserts: CHECK 3819, FOREIGN KEY 1452, UNIQUE 1062 | [SQL evidence](../validation_results.md) |
| `05_final_row_counts.png` | Row counts unchanged and zero test rows left after the DML tests | [SQL evidence](../validation_results.md) |
| `05_dml_baseline_combined.png`, `05_cascade_delete_verification.png`, `05_post_transaction_counts.png` | Step-by-step views of the same DML test | [SQL evidence](../validation_results.md) |
| `06_gap_score_top10.png` | `06_analytics.sql` Q5 on the final snapshot: commercial and residential scores, ranks, gates and `robust_top5` | [SQL evidence](../validation_results.md) |

The DML screenshots come from the database as loaded before the final reload (91,750 stations). The constraint behaviour they show does not depend on the snapshot.

## Lakehouse (Databricks)

| File | Shows | Report |
|---|---|---|
| `part_c_bronze_validation.png` | Bronze row-count checks passing | [Lakehouse validation](../lakehouse_validation.md) |
| `part_c_silver_validation.png` | Silver key, null and referential-integrity checks passing | [Lakehouse validation](../lakehouse_validation.md) |
| `part_c_bridge_reconciliation.png` | Rebuilt `station_connector` and `station_relation` match the clean CSVs (0 differences each way) | [Lakehouse validation](../lakehouse_validation.md) |
| `part_c_gold_reconciliation.png` | Original and rebuilt Gold marts compared with `EXCEPT ALL` (0 differences each way) | [Lakehouse validation](../lakehouse_validation.md) |

These four come from the baseline run, before the station and commercial-price refresh, so their row counts are the earlier ones. The same checks passed again on the final snapshot.

## Dashboard (`BI/screenshots/`)

| File | Shows |
|---|---|
| `EV Charging Gap Dashboard - COM.png` | Dashboard with the commercial price scenario |
| `EV Charging Gap Dashboard - RES.png` | Dashboard with the residential price scenario |
| `tableau_cloud_live_connection.png` | Tableau Cloud live connection to `workspace.cnde_gold.state_gap_score_rebuilt` (51 rows, 30 fields) |
