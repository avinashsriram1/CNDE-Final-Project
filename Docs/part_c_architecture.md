# Part C — Databricks Medallion Architecture and Trade-offs

**Purpose:** Explain the implemented lakehouse and how it supports the CNDE project question: which states should receive priority for additional public EV charging capacity?

## Implemented architecture

```mermaid
flowchart TD
    A[NREL/AFDC stations API] --> G[GCS dated raw objects]
    B[AFDC annual vehicle registrations] --> G
    C[EIA monthly electricity prices] --> G
    G --> V[Databricks Unity Catalog Volume: cnde_bronze.raw_files]
    V --> BR[Bronze Delta: stations / registrations / prices]
    BR --> ETL[Bronze-derived cleaning and validation]
    ETL --> SI[Rebuilt Silver Delta: 8 core tables + 2 reference dimensions]
    SI --> GO[Two Gold Delta marts, 51 jurisdictions each]
    GO --> EX[Gold extract or Tableau connector: Part D to confirm]
    G --> PA[Part A dated clean CSV snapshots]
    PA --> ORIG[Original Silver Delta]
    ORIG --> GO
    PA --> MYSQL[Part B Cloud SQL MySQL 8.4 OLTP]
    MYSQL -. December 6 benchmark matched both Gold marts .-> GO
```

## Storage and transformation responsibilities

| Component | Location | Why it exists |
|---|---|---|
| GCS raw | `gs://cnde-ev-raw-group3/raw/` | November 30 stations, November 24 registrations, and December 6 electricity prices |
| Unity Catalog Volume | `/Volumes/workspace/cnde_bronze/raw_files/` | file landing accessible to the Databricks Notebook; holds original `json.gz` and CSV bytes |
| Bronze Delta | `workspace.cnde_bronze.bronze_*` | queryable raw rows plus source path/batch/ingestion timestamp |
| Silver Delta | `workspace.cnde_silver_rebuilt.*` | typed, deduplicated, normalized facts / bridge tables; assertions on quality and referential integrity |
| Gold Delta | `workspace.cnde_gold.state_gap_score` and `workspace.cnde_gold.state_gap_score_rebuilt` | 51-jurisdiction marts sourced from the corresponding Silver schemas |
| OLTP comparison | Cloud SQL MySQL 8.4 (`ev_oltp`) | normalized operational reference, source of Part B 51-state reconciliation CSV |

The December 8 station refresh loaded original Silver station tables from the dated clean CSVs and rebuilt Silver station tables independently from the November 30 raw source. Original Silver prices come from the dated clean CSV, and rebuilt Silver prices are derived from Bronze. Both Gold queries read their corresponding Silver facts. Each published Gold mart matched all 14 fields of the [December 6 MySQL export](https://github.com/avinashsriram1/CNDE-Final-Project/blob/8c5e02a3c2cbddacce801b1a6519f337d92a059e/Docs/reconciliation_oltp_2026-12-06.csv) across 51 jurisdictions. Bidirectional `EXCEPT ALL` also found zero differences between the marts.

## Why Medallion + Delta Lake?

- **Bronze:** preserves an auditable snapshot and the raw JSON content, allowing transformation logic to change without re-querying third-party APIs.
- **Silver:** separates ingestion from typed domain logic; wide registrations become long, nested connector data becomes bridges, invalid locations/prices are excluded with traceable counts, and key/reference quality is checked.
- **Gold:** deliberately aggregates each domain to the 51-state grain *before* combining it, preventing cross-domain join fanout and producing a small, readable Tableau-ready mart.
- **Delta:** table persistence in managed storage, schema enforcement, and atomic writes make reproducible re-runs easier. Targeted price and station refreshes replace each Delta table in its own transaction. The December 8 station run recorded pre-publication Delta versions for all 15 targets before it wrote any tables. The baseline notebook path retains its skip-if-exists behavior for existing station and registration tables.

## Trade-offs and constraints

1. **Cloud SQL vs Databricks:** Cloud SQL MySQL 8.4 is the team-managed operational 3NF reference and enables transactional constraints/DML; Databricks is an analytics-oriented processing system with notebook-based transformations and Delta tables. The comparison is a complementary architecture, not a claim that one replaces the other.
2. **Databricks Free Edition:** serverless compute was used for actual Spark SQL/Python execution. Connection to Tableau is still pending under decision log D-002. A Gold CSV/Parquet extract is a reasonable fallback *if the team explicitly chooses and tests it*.
3. **Ingestion from GCS:** the team used browser download/upload into the managed Volume rather than automated cross-cloud credentials/IAM. This is reproducible with documented paths and files but is **not yet an unattended scheduled pipeline**.
4. **State-level grain:** one shared geographic key gives comparable supply/demand/price indicators across all sources; site-selection, charging-session behavior and sub-state equity need new data and are outside the MVP.
5. **Price and ranking:** Commercial cents/kWh is the primary cost proxy. Residential cents/kWh supports sensitivity analysis. Each sector uses the same 12-month window and a separate 51-jurisdiction `PERCENT_RANK` on the four-decimal average prices.
6. **Lineage and reproducibility.** Stations use raw `2026-11-30` and station-related clean tables from `clean/2026-12-06/` (station run `202612010004271`). Registrations use raw `2026-11-24` and the existing November 26 clean reference. The 2025 plug-in EV totals and EV year from those registrations matched the December 6 benchmark across all 51 jurisdictions. Electricity uses raw and clean `2026-12-06` (price run `202612070307492`). On December 7, Section H found zero differences in both directions between each Silver price table and its 31,516-row clean CSV. A source-wide SHA-256 audit and fresh-workspace reproduction remain unverified.

## Baseline initialization and station refresh

The numbered steps initialize the earlier station baseline (November 24 raw and November 26 clean references). They describe the inputs and counts used by the original notebooks. The station-only procedure below brings an existing workspace to the published November 30 station snapshot.

1. Create the Unity Catalog schemas `workspace.cnde_bronze`, `workspace.cnde_silver_rebuilt`, and `workspace.cnde_gold`, plus the Bronze Volume.
2. Stage the existing November 24 station and registration files and manifest, and stage the required November 26 clean reference CSVs under the existing filenames in `/Volumes/workspace/cnde_bronze/raw_files/`. Stage the December 6 raw `eia_prices/retail_sales.json.gz` as `eia_prices_retail_sales.json.gz`, and `clean/2026-12-06/electricity_price.csv` as `clean_2026-12-06_electricity_price.csv`.
3. Run `Scripts/databricks/PartC_01_Bronze_Ingestion.py`. Snapshot counts are 91,776 stations, 520 registration rows and 38,316 price rows.
4. Run `Scripts/databricks/06_reference_dimensions.sql` to create State (51 rows) and Vehicle Fuel Type (12 rows).
5. Run `Scripts/databricks/PartC_02_Bronze_to_Silver.py` to reconstruct and validate eight core Silver tables (328,011 rows for these inputs). If an original Silver price table exists, use a matching snapshot for the optional comparison.
6. Run `Scripts/databricks/04_gold_end_to_end_test.sql` for rebuilt Gold. Run `03_gold_gap_score.sql` when original Silver tables and the original Bronze state fixture are available.
7. Run `Scripts/databricks/05_validation.sql`. Section H requires the original Silver price table and staged clean price CSV.
8. Run `Scripts/databricks/07_optional_gold_reconciliation.sql` when both Gold tables use the COM/RES schema.

For an existing workspace, use the [price-only refresh](part_c_handoff.md#3-how-to-reproduce-the-part-c-validations) to reproduce the electricity update and the [station-only refresh](part_c_handoff.md#november-30-station-only-refresh) to reproduce the December 8 publication and benchmark checks. The station notebook defaults to `publish=false`.
