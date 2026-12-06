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
    BR --> ETL[PySpark cleaning and validation]
    ETL --> SI[Rebuilt Silver Delta: 8 core tables + 2 reference dimensions]
    SI --> GO[Gold Delta: state_gap_score_rebuilt, 51 states]
    GO --> EX[Gold extract or Tableau connector: Part D to confirm]
    G --> PA[Part A clean CSV snapshot, 2026-11-26]
    PA --> MYSQL[Part B Cloud SQL MySQL 8.4 OLTP]
    MYSQL -. reconciliation .-> GO
```

## Storage and transformation responsibilities

| Component | Location | Why it exists |
|---|---|---|
| GCS raw | `gs://cnde-ev-raw-group3/raw/2026-11-24/` | immutable dated source snapshots and manifest |
| Unity Catalog Volume | `/Volumes/workspace/cnde_bronze/raw_files/` | file landing accessible to the Databricks Notebook; holds original `json.gz` and CSV bytes |
| Bronze Delta | `workspace.cnde_bronze.bronze_*` | queryable raw rows plus source path/batch/ingestion timestamp |
| Silver Delta | `workspace.cnde_silver_rebuilt.*` | typed, deduplicated, normalized facts / bridge tables; assertions on quality and referential integrity |
| Gold Delta | `workspace.cnde_gold.state_gap_score_rebuilt` | 51-state decision-support mart built from reconstructed Silver |
| OLTP comparison | Cloud SQL MySQL 8.4 (`ev_oltp`) | normalized operational reference, source of Part B 51-state reconciliation CSV |

The project previously uploaded precleaned Part A CSVs to `workspace.cnde_silver` to develop the Gold calculation. The **separately rebuilt** `workspace.cnde_silver_rebuilt` schema now demonstrates a raw-file-based transformation without overwriting that reference snapshot. Full bidirectional Gold `EXCEPT ALL` gave 0 differences in each direction.

## Why Medallion + Delta Lake?

- **Bronze:** preserves an auditable snapshot and the raw JSON content, allowing transformation logic to change without re-querying third-party APIs.
- **Silver:** separates ingestion from typed domain logic; wide registrations become long, nested connector data becomes bridges, invalid locations/prices are excluded with traceable counts, and key/reference quality is checked.
- **Gold:** deliberately aggregates each domain to the 51-state grain *before* combining it, preventing cross-domain join fanout and producing a small, readable Tableau-ready mart.
- **Delta:** table persistence in managed storage, schema enforcement, and atomic writes make reproducible re-runs easier. The current Notebook's `tableExists` → skip behavior is a *snapshot initialization strategy*, not full incremental change-data processing or automatic upsert.

## Trade-offs and constraints

1. **Cloud SQL vs Databricks:** Cloud SQL MySQL 8.4 is the team-managed operational 3NF reference and enables transactional constraints/DML; Databricks is an analytics-oriented processing system with notebook-based transformations and Delta tables. The comparison is a complementary architecture, not a claim that one replaces the other.
2. **Databricks Free Edition:** serverless compute was used for actual Spark SQL/Python execution. Connection to Tableau is still pending under decision log D-002. A Gold CSV/Parquet extract is a reasonable fallback *if the team explicitly chooses and tests it*.
3. **Ingestion from GCS:** the team used browser download/upload into the managed Volume rather than automated cross-cloud credentials/IAM. This is reproducible with documented paths and files but is **not yet an unattended scheduled pipeline**.
4. **State-level grain:** one shared geographic key gives comparable supply/demand/price indicators across all sources; site-selection, charging-session behavior and sub-state equity need new data and are outside the MVP.
5. **Price and ranking:** residential cents/kWh is a cost proxy rather than station operating expense. PERCENT_RANK uses equal-weight 51-state universe; tie handling on four-decimal average cost is deliberate to match the Part B reference.
6. **Lineage & reproducibility:** the original manifest has `run_id=20261124T231504Z`; a user-uploaded manifest filename was shortened, so the Notebook references its actual Volume filename. SHA-256 of the copies was not verified. State and fuel reference dimensions have been materialized from Part A's clean CSV snapshot, and the bridge and lookup tables have passed their reconciliation checks. A fresh-workspace reproduction and source-file SHA-256 audit remain outstanding.

## Reproduction order / expected checks

1. Create the Unity Catalog schemas `workspace.cnde_bronze`, `workspace.cnde_silver_rebuilt`, and `workspace.cnde_gold`, plus the Bronze Volume.
2. Upload the three raw source files, manifest, and Part A clean reference CSVs to `/Volumes/workspace/cnde_bronze/raw_files/`.
3. Run `Scripts/databricks/PartC_01_Bronze_Ingestion.py`. Expected Bronze counts: 91,776 / 520 / 19,158.
4. Run `Scripts/databricks/06_reference_dimensions.sql` to create the State (51 rows) and Vehicle Fuel Type (12 rows) reference dimensions.
5. Run `Scripts/databricks/PartC_02_Bronze_to_Silver.py` to reconstruct and validate eight core Silver tables (312,252 total rows). Old reference-table comparisons are optional.
6. Run `Scripts/databricks/04_gold_end_to_end_test.sql` to build the 51-state Gold analytical mart.
7. Run `Scripts/databricks/05_validation.sql` to independently validate the rebuilt output.
8. Optionally run `Scripts/databricks/07_optional_gold_reconciliation.sql` if the original reference Gold exists (historically 0/0).

**Reproducibility limitation:** Historical benchmark comparisons are optional and require existing reference tables. Full execution in a completely fresh workspace has not yet been independently verified.


**Re-run caveat:** Existing rebuilt Silver tables are skipped, so changed transformations require an explicit versioned table or approved rebuild. Avoid treating skip-on-exists as incremental CDC/Delta merge. `CREATE OR REPLACE` Gold statements update their target tables.
