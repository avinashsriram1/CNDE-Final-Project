# Part B Screenshot Index

The `05_` prefix indicates evidence for `Scripts/sql/05_dml_demo.sql`;
the `06_` prefix indicates evidence for `Scripts/sql/06_analytics.sql`.

| File | Source / evidence |
|---|---|
| `05_dml_validation.png` | Existing DML baseline, DELETE CASCADE and post-ROLLBACK result grids |
| `05_constraint_validation.png` | Three **original** Workbench Action Output rows: CHECK 3819, FK 1452, UNIQUE 1062 |
| `05_final_row_counts.png` | Original read-only verification: station 91,750; station_port 93,557; station_connector 103,852; demo rows 0 |
| `05_dml_baseline_combined.png` | Original prior baseline evidence compilation |
| `05_cascade_delete_verification.png` | Original prior cascade evidence compilation |
| `05_post_transaction_counts.png` | Original prior post-transaction evidence compilation |
| `06_gap_score_top10.png` | Original Workbench screenshot of the `06_analytics.sql` Top-10 result |

**Scope:** This package includes one verified 06 result screenshot, not individual
screenshots for all five 06 analytics queries. The 06 CSV exports are separate.
No live SQL was executed while generating these files. The constraint images
retain the actual reported error codes; headings were added only outside the
source screenshot areas.
