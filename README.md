# Where should the next EV chargers go?

**A state-level charging-gap analysis for EV charging network operators**

Cloud-Native Data Engineering (ADSP 31011), final project, Group 3: Norah Alshahrani, Avinash Sriram, Marwa Alsleebi, Zhehao (Jack) Zhang.



**Briefing video:** [Watch the final presentation](https://drive.google.com/file/d/1sx6wICua8FAMtuUpf_BqDYgQPAvEV3Yu/view?usp=drive_link)


[Summary](#1-executive-summary) · [Problem](#2-business-problem-and-stakeholders) · [Architecture](#3-architecture) · [Data quality](#4-data-acquisition-profiling-hygiene-and-governance) · [Modeling](#5-architectural-modeling-oltp-and-lakehouse) · [Gap score](#6-gap-score-method) · [Results](#7-results-and-recommendations) · [Dashboard](#8-interactive-dashboard) · [DevOps](#9-devops-testing-and-deployment) · [Reproduce](#10-how-to-reproduce) · [Limitations](#11-limitations-and-next-steps) · [Repository](#12-repository-guide)

---

## 1. Executive summary

A charging network operator has to decide where its next stations should go. Public data on chargers, EV registrations and electricity prices exists, but it is spread across three agencies, published at different grains and in inconsistent formats. We built a cloud-native pipeline that collects the three sources automatically, validates and stores them in a normalized operational database (MySQL 8.4 on Cloud SQL), transforms them in a Databricks lakehouse (Bronze, Silver and Gold layers on Delta Lake), and scores every state on a transparent 0–100 charging-gap scale shown in a live Tableau dashboard.

**Findings.** Six states score **BUILD NOW**: Florida (82.7), New Jersey (81.4), Texas (79.1), Nevada (79.0), Louisiana (76.2) and Colorado (76.1). Twenty-one score **PILOT** and twenty-four **DEPRIORITIZE**. The ranking uses commercial electricity prices, the closest public proxy for what an operator pays. Re-scored with residential prices, five of the six stay BUILD NOW, and Florida, New Jersey, Nevada and Louisiana stay in the top five. Texas is the only state whose decision depends on the price assumption.

**Recommendation.** Direct the next capital to Florida, New Jersey, Nevada, Louisiana and Colorado. Make Texas conditional on securing commercial power rates. Revisit the 24 low-pressure states as adoption grows.

**Engineering outcome.** 329,326 records loaded with every integrity check passing. The operational store and the lakehouse agree on all 14 reconciled fields for all 51 states, with zero differences in either direction. 35 automated tests and two CI jobs run on every change.

## 2. Business problem and stakeholders

**Stakeholder.** Executives at a public EV charging network operator who approve station capital.

**Decision.** Which states should receive the next round of station investment, and which should wait.

**Why it is hard.** EV registrations grew 20.3× between 2016 and 2025 while public ports grew 17.7×, so the gap is widening, and unevenly: New Jersey has about 37 battery EVs per public port, Wyoming about 6 ([EDA findings 4–5](Docs/eda_findings.md)). Raw counts mislead, because California alone holds 26% of public ports. An operator needs a comparable, explainable ranking.

**Business questions.** Each question becomes one component of the score.

| # | Question | Score component | Weight |
|---|---|---|---:|
| 1 | Where is EV demand highest per public port? | **Pressure:** plug-in EVs per public Level 2 + DC fast port | 40% |
| 2 | Where is fast charging scarcest? | **Fast-charging gap:** plug-in EVs per DC fast port | 25% |
| 3 | Where is adoption growing fastest? | **Growth:** plug-in EV compound annual growth, 2022–2025 | 25% |
| 4 | Where is power cheapest to supply? | **Cost:** 12-month average commercial price (lower is better) | 10% |

**Decision gates.** A score of 75 or more means BUILD NOW (commit capital). 50 to under 75 means PILOT (test with a small deployment). Under 50 means DEPRIORITIZE (wait for demand).

## 3. Architecture

```
 SOURCES                     LAND                CLEAN                   STORE AND MODEL                         DECIDE
 NLR/AFDC stations API ─┐                                          ┌─> Cloud SQL MySQL 8.4 (OLTP, 3NF) ───┐
 AFDC registrations web ├─> GCS raw zone ──> cleaning workflow ──> │     system of record                  │ reconciled
 EIA electricity API ───┘   raw/YYYY-MM-DD/   clean/YYYY-MM-DD/    └─> Databricks lakehouse (Delta Lake) ──┴─> Tableau
   scheduled GitHub          untouched files,  18 tables +               Bronze → Silver → Gold mart           dashboard
   Actions                   run manifest      exclusion log                                                   (live)

 CI on every change: ruff lint and format, pytest, full MySQL load of test fixtures in a mysql:8.4 container
```

Every downstream layer reads a **dated, immutable snapshot**, so every result can be reproduced. The final analysis uses `gs://cnde-ev-raw-group3/clean/2026-12-06/`, built from stations downloaded on 2026-11-30, registrations on 2026-12-04 and EIA prices on 2026-12-06.

| Layer | Technology | Why this choice |
|---|---|---|
| Ingestion | Python (`requests`, `pandas`, `lxml`) in scheduled GitHub Actions, keyless sign-in to Google Cloud | Free runners, versioned code, no stored cloud keys |
| Object storage | Google Cloud Storage, `us-central1` | Durable raw zone within the always-free tier |
| Operational store (OLTP) | MySQL 8.4 InnoDB on Cloud SQL, plus a local `mysql:8.4` container | Enforced keys and constraints in one shared system of record |
| Analytical store | Databricks Free Edition, Delta Lake, Medallion layers | Spark SQL transformations, ACID tables, version history |
| Dashboard | Tableau Cloud with a live connection to the Gold mart | Native Databricks connector and interactive parameters |
| DevOps | GitHub Actions, pytest, ruff, Docker Compose | Tests on every change, same database engine locally and in CI |

## 4. Data acquisition, profiling, hygiene and governance

### 4.1 Sources and automated ingestion

| Source | Content | Method | Schedule |
|---|---|---|---|
| National Laboratory of the Rockies (formerly NREL), Alternative Fuel Stations API | Every electric charging station: location, status, access, network, ports by level | REST API, [`stations.py`](Scripts/ingestion/stations.py) | Weekly |
| AFDC vehicle registrations by state | Registered vehicles by state, year (2016–2025) and fuel type | Scrape of yearly HTML tables, [`registrations.py`](Scripts/ingestion/registrations.py) | Monthly |
| EIA API v2, electricity retail sales | Average price by state, month and sector (residential and commercial) | REST API with paging, [`prices.py`](Scripts/ingestion/prices.py) | Monthly |

The [`ingest`](.github/workflows/ingest.yml) workflow runs on schedule or on demand. Every request has a timeout, and HTTP 429 and 5xx responses are retried with exponential backoff ([`http_client.py`](Scripts/ingestion/http_client.py)). Each source must return a minimum number of rows, the EIA download is checked against the row total the API reports, and a failure in any source fails the run. Each run writes untouched files to `raw/YYYY-MM-DD/<source>/`, plus a manifest with row counts, timings, status and the SHA-256 hash of every file. The scraper honours `robots.txt` and waits one second between pages.

### 4.2 Profiling

[`profile_raw.py`](Scripts/profiling/profile_raw.py) profiles every raw file before any cleaning. The full report, with type, percent empty, distinct values and an example for every column, is [`Docs/profiling_report.md`](Docs/profiling_report.md).

| Source | Raw rows | Duplicate keys | Problems found | Cleaning decision |
|---|---:|---:|---|---|
| Stations | 92,166 | 0 | 37 of 77 columns at least 99% empty (other fuels, French copies); port counts often empty; 25 Puerto Rico stations; ZIP codes missing leading zeros | Drop sparse columns; empty port count = 0 ports; keep 50 states + DC; pad ZIP to 5 digits |
| Prices | 38,316 | 0 | US total and 10 regional codes mixed in with states; 2 empty residential prices; prices stored as text | Keep 51 jurisdictions; flag and exclude empty prices (no imputation); cast to numbers |
| Registrations | 520 | 0 | "United States" total row; wide format with one column per fuel; counting-method change in 2021 for some fuels | Check the states sum to the total, then drop it; reshape to long; use only EV and PHEV across years |

**Sparsity and missingness.** An empty port count means the station has no ports of that type, so it becomes zero. Only 6 stations have no port counts at all; they are kept as stations without port rows. `expected_date` (98% empty) applies only to planned or temporarily unavailable stations. Owner type and facility type are optional in the source and stay NULL rather than being guessed. No station lacks coordinates.

### 4.3 Cleaning and validation rules

[`cleaning.py`](Scripts/common/cleaning.py) builds 18 clean tables that match the OLTP design. The [`clean`](.github/workflows/clean.yml) workflow runs it automatically after every successful ingestion. The rules:

- Deduplicate stations on `station_id`, keeping the latest confirmation.
- Restrict every table to the 50 states and DC.
- Cast dates and numbers, and pad ZIP codes.
- Validate the registration total before dropping it.
- Drop EIA regional codes.
- Never impute.

Key uniqueness and foreign-key validity are checked before any file is saved, and every removed row is counted in `exclusion_log.csv`:

| Table | Rule | Rows |
|---|---|---:|
| electricity_price | US total and EIA regional codes removed | 6,798 |
| electricity_price | Empty price, flagged and excluded | 2 |
| station | State outside the 50 states + DC | 25 |
| station_port | Station has no port counts (station kept) | 6 |
| station_relation | Related station not in the station table | 112 |
| vehicle_registration | "United States" total row | 10 |

The result: 92,141 stations, 93,953 station-port rows, 104,279 connector rows, 6,120 registration rows and 31,516 price rows (15,759 commercial and 15,757 residential).

### 4.4 Exploratory data analysis

The analysis is in [`PartA_EDA.ipynb`](Scripts/profiling/PartA_EDA.ipynb), and the full table of findings is in [`Docs/eda_findings.md`](Docs/eda_findings.md).

- **The gap is widening.** EVs grew 20.3× from 2016 to 2025; public ports grew 17.7×.
- **The gap is uneven.** The most battery EVs per public port are in New Jersey (36.8), Hawaii (36.3) and Texas (33.9); the fewest in Wyoming (6.0), North Dakota (6.7) and Maine (8.4). This motivated a ratio-based score.
- **Fast charging is a minority.** DC fast chargers are 30% of public ports, which is why fast charging has its own component.
- **Outlier and anomaly.** California holds 32% of EVs and 26% of ports, so the score uses ratios and percentiles. A 2021 registration-method change affects biodiesel and CNG, so only the EV and PHEV series are used.
- **Correlation.** Electricity price correlates positively with EV adoption (Spearman r = 0.50), because coastal, higher-income states have both. Price is therefore used only as a cost factor, not as a demand signal.
- **Commercial versus residential.** Commercial power costs a median 78% of the residential price, and switching changes the cost ranking (Texas moves 25 places). This is why the score uses commercial price, with residential as a check.

### 4.5 Governance and security

- **No personal data.** Station phone numbers are removed before any file is saved. All sources are public or aggregated.
- **No secrets in code.** GitHub Actions signs in to Google Cloud with Workload Identity Federation, so no key files exist. API keys live only in GitHub Secrets and a local, git-ignored `Docker/.env`. A test fails if a secret value appears in the committed template.
- **Immutable raw data.** Raw files are never edited; every run writes a new dated folder with a manifest and file hashes.
- **Lineage.** Every station, registration and price row carries a `loaded_run_id` that links to the `ingestion_run` table.
- **Least privilege.** Bucket and database access are granted per person through IAM roles. Cloud SQL accepts SSL connections only, from individually authorized `/32` addresses, with one database user per person.

## 5. Architectural modeling: OLTP and lakehouse

### 5.1 Operational store: MySQL 8.4 in third normal form

![OLTP entity-relationship diagram](Docs/erd.png)

The schema in [`01_ddl.sql`](Scripts/sql/01_ddl.sql) has **18 InnoDB tables in third normal form**, with **20 foreign keys** and **12 CHECK constraints** enforced by the database.

- **Core entities:** `station`, `vehicle_registration` (state × year × fuel), `electricity_price` (state × month × sector) and `state`.
- **Weak and associative entities:**
  - `station_port` (station × charging level)
  - `station_connector` (station × connector type)
  - `station_relation` (a recursive station-to-station link)
- **Lookups:** status, access type, owner type, network, federal agency, charging level, connector type, fuel type, energy sector and census division. Each has an integer surrogate key and a UNIQUE business code such as `E`, `public`, `L2` or `COM`.
- **Lineage:** `ingestion_run`, which every fact row references.

Station status (operational, planned, temporarily unavailable) is a disjoint subclass held in one table with a discriminator, so site columns are not repeated.

**Load design.**

1. Clean CSVs are imported into text staging tables (`ev_stage`).
2. [`03_load.sql`](Scripts/sql/03_load.sql) checks every header, then maps business codes to keys and upserts all tables inside one transaction. If any code has no lookup row, the load stops and lists it, so nothing is dropped silently.
3. [`04_assertions.sql`](Scripts/sql/04_assertions.sql) runs 15 integrity and data-quality checks.

The final load holds **329,326 rows**. Staged rows equal loaded rows for every table, and every integrity check passes ([load report](Docs/oltp_load_report.md)).

**SQL demonstrations.**

- **DDL:** [`01_ddl.sql`](Scripts/sql/01_ddl.sql).
- **DML:** [`05_dml_demo.sql`](Scripts/sql/05_dml_demo.sql) runs INSERT, UPDATE, upsert and cascading DELETE inside a transaction that is rolled back. Three deliberate violations were rejected by the schema: CHECK (error 3819), foreign key (1452) and UNIQUE (1062) ([evidence](Docs/validation_results.md)).
- **Aggregations and window functions:** [`06_analytics.sql`](Scripts/sql/06_analytics.sql) answers five business questions:
  - `LAG` for year-over-year EV growth
  - `RANK` for EVs per port
  - cumulative `SUM() OVER` for port build-out
  - `GROUP BY` for supply by census division
  - `PERCENT_RANK` for the full gap score, recomputed independently in SQL

### 5.2 Analytical store: Databricks Medallion lakehouse

| Layer | Content | Rows |
|---|---|---:|
| **Bronze** | Raw records exactly as landed, plus source file, batch date and ingestion time. Append-only. | 92,166 stations · 520 registration rows · 38,316 prices |
| **Silver** | Typed, deduplicated tables, one grain each: station, station_port, station_connector, station_relation, vehicle_registration, electricity_price, ev_network, federal_agency, plus state and fuel-type reference tables | 329,225 in the eight core tables |
| **Gold** | `state_gap_score`: one row per state with the inputs, component percentiles, commercial and residential scores, ranks, gates and the robust-top-5 flag | 51 |

Gold aggregates each domain to state level **before** joining, so the station, registration and price grains never multiply. Silver is built twice, independently: once from the dated clean CSVs, and once directly from the raw Bronze records with the same rules re-implemented in Spark. The two resulting Gold marts are then compared row by row.

Each refresh replaces a Delta table in a single atomic write. Delta version history keeps every earlier snapshot (`DESCRIBE HISTORY`, `RESTORE`), which is how changes over time are tracked. More detail is in [`Docs/lakehouse_design.md`](Docs/lakehouse_design.md).

### 5.3 OLTP versus OLAP

| | OLTP: MySQL 8.4 on Cloud SQL | OLAP: Databricks lakehouse |
|---|---|---|
| Job | Record every fact once, correctly | Answer the business question quickly |
| Shape | 18 normalized tables (3NF) | Layered tables ending in one state-level mart |
| Integrity | Enforced primary, foreign, UNIQUE and CHECK constraints; transactions | Assertions and reconciliation in notebooks; keys are informational |
| Workload | Keyed upserts, constraint checks, point lookups | Large scans, joins, aggregations, window functions |
| Our use | System of record and independent cross-check | Gap score behind the dashboard |

Each store does what it is good at: the database guarantees consistent data, and the lakehouse makes the 51-state ranking cheap to recompute and explore. They were built independently and then reconciled. Both Gold marts match the MySQL export ([`reconciliation_oltp_2026-12-06.csv`](Docs/reconciliation_oltp_2026-12-06.csv)) on all 14 fields for all 51 states, with zero differences in either direction ([validation report](Docs/lakehouse_validation.md)). The full trade-off discussion is in [`Docs/architecture_tradeoffs.md`](Docs/architecture_tradeoffs.md).

## 6. Gap score method

For each of the 51 jurisdictions:

- **Supply:** ports at operational, public stations, counting Level 2 and DC fast. Level 1 is excluded as too slow for public charging.
- **Demand:** battery-electric plus plug-in hybrid vehicles registered in 2025.
- **Growth:** compound annual growth of that demand from 2022 to 2025.
- **Cost:** average commercial electricity price over the latest 12 months (October 2025 to September 2026).

Each of the four components becomes a percentile rank across the 51 states, so no unit of measure dominates. Then:

```
gap_score = 100 × (0.40 × pressure_pct + 0.25 × fast_gap_pct + 0.25 × growth_pct + 0.10 × (1 − cost_pct))
```

A **sensitivity score** repeats the calculation with residential prices, and a state is **robust top 5** if it ranks in the top five under both. The formula is implemented twice, independently: in the Databricks Gold SQL ([`03_gold_gap_score.sql`](Scripts/databricks/03_gold_gap_score.sql)) and in MySQL ([`06_analytics.sql`](Scripts/sql/06_analytics.sql)). Both give identical results.

## 7. Results and recommendations

| State | Commercial score | Rank | Residential score | Rank | Top 5 under both |
|---|---:|---:|---:|---:|:---:|
| Florida | 82.7 | 1 | 82.5 | 1 | Yes |
| New Jersey | 81.4 | 2 | 81.4 | 2 | Yes |
| Texas | 79.1 | 3 | 74.1 | 6 | No |
| Nevada | 79.0 | 4 | 78.4 | 4 | Yes |
| Louisiana | 76.2 | 5 | 79.0 | 3 | Yes |
| Colorado | 76.1 | 6 | 75.7 | 5 | No |

**Decision gates (commercial price):** 6 BUILD NOW, 21 PILOT, 24 DEPRIORITIZE. Under residential prices the split is 5, 22 and 24; only Texas changes gate.

| Gate | States | What drives it |
|---|---|---|
| **BUILD NOW** | FL, NJ, TX, NV, LA, CO | NJ has the second-highest EVs per port (37.1; only Hawaii is higher) and a severe fast-charging gap. FL and NV combine high pressure with strong growth. LA has the fastest growth (48% a year). CO has the third-scarcest fast charging (128 EVs per DC fast port, after DC and Hawaii). TX has the second-cheapest commercial power. |
| **PILOT** | 21 states, led by DE (69.4), AZ (68.8), WA (67.7), MI (66.5) and VA (66.5) | Strong demand, but supply is keeping pace or growth is slower |
| **DEPRIORITIZE** | 24 states; lowest are ME (12.0), VT (17.3) and WY (17.3) | Current chargers cover today's demand |

**Recommendations for the operator.**

1. **Commit capital in Florida, New Jersey, Nevada, Louisiana and Colorado.** All five are BUILD NOW under both price assumptions. Start site-level diligence: traffic corridors, grid capacity and host sites.
2. **Make Texas conditional.** It ranks third only because Texas commercial power is the second cheapest in the country (8.6¢/kWh, against 16.0¢ residential). Proceed if negotiated rates confirm that advantage.
3. **Use PILOT states to test cheaply**, for example Delaware, Arizona and Washington, with small deployments that measure utilization before scaling.
4. **Hold the 24 DEPRIORITIZE states and re-score them as the data refreshes.** The weekly station feed and monthly price feed keep the ranking current.

## 8. Interactive dashboard

The Tableau dashboard connects **live** to the Databricks Gold mart (`workspace.cnde_gold.state_gap_score_rebuilt`) through Tableau Cloud's Databricks connector ([connection screenshot](BI/screenshots/tableau_cloud_live_connection.png)). It shows:

- the number of states per gate, and national totals (7.45 M plug-in EVs, 267 K public ports, 81 K DC fast ports);
- a map of all 51 states coloured by gate;
- the top 10 states by score, against the PILOT and BUILD NOW thresholds;
- a pressure-versus-growth scatter plot;
- a table comparing commercial and residential ranks.

A **Price Scenario** parameter switches every view between commercial and residential prices.

![Dashboard, commercial price scenario](BI/screenshots/EV%20Charging%20Gap%20Dashboard%20-%20COM.png)

- Packaged workbook: [`BI/EV Charging Gap Dashboard.twbx`](<BI/EV Charging Gap Dashboard.twbx>)
- Residential view: [screenshot](BI/screenshots/EV%20Charging%20Gap%20Dashboard%20-%20RES.png)
- Wireframe: [`BI/wireframes/`](BI/wireframes/)

Opening the live connection requires access to a Databricks workspace that contains the Gold table (section 10.2).

## 9. DevOps, testing and deployment

**Continuous integration.** [`ci.yml`](.github/workflows/ci.yml) runs on every pull request and every push to `main`. Branch protection requires a reviewed pull request and a passing `lint-and-test` check.

| Job | What it proves |
|---|---|
| `lint-and-test` | `ruff` lint and format checks, plus 31 unit tests. The tests cover ingestion (mocked HTTP, retries, paging), the cleaning rules, and repository hygiene: required structure, no secrets, no raw data, no file over 5 MB. |
| `oltp-load` | Starts a throwaway `mysql:8.4` container and runs the full schema, load and assertion scripts on fixtures cut from the real snapshot. It then runs the reconciliation query and checks that 4 deliberately broken fixtures make the load fail. |

**Automated pipelines.** The [`ingest`](.github/workflows/ingest.yml) workflow collects the sources on a schedule, and [`clean`](.github/workflows/clean.yml) rebuilds the clean tables after every successful ingestion.

**Containers.** [`docker-compose.yml`](Docker/docker-compose.yml) runs the same MySQL 8.4 engine as Cloud SQL, so anyone can rebuild and test the operational store locally without cloud access. CI uses the same image.

**Cloud deployment scripts.** [`Scripts/deploy/`](Scripts/deploy/) holds Bash and `gcloud` scripts that create the Cloud SQL instance, authorize individual IP addresses, add database users, grant team access and delete the instance ([runbook](Scripts/deploy/CLOUDSQL.md)). [`import_clean_from_gcs.sh`](Scripts/load/import_clean_from_gcs.sh) loads a dated snapshot into Cloud SQL.

**Cost.** Everything runs on free tiers except the Cloud SQL instance. It costs about $9 a month, paid from GCP trial credit, and is deleted after the project.

## 10. How to reproduce

### 10.1 Local, with no cloud account (about 10 minutes)

Requires Python 3.12, Git, Docker and a MySQL command-line client (`brew install mysql-client` or `apt-get install mysql-client`).

```bash
git clone https://github.com/avinashsriram1/CNDE-Final-Project.git
cd CNDE-Final-Project
python3.12 -m venv .venv && source .venv/bin/activate        # Windows: .venv\Scripts\activate
pip install -r requirements-dev.txt
ruff check . && ruff format --check . && pytest               # 31 pass, 4 skip (they need MySQL)

cp Docker/.env.example Docker/.env                            # set DB_HOST=127.0.0.1, DB_PORT=3306,
                                                              # DB_USER=root, DB_PASSWORD=<any value>
docker compose -f Docker/docker-compose.yml up -d --wait mysql
set -a; . Docker/.env; set +a
bash Scripts/load/load_local.sh Scripts/tests/fixtures/clean  # schema, load and all assertions
pytest                                                        # now 35 pass
MYSQL_PWD="$DB_PASSWORD" mysql --protocol=TCP -h "$DB_HOST" -u "$DB_USER" --table < Scripts/sql/06_analytics.sql
docker compose -f Docker/docker-compose.yml down
```

The fixtures are a small cut of the real snapshot: every state, price and registration row, but only a sample of stations. Scores computed locally therefore differ from the published ones.

### 10.2 Full pipeline on your own accounts

1. **Keys and storage.** Get free API keys from api.data.gov (stations) and eia.gov (EIA), create a GCS bucket in `us-central1`, and fill in `Docker/.env`.
2. **Ingest, clean and profile.**
   ```bash
   gcloud auth application-default login
   python -m Scripts.ingestion.run --sources afdc_stations eia_prices afdc_registrations
   mkdir raw && gcloud storage cp -r "gs://<bucket>/raw/*" raw/
   python -m Scripts.common.build_clean --raw-root raw --out-dir clean_out
   python -m Scripts.profiling.profile_raw --raw-root raw --out Docs/profiling_report.md
   ```
   To run these steps on GitHub Actions instead, add the repository secrets listed in [`ingest.yml`](.github/workflows/ingest.yml).
3. **Operational store.** Either load into the local container with `bash Scripts/load/load_local.sh clean_out`, or create a Cloud SQL instance with [`create_cloudsql.sh`](Scripts/deploy/create_cloudsql.sh) and follow [`Scripts/sql/README.md`](Scripts/sql/README.md). Then run `04_assertions.sql`, `06_analytics.sql` and `07_reconciliation.sql`.
4. **Lakehouse.** In Databricks Free Edition, add this repository as a Git folder, upload the raw and clean files to a Unity Catalog volume, and run the notebooks in the order given in [`Docs/lakehouse_runbook.md`](Docs/lakehouse_runbook.md). The final step compares Gold with the MySQL export.
5. **Dashboard.** Open the `.twbx` in Tableau and point its Databricks connection at your workspace's SQL warehouse and `workspace.cnde_gold.state_gap_score_rebuilt`.
6. **Teardown.** Run `docker compose down` and stop Databricks compute. If you created a Cloud SQL instance, run `bash Scripts/deploy/teardown_cloudsql.sh`. Delete the bucket when you are done.

## 11. Limitations and next steps

**Limitations**

- Electricity prices are state averages and exclude demand charges, which matter for DC fast charging. Cost therefore carries only 10% of the weight.
- State grain hides local hot spots such as corridors and metro areas.
- Registration counts are rounded to the nearest 100, which limits precision for the smallest states.
- The stations API lists only stations that exist today, so historical build-out is slightly undercounted.
- The score is a snapshot ranking, not a forecast. Its weights are a transparent starting point for executives to debate.
- The lakehouse notebooks were validated in the team's workspace; a run in a brand-new workspace was not repeated end to end.

**Next steps**

- Score at county or ZIP level with sub-state demand data.
- Use site-level tariffs, including demand charges.
- Stream new stations into the pipeline as they appear.
- Add weight controls to the dashboard so executives can test their own priorities.

## 12. Repository guide

| Path | Contents |
|---|---|
| [`Docs/`](Docs/) | Profiling report, EDA findings, ERD, OLTP load report, DML and analytics evidence, lakehouse design, validation and runbook, architecture trade-offs, design decisions, reconciliation export, [evidence screenshots](Docs/screenshots/SCREENSHOT_INDEX.md) |
| [`Scripts/ingestion/`](Scripts/ingestion/) | Source modules, shared HTTP client with retries, GCS upload, run manifests |
| [`Scripts/common/`](Scripts/common/) | Cleaning rules and the clean-table builder |
| [`Scripts/profiling/`](Scripts/profiling/) | Profiling script and EDA notebook |
| [`Scripts/sql/`](Scripts/sql/) | MySQL DDL, staging, load, assertions, DML demo, analytics and reconciliation, with the run order in its README |
| [`Scripts/load/`](Scripts/load/) | Cloud SQL import, local loader, CSV preflight check |
| [`Scripts/databricks/`](Scripts/databricks/) | Bronze, Silver and Gold notebooks and SQL, validation suite, station refresh |
| [`Scripts/deploy/`](Scripts/deploy/) | Cloud SQL and GitHub setup scripts |
| [`Scripts/tests/`](Scripts/tests/) | pytest suites and fixtures |
| [`Docker/`](Docker/) | Docker Compose file for MySQL 8.4 and the `.env` template |
| [`.github/workflows/`](.github/workflows/) | CI, scheduled ingestion, cleaning |
| [`BI/`](BI/) | Tableau workbook, dashboard screenshots, wireframes |
| [`Video/`](Video/) | Link to the recorded executive briefing |
| [`References.md`](References.md) | APA citations for datasets, tools and documentation |

### Team

| Member | Contribution |
|---|---|
| Norah Alshahrani | Data acquisition and quality: ingestion and scheduled workflows, cleaning rules, profiling, EDA, governance, GCS raw zone |
| Avinash Sriram | Operational store: 3NF schema, Cloud SQL deployment scripts, staged load and assertions, commercial-price integration, repository and CI setup |
| Marwa Alsleebi | Reproduction and delivery: local MySQL load path, CI load job and fixtures, reconciliation query, Tableau dashboard |
| Zhehao (Jack) Zhang | Lakehouse and analytics: DML and analytics SQL validation, Databricks Bronze, Silver and Gold, gap-score mart, cross-store reconciliation |

**Briefing video:** [Watch the final presentation](https://drive.google.com/file/d/1sx6wICua8FAMtuUpf_BqDYgQPAvEV3Yu/view?usp=drive_link)


**AI disclosure:** we used Claude and ChatGPT as coding and writing assistants. What each tool helped with, and how we verified it, is logged in [`AI_USAGE.md`](AI_USAGE.md). The team is responsible for everything submitted.

**References:** [`References.md`](References.md).
