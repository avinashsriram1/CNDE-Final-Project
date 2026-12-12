# OLTP load report

Evidence that the final clean snapshot loaded completely into the MySQL 8.4 operational store on Cloud SQL, with every integrity rule enforced. The schema is in [`erd.png`](erd.png) and [`01_ddl.sql`](../Scripts/sql/01_ddl.sql). The run order is in [`Scripts/sql/README.md`](../Scripts/sql/README.md).

## What was loaded

| Item | Value |
|---|---|
| Source | `gs://cnde-ev-raw-group3/clean/2026-12-06/`: 18 table files plus the exclusion log |
| Target | Cloud SQL for MySQL 8.4, schema `ev_oltp` (18 tables, 3NF) |
| Path | Preflight check → `01_ddl.sql` → `02_staging.sql` → `import_clean_from_gcs.sh 2026-12-06` → `03_load.sql` → `04_assertions.sql` |
| Rows | **329,326**: 329,276 in the nine tables below, plus 50 in the eight lookup tables and `ingestion_run` |
| Lineage | `ingestion_run` records three source runs: stations 2026-11-30, registrations 2026-12-04, EIA prices 2026-12-06 |

The load was a full rebuild (`01_ddl.sql` first), because upserts never delete stations that disappear from a newer download.

## Row counts

| Table | Rows |
|---|---:|
| station | 92,141 |
| station_port | 93,953 |
| station_connector | 104,279 |
| station_relation | 1,088 |
| vehicle_registration | 6,120 |
| electricity_price | 31,516 (15,759 commercial + 15,757 residential) |
| ev_network | 99 |
| federal_agency | 29 |
| state | 51 |

The `03_load.sql` load report showed staged rows equal to loaded rows for every table: nothing dropped or duplicated.

## Exclusion log (from cleaning, loaded with the data)

| Table | Rule | Rows |
|---|---|---:|
| electricity_price | US total and EIA regional codes | 6,798 |
| electricity_price | Price is empty (flagged, not imputed) | 2 |
| electricity_price | Price outside 0–100 cents/kWh | 0 |
| electricity_price | Duplicate state + month + sector | 0 |
| station | State not in the 50 states + DC | 25 |
| station | Duplicate station id (kept latest confirmed) | 0 |
| station | Expected date cleared for an available station | 0 |
| station_port | Station has no port counts (station kept) | 6 |
| station_relation | Related station not in the station table | 112 |
| vehicle_registration | "United States" total row | 10 |
| vehicle_registration | State name not in the 50 states + DC | 0 |

## Assertions

[`04_assertions.sql`](../Scripts/sql/04_assertions.sql) runs 15 checks after the load. **Error-level** checks stop the script if they fail; **warning-level** checks report data facts to explain.

| Severity | Check |
|---|---|
| Error | 51 states (50 + DC); 10 census divisions |
| Error | Every registration year has 51 states × 12 fuels; years run from 2016 to the current year |
| Error | `expected_date` only on planned or temporarily unavailable stations |
| Error | Every fact row points at an ingestion run of the right source |
| Error | Both ends of every station relation exist |
| Warning | Price months missing for a sector; states missing commercial or residential months in the latest 12 |
| Warning | Stations missing coordinates; stations with no port counts |
| Warning | States with zero public Level 2 / DC fast ports; states with zero plug-in EVs in the latest year |
| Warning | Residential or commercial price outside 5–60 cents/kWh |

All error-level checks passed. The schema itself also enforces 20 foreign keys, 12 CHECK constraints and UNIQUE codes on every lookup, so orphans, duplicate keys, non-positive port counts and out-of-range coordinates or prices cannot be stored at all.

## What this means for the analysis

From [`reconciliation_oltp_2026-12-06.csv`](reconciliation_oltp_2026-12-06.csv):

- **Every state has public supply and demand.** The smallest public supply is Alaska, with 193 Level 2 and DC fast ports. The smallest 2025 plug-in EV count is North Dakota, with 3,000.
- **Both price inputs are complete.** Commercial and residential prices cover all 51 states over the same window, October 2025 to September 2026.
- **Commercial power is cheaper everywhere.** The commercial price is below the residential price in all 51 states, from 7.6 cents/kWh in North Dakota to 41.1 in Hawaii. Texas has the second-cheapest commercial price but ranks 27th on residential price, which is why it moves the most between the two scores.
- **The lakehouse agrees.** `06_analytics.sql` reproduces the Databricks Gold scores exactly. The commercial top five are FL 82.7, NJ 81.4, TX 79.1, NV 79.0 and LA 76.2.

## Design choices

- **Staging, then typed upserts.** Cloud SQL's CSV import loads by column position and keeps the header row. The load therefore checks each header first, so a moved column stops the load instead of shifting data silently.
- **Codes in, surrogate keys inside.** CSVs carry business codes (`E`, `public`, `L2`, `COM`), which are mapped through each lookup's UNIQUE code. A code without a lookup row stops the load and is listed.
- **One transaction.** A failure during the typed load rolls everything back, so `ev_oltp` is never half-loaded.
