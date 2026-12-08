# Part C — Lakehouse and OLAP Model

**Analytical grain:** one state/territory within the locked 50 states + DC universe; 51 rows in the Gold ranking.  
**Implementation:** Databricks Unity Catalog, Delta Lake.  
**Status:** On December 8, 2026, Databricks published the November 30 station snapshot. Both Gold marts matched the December 6 MySQL benchmark across 51 jurisdictions and all 14 exported fields. The Gold marts also matched each other. Fresh-workspace reproduction and Tableau integration remain unverified.

## 1. Implemented analytical relationships

```mermaid
erDiagram
    STATE_DIMENSION ||--o{ STATION : contains
    STATE_DIMENSION ||--o{ VEHICLE_REGISTRATION : reports
    STATE_DIMENSION ||--o{ ELECTRICITY_PRICE : prices
    STATE_DIMENSION ||--|| GOLD_STATE_GAP_SCORE : ranks

    STATION ||--o{ STATION_PORT : has
    STATION ||--o{ STATION_CONNECTOR : supports
    STATION ||--o{ STATION_RELATION : relates_from
    EV_NETWORK ||--o{ STATION : operates
    FEDERAL_AGENCY ||--o{ STATION : affiliated_with

    STATE_DIMENSION {
        string state_code PK
        string state_name
        string division_code
    }
    STATION {
        bigint station_id PK
        string state_code FK
        string status_code
        string access_code
        bigint network_id FK
        bigint federal_agency_id FK
    }
    STATION_PORT {
        bigint station_id PK,FK
        string level_code PK
        bigint port_count
    }
    STATION_CONNECTOR {
        bigint station_id PK,FK
        string connector_code PK
    }
    STATION_RELATION {
        bigint station_id PK,FK
        bigint related_station_id PK,FK
    }
    EV_NETWORK {
        bigint network_id PK
        string network_code
    }
    FEDERAL_AGENCY {
        bigint agency_id PK
        string agency_code
    }
    VEHICLE_REGISTRATION {
        string state_code PK,FK
        int year PK
        int fuel_type_id PK
        bigint vehicle_count
    }
    ELECTRICITY_PRICE {
        string state_code PK,FK
        date period_month PK
        string sector_id PK
        double price_cents_kwh
    }
    GOLD_STATE_GAP_SCORE {
        string state_code PK,FK
        bigint evs_2025
        bigint public_ports
        bigint dcfc_ports
        double gap_score_com
        double gap_score_res
        int rank_com
        int rank_res
        string decision_gate
    }
```


**Physical vs conceptual:** Ten Delta tables are now materialized in `workspace.cnde_silver_rebuilt`, including eight core Silver tables and two reference dimensions (`state` and `vehicle_fuel_type`). Both reference dimensions are sourced directly from Part A's dated clean CSV snapshot. The rebuilt Gold table uses both Silver reference dimensions. Section H compared all 31,516 rows in each Silver price table against the dated clean CSV and returned zero differences in both directions. The complete Kimball Star Schema remains a conceptual extension, not a deployed component.
`.

## 2. Row grains and transformations

| Layer/table | Grain | Key | Role |
|---|---|---|---|
| Bronze stations | one raw NREL station record | source station id | raw JSON payload + source/batch metadata |
| Bronze registrations | one state or US total × year (wide fuels) | state/year source fields | unpivot to Silver |
| Bronze prices | one EIA source state/region × month × sector | original source fields | normalize dates/price, exclude non-state rows |
| Silver station | one retained station | `station_id` | charging supply, location, owner/network |
| Silver station_port | one station × charging level | `station_id`, `level_code` | L2 + DCFC port aggregates |
| Silver station_connector | one station × connector code | `station_id`, `connector_code` | bridge table, nested array exploded |
| Silver station_relation | one station × related station | `station_id`, `related_station_id` | bridge table, validates both ends |
| Silver vehicle_registration | one state × year × fuel | `state_code`, `year`, `fuel_type_id` | EV/PHEV demand + growth |
| Silver electricity_price | one state × calendar month × sector | `state_code`, `period_month`, `sector_id` | COM primary and RES sensitivity prices |
| Gold state_gap_score | one state | `state_code` | 51-state priority scoring mart |

This is a **state-level analytical mart over normalized Silver facts**, not an assertion that a complete surrogate-key Kimball star schema was deployed. The diagram documents implemented logical relationships and the implemented reference dimensions and conceptual relationships.

## 3. Gold state-ranking calculation

The Gold SQL aggregates supply, demand, and prices to state grain before joining. Both scenarios use the same pressure, fast charging gap, and 2022–2025 EV growth CAGR percentiles with weights of 40%, 25%, and 25%. The remaining 10% uses inverse price percentile, computed independently from the COM and RES averages over the latest 12 months. The cost rank uses four-decimal price means, and the score uses the resulting percentiles at full precision.

COM is the primary score and decision. RES measures sensitivity to electricity cost and has its own score, rank, and gate. A state is robust Top 5 when it ranks in the Top 5 in both scenarios. Gates are `BUILD NOW` at 75 or higher, `PILOT` at 50 or higher, and `DEPRIORITIZE` below 50. Missing required inputs are flagged for review. See the [handoff field contract](part_c_handoff.md#2-output-contract-for-part-d--tableau).

**Decision-support scope:** The mart ranks state-level expansion priorities using retail electricity prices as a proxy for site tariffs. In the December 8 publication, Florida, New Jersey, Nevada, and Louisiana ranked in the Top 5 under both scenarios.

## 4. Productionization follow-ups

- State and Vehicle Fuel Type dimensions have been implemented and validated. Remaining productionization work includes fresh-workspace reproducibility testing, optional additional lookup dimensions, and automated source staging.
- Consider a star-schema serving mart with explicit `dim_state`, `dim_year`, `dim_charging_level` and state-month / state-year fact summaries if Tableau requires flexible dimensional slicing. These are **proposed**, not currently deployed.
- Stations use raw `2026-11-30` and station-related clean tables from `clean/2026-12-06/` (station run `202612010004271`). Registrations use raw `2026-11-24` and the existing November 26 clean reference. The 2025 plug-in EV totals and EV year from those registrations matched the December 6 benchmark across all 51 jurisdictions. Electricity uses raw and clean `2026-12-06` (price run `202612070307492`). A source-wide SHA-256 audit remains unverified.
