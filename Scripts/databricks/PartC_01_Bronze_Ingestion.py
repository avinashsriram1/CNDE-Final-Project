# Databricks notebook source

import json
import re

from pyspark.sql import functions as F

# ============================================================
# CNDE Part C - Bronze Ingestion Pipeline
# Source snapshots: stations/registrations 2026-11-24, prices 2026-12-06
# Target: workspace.cnde_bronze
# ============================================================


# ============================================================
# STEP 1 - Configuration
# ============================================================

BASE = "/Volumes/workspace/cnde_bronze/raw_files"
BRONZE = "workspace.cnde_bronze"
BATCH_DATE = "2026-11-24"

STATIONS_FILE = f"{BASE}/raw_2026-11-24_afdc_stations_stations.json.gz"

REGISTRATIONS_FILE = f"{BASE}/raw_2026-11-24_afdc_registrations_registrations.csv"

PRICES_FILE = f"{BASE}/eia_prices_retail_sales.json.gz"
PRICES_BATCH_DATE = "2026-12-06"
EXPECTED_PRICE_COUNTS = {"COM": 19158, "RES": 19158}

MANIFEST_FILE = f"{BASE}/20261124T504Z.json"

print("STEP 1: Configuration completed.")


def add_metadata(df, source_path, batch_date=BATCH_DATE):

    return (
        df.withColumn("_source_path", F.lit(source_path))
        .withColumn("_batch_date", F.lit(batch_date))
        .withColumn("_ingested_at", F.current_timestamp())
    )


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


def read_bronze_prices():
    prices_raw = spark.read.option("multiLine", "true").json(PRICES_FILE)
    required = {"stateid", "period", "sectorid", "price"}
    assert required.issubset(prices_raw.columns), "Unexpected electricity price columns"

    sector_counts = {
        row.sectorid: row["count"] for row in prices_raw.groupBy("sectorid").count().collect()
    }
    assert sector_counts == EXPECTED_PRICE_COUNTS, (
        f"Unexpected Bronze price counts: {sector_counts}"
    )

    print(f"Raw electricity prices for {PRICES_BATCH_DATE}: {sector_counts}")
    return normalize_columns(add_metadata(prices_raw, PRICES_FILE, PRICES_BATCH_DATE))


def refresh_bronze_prices(prices):
    target = f"{BRONZE}.bronze_prices"
    if spark.catalog.tableExists(target):
        existing_columns = spark.table(target).columns
        # Preserve the metadata names used by existing Bronze notebook versions.
        for name in ("source_path", "batch_date", "ingested_at"):
            if f"_{name}" in existing_columns:
                prices = prices.withColumnRenamed(name, f"_{name}")
    prices.write.format("delta").mode("overwrite").saveAsTable(target)
    print(f"Refreshed {target} for {PRICES_BATCH_DATE}")


dbutils.widgets.dropdown("prices_only", "false", ["false", "true"])
if dbutils.widgets.get("prices_only") == "true":
    refresh_bronze_prices(read_bronze_prices())
    dbutils.notebook.exit("Bronze electricity prices refreshed")


# COMMAND ----------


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

available = {f.name.rstrip("/") for f in files}

required_files = [STATIONS_FILE, REGISTRATIONS_FILE, PRICES_FILE, MANIFEST_FILE]

for path in required_files:
    filename = path.split("/")[-1]

    assert filename in available, f"Missing file: {filename}"

    print("FOUND:", filename)

print("\nAll required files verified.")


# ============================================================
# STEP 3 - Read Source Ingestion Manifest
# ============================================================

print("\nSTEP 3: Reading ingestion manifest...")

manifest_text = dbutils.fs.head(MANIFEST_FILE, 100000)

manifest = json.loads(manifest_text)

print(json.dumps(manifest, indent=2)[:12000])

print("\nManifest loaded successfully.")


# ============================================================
# STEP 4 - Read Raw Charging Stations
# ============================================================

print("\nSTEP 4: Loading raw stations...")

# JSON file contains a fuel_stations array.
# Spark automatically handles .gz compression.

stations_document = spark.read.option("multiLine", "true").json(STATIONS_FILE)

assert "fuel_stations" in stations_document.columns, "Missing fuel_stations array"

stations_raw = stations_document.select(F.explode("fuel_stations").alias("station")).select(
    F.col("station.id").cast("string").alias("raw_station_id"),
    F.to_json(F.col("station")).alias("raw_json"),
)

stations_count = stations_raw.count()

assert stations_count > 0, "Raw stations table is empty"

print("Raw stations:", stations_count)


# ============================================================
# STEP 5 - Read Raw Vehicle Registrations
# ============================================================

print("\nSTEP 5: Loading raw registrations...")

registrations_raw = (
    spark.read.option("header", "true")
    .option("multiLine", "true")
    .option("escape", '"')
    .csv(REGISTRATIONS_FILE)
)

assert {"State", "year"}.issubset(set(registrations_raw.columns)), (
    "Unexpected registration CSV columns"
)

registrations_count = registrations_raw.count()

assert registrations_count > 0, "Raw registrations table is empty"

print("Raw registrations:", registrations_count)

bronze_prices = read_bronze_prices()


# ============================================================
# STEP 6 - Add Bronze Metadata
# ============================================================

print("\nSTEP 6: Adding ingestion metadata...")


bronze_stations = add_metadata(stations_raw, STATIONS_FILE)

bronze_registrations = add_metadata(registrations_raw, REGISTRATIONS_FILE)

print("Metadata added successfully.")


# ============================================================
# STEP 7 - Create or Refresh Bronze Delta Tables
# ============================================================


print("\nSTEP 7: Creating or refreshing Bronze Delta tables...")


# Save as Delta Tables
def save_bronze(df, table_name):

    full_name = f"{BRONZE}.{table_name}"

    if spark.catalog.tableExists(full_name):
        print(f"SKIPPED - Already exists: {full_name}")
        return

    (df.write.format("delta").mode("append").saveAsTable(full_name))

    print(f"CREATED: {full_name}")


# Stations already have valid column names
save_bronze(bronze_stations, "bronze_stations")


# Normalize registration column names
save_bronze(normalize_columns(bronze_registrations), "bronze_registrations")


# Replace the electricity snapshot atomically instead of appending another copy.
refresh_bronze_prices(bronze_prices)

print("\nSTEP 7 completed.")


# ============================================================
# STEP 8 - Validate Bronze Tables
# ============================================================

print("\nSTEP 8: Validating Bronze Tables...")

tables = ["bronze_stations", "bronze_registrations", "bronze_prices"]

for table in tables:
    full_name = f"{BRONZE}.{table}"

    df = spark.table(full_name)

    count = df.count()

    assert count > 0, f"{table} is empty"

    print(f"{table}: {count:,} rows")


# ============================================================
# STEP 9 - Final Summary
# ============================================================

print("\n======================================")
print("CNDE PART C - BRONZE INGESTION COMPLETE")
print("======================================")

print("Stations and registrations source batch:", BATCH_DATE)
print("Electricity price source batch:", PRICES_BATCH_DATE)
print("Target schema:", BRONZE)

print("\nCreated or verified tables:")

for table in tables:
    print(f"- {BRONZE}.{table}")

print("\nBronze validation: PASSED")

print("\nExisting Silver and Gold tables were not modified.")
