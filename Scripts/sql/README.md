# OLTP SQL (MySQL 8.4)

Implements the OLTP EER diagram (`Docs/erd.png`) and loads the clean CSVs from
`gs://cnde-ev-raw-group3/clean/<YYYY-MM-DD>/`. Tested end to end on MySQL 8 in strict
mode with GTID enforcement (Cloud SQL's settings), using CSVs produced by
`Scripts/common/build_clean.py`.

| File | What it does | Run it |
|---|---|---|
| `01_ddl.sql` | 18 tables in `ev_oltp`: PK, FK, UNIQUE, NOT NULL, CHECK | First time, or to rebuild (drops data) |
| `02_staging.sql` | `ev_stage`: text landing tables + `assert_true` procedure | Before every import (empties staging) |
| `../load/import_clean_from_gcs.sh` | `gcloud sql import csv` of 19 files into `ev_stage` | Cloud Shell, after 02 |
| `03_load.sql` | Header check, code to key mapping, typed upserts, load report | After the import |
| `04_assertions.sql` | Integrity (error) and data-quality (warn) checks | After 03; also in CI |
| `05_dml_demo.sql` | Transactional INSERT/UPDATE/UPSERT/DELETE CASCADE, ROLLBACK, opt-in constraint-error demos | After the load; demo transaction rolls back; only enable deliberate failures with team approval |
| `06_analytics.sql` | Read-only Q1–Q5: LAG, RANK, cumulative SUM, PERCENT_RANK, GROUP BY and gap score | On populated `ev_oltp`; Q5 cross-checks the Gold mart |
| `07_reconciliation.sql` | Per-state counts for the OLTP-to-Gold reconciliation (read-only) | Any time after 03; also in CI |
| `../load/load_local.sh` | 01 → 02 → `LOAD DATA LOCAL` (same settings as the Cloud SQL import) → 03 → 04 on a CSV folder | Local `mysql:8.4` and CI, never Cloud SQL |

## Load the shared Cloud SQL database

0. Optional but recommended, Cloud Shell: check the snapshot fits the schema first.
   `mkdir -p /tmp/snap && gcloud storage cp "gs://cnde-ev-raw-group3/clean/2026-12-06/*.csv" /tmp/snap/ && python3 Scripts/load/preflight_clean_csv.py /tmp/snap`
1. Workbench: run `01_ddl.sql` (first time, or to reload a newer snapshot cleanly; it drops
   the loaded data, so tell the team first), then `02_staging.sql`.
2. Cloud Shell, repo root: `bash Scripts/load/import_clean_from_gcs.sh 2026-12-06`
3. Workbench: run `03_load.sql`. Check the header grid (all `OK`), the unmapped-codes grid
   (empty), and the load report (`staged_rows` = `oltp_rows`).
4. Workbench: run `04_assertions.sql`. Error rows must all be `PASS`; warn rows are facts
   to explain in the deck.
5. Workbench: run `07_reconciliation.sql` and export the grid to
   `Docs/reconciliation_oltp_<snapshot>.csv` for the Databricks reconciliation; run `06_analytics.sql` Q5 for the
   OLTP cross-check of the gap score (COM main, RES check).

Current load: snapshot **2026-12-06** (see `Docs/oltp_load_report.md`).

`03_load.sql` checks headers and cleans staging **before** its typed-upsert transaction; it stops with a readable error if a CSV's columns moved,
a code has no lookup row, or the import was skipped. In Workbench, run `ROLLBACK;` after a
failure. Re-running 02 → import → 03 changes nothing (idempotent upserts; ids stay stable).

DML and analytics execution evidence is documented in [`Docs/validation_results.md`](../../Docs/validation_results.md). The three deliberate constraint violations in `05_dml_demo.sql` must remain commented out in the standard script; enable one INSERT at a time only with team approval.

## Design notes

- **Why staging.** `gcloud sql import csv` loads by column position, keeps the header row,
  and turns empty fields into `''`. Text staging plus an explicit header check makes a
  silent column shift impossible, and `NULLIF(x, '')` restores NULLs.
- **Codes vs. ids.** CSVs carry codes (`E`, `public`, `L2`, `RES`); `ev_oltp` uses integer
  surrogate keys, mapped in 03 by joining on each lookup's UNIQUE code. Network ids are
  re-derived from `network_code` because cleaning renumbers them on every run.
- **Dates.** `STR_TO_DATE`, not `CAST(NULLIF(x, '') AS DATE)`: MySQL evaluates the latter
  in an integer context and returns NULL for valid dates.
- **Not deleted on reload.** Upserts never remove rows that vanished from a newer
  snapshot; for a clean rebuild, run `01_ddl.sql` first.

## Local and CI (no Cloud SQL)

The same SQL runs on the committed fixtures (`Scripts/tests/fixtures/clean/`, built by
`Scripts/tests/make_fixtures.py`) in a throwaway `mysql:8.4`:

```bash
cp Docker/.env.example Docker/.env   # DB_HOST=127.0.0.1, DB_PORT=3306, DB_USER=root, any DB_PASSWORD
docker compose -f Docker/docker-compose.yml up -d --wait mysql
set -a; . Docker/.env; set +a
bash Scripts/load/load_local.sh Scripts/tests/fixtures/clean
```

CI's `oltp-load` job does the same on every PR, runs `07_reconciliation.sql`, and
`Scripts/tests/test_oltp_load.py` checks that broken fixtures (swapped columns, unknown code,
missing registrations, missing file) make the load fail.
