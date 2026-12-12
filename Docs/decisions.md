# Design decisions

The main design decisions, what was chosen, and why. Trade-offs are discussed in [`architecture_tradeoffs.md`](architecture_tradeoffs.md).

## D-1 Spatial grain: state

**Decision.** Score at state level: the 50 states and DC, 51 rows.

**Why.** State is the only grain shared by all three sources. Registrations are published by state and year, and EIA prices by state and month. A finer grain such as county or ZIP would need new demand and price data, so it is listed as a next step.

## D-2 Operational store: MySQL 8.4 on Cloud SQL, with a local container

| Aspect | Choice | Why |
|---|---|---|
| Engine | MySQL 8.4 (InnoDB), long-term-support release | Approved relational engine; the team works in MySQL Workbench |
| Shared database | Cloud SQL Enterprise `db-f1-micro`, `us-central1`, 10 GB, SSL only, per-person `/32` authorized networks, deletion protection | One database everyone queries; about $9 a month from trial credit |
| Projects | Database in its own GCP project; data stays in the bucket's project; the instance's service account has read-only access to the bucket | Separation of data and compute |
| Access | `roles/cloudsql.admin` and `roles/browser` per teammate, never `roles/owner`; one MySQL user each | Least privilege |
| Reproduction and CI | A local `mysql:8.4` container runs the same SQL files; CI never connects to Cloud SQL | Anyone can rebuild the store for free |

## D-3 OLTP load design: dated snapshot, staged, idempotent

**Decision.** Load the clean CSVs from a **dated** folder (`clean/YYYY-MM-DD/`), never the rolling `clean/latest/`. The path is `gcloud sql import csv` into text staging (`ev_stage`), then `03_load.sql`, then `04_assertions.sql`. `03_load.sql` checks every header, maps codes to keys, and upserts everything in one transaction.

**Why.** Pinned inputs make every result reproducible. Staging protects against Cloud SQL's positional CSV import. Upserts make a re-run harmless.

**Consequence.** Upserts never delete rows, so loading a newer snapshot that drops stations requires a clean rebuild with `01_ddl.sql`. The final snapshot, 2026-12-06, was loaded this way: 329,326 rows, all integrity checks passed ([load report](oltp_load_report.md)).

## D-4 Analytical layer and dashboard: Databricks Medallion, Tableau Cloud live

| Aspect | Choice | Why |
|---|---|---|
| Platform | Databricks Free Edition, Unity Catalog, Delta Lake | Free serverless Spark; approved lakehouse option |
| Model | Bronze → Silver → one state-level Gold mart, with Silver built twice (from clean CSVs and from raw) | Full lineage from raw record to score; two independent paths that must agree |
| Dashboard connection | Tableau Cloud's Databricks connector, **live** connection to `cnde_gold.state_gap_score_rebuilt` | Tested and working; no extract to keep in sync |

## D-5 Electricity cost input: commercial primary, residential check

| Aspect | Choice | Why |
|---|---|---|
| Primary score | 12-month average **commercial (COM)** price | Closest public proxy to what a charging operator pays |
| Sensitivity check | Same formula with the **residential (RES)** price | Shows whether recommendations depend on the price assumption |
| Robust shortlist | `robust_top5`: top five under both | The safest recommendations |
| Window | Latest 12 months per sector, October 2025 to September 2026 | Same rule in MySQL and Databricks |
| Column names | `com_price_12m_cents`, `res_price_12m_cents` in MySQL, Gold and Tableau | One contract across the platform |

**Limits.** Cost carries only 10% of the score. EIA commercial prices are state averages across all commercial customers and exclude demand charges, which matter for DC fast charging.

**Result.** The commercial top five are FL, NJ, TX, NV and LA. The robust top five are FL, NJ, NV and LA. Texas is the price-sensitive case: it has the second-cheapest commercial price but ranks 27th on residential price, and it is third on the commercial score but sixth on the residential score.

## D-6 Gap score weights and gates

**Decision.** The score is 40% pressure, 25% fast-charging gap, 25% growth and 10% cost. Each component is a percentile across the 51 states. Gates: 75 or more is BUILD NOW, 50 to under 75 is PILOT, under 50 is DEPRIORITIZE.

**Why.** Pressure is the most direct measure of unmet demand, so it carries the most weight. Fast charging and growth matter for future revenue. Cost is a weaker, averaged proxy. Percentiles make components with different units comparable. The weights are a transparent starting point for executives to debate.
