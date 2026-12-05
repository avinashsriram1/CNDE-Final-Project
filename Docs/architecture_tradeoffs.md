# EV Charging Infrastructure Gap Analysis — Architecture Trade-offs

**Scope:** Part B (B1/B3), OLTP architecture and modeling logic  
**Project:** CNDE Final Project, Group 3  
**Operational platform:** Cloud SQL for MySQL 8.4 / InnoDB (`cnde-ev-oltp`, schema `ev_oltp`)  
**Reference data:** Clean snapshot dated 2026-11-26; first Cloud SQL load completed 2026-12-02  
**Ownership boundary:** Part B documents and validates the OLTP design. Part C owns implementation details and final validation of the Databricks Medallion/OLAP layer.

## 1. Business question and architecture boundary

**Decision to support:** Where should a charging network operator prioritize additional public EV charging infrastructure?

The project combines **supply** (NREL/AFDC public charging stations and ports), **demand** (AFDC state-level plug-in vehicle registrations), and a **cost proxy** (EIA residential electricity prices). The team locked the **51-state spatial grain (50 states + DC)** in decision **D-001**, because it is the common geographic grain of these three sources. A sub-state recommendation would require additional data and is outside the initial MVP.

```text
NREL/AFDC stations + AFDC registrations + EIA electricity prices
                           |
                 Part A: Python ingestion / cleaning
                           |
             GCS raw and dated clean CSV snapshots
                           |
            +--------------+------------------+
            |                                 |
            v                                 v
 Part B: Cloud SQL MySQL 8.4            Part C: Databricks / Delta Lake
  ev_stage (text landing)                proposed Bronze -> Silver -> Gold
       -> ev_oltp (3NF)                   state-level analytical metrics
            |                                 |
       05 DML + 06 analytics               Tableau / reporting route
       and integrity checks                subject to Part C validation
            +----------- reconcile -----------+
```

GCS is **object storage**, not a relational OLTP database or a substitute for an analytical warehouse. Cloud SQL is the constrained, shared operational reference. Databricks is the intended analytical processing layer; its actual Bronze/Silver/Gold datasets, dashboard connection and operational status are **to be documented by Part C**, not assumed deployed from this diagram.

## 2. Architecture decisions and alternatives

### D-004 — Why MySQL 8.4 on managed Cloud SQL instead of the original PostgreSQL plan?

On **2026-12-02**, the team explicitly replaced the earlier local PostgreSQL design with **MySQL 8.4 (InnoDB) on Cloud SQL**, an accepted relational-store alternative under the project specification. The team was already using MySQL Workbench. The decision log also records an anticipated Cloud SQL extended-support charge for MySQL 8.0 beginning 2027-01-01 as a reason for using 8.4. This is a **project-specific decision**, not a general claim that MySQL outperforms PostgreSQL.

| Choice | Benefit in this project | Cost / limitation |
|---|---|---|
| **Cloud SQL MySQL 8.4 (shared OLTP)** | One centrally available, managed database and consistent result sets for all members | Trial-credit/billing exposure; an incorrectly executed DDL/load affects others; cloud connectivity and access control needed |
| **Local `mysql:8.4` container (reproduction and CI target)** | Repeatable schema/load tests without modifying the shared database; no need to expose Cloud SQL credentials to CI | Requires fixture data, container configuration and separate testing; does not itself prove live deployment correctness |
| **Original local PostgreSQL plan (superseded)** | Could satisfy a 3NF operational layer | Would require maintaining a different engine and SQL toolchain from the team's actual working setup |

D-004 records a Cloud SQL **Enterprise, `db-f1-micro`, single-zone `us-central1`, 10 GB** instance, **SSL required**, authorized public networks limited to per-person `/32` entries, and deletion protection. The roughly **$9/month** figure in the decision log is a **team estimate**, not a verified invoice. Single-zone deployment and a small instance are adequate for a course MVP but are not a high-availability production architecture. The planned teardown/revocation after the presentation is operational work, not evidence that teardown has happened.

**Project separation and access:** The Cloud SQL instance lives in Avinash's Part B GCP project, while the cleaned files remain in Part A's `gs://cnde-ev-raw-group3` bucket. The instance service account has the recorded read-only bucket access needed for cross-project import. Team members use individual MySQL users rather than sharing passwords; the decision log describes `roles/cloudsql.admin` plus `roles/browser` rather than broad project Owner access. The DDL and password-bearing operations must never be committed to the repository with live credentials.

### D-005 — Why a dated snapshot and staged, idempotent load?

The first reproducible load is pinned to `gs://cnde-ev-raw-group3/clean/2026-11-26/`, **not** the mutable `clean/latest/` directory. This avoids silently changing inputs between runs. Part B loads into `ev_stage` and only then into `ev_oltp`, where relational types and keys are enforced. The project's `Scripts/sql/README.md`, `03_load.sql` and `Docs/oltp_load_report.md` provide the implementation and evidence.

## 3. The 3NF operational model and key design

The implemented EER and `01_ddl.sql` define **18 InnoDB tables**. Normalization separates repeating values, many-to-many relationships, source metadata, and different observational grains instead of creating a single wide, duplicative table.

| Relation | Grain / key | Rationale |
|---|---|---|
| `station` | AFDC `station_id` | A site entity with location, status and access details |
| `station_port` | (`station_id`, `level_id`) | Positive port count for each station / charging-level pair; a weak entity |
| `station_connector` | (`station_id`, `connector_type_id`) | Associative table for multivalued connector types |
| `station_relation` | (`station_id`, `related_station_id`) | Directed recursive station relationships, excluding self-links |
| `vehicle_registration` | (`state_id`, `year`, `fuel_type_id`) | Annual state-by-fuel-type vehicle demand |
| `electricity_price` | (`state_id`, `period_month`, `sector_id`) | Monthly state-by-sector electricity price |
| `ingestion_run` | `run_id` | Provenance to the upstream source and snapshot |
| Lookup and location tables | IDs and UNIQUE codes | Shared definitions: state, census division, charging levels, connectors, network, status, access, owner, fuel, energy sector and federal agency |

**Surrogate vs. natural keys.** Lookup entities generally use integer surrogate IDs; source-facing business codes such as `E`, `public`, `L2`, `RES` and `IL` are retained as **UNIQUE** attributes. This allows short, stable foreign keys without losing traceable source labels. `station.station_id` and `federal_agency.agency_id` preserve stable AFDC natural identifiers; `vehicle_fuel_type.fuel_type_id` is a fixed source/reference identifier. ZIP codes remain strings to retain leading zeros.

**Status representation.** Operational (`E`), planned (`P`) and temporarily unavailable (`T`) station subtypes are represented by **one** `station` table plus a `status_id` reference, rather than separate tables with repeated site columns. `expected_date` is applicable to **both P and T**, checked by cleaning/`04_assertions.sql`, not enforced by a dedicated status-sensitive `CHECK` in `01_ddl.sql`.

The model limits redundancy and update anomalies, but normalization increases join cost. That is appropriate for a validated operational store; Part C is expected to create analytics-ready aggregates instead of repeatedly joining every OLTP table in Tableau.

## 4. Integrity constraints and physical design

The supplied DDL contains **20 foreign-key declarations** and **12 named CHECK constraints**. Its relational rules are backed by InnoDB and complemented by uniqueness constraints, nullable/non-nullable attributes and the load assertions.

| Mechanism / physical addition | Example in `01_ddl.sql` | Effect |
|---|---|---|
| PK and UNIQUE | `pk_station`, composite `pk_station_port`; `uq_state_code` | Block duplicate records and preserve unique reference labels |
| Foreign keys | `fk_station_state`, `fk_reg_fuel`, `fk_price_sector`, `fk_station_run` | Reject orphan references and preserve source lineage |
| CHECK | `ck_port_count` (`port_count > 0`); coordinate bounds | Reject invalid basic ranges |
| CHECK | `ck_price_range` (0 < price ≤ 100); `ck_price_first` (first of month) | Enforce valid cost values and time grain |
| CHECK | `ck_run_times` (`finished_at` ≥ `started_at`, when present) | Reject inconsistent ingestion-run times |
| Cascading delete | `station_port`, `station_connector`, both station links of `station_relation` | Clean up child records if a parent station is deleted |
| `ix_station_gap` | (`state_id`, `status_id`, `access_type_id`) | Index aligned to state/status/access filters used in supply queries |

`ix_station_gap` is a **plausible workload-focused index**, but no benchmark has been supplied to demonstrate a particular latency improvement. The database does **not** encode every domain rule: e.g., the P/T `expected_date` condition is enforced in cleaning/assertions, not as a DDL CHECK.

## 5. Actual data-loading sequence and its trade-offs

The implemented workflow (D-005) is:

1. **Preflight** (`Scripts/load/preflight_clean_csv.py`): validate source headers/order, text lengths, numeric ranges, and codes before imports.
2. **Text landing** (`02_staging.sql`, `Scripts/load/import_clean_from_gcs.sh`): load **19 clean CSVs** into `ev_stage`; the source includes an exclusion log, whereas the curated OLTP model has 18 tables. Cloud SQL CSV import is positional and retains header rows in the staging data.
3. **Header and staging sanity checks** (`03_load.sql`, before `START TRANSACTION`): build `tmp_headers`, check exactly one expected header per file, assert that station data exists, then delete the staging header rows.
4. **Typed normalization and keyed upserts** (`03_load.sql`, `START TRANSACTION` through `COMMIT`): insert/update lookups and `ingestion_run`; form and verify `tmp_unmapped` (must be empty); convert strings, dates and booleans; join business codes to FK IDs; upsert sites, children, registrations and prices.
5. **Post-load validation** (`04_assertions.sql`): run data-quality and integrity assertions against the committed OLTP tables.

**Important transaction boundary:** the *typed upsert portion* of `03_load.sql` is wrapped in one transaction and explicitly commits; the preliminary **staging header deletion occurs before** that transaction. It is inaccurate to claim that the entire multi-stage GCS import and all staging operations are one atomic transaction. If a failure occurs before commit, the operator should follow the SQL README's recovery procedure rather than rerunning destructive scripts blindly.

**Implementation specifics:** `NULLIF(value, '')` converts empty staging strings to SQL NULL where appropriate. Dates use `STR_TO_DATE`; the source comments document a failure mode with the alternate `CAST(NULLIF(... ) AS DATE)` expression. `station.network_id` is re-derived by matching the cleaned CSV's network ID to its `network_code` and then matching that code to the stable OLTP `ev_network.network_id`, because source cleaning may renumber network IDs. The `tmp_unmapped` query stops the load when a source code lacks a lookup row rather than silently dropping the record. `INSERT ... ON DUPLICATE KEY UPDATE` implements repeatable upserts.

**Limits of idempotency:** Repeating the **same** snapshot avoids duplicate primary-key records. The design is **upsert-only**, not snapshot replacement or change-data capture: if a site disappears from the next snapshot, the old row **remains** unless the team explicitly reconciles/deletes it or performs a coordinated rebuild. A rebuild uses `01_ddl.sql`, which drops populated tables; **never run it against the shared database without team approval and a reload plan**.

## 6. Validation evidence: what has and has not been demonstrated

The recorded 2026-11-26 clean snapshot contained **312,353 rows across the source's 18 modeled table files**. The nine separately reconciled tables contributed **312,303 rows**, with the remaining 50 in smaller lookup/lineage tables. Cloud SQL import completed 2026-12-02, and the supplied load report records the following row-for-row matches:

| Table | Clean snapshot | `ev_oltp` | Match |
|---|---:|---:|---|
| `station` | 91,750 | 91,750 | Yes |
| `station_port` | 93,557 | 93,557 | Yes |
| `station_connector` | 103,852 | 103,852 | Yes |
| `station_relation` | 1,088 | 1,088 | Yes |
| `vehicle_registration` | 6,120 | 6,120 | Yes |
| `electricity_price` | 15,757 | 15,757 | Yes |
| `ev_network` | 99 | 99 | Yes |
| `federal_agency` | 29 | 29 | Yes |
| `state` | 51 | 51 | Yes |

`04_assertions.sql` checks recorded in `Docs/oltp_load_report.md` passed, including all 51 states, complete 2016–2025 state-year/fuel combinations, valid recursive relationships, appropriate `expected_date` statuses, source/lineage matching, and no stations missing coordinates in that snapshot. These are **snapshot-specific observations**, not proof that every future source feed will satisfy the rules.

**B1 DML runtime evidence (performed in MySQL Workbench):** `05_dml_demo.sql` inserted a fake site (`station_id = 999000001`) with one port and one connector record; UPDATE and UPSERT produced the expected labels; deleting the parent left zero demo site/port/connector rows. The `ROLLBACK` action was confirmed in the execution log. Before/after counts matched: **91,750 stations; 93,557 ports; 103,852 connectors**. This demonstrates transactional DML behavior and cascade logic without lasting changes to the shared data. After team approval, the three deliberately failing INSERT-only demonstrations were executed separately on the shared MySQL instance: `ck_port_count` rejected `port_count = 0` (MySQL error **3819**), `fk_station_state` rejected an unmapped state ID (error **1452**), and `uq_station_status_code` rejected duplicate code `E` (error **1062**). The recorded post-test counts again matched **91,750 stations, 93,557 station_port records, and 103,852 station_connector records**, with **zero** remaining demo station IDs (`999000001`, `999000002`). These results were verified in MySQL Workbench; see [`Docs/validation_results.md`](validation_results.md).

**B1 read-only analytics evidence:** the five Q1–Q5 queries in `06_analytics.sql` were run and corresponding result sets saved. The Q5 **Top 10** output was captured and verified against its visible score formula. A complete **51-state OLTP-to-Databricks reconciliation** has **not yet been recorded**.

## 7. OLTP vs. OLAP design, scoring and grain alignment

| Dimension | OLTP: MySQL 8.4 / InnoDB / 3NF | Planned OLAP: Databricks / Delta Lake |
|---|---|---|
| Primary job | Preserve validated entities and relationships | Publish harmonized decision metrics and trend views |
| Update / access pattern | Keyed upserts, constraints, read-only audits | Larger analytical joins, window functions, aggregations |
| Typical grain | Station; station/level; state/year/fuel; state/month/sector | State-level, period-specific metric rows in Gold |
| Quality controls | PK/FK/UNIQUE/CHECK, lookup validation, `ingestion_run` | Silver/Gold tests, metric definitions, source reconciliation (Part C to document) |
| Project responsibility | Part B source of relational truth | Part C intended source of truth for final gap-score reporting |

A direct join of station, vehicle registration and electricity-price *raw* rows would multiply records across grains. Correct analysis **aggregates each source to state and the relevant period before joining**, then checks completeness and definitions.

The agreed **gap score v0** in the B1/B3 handoff uses:

- **Public supply:** ports at operational (`E`), public stations, using levels marked `counts_as_public_supply` (L2 and DCFC); separately track DCFC ports.
- **Demand:** registered plug-in EV and PHEV counts in the latest available registration year (**2025** in this snapshot).
- **Pressure:** plug-in EVs / `GREATEST(public_ports, 1)`; **fast gap:** plug-in EVs / `GREATEST(dcfc_ports, 1)`.
- **Growth:** 3-year plug-in EV CAGR, **2022–2025**.
- **Cost proxy:** average **residential (`RES`)** cents/kWh over the latest 12 months in the available data. This is not necessarily the operator's commercial charging tariff.
- **Percentile composite:** `100 * (0.40 * pressure_pct + 0.25 * fast_gap_pct + 0.25 * growth_pct + 0.10 * (1 - cost_pct))` across the 51 states.
- **Decision gates:** score ≥ 75 `BUILD NOW`; 50 ≤ score < 75 `PILOT`; score < 50 `DEPRIORITIZE`; missing required data receives a separate review status.

The ranking is **directional, not causal**: EV registrations are rounded to hundreds, available-site snapshots do not include a complete history of closed stations, `open_date` on surviving sites is not historical installed capacity, and a 2025 registration value is compared with a late-2026 station snapshot. Scores are a planning triage, **not** proof of investment returns.

**Handoff / reconciliation to Part C:** align the source snapshot, universe of 51 states, station `E`/public filters, eligible L2/DCFC definitions, plug-in fuel categories, 2022–2025 CAGR, residential 12-month price window, `PERCENT_RANK` treatment of ties/missingness, and displayed-vs-full precision. Compare **supply, demand, growth and price components** before comparing the aggregate score. Part C's final Gold output should be treated as authoritative only once implemented and reconciled; the OLTP Q5 result is its cross-check.

### Part C to complete (not yet verified)

Document the *actual* Databricks Bronze/Silver/Gold tables and grains; Delta Lake format, incremental/rebuild strategy, validation rules, optimization and lineage; reconciliation outputs; exact dashboard connection (live/extract/fallback, D-002 remains marked pending in the provided decision log); and the separate OLAP EER. Do not treat a proposed Medallion diagram or dashboard path as confirmed runtime evidence.

## 8. Operational guardrails and evidence references

**Shared database:** Do not run `01_ddl.sql` on the populated shared Cloud SQL instance. Personal experiments belong in `scratch_<user>`. Read-only analytics can use `ev_oltp`; DML demonstrations must use an explicit transaction with `ROLLBACK`. Never permit `0.0.0.0/0` as a convenience authorized network. CI/local tests should use fixtures and must not depend on Cloud SQL credentials.

**Repo evidence:**

- [OLTP EER](erd.png) · [decisions D-001/D-004/D-005](decisions.md) · [load report](oltp_load_report.md) · [Part B handoff](part_b_handoff.md)
- [`01_ddl.sql`](../Scripts/sql/01_ddl.sql) · [`03_load.sql`](../Scripts/sql/03_load.sql) · [`04_assertions.sql`](../Scripts/sql/04_assertions.sql)
- [`05_dml_demo.sql`](../Scripts/sql/05_dml_demo.sql) · [`06_analytics.sql`](../Scripts/sql/06_analytics.sql) · [SQL reproduction guide](../Scripts/sql/README.md)

**Remaining reviewer checkpoints:** Attach the original MySQL Workbench screenshot files to `Docs/screenshots/` (the text evidence is recorded in `validation_results.md`); obtain Part C review and full 51-state OLTP-to-Gold reconciliation; and merge the PR only after the team's review and CI checks.