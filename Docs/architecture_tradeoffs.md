# Architecture trade-offs: operational store versus lakehouse

This document explains why the platform has two stores, a normalized MySQL database (OLTP) and a Databricks lakehouse (OLAP), and what each choice costs. The summary is in the [README, section 5](../README.md#5-architectural-modeling-oltp-and-lakehouse).

## 1. Why two stores

The operator needs two different things from the same data: a trustworthy record of every station, registration and price, and a fast, recomputable ranking of 51 states. One system optimized for both would compromise both.

| Need | Best served by | Why |
|---|---|---|
| Every fact stored once, with keys and rules enforced at write time | **MySQL 8.4 (OLTP)** | Primary, foreign, UNIQUE and CHECK constraints reject bad rows; transactions keep loads atomic |
| Aggregating hundreds of thousands of rows to state level and recomputing scores | **Databricks lakehouse (OLAP)** | Distributed Spark SQL, columnar Delta tables, cheap full recomputation |
| Confidence that the analytics are right | **Both, reconciled** | Two independent implementations must agree before results are published |

## 2. Operational store: MySQL 8.4 on Cloud SQL

| Choice | Benefit | Cost or limitation |
|---|---|---|
| Managed Cloud SQL instance | One shared database for the whole team; backups, SSL and patching handled by Google | About $9 a month; a mistaken DDL or load affects everyone, so destructive scripts are run only by agreement |
| MySQL 8.4 (long-term-support release) | Approved relational engine in the course stack; the team's tooling (MySQL Workbench) | MySQL-specific SQL (`STR_TO_DATE`, `ON DUPLICATE KEY UPDATE`) is less portable than ANSI SQL |
| Local `mysql:8.4` container | Anyone, including CI, can rebuild the store without cloud credentials | Needs representative fixtures; does not by itself prove the cloud load |
| Small, single-zone instance (`db-f1-micro`, 10 GB) | Lowest cost that fits the data | Not highly available; adequate for analysis, not for a production write path |

### Normalization (3NF)

The 18 tables separate each fact at its natural grain: a station, a station's ports per charging level, a state's registrations per year and fuel, a state's price per month and sector. Lookups hold each code once.

- **Benefit:** no update anomalies. Renaming a network or correcting a status touches one row.
- **Benefit:** every relationship is enforced by a foreign key.
- **Cost:** analysis needs many joins, and joining grains naively multiplies rows. That cost is exactly why the analytical layer aggregates each domain to state level before combining them.

### Keys

Integer surrogate keys give short, stable foreign keys, and each lookup keeps its source code (`E`, `public`, `L2`, `COM`) as a UNIQUE column, so loads map codes to keys by joining on the code. Stable source identifiers (`station_id`, `agency_id`) are kept as natural keys. ZIP codes stay strings to preserve leading zeros.

### Load design

Clean CSVs land in text staging tables first. `03_load.sql` then verifies every header, maps codes to keys and upserts all tables in one transaction.

| Property | Benefit | Limitation |
|---|---|---|
| Header check before loading | A moved column stops the load instead of silently shifting data | Adds a staging step |
| Stop on any unmapped code | Nothing is dropped silently | A new source code needs a lookup row before it can load |
| Idempotent upserts | Re-running the same snapshot changes nothing | Upserts never delete; a newer snapshot that drops stations needs a full rebuild (`01_ddl.sql`), which is how the final snapshot was loaded |

### Constraints that the schema cannot express

Some rules span tables, for example "expected date only on planned or temporarily unavailable stations", or "every fact row points at an ingestion run of the right source". These run as assertions in `04_assertions.sql` after every load. Error-level failures stop the script; warning-level results are reported as data facts.

## 3. Analytical store: Databricks Medallion on Delta Lake

| Choice | Benefit | Cost or limitation |
|---|---|---|
| Databricks Free Edition | Free, serverless Spark with Unity Catalog and Delta Lake | Daily compute quota; files are staged into a volume by hand rather than by a scheduled cross-cloud job |
| Bronze layer, append-only raw records | Transformations can be re-run without calling the source APIs again | Stores data twice (raw and cleaned) |
| Silver layer, one typed table per grain | Separates parsing from business logic; quality checks live in one place | More tables to maintain |
| Two independent Silver builds | Silver is built from the clean CSVs and, separately, from raw Bronze in Spark; agreement proves both cleaning paths | Roughly doubles Silver compute |
| Gold as one state-level mart | 51 rows that answer the business question directly and feed Tableau without joins | Not a general-purpose dimensional model |
| Delta table replacement with version history | Each refresh is one atomic write; any earlier snapshot can be queried or restored | History is kept only as long as Delta retention allows |

### Why a Medallion mart rather than a star schema

The project allows either a star schema or a Medallion lakehouse. At a 51-row state grain, separate fact and dimension tables would add joins without adding analytical flexibility. Every dashboard view is a slice of the same 51 rows. The Medallion design keeps the full lineage from raw record to score, which mattered more for defending the ranking.

Change over time is handled by snapshot replacement plus Delta history: each refresh overwrites the table (current state, as in an SCD Type 1), and `DESCRIBE HISTORY` / `RESTORE` recover any earlier version. If the operator later needs state-by-month trends, a star schema with state and month dimensions is the natural next step.

## 4. OLTP versus OLAP at a glance

| | OLTP: MySQL 8.4 | OLAP: Databricks |
|---|---|---|
| Primary job | Preserve validated entities and relationships | Publish decision metrics |
| Shape | 18 tables in 3NF | Bronze → Silver → one Gold mart |
| Integrity | Enforced constraints, transactions | Assertions, reconciliation, informational keys |
| Typical query | Keyed upsert, point lookup, constraint check | Full scan, aggregation, `PERCENT_RANK` across states |
| Grain | Station; station × level; state × year × fuel; state × month × sector | State |
| Role in this project | System of record and independent cross-check | Source of the published gap score and the dashboard |

## 5. How the two are reconciled

Both stores read the same dated snapshot. `07_reconciliation.sql` exports 14 fields per state from MySQL ([`reconciliation_oltp_2026-12-06.csv`](reconciliation_oltp_2026-12-06.csv)). The fields cover station and port counts, 2025 plug-in EVs, and both 12-month prices with their windows.

The Databricks notebooks compare each Gold mart with this export, and the two Gold marts with each other, using bidirectional `EXCEPT ALL`. Every comparison returned zero differences ([validation report](lakehouse_validation.md)). The gap score itself is also computed in both stores (`06_analytics.sql` and the Gold SQL), and the rankings are identical.

## 6. Risks accepted

- **Single-zone, small Cloud SQL instance.** Acceptable for an analysis platform; a production write path would need high availability.
- **Retail electricity prices as a cost proxy.** They exclude demand charges; this is mitigated by a 10% weight and the residential sensitivity check.
- **Snapshot-replace Silver tables.** Point-in-time history depends on Delta retention rather than explicit history tables.
