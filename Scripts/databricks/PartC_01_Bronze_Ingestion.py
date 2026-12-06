# Databricks notebook source

# ============================================================
# CNDE Part C - Bronze Ingestion Pipeline
# Source Snapshot: 2026-11-24
# Target: workspace.cnde_bronze
# ============================================================

import json
from pyspark.sql import functions as F

# ============================================================
# STEP 1 - Configuration
# ============================================================

BASE = "/Volumes/workspace/cnde_bronze/raw_files"
BRONZE = "workspace.cnde_bronze"
BATCH_DATE = "2026-11-24"

STATIONS_FILE = (
    f"{BASE}/raw_2026-11-24_afdc_stations_stations.json.gz"
)

REGISTRATIONS_FILE = (
    f"{BASE}/raw_2026-11-24_afdc_registrations_registrations.csv"
)

PRICES_FILE = (
    f"{BASE}/raw_2026-11-24_eia_prices_retail_sales.json.gz"
)

MANIFEST_FILE = (
    f"{BASE}/20261124T504Z.json"
)

print("STEP 1: Configuration completed.")


# ============================================================
# STEP 2 - Verify Uploaded Files
# ============================================================

print("\nSTEP 2: Checking Bronze Volume files...")

files = dbutils.fs.ls(BASE)

print("\nFiles found in Volume:")

for f in files:
    print(f.name, "|", f.size, "bytes")

# Compare filenames instead of full paths
# This avoids dbfs:/ vs /Volumes/ path mismatches.

available = {
    f.name.rstrip("/")
    for f in files
}

required_files = [
    STATIONS_FILE,
    REGISTRATIONS_FILE,
    PRICES_FILE,
    MANIFEST_FILE
]

for path in required_files:

    filename = path.split("/")[-1]

    assert filename in available, (
        f"Missing file: {filename}"
    )

    print("FOUND:", filename)

print("\nAll required files verified.")


# ============================================================
# STEP 3 - Read Source Ingestion Manifest
# ============================================================

print("\nSTEP 3: Reading ingestion manifest...")

manifest_text = dbutils.fs.head(
    MANIFEST_FILE,
    100000
)

manifest = json.loads(manifest_text)

print(
    json.dumps(
        manifest,
        indent=2
    )[:12000]
)

print("\nManifest loaded successfully.")


# ============================================================
# STEP 4 - Read Raw Charging Stations
# ============================================================

print("\nSTEP 4: Loading raw stations...")

# JSON file contains a fuel_stations array.
# Spark automatically handles .gz compression.

stations_document = (
    spark.read
    .option("multiLine", "true")
    .json(STATIONS_FILE)
)

assert "fuel_stations" in stations_document.columns, (
    "Missing fuel_stations array"
)

stations_raw = (
    stations_document
    .select(
        F.explode("fuel_stations").alias("station")
    )
    .select(
        F.col("station.id")
            .cast("string")
            .alias("raw_station_id"),

        F.to_json(
            F.col("station")
        ).alias("raw_json")
    )
)

stations_count = stations_raw.count()

assert stations_count > 0, (
    "Raw stations table is empty"
)

print("Raw stations:", stations_count)


# ============================================================
# STEP 5 - Read Raw Vehicle Registrations
# ============================================================

print("\nSTEP 5: Loading raw registrations...")

registrations_raw = (
    spark.read
    .option("header", "true")
    .option("multiLine", "true")
    .option("escape", '"')
    .csv(REGISTRATIONS_FILE)
)

assert {"State", "year"}.issubset(
    set(registrations_raw.columns)
), "Unexpected registration CSV columns"

registrations_count = registrations_raw.count()

assert registrations_count > 0, (
    "Raw registrations table is empty"
)

print("Raw registrations:", registrations_count)


# ============================================================
# STEP 6 - Read Raw Electricity Prices
# ============================================================

print("\nSTEP 6: Loading raw electricity prices...")

prices_raw = (
    spark.read
    .option("multiLine", "true")
    .json(PRICES_FILE)
)

assert {
    "stateid",
    "period",
    "price"
}.issubset(
    set(prices_raw.columns)
), "Unexpected electricity price columns"

prices_count = prices_raw.count()

assert prices_count > 0, (
    "Raw electricity prices table is empty"
)

print("Raw electricity prices:", prices_count)


# ============================================================
# STEP 7 - Add Bronze Metadata
# ============================================================

print("\nSTEP 7: Adding ingestion metadata...")

def add_metadata(df, source_path):

    return (
        df
        .withColumn(
            "_source_path",
            F.lit(source_path)
        )
        .withColumn(
            "_batch_date",
            F.lit(BATCH_DATE)
        )
        .withColumn(
            "_ingested_at",
            F.current_timestamp()
        )
    )


bronze_stations = add_metadata(
    stations_raw,
    STATIONS_FILE
)

bronze_registrations = add_metadata(
    registrations_raw,
    REGISTRATIONS_FILE
)

bronze_prices = add_metadata(
    prices_raw,
    PRICES_FILE
)

print("Metadata added successfully.")


# ============================================================
# STEP 8 - Create Bronze Delta Tables
# ============================================================


# ============================================================
# STEP 8 - Normalize Columns and Create Bronze Delta Tables
# ============================================================

import re

print("\nSTEP 8: Creating Bronze Delta Tables...")


# Normalize column names for Delta compatibility
def normalize_columns(df):

    new_names = []

    for old_name in df.columns:

        name = old_name.strip().lower()

        name = re.sub(r"[^a-z0-9_]", "_", name)

        name = re.sub(r"_+", "_", name).strip("_")

        if not name:
            raise ValueError(f"Invalid column: {old_name}")

        if name[0].isdigit():
            name = "col_" + name

        new_names.append(name)

    if len(new_names) != len(set(new_names)):
        raise ValueError("Duplicate normalized column names")

    return df.toDF(*new_names)


# Save as Delta Tables
def save_bronze(df, table_name):

    full_name = f"{BRONZE}.{table_name}"

    if spark.catalog.tableExists(full_name):
        print(f"SKIPPED - Already exists: {full_name}")
        return

    (
        df.write
        .format("delta")
        .mode("append")
        .saveAsTable(full_name)
    )

    print(f"CREATED: {full_name}")


# Stations already have valid column names
save_bronze(
    bronze_stations,
    "bronze_stations"
)


# Normalize registration column names
save_bronze(
    normalize_columns(bronze_registrations),
    "bronze_registrations"
)


# Normalize electricity price column names
save_bronze(
    normalize_columns(bronze_prices),
    "bronze_prices"
)

print("\nSTEP 8 completed.")


# ============================================================
# STEP 9 - Validate Bronze Tables
# ============================================================

print("\nSTEP 9: Validating Bronze Tables...")

tables = [
    "bronze_stations",
    "bronze_registrations",
    "bronze_prices"
]

for table in tables:

    full_name = f"{BRONZE}.{table}"

    df = spark.table(full_name)

    count = df.count()

    assert count > 0, (
        f"{table} is empty"
    )

    print(
        f"{table}: {count:,} rows"
    )


# ============================================================
# STEP 10 - Final Summary
# ============================================================

print("\n======================================")
print("CNDE PART C - BRONZE INGESTION COMPLETE")
print("======================================")

print("Source batch:", BATCH_DATE)
print("Target schema:", BRONZE)

print("\nCreated or verified tables:")

for table in tables:
    print(
        f"- {BRONZE}.{table}"
    )

print("\nBronze validation: PASSED")

print("\nExisting Silver and Gold tables were not modified.")


# COMMAND ----------


# ============================================================
# CNDE Part C - Complete Bronze Ingestion Fix
# Self-contained: no previous variables required
# ============================================================

import re
from pyspark.sql import functions as F

BASE = "/Volumes/workspace/cnde_bronze/raw_files"
BRONZE = "workspace.cnde_bronze"
BATCH_DATE = "2026-11-24"

# ------------------------------------------------------------
# STEP 1: Read raw files
# ------------------------------------------------------------

registrations_path = (
    f"{BASE}/raw_2026-11-24_afdc_registrations_registrations.csv"
)

prices_path = (
    f"{BASE}/raw_2026-11-24_eia_prices_retail_sales.json.gz"
)

registrations_raw = (
    spark.read
    .option("header", "true")
    .option("multiLine", "true")
    .option("escape", '"')
    .csv(registrations_path)
)

prices_raw = (
    spark.read
    .option("multiLine", "true")
    .json(prices_path)
)

print("Raw registrations:", registrations_raw.count())
print("Raw prices:", prices_raw.count())


# ------------------------------------------------------------
# STEP 2: Normalize column names
# ------------------------------------------------------------

def normalize_columns(df):
    new_names = []

    for old_name in df.columns:
        name = old_name.strip().lower()
        name = re.sub(r"[^a-z0-9_]", "_", name)
        name = re.sub(r"_+", "_", name).strip("_")

        if not name:
            raise ValueError(f"Invalid column: {old_name}")

        if name[0].isdigit():
            name = "col_" + name

        new_names.append(name)

    if len(new_names) != len(set(new_names)):
        raise ValueError("Duplicate normalized column names")

    return df.toDF(*new_names)


# ------------------------------------------------------------
# STEP 3: Add metadata
# ------------------------------------------------------------

def prepare_bronze(df, source_path):
    df = normalize_columns(df)

    return (
        df
        .withColumn("_source_path", F.lit(source_path))
        .withColumn("_batch_date", F.lit(BATCH_DATE))
        .withColumn("_ingested_at", F.current_timestamp())
    )


bronze_registrations = prepare_bronze(
    registrations_raw,
    registrations_path
)

bronze_prices = prepare_bronze(
    prices_raw,
    prices_path
)


# ------------------------------------------------------------
# STEP 4: Save Delta Tables
# ------------------------------------------------------------

def save_bronze(df, table_name):
    full_name = f"{BRONZE}.{table_name}"

    if spark.catalog.tableExists(full_name):
        print("ALREADY EXISTS:", full_name)
        return

    (
        df.write
        .format("delta")
        .mode("append")
        .saveAsTable(full_name)
    )

    print("CREATED:", full_name)


save_bronze(bronze_registrations, "bronze_registrations")
save_bronze(bronze_prices, "bronze_prices")


# ------------------------------------------------------------
# STEP 5: Validate all three Bronze tables
# ------------------------------------------------------------

expected = {
    "bronze_stations": 91776,
    "bronze_registrations": 520,
    "bronze_prices": 19158
}

print("\nBRONZE VALIDATION RESULTS")
print("=" * 45)

for table_name, expected_count in expected.items():
    full_name = f"{BRONZE}.{table_name}"
    actual = spark.table(full_name).count()

    assert actual == expected_count, (
        f"{table_name}: expected {expected_count}, got {actual}"
    )

    print(f"PASS: {table_name} = {actual:,} rows")

print("\nALL BRONZE TABLES VALIDATED!")
