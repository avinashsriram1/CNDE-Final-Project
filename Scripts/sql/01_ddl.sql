-- =============================================================================
-- 01_ddl.sql  |  EV Charging Gap Analysis  |  OLTP schema (MySQL 8.4, InnoDB, 3NF)
-- Implements the OLTP EER diagram (Docs/erd.png).
--
-- Run in MySQL Workbench against the shared Cloud SQL instance, or the local
-- mysql:8.4 container (CI / README reproduction). Re-runnable: drops and recreates
-- ev_oltp's tables. WARNING: that deletes the loaded data; reload with 03_load.sql.
--
-- Conventions (from the ERD):
--   * Integer surrogate keys; natural codes kept as UNIQUE columns.
--   * station_id and agency_id keep the AFDC ids (stable natural keys from the API).
--   * Station subtypes (PLANNED / TEMP_UNAVAILABLE / OPERATIONAL) use single-table
--     mapping with status as the discriminator; expected_date applies to P and T only
--     (enforced by the cleaning rule and checked in 04_assertions.sql).
--   * loaded_run_id on every fact-like table points at ingestion_run (lineage).
-- =============================================================================

CREATE DATABASE IF NOT EXISTS ev_oltp CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;
USE ev_oltp;

SET FOREIGN_KEY_CHECKS = 0;   -- drop in any order; re-enabled below
DROP TABLE IF EXISTS station_relation, station_connector, station_port, station,
                     vehicle_registration, electricity_price,
                     state, census_division, ev_network, federal_agency,
                     station_status, access_type, owner_type, charging_level,
                     connector_type, vehicle_fuel_type, energy_sector, ingestion_run;
SET FOREIGN_KEY_CHECKS = 1;

-- ---------------------------------------------------------------------------
-- Lineage
-- ---------------------------------------------------------------------------
CREATE TABLE ingestion_run (
  run_id         BIGINT UNSIGNED  NOT NULL AUTO_INCREMENT,
  source         VARCHAR(30)      NOT NULL,
  snapshot_date  DATE             NOT NULL,
  file_uri       VARCHAR(500)     NOT NULL,
  file_hash      CHAR(64)         NULL,            -- SHA-256 hex
  row_count      INT UNSIGNED     NULL,
  started_at     DATETIME         NULL,            -- UTC
  finished_at    DATETIME         NULL,            -- UTC
  status         VARCHAR(10)      NOT NULL,
  CONSTRAINT pk_ingestion_run PRIMARY KEY (run_id),
  CONSTRAINT ck_run_source CHECK (source IN ('afdc_stations', 'afdc_registrations', 'eia_prices')),
  CONSTRAINT ck_run_status CHECK (status IN ('success', 'failed')),
  CONSTRAINT ck_run_times  CHECK (finished_at IS NULL OR started_at IS NULL OR finished_at >= started_at)
) ENGINE = InnoDB;

-- ---------------------------------------------------------------------------
-- Lookup / reference entities
-- ---------------------------------------------------------------------------
CREATE TABLE station_status (
  status_id    TINYINT UNSIGNED NOT NULL AUTO_INCREMENT,
  status_code  VARCHAR(1)       NOT NULL,          -- E, P, T
  description  VARCHAR(50)      NOT NULL,
  CONSTRAINT pk_station_status PRIMARY KEY (status_id),
  CONSTRAINT uq_station_status_code UNIQUE (status_code)
) ENGINE = InnoDB;

CREATE TABLE access_type (
  access_type_id  TINYINT UNSIGNED NOT NULL AUTO_INCREMENT,
  access_code     VARCHAR(10)      NOT NULL,       -- public, private
  description     VARCHAR(50)      NOT NULL,
  CONSTRAINT pk_access_type PRIMARY KEY (access_type_id),
  CONSTRAINT uq_access_type_code UNIQUE (access_code)
) ENGINE = InnoDB;

CREATE TABLE owner_type (
  owner_type_id    TINYINT UNSIGNED NOT NULL AUTO_INCREMENT,
  owner_type_code  VARCHAR(2)       NOT NULL,      -- P, T, FG, SG, LG, J
  description      VARCHAR(50)      NOT NULL,
  CONSTRAINT pk_owner_type PRIMARY KEY (owner_type_id),
  CONSTRAINT uq_owner_type_code UNIQUE (owner_type_code)
) ENGINE = InnoDB;

CREATE TABLE ev_network (
  network_id    SMALLINT UNSIGNED NOT NULL AUTO_INCREMENT,
  network_code  VARCHAR(50)       NOT NULL,        -- e.g. SHELL_RECHARGE, Non-Networked
  network_web   VARCHAR(500)      NULL,
  CONSTRAINT pk_ev_network PRIMARY KEY (network_id),
  CONSTRAINT uq_ev_network_code UNIQUE (network_code)
) ENGINE = InnoDB;

CREATE TABLE federal_agency (
  agency_id    INT UNSIGNED  NOT NULL,             -- AFDC federal_agency.id
  agency_code  VARCHAR(20)   NULL,
  agency_name  VARCHAR(150)  NULL,
  CONSTRAINT pk_federal_agency PRIMARY KEY (agency_id)
) ENGINE = InnoDB;

CREATE TABLE connector_type (
  connector_type_id  TINYINT UNSIGNED NOT NULL AUTO_INCREMENT,
  connector_code     VARCHAR(20)      NOT NULL,    -- J1772, J1772COMBO, CHADEMO, TESLA ...
  description        VARCHAR(100)     NULL,
  CONSTRAINT pk_connector_type PRIMARY KEY (connector_type_id),
  CONSTRAINT uq_connector_type_code UNIQUE (connector_code)
) ENGINE = InnoDB;

CREATE TABLE charging_level (
  level_id                 TINYINT UNSIGNED NOT NULL AUTO_INCREMENT,
  level_code               VARCHAR(4)       NOT NULL,   -- L1, L2, DCFC
  description              VARCHAR(50)      NOT NULL,
  counts_as_public_supply  BOOLEAN          NOT NULL,   -- L1 false; L2, DCFC true
  CONSTRAINT pk_charging_level PRIMARY KEY (level_id),
  CONSTRAINT uq_charging_level_code UNIQUE (level_code)
) ENGINE = InnoDB;

CREATE TABLE vehicle_fuel_type (
  fuel_type_id  TINYINT UNSIGNED NOT NULL AUTO_INCREMENT,
  fuel_name     VARCHAR(50)      NOT NULL,         -- 12 categories, headers trimmed
  is_plug_in    BOOLEAN          NOT NULL,         -- true for EV and PHEV
  CONSTRAINT pk_vehicle_fuel_type PRIMARY KEY (fuel_type_id),
  CONSTRAINT uq_vehicle_fuel_type_name UNIQUE (fuel_name)
) ENGINE = InnoDB;

CREATE TABLE energy_sector (
  sector_id    TINYINT UNSIGNED NOT NULL AUTO_INCREMENT,
  sector_code  VARCHAR(3)       NOT NULL,          -- RES residential, COM commercial
  sector_name  VARCHAR(30)      NOT NULL,
  CONSTRAINT pk_energy_sector PRIMARY KEY (sector_id),
  CONSTRAINT uq_energy_sector_code UNIQUE (sector_code)
) ENGINE = InnoDB;

CREATE TABLE census_division (
  division_id    TINYINT UNSIGNED NOT NULL AUTO_INCREMENT,
  division_code  VARCHAR(4)       NOT NULL,        -- EIA divisions; Pacific split PACC / PACN
  division_name  VARCHAR(30)      NOT NULL,
  CONSTRAINT pk_census_division PRIMARY KEY (division_id),
  CONSTRAINT uq_census_division_code UNIQUE (division_code)
) ENGINE = InnoDB;

-- ---------------------------------------------------------------------------
-- Core entities
-- ---------------------------------------------------------------------------
CREATE TABLE state (
  state_id     TINYINT UNSIGNED NOT NULL AUTO_INCREMENT,
  state_code   CHAR(2)          NOT NULL,          -- 50 states + DC (PR excluded, count logged)
  state_name   VARCHAR(50)      NOT NULL,
  division_id  TINYINT UNSIGNED NOT NULL,
  CONSTRAINT pk_state PRIMARY KEY (state_id),
  CONSTRAINT uq_state_code UNIQUE (state_code),
  CONSTRAINT uq_state_name UNIQUE (state_name),
  CONSTRAINT fk_state_division FOREIGN KEY (division_id) REFERENCES census_division (division_id)
) ENGINE = InnoDB;

-- Superclass. Subtypes by status: P = PLANNED (expected_date), T = TEMP_UNAVAILABLE,
-- E = OPERATIONAL (counted as supply if public). Disjoint, single-table mapping.
CREATE TABLE station (
  station_id             INT UNSIGNED      NOT NULL,      -- AFDC id
  station_name           VARCHAR(255)      NOT NULL,
  fuel_type_code         VARCHAR(4)        NOT NULL,
  status_id              TINYINT UNSIGNED  NOT NULL,
  access_type_id         TINYINT UNSIGNED  NOT NULL,
  owner_type_id          TINYINT UNSIGNED  NULL,
  network_id             SMALLINT UNSIGNED NULL,
  federal_agency_id      INT UNSIGNED      NULL,
  state_id               TINYINT UNSIGNED  NOT NULL,
  street_address         VARCHAR(255)      NULL,
  city                   VARCHAR(100)      NULL,
  zip                    VARCHAR(10)       NULL,          -- string: keeps leading zeros
  latitude               DECIMAL(9,6)      NULL,
  longitude              DECIMAL(9,6)      NULL,
  facility_type          VARCHAR(30)       NULL,
  maximum_vehicle_class  VARCHAR(2)        NULL,
  open_date              DATE              NULL,
  expected_date          DATE              NULL,          -- PLANNED / TEMP_UNAVAILABLE only
  date_last_confirmed    DATE              NULL,
  updated_at             DATETIME          NULL,          -- UTC
  unverified             BOOLEAN           NOT NULL,
  restricted_access      BOOLEAN           NULL,
  ev_workplace_charging  BOOLEAN           NULL,
  access_days_time       TEXT              NULL,
  ev_pricing             TEXT              NULL,
  loaded_run_id          BIGINT UNSIGNED   NOT NULL,
  CONSTRAINT pk_station PRIMARY KEY (station_id),
  CONSTRAINT fk_station_status   FOREIGN KEY (status_id)         REFERENCES station_status (status_id),
  CONSTRAINT fk_station_access   FOREIGN KEY (access_type_id)    REFERENCES access_type (access_type_id),
  CONSTRAINT fk_station_owner    FOREIGN KEY (owner_type_id)     REFERENCES owner_type (owner_type_id),
  CONSTRAINT fk_station_network  FOREIGN KEY (network_id)        REFERENCES ev_network (network_id),
  CONSTRAINT fk_station_agency   FOREIGN KEY (federal_agency_id) REFERENCES federal_agency (agency_id),
  CONSTRAINT fk_station_state    FOREIGN KEY (state_id)          REFERENCES state (state_id),
  CONSTRAINT fk_station_run      FOREIGN KEY (loaded_run_id)     REFERENCES ingestion_run (run_id),
  CONSTRAINT ck_station_fuel     CHECK (fuel_type_code = 'ELEC'),
  CONSTRAINT ck_station_lat      CHECK (latitude  BETWEEN  -90 AND  90),
  CONSTRAINT ck_station_lon      CHECK (longitude BETWEEN -180 AND 180),
  CONSTRAINT ck_station_class    CHECK (maximum_vehicle_class IN ('LD', 'MD', 'HD')),
  INDEX ix_station_gap (state_id, status_id, access_type_id)   -- supply-by-state queries
) ENGINE = InnoDB;

-- Weak entity: ports per station and charging level (partial key level_id).
CREATE TABLE station_port (
  station_id  INT UNSIGNED      NOT NULL,
  level_id    TINYINT UNSIGNED  NOT NULL,
  port_count  SMALLINT UNSIGNED NOT NULL,
  CONSTRAINT pk_station_port PRIMARY KEY (station_id, level_id),
  CONSTRAINT fk_port_station FOREIGN KEY (station_id) REFERENCES station (station_id) ON DELETE CASCADE,
  CONSTRAINT fk_port_level   FOREIGN KEY (level_id)   REFERENCES charging_level (level_id),
  CONSTRAINT ck_port_count   CHECK (port_count > 0)
) ENGINE = InnoDB;

-- Associative M:N: resolves the multi-valued ev_connector_types column (what makes station 3NF).
CREATE TABLE station_connector (
  station_id         INT UNSIGNED     NOT NULL,
  connector_type_id  TINYINT UNSIGNED NOT NULL,
  CONSTRAINT pk_station_connector PRIMARY KEY (station_id, connector_type_id),
  CONSTRAINT fk_conn_station FOREIGN KEY (station_id)        REFERENCES station (station_id) ON DELETE CASCADE,
  CONSTRAINT fk_conn_type    FOREIGN KEY (connector_type_id) REFERENCES connector_type (connector_type_id)
) ENGINE = InnoDB;

-- Recursive M:N between stations (e.g. co-located sites). A pair is stored once per
-- direction as the source lists it; a station cannot relate to itself.
CREATE TABLE station_relation (
  station_id          INT UNSIGNED NOT NULL,
  related_station_id  INT UNSIGNED NOT NULL,
  CONSTRAINT pk_station_relation PRIMARY KEY (station_id, related_station_id),
  CONSTRAINT fk_rel_station FOREIGN KEY (station_id)         REFERENCES station (station_id) ON DELETE CASCADE,
  CONSTRAINT fk_rel_related FOREIGN KEY (related_station_id) REFERENCES station (station_id) ON DELETE CASCADE,
  CONSTRAINT ck_rel_not_self CHECK (station_id <> related_station_id)
) ENGINE = InnoDB;

-- Demand: wide AFDC file reshaped to long; 'United States' total row excluded.
CREATE TABLE vehicle_registration (
  state_id       TINYINT UNSIGNED  NOT NULL,
  year           SMALLINT UNSIGNED NOT NULL,
  fuel_type_id   TINYINT UNSIGNED  NOT NULL,
  vehicle_count  INT UNSIGNED      NOT NULL,      -- source rounds to the nearest 100
  loaded_run_id  BIGINT UNSIGNED   NOT NULL,
  CONSTRAINT pk_vehicle_registration PRIMARY KEY (state_id, year, fuel_type_id),
  CONSTRAINT fk_reg_state FOREIGN KEY (state_id)      REFERENCES state (state_id),
  CONSTRAINT fk_reg_fuel  FOREIGN KEY (fuel_type_id)  REFERENCES vehicle_fuel_type (fuel_type_id),
  CONSTRAINT fk_reg_run   FOREIGN KEY (loaded_run_id) REFERENCES ingestion_run (run_id),
  CONSTRAINT ck_reg_year  CHECK (year >= 2016)
) ENGINE = InnoDB;

-- Cost: monthly price by state and sector; EIA regional codes excluded.
CREATE TABLE electricity_price (
  state_id         TINYINT UNSIGNED NOT NULL,
  period_month     DATE             NOT NULL,     -- first day of the month
  sector_id        TINYINT UNSIGNED NOT NULL,
  price_cents_kwh  DECIMAL(6,2)     NOT NULL,
  loaded_run_id    BIGINT UNSIGNED  NOT NULL,
  CONSTRAINT pk_electricity_price PRIMARY KEY (state_id, period_month, sector_id),
  CONSTRAINT fk_price_state  FOREIGN KEY (state_id)      REFERENCES state (state_id),
  CONSTRAINT fk_price_sector FOREIGN KEY (sector_id)     REFERENCES energy_sector (sector_id),
  CONSTRAINT fk_price_run    FOREIGN KEY (loaded_run_id) REFERENCES ingestion_run (run_id),
  CONSTRAINT ck_price_range  CHECK (price_cents_kwh > 0 AND price_cents_kwh <= 100),
  CONSTRAINT ck_price_first  CHECK (DAY(period_month) = 1)
) ENGINE = InnoDB;
