# Databricks notebook source
# MAGIC %md
# MAGIC # Part C station supply refresh
# MAGIC
# MAGIC Import this source notebook under Scripts/databricks in the CNDE-Final-Project Git folder on c/fix-com at 3cbfb2e.
# MAGIC Attach Python serverless compute (Standard environment 5). Set **repo_root** to the absolute /Workspace Git folder path if it is not found automatically.
# MAGIC Use **Run all** with **publish=false** for a read-only preflight. After it passes, set **publish=true** and use **Run all** to revalidate and publish.
# MAGIC The notebook refreshes Bronze stations, the six station-related tables in each Silver schema, and both Gold marts.
# MAGIC It reads the existing electricity prices and registrations when running the current Gold SQL.
# MAGIC All eight input names are declared below. Save the printed Delta checkpoint and the published checks as run evidence. See the Part C handoff for recovery.

# COMMAND ----------

import gzip
import hashlib
import json
import sys
from collections import defaultdict
from importlib import import_module
from pathlib import Path

from pyspark.sql import functions as F

dbutils.widgets.text("repo_root", "")
dbutils.widgets.dropdown("publish", "false", ["false", "true"])
publish = dbutils.widgets.get("publish") == "true"
preflight_passed = False
versions_before = None

# Serverless does not guarantee the working directory. Use an explicit workspace path
# or the absolute Git root Databricks added to Python's import path.
root = dbutils.widgets.get("repo_root").strip()
roots = [Path(root)] if root else [Path(entry) for entry in sys.path if Path(entry).is_absolute()]
repo = next(
    (
        path
        for path in roots
        if path.is_absolute()
        and (path / "Scripts/common/cleaning.py").is_file()
        and (path / "Scripts/common/reference.py").is_file()
        and (path / "Scripts/databricks/03_gold_gap_score.sql").is_file()
        and (path / "Scripts/databricks/04_gold_end_to_end_test.sql").is_file()
    ),
    None,
)
if repo is None:
    raise FileNotFoundError(
        "Set repo_root to the absolute /Workspace path of the c/fix-com Git folder "
        "that contains Scripts/common and the existing Gold SQL files."
    )

sys.path.insert(0, str(repo))
station_cleaning = import_module("Scripts.common.cleaning")

VOLUME = Path("/Volumes/workspace/cnde_bronze/raw_files")
RAW = VOLUME / "raw_2026-11-30_afdc_stations_stations.json.gz"
BENCHMARK = VOLUME / "reconciliation_oltp_2026-12-06.csv"
BENCHMARK_SHA256 = "c9e649f448fba14594b3ed013dc2730cd143f46cb8f07363231a101e0f025e5a"
STATION_RUN_ID = 202612010004271
BRONZE = "workspace.cnde_bronze.bronze_stations"
ORIGINAL = "workspace.cnde_silver"
REBUILT = "workspace.cnde_silver_rebuilt"
STATION_TABLES = {
    "station": (92141, ["station_id"]),
    "station_port": (93953, ["station_id", "level_code"]),
    "station_connector": (104279, ["station_id", "connector_code"]),
    "station_relation": (1088, ["station_id", "related_station_id"]),
    "ev_network": (99, ["network_id"]),
    "federal_agency": (29, ["agency_id"]),
}
GOLD_SCRIPTS = {
    ORIGINAL: ("03_gold_gap_score.sql", "workspace.cnde_gold.state_gap_score"),
    REBUILT: ("04_gold_end_to_end_test.sql", "workspace.cnde_gold.state_gap_score_rebuilt"),
}
MYSQL_TYPES = {
    "state_code": "string",
    "state_name": "string",
    "total_stations": "bigint",
    "gap_universe_stations": "bigint",
    "public_l2_ports": "bigint",
    "public_dcfc_ports": "bigint",
    "plug_in_evs": "bigint",
    "ev_year": "int",
    "com_price_12m_cents": "decimal(12,4)",
    "res_price_12m_cents": "decimal(12,4)",
    "com_price_from": "date",
    "com_price_to": "date",
    "res_price_from": "date",
    "res_price_to": "date",
}
CLEAN_FILES = {name: VOLUME / f"clean_2026-12-06_{name}.csv" for name in STATION_TABLES}

spark.conf.set("spark.sql.session.timeZone", "UTC")

missing = [path.name for path in (RAW, BENCHMARK, *CLEAN_FILES.values()) if not path.is_file()]
if missing:
    raise FileNotFoundError(f"Missing staged files in {VOLUME}: {missing}")
if hashlib.sha256(BENCHMARK.read_bytes()).hexdigest() != BENCHMARK_SHA256:
    raise ValueError("The staged MySQL CSV differs from the pinned b/commercial-prices export.")


# COMMAND ----------


def read_csv(path):
    return (
        spark.read.option("header", "true")
        .option("multiLine", "true")
        .option("escape", '"')
        .option("mode", "FAILFAST")
        .csv(str(path))
    )


def align(df, schema):
    if set(df.columns) != set(schema.names):
        raise ValueError(f"Unexpected columns: {df.columns}. Expected: {schema.names}")
    return df.select(
        *[F.col(field.name).cast(field.dataType).alias(field.name) for field in schema]
    )


def assert_keys(label, df, row_count, keys):
    invalid_key = F.col(keys[0]).isNull()
    for key in keys[1:]:
        invalid_key = invalid_key | F.col(key).isNull()
    stats = df.agg(
        F.count("*").alias("rows"),
        F.countDistinct(*keys).alias("distinct_keys"),
        F.count(F.when(invalid_key, 1)).alias("null_keys"),
    ).first()
    if (stats.rows, stats.distinct_keys, stats.null_keys) != (row_count, row_count, 0):
        raise ValueError(f"{label}: {stats.asDict()}, expected {row_count:,} unique non-null keys")
    print(f"{label}: {row_count:,} rows with unique non-null keys")


def report_mysql_differences(actual, benchmark):
    actual_by_state = defaultdict(list)
    mysql_by_state = defaultdict(list)
    for row in actual.collect():
        actual_by_state[row.state_code].append(row.asDict())
    for row in benchmark.collect():
        mysql_by_state[row.state_code].append(row.asDict())
    for state_code in sorted(actual_by_state.keys() | mysql_by_state.keys(), key=str):
        actual_rows = actual_by_state[state_code]
        mysql_rows = mysql_by_state[state_code]
        if len(actual_rows) != 1 or len(mysql_rows) != 1:
            print(
                f"{state_code!r} state_code: Databricks rows={len(actual_rows)}, MySQL rows={len(mysql_rows)}"
            )
            continue
        actual_row, mysql_row = actual_rows[0], mysql_rows[0]
        for field in MYSQL_TYPES:
            if actual_row[field] != mysql_row[field]:
                print(
                    f"{state_code} {field}: Databricks={actual_row[field]!r}, MySQL={mysql_row[field]!r}"
                )


def reconcile(label, left, right, *, require_match=True, report_differences=None):
    only_left = left.exceptAll(right)
    only_right = right.exceptAll(left)
    counts = (only_left.count(), only_right.count())
    print(f"{label}: left only={counts[0]:,}, right only={counts[1]:,}")
    if counts != (0, 0):
        if report_differences is None:
            only_left.show(5, truncate=False)
            only_right.show(5, truncate=False)
        else:
            report_differences(left, right)
        if require_match:
            raise ValueError(f"{label} returned differences")


# Check the Bronze candidate using the same JSON representation as the existing ingestion.
stations_document = spark.read.option("multiLine", "true").json(str(RAW))
bronze = stations_document.select(F.explode("fuel_stations").alias("station")).select(
    F.col("station.id").cast("string").alias("raw_station_id"),
    F.to_json("station").alias("raw_json"),
)
assert_keys("Bronze candidate", bronze, 92166, ["raw_station_id"])
bronze = align(
    bronze.withColumn("_source_path", F.lit(str(RAW)))
    .withColumn("_batch_date", F.lit("2026-11-30"))
    .withColumn("_ingested_at", F.current_timestamp()),
    spark.table(BRONZE).schema,
)

# Independently build rebuilt Silver from the same dated raw source with the repository's
# shared station cleaner. Original Silver derives from the six dated clean CSVs.
with gzip.open(RAW, mode="rt", encoding="utf-8") as handle:
    raw_stations = json.load(handle)["fuel_stations"]
log = station_cleaning.ExclusionLog()
cleaned = station_cleaning.clean_stations(raw_stations, log, STATION_RUN_ID)
del raw_stations
print(log.to_frame().to_string(index=False))

original = {}
rebuilt = {}
for name, (expected, keys) in STATION_TABLES.items():
    rebuilt_schema = spark.table(f"{REBUILT}.{name}").schema
    original_table = f"{ORIGINAL}.{name}"
    original_schema = (
        spark.table(original_table).schema
        if spark.catalog.tableExists(original_table)
        else rebuilt_schema
    )
    original[name] = align(read_csv(CLEAN_FILES[name]), original_schema)

    frame = cleaned.pop(name)
    # Match CSV empty-field semantics while retaining ZIPs and full price-independent station values.
    rows = [
        tuple(value if value != "" else None for value in row)
        for row in frame.astype("string").to_numpy(dtype=object, na_value=None)
    ]
    string_schema = ", ".join(f"{column} STRING" for column in frame.columns)
    rebuilt[name] = align(spark.createDataFrame(rows, schema=string_schema), rebuilt_schema)

    assert_keys(f"Original {name} candidate", original[name], expected, keys)
    assert_keys(f"Rebuilt {name} candidate", rebuilt[name], expected, keys)
    reconcile(name, rebuilt[name], align(original[name], rebuilt_schema))

if original["station"].filter(~F.col("loaded_run_id").eqNullSafe(STATION_RUN_ID)).count():
    raise ValueError(f"Station clean CSV must carry run ID {STATION_RUN_ID}")

references = [
    ("station_port", "station_id", "station", "station_id"),
    ("station_connector", "station_id", "station", "station_id"),
    ("station_relation", "station_id", "station", "station_id"),
    ("station_relation", "related_station_id", "station", "station_id"),
    ("station", "network_id", "ev_network", "network_id"),
    ("station", "federal_agency_id", "federal_agency", "agency_id"),
]
for child, fk, parent, pk in references:
    target = rebuilt[parent].select(F.col(pk).alias(fk))
    missing_refs = (
        rebuilt[child].select(fk).where(F.col(fk).isNotNull()).join(target, fk, "left_anti")
    )
    if missing_refs.take(1):
        raise ValueError(f"{child}.{fk} contains references absent from {parent}.{pk}")

# COMMAND ----------

mysql_csv = read_csv(BENCHMARK)
if list(MYSQL_TYPES) != mysql_csv.columns:
    raise ValueError(f"Unexpected MySQL CSV header: {mysql_csv.columns}")
mysql = mysql_csv.select(
    *[F.col(name).cast(dtype).alias(name) for name, dtype in MYSQL_TYPES.items()]
)
assert_keys("MySQL reconciliation export", mysql, 51, ["state_code"])


def gold_ddl(schema):
    script_name, target = GOLD_SCRIPTS[schema]
    source = (repo / "Scripts/databricks" / script_name).read_text(encoding="utf-8")
    statement, _, _ = source.partition(";")
    if f"CREATE OR REPLACE TABLE {target}" not in statement:
        raise ValueError(f"Unexpected Gold table declaration in {script_name}")
    return statement


def gold_preview(schema, stations, ports):
    suffix = schema.rsplit(".", 1)[-1]
    station_view = f"station_refresh_{suffix}"
    port_view = f"station_port_refresh_{suffix}"
    stations.createOrReplaceTempView(station_view)
    ports.createOrReplaceTempView(port_view)
    _, marker, query = gold_ddl(schema).partition("\nAS\n")
    station_reference = f"{schema}.station s"
    port_reference = f"{schema}.station_port p"
    if not marker or station_reference not in query or port_reference not in query:
        raise ValueError(f"Expected Gold station inputs for {schema}")
    return spark.sql(
        query.replace(station_reference, f"{station_view} s").replace(
            port_reference, f"{port_view} p"
        )
    )


def check_gold(label, schema, gold, stations):
    # Match the export's 14 columns. The MySQL export reports L2 and DCFC separately.
    station_counts = stations.groupBy("state_code").agg(F.count("*").alias("total_stations"))
    last_month = (
        spark.table(f"{schema}.electricity_price")
        .where(F.col("sector_id").isin("COM", "RES"))
        .agg(F.max("period_month").alias("price_to"))
    )
    metrics = (
        gold.join(station_counts, "state_code", "left")
        .crossJoin(last_month)
        .withColumn("total_stations", F.coalesce("total_stations", F.lit(0)))
        .withColumnRenamed("operational_public_stations", "gap_universe_stations")
        .withColumn("public_l2_ports", F.col("public_ports") - F.col("dcfc_ports"))
        .withColumnRenamed("dcfc_ports", "public_dcfc_ports")
        .withColumnRenamed("evs_2025", "plug_in_evs")
        .withColumn("ev_year", F.lit(2025))  # The existing Gold output uses evs_2025.
        .withColumn("com_price_to", F.col("price_to"))
        .withColumn("res_price_to", F.col("price_to"))
        .withColumn("com_price_from", F.add_months("price_to", -11))
        .withColumn("res_price_from", F.add_months("price_to", -11))
        .select(*[F.col(name).cast(dtype).alias(name) for name, dtype in MYSQL_TYPES.items()])
    )
    reconcile(
        f"{label} all 14 fields vs MySQL CSV",
        metrics,
        mysql,
        require_match=True,
        report_differences=report_mysql_differences,
    )
    assert_keys(label, gold, 51, ["state_code"])
    invalid = gold.where(
        F.col("gap_score_com").isNull()
        | F.col("gap_score_res").isNull()
        | ~F.col("gap_score").eqNullSafe(F.col("gap_score_com"))
        | ~F.col("com_months_with_price").eqNullSafe(12)
        | ~F.col("res_months_with_price").eqNullSafe(12)
    ).count()
    if invalid:
        raise ValueError(f"{label}: {invalid} incomplete or inconsistent score rows")


preflight_passed = False
versions_before = None
previews = {}
for schema, tables in ((ORIGINAL, original), (REBUILT, rebuilt)):
    preview = gold_preview(schema, tables["station"], tables["station_port"])
    check_gold(f"{schema} Gold preview", schema, preview, tables["station"])
    previews[schema] = preview
reconcile("Gold previews", previews[REBUILT], previews[ORIGINAL])
preflight_passed = True

# COMMAND ----------

station_writes = {BRONZE: bronze}
for schema, tables in ((ORIGINAL, original), (REBUILT, rebuilt)):
    for name in (
        "ev_network",
        "federal_agency",
        "station",
        "station_port",
        "station_connector",
        "station_relation",
    ):
        station_writes[f"{schema}.{name}"] = tables[name]


def delta_version(table):
    if spark.catalog.tableExists(table):
        return spark.sql(f"DESCRIBE HISTORY {table} LIMIT 1").select("version").first()["version"]
    return None


if publish:
    if not preflight_passed:
        raise RuntimeError("Run all notebook cells and pass preflight before publishing.")
    targets = [*station_writes, *(target for _, target in GOLD_SCRIPTS.values())]
    versions_before = {table: delta_version(table) for table in targets}
    print("Pre-publication Delta checkpoint (null means table absent):", flush=True)
    print(json.dumps(versions_before, indent=2), flush=True)

# COMMAND ----------

if publish:
    # Consume the successful preflight so restarting at this cell cannot retry a partial publication.
    if not preflight_passed or versions_before is None:
        raise RuntimeError(
            "Use Run all to take a new checkpoint and repeat preflight before publishing."
        )
    preflight_passed = False

    for table, candidate in station_writes.items():
        if delta_version(table) != versions_before[table]:
            raise RuntimeError(
                f"{table} changed after the checkpoint. See the handoff recovery instructions."
            )
        print(f"Publishing {table}", flush=True)
        candidate.createOrReplaceTempView("station_refresh_write")
        if versions_before[table] is None:
            spark.sql(f"CREATE TABLE {table} USING DELTA AS SELECT * FROM station_refresh_write")
        else:
            # Replace the data while preserving the existing table and its Delta history.
            spark.sql(f"INSERT OVERWRITE TABLE {table} SELECT * FROM station_refresh_write")
        saved = spark.table(table)
        if table == BRONZE:
            reconcile(
                f"Published {table}", saved.drop("_ingested_at"), candidate.drop("_ingested_at")
            )
        else:
            reconcile(f"Published {table}", saved, candidate)

    for schema, (_, table) in GOLD_SCRIPTS.items():
        if delta_version(table) != versions_before[table]:
            raise RuntimeError(
                f"{table} changed after the checkpoint. See the handoff recovery instructions."
            )
        print(f"Publishing {table}", flush=True)
        spark.sql(gold_ddl(schema))

    gold_tables = {schema: spark.table(target) for schema, (_, target) in GOLD_SCRIPTS.items()}
    for schema, gold in gold_tables.items():
        check_gold(f"{schema} published Gold", schema, gold, spark.table(f"{schema}.station"))
    reconcile("Published Gold marts", gold_tables[REBUILT], gold_tables[ORIGINAL])
    display(
        gold_tables[REBUILT]
        .where((F.col("rank_com") <= 5) | (F.col("rank_res") <= 5))
        .select(
            "state_code", "gap_score_com", "gap_score_res", "rank_com", "rank_res", "robust_top5"
        )
        .orderBy("rank_com")
    )
    print("Station supply refresh and published-table reconciliation completed.")
else:
    print("Station supply preview checks completed. Set publish=true to apply the refresh.")
