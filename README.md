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


**Analytical status:** Part C successfully implemented and validated the Databricks Medallion pipeline, including 3 Bronze tables, 8 rebuilt Silver Delta tables, and a 51-state Gold Gap Score. The end-to-end Gold reconciliation returned 0 differences in both directions. See [Part C Architecture](Docs/part_c_architecture.md), [OLAP Model](Docs/part_c_olap_model.md), and [Validation Report](Docs/part_c_validation_report.md). Tableau integration remains pending.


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
| A | Data Acquisition and Quality | _TBD_ | B |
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


### Databricks Part C Reproduction

**Source snapshots:**
- Raw data: GCS, 2026-11-24
- Clean reference CSVs: GCS, 2026-11-26

**Execution order:**
1. `Scripts/databricks/PartC_01_Bronze_Ingestion.py`
2. `Scripts/databricks/06_reference_dimensions.sql`
3. `Scripts/databricks/PartC_02_Bronze_to_Silver.py`
4. `Scripts/databricks/04_gold_end_to_end_test.sql`
5. `Scripts/databricks/05_validation.sql`
6. `Scripts/databricks/07_optional_gold_reconciliation.sql` (**optional**, only when the original benchmark Gold exists)

**Validated results:**
- Bronze: 3 Delta tables.
- Silver: 8 core tables (312,252 records) plus 2 reference dimensions.
- Data quality: primary key, null, and referential integrity checks passed.
- Silver reconciliation: 0 differences in tested fields.
- Gold: 51-state Gap Score.
- Final bidirectional Gold reconciliation: 0/0 differences.
- GitHub CI: lint-and-test and oltp-load passed.

**Prerequisites and limitations:**
- Raw files and Part A reference CSVs must be staged in the Databricks Volume.
- Silver comparisons with previously loaded reference tables are optional.
- Optional historical Gold comparison requires the original reference Gold table.
- A completely fresh-workspace reproduction is not yet verified.
- Tableau integration is owned by Part D.

For details, see [Part C Handoff](Docs/part_c_handoff.md) and [Validation Report](Docs/part_c_validation_report.md).


## Teardown and cost

Target spend is $0. After each session: stop containers (`docker compose down`), suspend/stop any Databricks compute, and keep the GCS bucket in us-central1. Final teardown script: `Scripts/deploy/teardown.sh` (*TBD*, Part A).

## Presentation

Video link: see [`Video/link.md`](Video/link.md) (*TBD*, 12/9).

## AI usage disclosure

We used generative AI (Claude and ChatGPT) as assistants for parts of this project. What it helped with, and who verified it, is logged in [`AI_USAGE.md`](AI_USAGE.md). The team is responsible for the correctness of everything submitted.

## References

See [`References.md`](References.md).
