# Part C — Lakehouse and OLAP Model

**Analytical grain:** one state/territory within the locked 50 states + DC universe; 51 rows in the Gold ranking.  
**Implementation:** Databricks Unity Catalog, Delta Lake.  
**Status:** Bronze, the eight listed rebuilt Silver tables, and state-level Gold are deployed and validated. Some lookup dimensions shown below are conceptual or sourced temporarily from the Bronze fixture and are noted explicitly.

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
        double gap_score
        string decision_gate
    }
```

**Physical vs conceptual:** Eight reconstructed Silver tables are persisted in `workspace.cnde_silver_rebuilt`: `station`, `station_port`, `station_connector`, `station_relation`, `vehicle_registration`, `electricity_price`, `ev_network`, `federal_agency`. A separate, uploaded 51-state reference fixture exists as `workspace.cnde_bronze.bronze_state`; `STATE_DIMENSION` in the diagram is currently fulfilled by that fixture in Gold SQL but has **not yet** been materialized as an independently sourced Silver dimension. The `vehicle_fuel_type` lookup exists in the previously imported `cnde_silver` tables but is not yet reproduced in `cnde_silver_rebuilt`.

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
| Silver electricity_price | one state × calendar month × sector | `state_code`, `period_month`, `sector_id` | trailing-12-month residential cost proxy |
| Gold state_gap_score | one state | `state_code` | 51-state priority scoring mart |

This is a **state-level analytical mart over normalized Silver facts**, not an assertion that a complete surrogate-key Kimball star schema was deployed. The diagram documents implemented logical relationships and the incomplete state dimension explicitly.

## 3. Gold state-ranking calculation

The Gold SQL first separately aggregates supply, demand, and cost to **state grain** so that joining their tables cannot multiply port or registration facts. It computes (i) EVs per public port, (ii) EVs per DCFC port, (iii) 2022→2025 plug-in EV CAGR, (iv) most recent 12-month residential cents/kWh, then applies `PERCENT_RANK` percentiles over 51 states. Higher pressure/fast-gap/growth scores favor building; higher residential cost reduces priority. Thresholds are `BUILD NOW` ≥75, `PILOT` ≥50, `DEPRIORITIZE` otherwise, and missing required inputs are flagged.

**Decision-support scope:** Different states may have similar scores; the metric ranks state-level expansion priorities. It does not locate a charger at a street address, model EV charging utilization, or use commercial operating tariffs.

## 4. Productionization follow-ups

- Materialize proper reference `state`, `vehicle_fuel_type`, `charging_level` tables from the dated Part A clean snapshot or deterministic source-controlled mapping, then update Gold SQL to use the rebuilt Silver state/fuel dimensions.
- Consider a star-schema serving mart with explicit `dim_state`, `dim_year`, `dim_charging_level` and state-month / state-year fact summaries if Tableau requires flexible dimensional slicing. These are **proposed**, not currently deployed.
- Record lineage and snapshot governance: GCS raw `2026-11-24` ingestion; cleaned Part A snapshot `2026-11-26`; Databricks Bronze/Silver/Gold run dates. Demonstrate source SHA-256 before claiming byte-for-byte provenance.
