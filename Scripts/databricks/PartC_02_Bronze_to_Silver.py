# Databricks notebook source

from functools import reduce
from operator import or_

from pyspark.sql import functions as F
from pyspark.sql.types import ArrayType, LongType, StringType, StructField, StructType
from pyspark.sql.window import Window

# Electricity prices use the December 6 snapshot. Stations and registrations keep their prior lineage.
PRICE_BATCH_DATE = "2026-12-06"
# Verified against loaded_run_id in the dated Part A clean electricity_price.csv.
PRICE_RUN_ID = 202612070307492
PRICE_SECTOR_COUNTS = {"COM": 15759, "RES": 15757}
PRICE_ROW_COUNT = sum(PRICE_SECTOR_COUNTS.values())
PRICE_KEYS = ["state_code", "period_month", "sector_id"]
PRICE_COLUMNS = [*PRICE_KEYS, "price_cents_kwh", "loaded_run_id"]
PRICE_CSV = "/Volumes/workspace/cnde_bronze/raw_files/clean_2026-12-06_electricity_price.csv"
REBUILT_PRICES = "workspace.cnde_silver_rebuilt.electricity_price"
ORIGINAL_PRICES = "workspace.cnde_silver.electricity_price"


def validate_price_snapshot(prices):
    stats = {
        row.sector_id: (row.rows, row.jurisdictions)
        for row in prices.groupBy("sector_id")
        .agg(F.count("*").alias("rows"), F.countDistinct("state_code").alias("jurisdictions"))
        .collect()
    }
    expected = {sector: (count, 51) for sector, count in PRICE_SECTOR_COUNTS.items()}
    assert stats == expected, f"Unexpected Silver price counts or coverage: {stats}"
    invalid = prices.filter(
        F.col("state_code").isNull()
        | F.col("period_month").isNull()
        | (F.dayofmonth("period_month") != 1)
        | F.col("price_cents_kwh").isNull()
        | (F.col("price_cents_kwh") <= 0)
        | ~(F.col("price_cents_kwh") <= 100)
        | ~F.col("loaded_run_id").eqNullSafe(PRICE_RUN_ID)
    )
    assert invalid.count() == 0, "Invalid Silver price values or source run ID"
    assert prices.select(*PRICE_KEYS).distinct().count() == PRICE_ROW_COUNT, (
        "Duplicate price keys require review"
    )

    latest = prices.agg(F.max("period_month").alias("last_month"))
    coverage = (
        prices.crossJoin(latest)
        .where(F.col("period_month").between(F.add_months("last_month", -11), F.col("last_month")))
        .groupBy("sector_id", "state_code")
        .count()
    )
    assert coverage.filter(F.col("count") == 12).count() == 2 * 51, (
        "Expected 12 monthly prices for all 51 jurisdictions in both sectors"
    )


def rebuild_electricity_prices():
    raw_prices = spark.table("workspace.cnde_bronze.bronze_prices")
    batch_date = "_batch_date" if "_batch_date" in raw_prices.columns else "batch_date"
    assert raw_prices.filter(~F.col(batch_date).eqNullSafe(PRICE_BATCH_DATE)).count() == 0, (
        "Unexpected Bronze electricity snapshot date"
    )
    valid_states = (
        spark.table("workspace.cnde_silver_rebuilt.state").select("state_code").distinct()
    )
    typed_prices = raw_prices.select(
        F.trim(F.col("stateid")).alias("state_code"),
        F.expr("try_cast(concat(period, '-01') AS DATE)").alias("period_month"),
        F.trim(F.col("sectorid")).alias("sector_id"),
        F.expr("try_cast(price AS DOUBLE)").alias("price_cents_kwh"),
    )

    # Remove US total and regional codes before checking the state-level facts.
    state_prices = typed_prices.join(valid_states, on="state_code", how="inner")
    assert (
        state_prices.filter(F.col("period_month").isNull() | F.col("sector_id").isNull()).count()
        == 0
    ), "Invalid period or sector"

    clean_prices = state_prices.filter(
        F.col("sector_id").isin(*PRICE_SECTOR_COUNTS)
        & F.col("price_cents_kwh").isNotNull()
        & (F.col("price_cents_kwh") > 0)
        & (F.col("price_cents_kwh") <= 100)
    )
    return clean_prices.withColumn("loaded_run_id", F.lit(PRICE_RUN_ID).cast("long")).select(
        *PRICE_COLUMNS
    )


def refresh_silver_prices(prices, target):
    validate_price_snapshot(prices)
    prices.write.format("delta").mode("overwrite").saveAsTable(target)
    assert spark.table(target).count() == PRICE_ROW_COUNT, f"Saved row count mismatch: {target}"
    print(f"Refreshed {target}: {PRICE_ROW_COUNT:,} rows from run {PRICE_RUN_ID}")


dbutils.widgets.dropdown(
    "price_refresh", "full", ["full", "rebuilt_prices_only", "original_prices_only"]
)
price_refresh = dbutils.widgets.get("price_refresh")
if price_refresh == "original_prices_only":
    original_prices = (
        spark.read.option("header", "true")
        .option("enforceSchema", "false")
        .option("mode", "FAILFAST")
        .schema(
            "state_code STRING, period_month DATE, sector_id STRING, price_cents_kwh DOUBLE, loaded_run_id BIGINT"
        )
        .csv(PRICE_CSV)
    )
    refresh_silver_prices(original_prices, ORIGINAL_PRICES)
    dbutils.notebook.exit("Original Silver electricity prices refreshed from the dated clean CSV")

silver_prices_rebuilt = rebuild_electricity_prices()
if price_refresh == "rebuilt_prices_only":
    refresh_silver_prices(silver_prices_rebuilt, REBUILT_PRICES)
    dbutils.notebook.exit("Rebuilt Silver electricity prices refreshed from Bronze")

validate_price_snapshot(silver_prices_rebuilt)


# COMMAND ----------


# Optional comparison with original Silver. See 05_validation.sql for the dated CSV comparison.
if spark.catalog.tableExists(ORIGINAL_PRICES):
    existing_prices = spark.table(ORIGINAL_PRICES).select(
        "state_code",
        F.col("period_month").cast("date").alias("period_month"),
        "sector_id",
        F.col("price_cents_kwh").cast("double").alias("price_cents_kwh"),
        F.col("loaded_run_id").cast("long").alias("loaded_run_id"),
    )
    only_rebuilt = silver_prices_rebuilt.exceptAll(existing_prices).count()
    only_original = existing_prices.exceptAll(silver_prices_rebuilt).count()
    print("Price rows only in rebuilt Silver:", only_rebuilt)
    print("Price rows only in original Silver:", only_original)
    assert only_rebuilt == 0 and only_original == 0, "Original and rebuilt Silver prices differ"
else:
    print(f"SKIP optional price reconciliation: {ORIGINAL_PRICES} not available")


# COMMAND ----------


# ============================================================
# CNDE Part C - Bronze to Silver
# Step 1: Vehicle Registration Transformation
# ============================================================


BRONZE = "workspace.cnde_bronze"
SILVER = "workspace.cnde_silver"

# Read Bronze data
raw = spark.table(f"{BRONZE}.bronze_registrations")

# Part A fuel type mapping
fuel_columns = {
    "electric_ev": 1,
    "plug_in_hybrid_electric_phev": 2,
    "hybrid_electric_hev": 3,
    "biodiesel": 4,
    "ethanol_flex_e85": 5,
    "compressed_natural_gas_cng": 6,
    "propane": 7,
    "hydrogen": 8,
    "methanol": 9,
    "gasoline": 10,
    "diesel": 11,
    "unknown_fuel": 12,
}

# Check expected source columns
required = {"state", "year", *fuel_columns.keys()}
missing = required - set(raw.columns)

assert not missing, f"Missing columns: {missing}"

# Convert numeric columns
wide = raw.select(
    F.trim(F.col("state")).alias("state_name"),
    F.col("year").cast("int").alias("year"),
    *[F.regexp_replace(F.col(c), ",", "").cast("long").alias(c) for c in fuel_columns],
)

# Fail if a required value is invalid
invalid_condition = F.col("state_name").isNull() | F.col("year").isNull()

for c in fuel_columns:
    invalid_condition = invalid_condition | F.col(c).isNull() | (F.col(c) < 0)

assert wide.filter(invalid_condition).count() == 0, "Invalid registration values"

# Remove the United States total rows
us_total = wide.filter(F.col("state_name") == "United States")

states = wide.filter(F.col("state_name") != "United States")

assert us_total.count() == 10
assert states.count() == 510

# Validate source totals against US rows
fuel_cols = list(fuel_columns)

state_totals = states.groupBy("year").agg(*[F.sum(c).alias(c) for c in fuel_cols])

comparison = state_totals.alias("s").join(us_total.alias("u"), "year", "inner")

assert comparison.count() == 10

mismatch_condition = F.lit(False)

for c in fuel_cols:
    mismatch_condition = mismatch_condition | (F.col(f"s.{c}") != F.col(f"u.{c}"))

assert comparison.filter(mismatch_condition).count() == 0, "State sums do not match US totals"

# Map state names to state codes
state_lookup = spark.table("workspace.cnde_silver_rebuilt.state").select("state_name", "state_code")

mapped = states.join(state_lookup, on="state_name", how="left")

assert mapped.filter(F.col("state_code").isNull()).count() == 0, "Unknown states found"

# Convert 12 fuel columns from wide to long
fuel_array = F.array(
    *[
        F.struct(F.lit(fuel_id).alias("fuel_type_id"), F.col(col_name).alias("vehicle_count"))
        for col_name, fuel_id in fuel_columns.items()
    ]
)

silver_rebuilt = (
    mapped.select("state_code", "year", F.explode(fuel_array).alias("fuel"))
    .select(
        "state_code",
        "year",
        F.col("fuel.fuel_type_id").alias("fuel_type_id"),
        F.col("fuel.vehicle_count").alias("vehicle_count"),
    )
    .withColumn("loaded_run_id", F.lit(202611242315043).cast("long"))
)

# Validate reconstructed table
row_count = silver_rebuilt.count()

unique_count = silver_rebuilt.select("state_code", "year", "fuel_type_id").distinct().count()

print("Rebuilt Silver rows:", row_count)
print("Unique keys:", unique_count)

assert row_count == 6120
assert unique_count == 6120

print("Vehicle Registration transformation: PASS")


# COMMAND ----------

# Optional baseline reconciliation; independent reconstruction does not require old tables.
if spark.catalog.tableExists("workspace.cnde_silver.vehicle_registration"):
    # Compare rebuilt data with existing Silver
    # Do NOT overwrite existing Silver tables

    existing = spark.table("workspace.cnde_silver.vehicle_registration")

    compare_columns = ["state_code", "year", "fuel_type_id", "vehicle_count"]

    rebuilt_data = silver_rebuilt.select(*compare_columns)
    existing_data = existing.select(*compare_columns)

    only_rebuilt = rebuilt_data.exceptAll(existing_data).count()

    only_existing = existing_data.exceptAll(rebuilt_data).count()

    print("Rows only in rebuilt Silver:", only_rebuilt)
    print("Rows only in existing Silver:", only_existing)

    if only_rebuilt == 0 and only_existing == 0:
        print("PASS: Bronze-to-Silver matches existing data")
    else:
        print("REVIEW: Differences detected")
else:
    print(
        "SKIP optional reference reconciliation: workspace.cnde_silver.vehicle_registration not available"
    )

# COMMAND ----------


# ============================================================
# STEP 5 - Bronze to Silver: Stations and Ports
# ============================================================


raw_stations = spark.table("workspace.cnde_bronze.bronze_stations")

# Extract the fields needed for station and port ETL
station_schema = StructType(
    [
        StructField("id", LongType()),
        StructField("station_name", StringType()),
        StructField("state", StringType()),
        StructField("fuel_type_code", StringType()),
        StructField("status_code", StringType()),
        StructField("access_code", StringType()),
        StructField("date_last_confirmed", StringType()),
        StructField("updated_at", StringType()),
        StructField("ev_level1_evse_num", LongType()),
        StructField("ev_level2_evse_num", LongType()),
        StructField("ev_dc_fast_num", LongType()),
    ]
)

parsed = (
    raw_stations.select(F.from_json(F.col("raw_json"), station_schema).alias("station"))
    .select("station.*")
    .withColumnRenamed("id", "station_id")
    .withColumnRenamed("state", "state_code")
)

assert parsed.filter(F.col("station_id").isNull()).count() == 0, "Missing station IDs"

# Deduplicate: keep most recently confirmed
w = Window.partitionBy("station_id").orderBy(
    F.col("date_last_confirmed").desc_nulls_last(), F.col("updated_at").desc_nulls_last()
)

deduplicated = (
    parsed.withColumn("_rn", F.row_number().over(w)).filter(F.col("_rn") == 1).drop("_rn")
)

# Keep only 50 US states + DC
valid_states = spark.table("workspace.cnde_silver_rebuilt.state").select("state_code").distinct()

station_candidate = deduplicated.join(valid_states, on="state_code", how="inner")

# Convert level counts into station_port rows
port_array = F.array(
    F.struct(F.lit("L1").alias("level_code"), F.col("ev_level1_evse_num").alias("port_count")),
    F.struct(F.lit("L2").alias("level_code"), F.col("ev_level2_evse_num").alias("port_count")),
    F.struct(F.lit("DCFC").alias("level_code"), F.col("ev_dc_fast_num").alias("port_count")),
)

port_candidate = (
    station_candidate.select("station_id", F.explode(port_array).alias("port"))
    .select(
        "station_id",
        F.col("port.level_code").alias("level_code"),
        F.col("port.port_count").cast("long").alias("port_count"),
    )
    .filter(F.col("port_count") > 0)
)

raw_count = raw_stations.count()
dedup_count = deduplicated.count()
station_count = station_candidate.count()
port_count = port_candidate.count()

print("Raw stations:", raw_count)
print("Duplicates removed:", raw_count - dedup_count)
print("Outside 51-state universe:", dedup_count - station_count)
print("Silver station candidates:", station_count)
print("Silver port candidates:", port_count)

assert station_candidate.select("station_id").distinct().count() == station_count

assert port_candidate.select("station_id", "level_code").distinct().count() == port_count

print("Station key validation: PASS")


# COMMAND ----------

# Optional baseline reconciliation; independent reconstruction does not require old tables.
if spark.catalog.tableExists("workspace.cnde_silver.station"):
    # ============================================================
    # STEP 6 - Reconcile Stations and Ports
    # ============================================================

    existing_station = spark.table("workspace.cnde_silver.station")

    existing_port = spark.table("workspace.cnde_silver.station_port")

    # Compare source-derived station fields
    station_cols = [
        "station_id",
        "station_name",
        "state_code",
        "fuel_type_code",
        "status_code",
        "access_code",
    ]

    a = station_candidate.select(*station_cols)
    b = existing_station.select(*station_cols)

    station_diff_new = a.exceptAll(b).count()
    station_diff_old = b.exceptAll(a).count()

    # Compare all three port fields
    port_cols = ["station_id", "level_code", "port_count"]

    c = port_candidate.select(*port_cols)
    d = existing_port.select(*port_cols)

    port_diff_new = c.exceptAll(d).count()
    port_diff_old = d.exceptAll(c).count()

    print("STATION RECONCILIATION")
    print("Only in rebuilt:", station_diff_new)
    print("Only in existing:", station_diff_old)

    print("\nPORT RECONCILIATION")
    print("Only in rebuilt:", port_diff_new)
    print("Only in existing:", port_diff_old)

    if all(x == 0 for x in [station_diff_new, station_diff_old, port_diff_new, port_diff_old]):
        print("\nPASS: Core Stations and Ports match Silver")
    else:
        print("\nREVIEW: Differences need investigation")
else:
    print("SKIP optional reference reconciliation: workspace.cnde_silver.station not available")

# COMMAND ----------


# ============================================================
# STEP 7 - Bronze to Silver:
# Station Connectors and Related Stations
# ============================================================


# Read source Bronze records
raw = spark.table("workspace.cnde_bronze.bronze_stations")

# Parse nested station fields
schema = StructType(
    [
        StructField("id", LongType()),
        StructField("ev_connector_types", ArrayType(StringType())),
        StructField("related_stations", ArrayType(StructType([StructField("id", LongType())]))),
    ]
)

parsed = (
    raw.select(F.from_json("raw_json", schema).alias("s"))
    .select("s.*")
    .withColumnRenamed("id", "station_id")
)

# Only stations retained by our Silver cleaning
valid_ids = station_candidate.select("station_id").distinct()

parsed = parsed.join(valid_ids, on="station_id", how="inner")

# ------------------------------------------------------------
# A. Station Connectors
# ------------------------------------------------------------

connector_candidate = (
    parsed.select("station_id", F.explode("ev_connector_types").alias("connector_code"))
    .filter(F.col("connector_code").isNotNull())
    .dropDuplicates(["station_id", "connector_code"])
)

# ------------------------------------------------------------
# B. Related Stations
# ------------------------------------------------------------

relations = (
    parsed.select("station_id", F.explode("related_stations").alias("related"))
    .select("station_id", F.col("related.id").alias("related_station_id"))
    .filter(
        F.col("related_station_id").isNotNull()
        & (F.col("station_id") != F.col("related_station_id"))
    )
    .dropDuplicates(["station_id", "related_station_id"])
)

# Remove references to excluded/nonexistent stations
relation_candidate = relations.join(
    valid_ids.select(F.col("station_id").alias("related_station_id")),
    on="related_station_id",
    how="left_semi",
)

# ------------------------------------------------------------
# C. Validate
# ------------------------------------------------------------

connector_count = connector_candidate.count()
relation_count = relation_candidate.count()

print("STATION RELATIONSHIP VALIDATION")
print("=" * 45)

print("Station Connectors:", connector_count, "(expected 103852)")

print("Station Relations:", relation_count, "(expected 1088)")

assert connector_count == 103852, "Station Connector count mismatch"

assert relation_count == 1088, "Station Relation count mismatch"

print("\nPASS: Station relationship counts validated")


# COMMAND ----------


# ============================================================
# STEP 8 - Rebuild Network and Federal Agency Lookups
# ============================================================


raw = spark.table("workspace.cnde_bronze.bronze_stations")

schema = StructType(
    [
        StructField("id", LongType()),
        StructField("ev_network", StringType()),
        StructField("ev_network_web", StringType()),
        StructField(
            "federal_agency",
            StructType(
                [
                    StructField("id", LongType()),
                    StructField("code", StringType()),
                    StructField("name", StringType()),
                ]
            ),
        ),
    ]
)

details = (
    raw.select(F.from_json("raw_json", schema).alias("s"))
    .select("s.*")
    .withColumnRenamed("id", "station_id")
    .join(station_candidate.select("station_id"), on="station_id", how="inner")
)

# EV Network lookup
network_codes = (
    details.filter(F.col("ev_network").isNotNull())
    .select(F.col("ev_network").alias("network_code"))
    .distinct()
)

network_window = Window.orderBy("network_code")

network_candidate = network_codes.withColumn("network_id", F.row_number().over(network_window))

# Federal Agency lookup
agency_candidate = (
    details.filter(F.col("federal_agency.id").isNotNull())
    .select(
        F.col("federal_agency.id").alias("agency_id"),
        F.col("federal_agency.code").alias("agency_code"),
        F.col("federal_agency.name").alias("agency_name"),
    )
    .dropDuplicates(["agency_id"])
)

network_count = network_candidate.count()
agency_count = agency_candidate.count()

print("EV Networks:", network_count)
print("Federal Agencies:", agency_count)

assert network_count == 99
assert agency_count == 29

print("PASS: Network and Agency counts")


# COMMAND ----------

# Optional baseline reconciliation; independent reconstruction does not require old tables.
if spark.catalog.tableExists("workspace.cnde_silver.station"):
    # ============================================================
    # STEP 9 - Validate Station Lookup References
    # ============================================================

    rebuilt_links = (
        details.join(
            network_candidate, details.ev_network == network_candidate.network_code, "left"
        )
        .select("station_id", "network_id", F.col("federal_agency.id").alias("federal_agency_id"))
        .alias("r")
    )

    existing_links = (
        spark.table("workspace.cnde_silver.station")
        .select("station_id", "network_id", "federal_agency_id")
        .alias("e")
    )

    comparison = rebuilt_links.join(existing_links, on="station_id", how="full")

    mismatches = comparison.filter(
        ~F.col("r.network_id").eqNullSafe(F.col("e.network_id"))
        | ~F.col("r.federal_agency_id").eqNullSafe(F.col("e.federal_agency_id"))
    ).count()

    print("Station lookup ID mismatches:", mismatches)

    if mismatches == 0:
        print("PASS: Station references match Silver")
    else:
        print("REVIEW: Lookup mapping differs")
else:
    print("SKIP optional reference reconciliation: workspace.cnde_silver.station not available")

# COMMAND ----------


# ============================================================
# STEP 10 - Full Station Field Reconciliation
# Read-only: does not overwrite existing Silver tables
# ============================================================


source = spark.table("workspace.cnde_bronze.bronze_stations")

has_reference_station = spark.catalog.tableExists("workspace.cnde_silver.station")
existing = spark.table("workspace.cnde_silver.station") if has_reference_station else None


# Extract a field from the original station JSON
def get_raw(name):
    return F.get_json_object(F.col("raw_json"), f"$.{name}")


raw_fields = [
    "station_name",
    "fuel_type_code",
    "status_code",
    "access_code",
    "owner_type_code",
    "state",
    "street_address",
    "city",
    "zip",
    "latitude",
    "longitude",
    "facility_type",
    "maximum_vehicle_class",
    "open_date",
    "expected_date",
    "date_last_confirmed",
    "updated_at",
    "unverified",
    "restricted_access",
    "ev_workplace_charging",
    "access_days_time",
    "ev_pricing",
    "ev_network",
]

full = source.select(
    get_raw("id").cast("long").alias("station_id"),
    *[get_raw(c).alias(c) for c in raw_fields],
    get_raw("federal_agency.id").cast("long").alias("federal_agency_id"),
)

# Keep the 91,750 valid station IDs from earlier ETL
valid_ids = station_candidate.select("station_id").distinct()

full = full.join(valid_ids, "station_id", "left_semi")

# Part A ZIP normalization
zip_clean = F.regexp_replace(F.col("zip"), r"\.0$", "")

full = (
    full.withColumnRenamed("state", "state_code")
    .withColumn("zip", zip_clean)
    .withColumn(
        "zip",
        F.when(F.col("zip").rlike(r"^[0-9]{1,4}$"), F.lpad("zip", 5, "0")).otherwise(F.col("zip")),
    )
    .withColumn("open_date", F.to_date("open_date"))
    .withColumn("date_last_confirmed", F.to_date("date_last_confirmed"))
    .withColumn(
        "expected_date",
        F.when(F.col("status_code").isin("P", "T"), F.to_date("expected_date")).otherwise(
            F.lit(None).cast("date")
        ),
    )
    .withColumn("updated_at", F.try_to_timestamp("updated_at"))
)

# Apply the network IDs generated in Cell 8
full = full.join(
    network_candidate.select("network_code", "network_id"),
    full.ev_network == F.col("network_code"),
    "left",
)

# Manifest run ID + source number 1 (stations)
full = full.withColumn("loaded_run_id", F.lit(202611242315041).cast("long"))

# Align source-derived values with the existing schema
if has_reference_station:
    # Preserve exact historical types and column order for the existing benchmark.
    fields = existing.schema.fields
else:
    # Explicit source-derived schema allows an independent first run.
    # Values originate from Bronze JSON, not the old Silver snapshot.
    station_types = [
        ("station_id", "BIGINT"),
        ("station_name", "STRING"),
        ("fuel_type_code", "STRING"),
        ("status_code", "STRING"),
        ("access_code", "STRING"),
        ("owner_type_code", "STRING"),
        ("state_code", "STRING"),
        ("street_address", "STRING"),
        ("city", "STRING"),
        ("zip", "STRING"),
        ("latitude", "DOUBLE"),
        ("longitude", "DOUBLE"),
        ("facility_type", "STRING"),
        ("maximum_vehicle_class", "STRING"),
        ("open_date", "DATE"),
        ("expected_date", "DATE"),
        ("date_last_confirmed", "DATE"),
        ("updated_at", "TIMESTAMP"),
        ("unverified", "BOOLEAN"),
        ("restricted_access", "BOOLEAN"),
        ("ev_workplace_charging", "BOOLEAN"),
        ("access_days_time", "STRING"),
        ("ev_pricing", "STRING"),
        ("network_id", "BIGINT"),
        ("federal_agency_id", "BIGINT"),
        ("loaded_run_id", "BIGINT"),
    ]
    fields = spark.sql(
        "SELECT " + ", ".join(f"CAST(NULL AS {dtype}) AS `{name}`" for name, dtype in station_types)
    ).schema.fields
target_columns = [field.name for field in fields]

missing = set(target_columns) - set(full.columns)
assert not missing, f"Missing fields: {missing}"

candidate = full.select(
    *[F.col(field.name).cast(field.dataType).alias(field.name) for field in fields]
)

if has_reference_station:
    # Compare by primary key, field by field
    a = candidate.alias("a")
    b = existing.alias("b")

    joined = a.join(b, F.col("a.station_id") == F.col("b.station_id"), "full")

    checks = [
        F.sum(F.when(F.col("a.station_id").isNull(), 1).otherwise(0)).alias("only_existing"),
        F.sum(F.when(F.col("b.station_id").isNull(), 1).otherwise(0)).alias("only_rebuilt"),
    ]

    for col_name in target_columns:
        if col_name == "station_id":
            continue

        checks.append(
            F.sum(
                F.when(~F.col(f"a.`{col_name}`").eqNullSafe(F.col(f"b.`{col_name}`")), 1).otherwise(
                    0
                )
            ).alias(col_name)
        )

    results = joined.agg(*checks).first().asDict()

    print("FULL STATION RECONCILIATION")
    print("=" * 45)
    print("Compared columns:", len(target_columns))
    print("Rebuilt rows:", candidate.count())
    print("Existing rows:", existing.count())

    differences = {k: v for k, v in results.items() if v is not None and v > 0}

    if differences:
        print("\nFields requiring investigation:")
        for name, count in differences.items():
            print(f"  {name}: {count:,}")
    else:
        print("\nPASS: All Station fields match Silver")
else:
    print("SKIP optional full-station reconciliation: reference Silver not available")

# COMMAND ----------


# ============================================================
# STEP 11 - Materialize Rebuilt Silver Delta Tables
# ============================================================

REBUILT = "workspace.cnde_silver_rebuilt"

spark.sql(f"CREATE SCHEMA IF NOT EXISTS {REBUILT}")

refresh_silver_prices(silver_prices_rebuilt, REBUILT_PRICES)

# Use DataFrames generated in previous cells
datasets = [
    ("station", candidate, 91750),
    ("station_port", port_candidate, 93557),
    ("vehicle_registration", silver_rebuilt, 6120),
    ("station_connector", connector_candidate, 103852),
    ("station_relation", relation_candidate, 1088),
]

print("MATERIALIZING SILVER DELTA TABLES")
print("=" * 50)

for name, df, expected in datasets:
    full_name = f"{REBUILT}.{name}"

    # Validate before writing
    actual = df.count()

    assert actual == expected, f"{name}: expected {expected}, got {actual}"

    # Avoid duplicate inserts on reruns
    if spark.catalog.tableExists(full_name):
        print(f"EXISTS: {name}")
    else:
        (df.write.format("delta").mode("append").saveAsTable(full_name))
        print(f"CREATED: {name}")

    saved_count = spark.table(full_name).count()

    assert saved_count == expected, f"Saved row count mismatch: {name}"

    print(f"  Validated: {saved_count:,} rows")

print("\nSILVER MATERIALIZATION COMPLETED")
print("Existing cnde_silver and cnde_gold unchanged.")


# COMMAND ----------


# ============================================================
# STEP 12 - Materialize Lookup Tables
# ============================================================


TARGET = "workspace.cnde_silver_rebuilt"

# Rebuild EV Network lookup
# network_candidate and details were created in Cell 8.

network_web = (
    details.filter(F.col("ev_network").isNotNull())
    .groupBy("ev_network")
    .agg(
        F.min("ev_network_web").alias("network_web"),
        F.countDistinct("ev_network_web").alias("web_variants"),
    )
)

# Report conflicting website values, if any
conflicts = network_web.filter(F.col("web_variants") > 1).count()

print("Networks with multiple website values:", conflicts)

network_final = network_candidate.join(
    network_web, network_candidate.network_code == network_web.ev_network, "left"
).select("network_id", "network_code", "network_web")

agency_final = agency_candidate.select("agency_id", "agency_code", "agency_name")


def save_lookup(name, df, expected):
    table = f"{TARGET}.{name}"

    assert df.count() == expected

    if not spark.catalog.tableExists(table):
        (df.write.format("delta").mode("append").saveAsTable(table))
        print("CREATED:", table)
    else:
        print("EXISTS:", table)

    actual = spark.table(table).count()
    assert actual == expected

    print(f"PASS: {name} = {actual:,} rows")


save_lookup("ev_network", network_final, 99)
save_lookup("federal_agency", agency_final, 29)

print("\nLOOKUP MATERIALIZATION COMPLETED")


# COMMAND ----------


# ============================================================
# STEP 13 - Final Silver Data Quality Validation
# ============================================================


BASE = "workspace.cnde_silver_rebuilt"

specs = {
    "station": (91750, ["station_id"]),
    "station_port": (93557, ["station_id", "level_code"]),
    "vehicle_registration": (6120, ["state_code", "year", "fuel_type_id"]),
    "electricity_price": (PRICE_ROW_COUNT, PRICE_KEYS),
    "station_connector": (103852, ["station_id", "connector_code"]),
    "station_relation": (1088, ["station_id", "related_station_id"]),
    "ev_network": (99, ["network_id"]),
    "federal_agency": (29, ["agency_id"]),
}

failures = []

print("SILVER DATA QUALITY VALIDATION")
print("=" * 60)

for name, (expected, keys) in specs.items():
    df = spark.table(f"{BASE}.{name}")

    rows = df.count()
    unique_keys = df.select(*keys).distinct().count()

    null_condition = reduce(or_, [F.col(k).isNull() for k in keys])
    null_keys = df.filter(null_condition).count()

    passed = rows == expected and unique_keys == rows and null_keys == 0

    status = "PASS" if passed else "FAIL"

    print(f"{name}: {status} | rows={rows:,} | unique_keys={unique_keys:,} | null_keys={null_keys}")

    if not passed:
        failures.append(name)


# ============================================================
# Referential Integrity
# ============================================================

station = spark.table(f"{BASE}.station")
station_ids = station.select("station_id").distinct()

checks = {}

# Port references
port = spark.table(f"{BASE}.station_port")

checks["orphan_ports"] = port.join(station_ids, "station_id", "left_anti").count()

# Connector references
connector = spark.table(f"{BASE}.station_connector")

checks["orphan_connectors"] = connector.join(station_ids, "station_id", "left_anti").count()

# Station relation references
relation = spark.table(f"{BASE}.station_relation")

checks["orphan_relation_source"] = relation.join(station_ids, "station_id", "left_anti").count()

related_ids = station_ids.select(F.col("station_id").alias("related_station_id"))

checks["orphan_relation_target"] = relation.join(
    related_ids, "related_station_id", "left_anti"
).count()

# Network references
network = spark.table(f"{BASE}.ev_network")

checks["orphan_network_id"] = (
    station.filter(F.col("network_id").isNotNull())
    .join(network.select("network_id"), "network_id", "left_anti")
    .count()
)

# Federal agency references
agency = spark.table(f"{BASE}.federal_agency")

checks["orphan_agency_id"] = (
    station.filter(F.col("federal_agency_id").isNotNull())
    .join(
        agency.select(F.col("agency_id").alias("federal_agency_id")),
        "federal_agency_id",
        "left_anti",
    )
    .count()
)

print("\nREFERENTIAL INTEGRITY")
print("=" * 60)

for name, count in checks.items():
    status = "PASS" if count == 0 else "FAIL"
    print(f"{name}: {count} - {status}")

    if count != 0:
        failures.append(name)


# ============================================================
# Final Result
# ============================================================

print("\n" + "=" * 60)

if failures:
    print("VALIDATION FAILED:", failures)
    raise AssertionError("Silver data quality checks failed")
else:
    print("ALL SILVER DATA QUALITY CHECKS PASSED")
