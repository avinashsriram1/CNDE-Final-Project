# Part B — OLTP SQL Runtime Validation

**Scope:** `Scripts/sql/05_dml_demo.sql` and `Scripts/sql/06_analytics.sql` on shared Cloud SQL MySQL 8.4 (`ev_oltp`).  
**Performed by:** Zhehao (Jack) Zhang.  
**Recorded:** 2026-12-05.

## 05 — DML and constraint testing

The main demonstration inserted a clearly marked fake station (`station_id = 999000001`) together with a `station_port` and `station_connector` row, then tested UPDATE, an upsert, parent DELETE and child-row `ON DELETE CASCADE` behavior in a transaction. `ROLLBACK;` was executed; no change to the three table counts was observed.

After team approval, each deliberately failing INSERT was executed independently in MySQL Workbench. The **expected** error is the evidence of the protection working:

| Test | Invalid operation | Actual MySQL error | Result |
|---|---|---|---|
| A — CHECK | `station_port.port_count = 0` | **3819** (`ck_port_count`) | PASS |
| B — FOREIGN KEY | `station.state_id = 255` (nonexistent) | **1452** (`fk_station_state`) | PASS |
| C — UNIQUE | Duplicate `station_status.status_code = 'E'` | **1062** (`uq_station_status_code`) | PASS |

Final read-only verification after testing:

| Table / condition | Result |
|---|---:|
| `ev_oltp.station` | 91,750 |
| `ev_oltp.station_port` | 93,557 |
| `ev_oltp.station_connector` | 103,852 |
| `station_id IN (999000001, 999000002)` | **0 rows** |

These values match the previously recorded baseline for the shared snapshot. The named constraint errors and final counts were observed in actual Workbench Action Output and result grids; no invalid insert was committed.

**Evidence image filenames (to be attached in `Docs/screenshots/`):**
- `05_dml_validation.png` — original DML validation result grids
- `05_constraint_validation.png` — one composite of actual 3819, 1452 and 1062 Action Output screenshots
- `05_final_row_counts.png` — final read-only verification grids

## 06 — OLTP analytics

The five queries in `Scripts/sql/06_analytics.sql` were run in Workbench:
- Q1 — plug-in EV registration trends using `LAG`
- Q2 — states ranked by EVs per public charging port using `RANK`
- Q3 — cumulative public charging port counts using `SUM` over open years (surviving-station caveat)
- Q4 — public charging supply grouped by census division
- Q5 — state-level Gap Score v0, component percentiles and decision gates

The Q5 Top 10 were exported and inspected; leading states in the captured result are **FL 82.5**, **NJ 81.4**, **LA 79.0**, **NV 78.4**, **CO 75.7**. The screenshot is labeled `06_gap_score_top10.png` and **still needs to be attached to the PR**. The score output should be sent to Part C for comparison with Gold.

**Not yet confirmed:** complete 51-state OLTP-to-Databricks reconciliation or Part C review/merge.

## Reviewer / reproducibility notes

- Leave the deliberately failing SQL statements commented out by default; do not run them as part of the full `05` script.
- Use a dedicated transaction and `ROLLBACK;` for DML demonstrations on shared Cloud SQL.
- The `06` analytics are SELECT-only.
- Screenshots are evidence of the reported runtime; this Markdown does not substitute for their upload.
