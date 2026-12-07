# EV Charging Infrastructure Gap Analysis

Cloud Native Data Engineering (CNDE) Final Project, Group 3: Norah Alshahrani, Avinash Sriram, Marwa Alsleebi, Zhehao (Jack) Zhang.

**Business question:** where should a charging network operator build its next public stations? We combine existing charger supply (NREL/AFDC stations API), EV demand (AFDC state registrations), and operating-cost proxy (EIA electricity prices) into an explainable, state-level gap score, delivered through a Tableau dashboard.


> **Status (2026-12-05):** Part B's MySQL OLTP reference and Part C's Databricks Bronze → Silver → Gold pipeline have been implemented and validated. Tableau connectivity and final dashboard delivery remain pending.


## Architecture

```
NREL/AFDC stations API ─┐
AFDC registrations file ├─> Python ingestion (Docker) ─> GCS raw zone  raw/YYYY-MM-DD/<source>/
EIA API v2 prices ──────┘                                   │
                                     ┌──────────────────────┴───────────────────┐
                                     ▼                                          ▼
                     Cloud SQL MySQL 8.4 OLTP (3NF, InnoDB)             Databricks Medallion (Delta)
                                                               Bronze → Silver → Gold
                                                                                │
                                                                                ▼
                                                                    Tableau dashboard
CI: GitHub Actions (ruff, pytest, local mysql:8.4 service container, docker build; verify workflow status)
```

**Operational implementation:** The original PostgreSQL plan was superseded by team decision [D-004](Docs/decisions.md): a populated shared Cloud SQL MySQL 8.4 instance with a local `mysql:8.4` reproduction target. Clean GCS snapshots land in `ev_stage` and are typed/upserted into `ev_oltp` per [D-005](Docs/decisions.md); see the [SQL guide](Scripts/sql/README.md), [OLTP architecture trade-offs](Docs/architecture_tradeoffs.md), and [SQL validation evidence](Docs/validation_results.md). Part B's 05 DML and 06 analytics scripts are in `Scripts/sql/`. Do not run destructive `01_ddl.sql` against the populated shared instance.


**Analytical status:** Part C's Databricks Medallion pipeline produces a 51-state Gold Gap Score with commercial electricity as the primary cost input and residential electricity as a sensitivity check. Original and rebuilt Gold returned zero differences in both directions for the current mixed-version inputs. On December 7, 2026, Databricks section H found that both Silver electricity price tables matched the December 6 clean CSV across all 31,516 rows. Full December 6 MySQL reconciliation remains pending. See the [Part C Architecture](Docs/part_c_architecture.md), [OLAP Model](Docs/part_c_olap_model.md), and [Validation Report](Docs/part_c_validation_report.md).


## Repository layout

| Path | Contents | Owner |
|---|---|---|
| `Docs/` | Scope approval, data contract, decisions log, profiling, cleaning rules, gap score, tradeoffs, recommendations, ERD, deck | All |
| `Scripts/ingestion/` | Source modules, shared HTTP client, GCS upload, Databricks push | Part A |
| `Scripts/common/` | Shared cleaning module (used by MySQL loader and intended Silver processing) | Part A |
| `Scripts/profiling/` | Profiling script, EDA notebook | Part A |
| `Scripts/sql/`, `Scripts/load/` | MySQL 8.4 DDL/DML/analytics/assertions, staged GCS loader | Part B |
| `Scripts/databricks/` | Bronze/Silver/Gold notebooks (source format), Gold assertions | Part C |
| `Scripts/deploy/` | gcloud bucket create/teardown, GitHub repo setup | Parts A, D |
| `Scripts/tests/` | pytest suites and small sample fixtures | All (wired by D) |
| `Docker/` | Dockerfile, docker-compose.yml, `.env.example` | Part D |
| `.github/workflows/` | CI | Part D |
| `BI/` | Wireframes, packaged `.twbx`, screenshots | Part D |
| `Video/` | Link to the recorded briefing | Part B |

## Team and ownership

Parts were assigned by random draw at kickoff (11/18). Each member commits their Part under their own GitHub account and presents it in the video.

| Part | Layer | Owner | Reviews PRs of |
|---|---|---|---|
| A | Data Acquisition and Quality | Norah Alshahrani | B |
| B | Operational Store and Business Framing | _TBD_ | C |
| C | Lakehouse and Gap Analytics | Zhehao (Jack) Zhang | D |
| D | DevOps and Visual Delivery | _TBD_ | A |

Platform owners: GCP = Part A, Databricks = Part C, GitHub admin = Avinash (settings managed by Part D). Never share passwords; owners add teammates as users.

## Developer setup

```bash
git clone https://github.com/avinashsriram1/CNDE-Final-Project.git
cd CNDE-Final-Project
python3.12 -m venv .venv && source .venv/bin/activate   # Windows: .venv\Scripts\activate
pip install -r requirements-dev.txt
cp Docker/.env.example Docker/.env                      # fill in your own keys; never commit
ruff check . && ruff format --check . && pytest
```

## Contribution workflow

1. Branch per task: `<part>/<task-id>-<slug>`, e.g. `a/k3-data-contract`.
2. Small commits under your own account. Add tests for your own code.
3. Open a PR (template auto-fills). Request your rotating reviewer.
4. Merge only with 1 approval and green CI. A task is **done** when merged to `main`, not when it works on a laptop.

## Reproduction (end to end)

*TBD (W2-11, Part D).* Will cover: prerequisites and free accounts, `docker compose` one-command run (ingest → GCS → MySQL load → tests), Databricks notebook order, Tableau connection, and expected row counts. Verified by two fresh-clone tests (12/5, 12/8).

### Part A: Data Acquisition and Quality

**Owner:** Norah Alshahrani. **Category 2:** acquisition, profiling, hygiene, governance, EDA.

**Sources (3)**

| Source | How | Schedule |
|---|---|---|
| NREL/NLR Alternative Fuel Stations API (electric stations, all statuses) | REST API, `Scripts/ingestion/stations.py` | Every Monday |
| EIA API v2, electricity retail sales (price by state and month) | REST API with paging, `Scripts/ingestion/prices.py` | 3rd of each month |
| AFDC vehicle registration counts by state, 2016–2025 | Web scrape of yearly HTML tables, `Scripts/ingestion/registrations.py` | 3rd of each month |

**1. Automated ingestion (GitHub Actions)**

- Workflow: `.github/workflows/ingest.yml`. It runs on the schedule above, or by hand: **Actions → ingest → Run workflow**.
- Login to Google Cloud is keyless (Workload Identity Federation). API keys are stored only in GitHub Secrets: `NREL_API_KEY`, `EIA_API_KEY`, `GCS_BUCKET`, `WIF_PROVIDER`, `WIF_SERVICE_ACCOUNT`.
- Error handling: retries with backoff on HTTP 429/5xx, minimum row checks per source, EIA row-count check against the API total; a failed source marks the run as failed.
- Output (raw zone, never edited): `gs://cnde-ev-raw-group3/raw/YYYY-MM-DD/<source>/` plus a run manifest `raw/YYYY-MM-DD/_manifest/<run_id>.json` (row counts, start/finish times, status, SHA-256 of each file).

Run locally instead (from the repo root):

```bash
cp Docker/.env.example Docker/.env    # fill NREL_API_KEY, EIA_API_KEY, GCS_BUCKET
gcloud auth application-default login
python -m Scripts.ingestion.run --sources afdc_stations eia_prices afdc_registrations
```

**2. Cleaning (raw → clean tables)**

Automated: `.github/workflows/clean.yml` runs after every successful ingest run (or by hand: **Actions → clean → Run workflow**). It rebuilds the tables and saves them to `clean/YYYY-MM-DD/` and `clean/latest/`. To run it yourself instead:

```bash
mkdir raw && gcloud storage cp -r "gs://cnde-ev-raw-group3/raw/*" raw/
python -m Scripts.common.build_clean --raw-root raw --out-dir clean_out
gcloud storage cp clean_out/*.csv gs://cnde-ev-raw-group3/clean/latest/
```

- Uses the newest raw file of each source, so a stations-only Monday run still works.
- Output: 18 CSV tables that match the OLTP EER, plus `exclusion_log.csv`.
- **For the final project, everyone uses `gs://cnde-ev-raw-group3/clean/2026-12-06/`.** This folder never changes. `clean/latest/` is updated automatically every week, so its numbers can change.
- Main rules (`Scripts/common/cleaning.py`): keep 50 states + DC; remove duplicate stations; empty port count = 0 ports; pad ZIP codes to 5 digits; type dates and numbers; check that state registrations add up to the U.S. total, then drop the total row; drop EIA regional codes; no imputation (empty prices are flagged and excluded). Every removed row is counted in `exclusion_log.csv`. Key and foreign-key checks run before saving.
- Lineage: every main table has `loaded_run_id`, which points to the `ingestion_run` table built from the run manifests.

**3. Profiling and EDA**

```bash
python -m Scripts.profiling.profile_raw --raw-root raw --out Docs/profiling_report.md
```

- Profiling report: [`Docs/profiling_report.md`](Docs/profiling_report.md) (row counts, schema, empty values, sparse columns, duplicate keys).
- EDA notebook: `Scripts/profiling/PartA_EDA.ipynb` (reads `clean/latest/`); findings in [`Docs/eda_findings.md`](Docs/eda_findings.md).

**4. Governance**

- Phone numbers (`station_phone`) are removed before any file is saved.
- No key files: GitHub signs in to Google Cloud with Workload Identity Federation; keys live only in GitHub Secrets and the local `Docker/.env` (never committed).
- Raw data is never changed; each run writes a new dated folder.
- `afdc.energy.gov/robots.txt` was checked before scraping; the scraper waits 1 second between pages.
- Bucket access is given per person with IAM roles; the bucket is in `us-central1`.

**5. Known limitations**

- Electricity prices are state averages from EIA, not the exact rate at each station. Both residential (`RES`, what drivers pay at home) and commercial (`COM`, the operator's cost) are included for all 51 states.
- The stations API lists only stations that exist today, so charger counts for earlier years are slightly low (closed stations are missing).
- Registrations changed their counting method in 2021 (biodiesel, CNG) and are rounded to the nearest 100. EV and plug-in hybrid counts are consistent across years.



### Databricks Part C Reproduction

**Source snapshots:**
- Stations and registrations: raw `2026-11-24` and existing clean references from `2026-11-26`.
- Electricity: raw and clean `2026-12-06`. The clean price rows carry `loaded_run_id = 202612070307492`.

**Execution order:**
1. `Scripts/databricks/PartC_01_Bronze_Ingestion.py`
2. `Scripts/databricks/06_reference_dimensions.sql`
3. `Scripts/databricks/PartC_02_Bronze_to_Silver.py`
4. `Scripts/databricks/04_gold_end_to_end_test.sql` and `03_gold_gap_score.sql` when the original sources are available
5. `Scripts/databricks/05_validation.sql`
6. `Scripts/databricks/07_optional_gold_reconciliation.sql` when both COM/RES Gold tables are available

**Observed with these inputs:**
- Bronze electricity: 38,316 rows. Silver electricity: 31,516 rows across 51 jurisdictions per sector.
- Gold: 51 unique states, no missing COM or RES scores, and four states in both Top 5 lists.
- Bidirectional Gold reconciliation: zero differences in each direction.
- Section H: zero Silver-only and CSV-only rows for both Silver price tables.

Raw and reference files require manual Volume staging. Stations and registrations use the prior snapshot. Full December 6 MySQL reconciliation remains pending, and a fresh-workspace run and Tableau integration remain unverified.

For details, see [Part C Handoff](Docs/part_c_handoff.md) and [Validation Report](Docs/part_c_validation_report.md).


## Teardown and cost

Target spend is $0. After each session: stop containers (`docker compose down`), suspend/stop any Databricks compute, and keep the GCS bucket in us-central1. GCS teardown (only after grading): gcloud storage rm -r gs://cnde-ev-raw-group3 (deletes all data).

## Presentation

Video link: see [`Video/link.md`](Video/link.md) (*TBD*, 12/9).

## AI usage disclosure

We used generative AI (Claude and ChatGPT) as assistants for parts of this project. What it helped with, and who verified it, is logged in [`AI_USAGE.md`](AI_USAGE.md). The team is responsible for the correctness of everything submitted.

## References

See [`References.md`](References.md).
