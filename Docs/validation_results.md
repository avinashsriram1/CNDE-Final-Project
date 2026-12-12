# SQL execution evidence: DML and analytics

Evidence for [`05_dml_demo.sql`](../Scripts/sql/05_dml_demo.sql) and [`06_analytics.sql`](../Scripts/sql/06_analytics.sql), run in MySQL Workbench on the shared Cloud SQL database (`ev_oltp`). Screenshots are in [`screenshots/`](screenshots/SCREENSHOT_INDEX.md).

## 05: DML and constraint tests

The demonstration inserts a clearly marked test station (`station_id = 999000001`) with one port row and one connector row. It then runs an UPDATE, an upsert (`INSERT … ON DUPLICATE KEY UPDATE`) and a parent DELETE that cascades to the child rows. Everything runs inside one transaction, which ends with `ROLLBACK`, so the shared data is unchanged.

Three deliberately invalid inserts were then run one at a time. Each was rejected by the schema, and the expected error is the evidence that the protection works:

| Test | Invalid operation | MySQL error | Result |
|---|---|---|---|
| CHECK | `station_port.port_count = 0` | **3819** (`ck_port_count`) | Rejected |
| FOREIGN KEY | `station.state_id = 255` (no such state) | **1452** (`fk_station_state`) | Rejected |
| UNIQUE | A second `station_status.status_code = 'E'` | **1062** (`uq_station_status_code`) | Rejected |

Final read-only check after testing:

| Table or condition | Result |
|---|---:|
| `ev_oltp.station` | 91,750 |
| `ev_oltp.station_port` | 93,557 |
| `ev_oltp.station_connector` | 103,852 |
| `station_id IN (999000001, 999000002)` | **0 rows** |

These counts equal the baseline taken before testing, so no test row was committed. The tests were run before the database was reloaded with the final snapshot, which is why the counts are lower than the final 92,141 stations. The constraint behaviour does not depend on the snapshot.

The invalid inserts stay commented out in the script, so a normal run of `05_dml_demo.sql` never fails on purpose.

## 06: analytics queries

All five read-only queries were run:

| Query | Business question | SQL technique |
|---|---|---|
| Q1 | How fast are plug-in EV registrations growing in each state? | `LAG` over years |
| Q2 | Which states have the most plug-in EVs per public port? | `RANK` |
| Q3 | How has a state's public port count built up by opening year? | Cumulative `SUM() OVER` |
| Q4 | How is public charging distributed by census division? | Two-level `GROUP BY` |
| Q5 | Where should the next stations go? | `PERCENT_RANK` for each component, weighted gap score, decision gates, `RANK` under both price scenarios |

Q5 on the final snapshot (`06_gap_score_top10.png`) gives the same commercial top five as the Databricks Gold mart: FL 82.7, NJ 81.4, TX 79.1, NV 79.0 and LA 76.2. It also gives the same robust top five under both price scenarios: FL, NJ, NV and LA.

Q3 counts ports at stations that still exist, so it understates historical build-out (closed stations are absent from today's data).
