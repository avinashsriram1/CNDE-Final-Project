"""Preflight: check a downloaded clean/ snapshot against the MySQL schema before importing.

Catches, before anything touches Cloud SQL, what would make 03_load.sql stop:
header or column-order drift, Windows line endings, values longer than the DDL allows,
codes with no lookup row, and out-of-range numbers. Standard library only.

Usage (Cloud Shell, repo root):
    mkdir -p /tmp/snap
    gcloud storage cp "gs://cnde-ev-raw-group3/clean/2026-12-06/*.csv" /tmp/snap/
    python3 Scripts/load/preflight_clean_csv.py /tmp/snap
"""

import csv
import sys
from pathlib import Path

csv.field_size_limit(10**8)

# Column order must match Scripts/sql/02_staging.sql (the import loads by position).
HEADERS = {
    "station_status": "status_code,description",
    "access_type": "access_code,description",
    "owner_type": "owner_type_code,description",
    "charging_level": "level_code,description,counts_as_public_supply",
    "connector_type": "connector_code,description",
    "vehicle_fuel_type": "fuel_type_id,fuel_name,is_plug_in",
    "energy_sector": "sector_id,sector_name",
    "census_division": "division_code,division_name",
    "state": "state_code,state_name,division_code",
    "ingestion_run": "run_id,source,snapshot_date,file_uri,file_hash,row_count,"
    "started_at,finished_at,status",
    "ev_network": "network_id,network_code,network_web",
    "federal_agency": "agency_id,agency_code,agency_name",
    "station": "station_id,station_name,fuel_type_code,status_code,access_code,"
    "owner_type_code,network_id,federal_agency_id,state_code,street_address,city,zip,"
    "latitude,longitude,facility_type,maximum_vehicle_class,open_date,expected_date,"
    "date_last_confirmed,updated_at,unverified,restricted_access,ev_workplace_charging,"
    "access_days_time,ev_pricing,loaded_run_id",
    "station_port": "station_id,level_code,port_count",
    "station_connector": "station_id,connector_code",
    "station_relation": "station_id,related_station_id",
    "vehicle_registration": "state_code,year,fuel_type_id,vehicle_count,loaded_run_id",
    "electricity_price": "state_code,period_month,sector_id,price_cents_kwh,loaded_run_id",
    "exclusion_log": "table,rule,rows_excluded",
}

# Max lengths from Scripts/sql/01_ddl.sql (only columns with a VARCHAR/CHAR limit).
MAX_LEN = {
    "station_status": {"status_code": 1, "description": 50},
    "access_type": {"access_code": 10, "description": 50},
    "owner_type": {"owner_type_code": 2, "description": 50},
    "charging_level": {"level_code": 4, "description": 50},
    "connector_type": {"connector_code": 20, "description": 100},
    "vehicle_fuel_type": {"fuel_name": 50},
    "energy_sector": {"sector_id": 3, "sector_name": 30},
    "census_division": {"division_code": 4, "division_name": 30},
    "state": {"state_code": 2, "state_name": 50},
    "ingestion_run": {"source": 30, "file_uri": 500, "file_hash": 64, "status": 10},
    "ev_network": {"network_code": 50, "network_web": 500},
    "federal_agency": {"agency_code": 20, "agency_name": 150},
    "station": {
        "station_name": 255,
        "fuel_type_code": 4,
        "street_address": 255,
        "city": 100,
        "zip": 10,
        "facility_type": 30,
        "maximum_vehicle_class": 2,
    },
}

# (data table, column) -> (lookup table, column): every non-empty value must exist.
CODES = [
    ("station", "status_code", "station_status", "status_code"),
    ("station", "access_code", "access_type", "access_code"),
    ("station", "owner_type_code", "owner_type", "owner_type_code"),
    ("station", "state_code", "state", "state_code"),
    ("station", "network_id", "ev_network", "network_id"),
    ("station", "federal_agency_id", "federal_agency", "agency_id"),
    ("station", "loaded_run_id", "ingestion_run", "run_id"),
    ("station_port", "level_code", "charging_level", "level_code"),
    ("station_port", "station_id", "station", "station_id"),
    ("station_connector", "connector_code", "connector_type", "connector_code"),
    ("station_connector", "station_id", "station", "station_id"),
    ("station_relation", "related_station_id", "station", "station_id"),
    ("state", "division_code", "census_division", "division_code"),
    ("vehicle_registration", "state_code", "state", "state_code"),
    ("vehicle_registration", "fuel_type_id", "vehicle_fuel_type", "fuel_type_id"),
    ("vehicle_registration", "loaded_run_id", "ingestion_run", "run_id"),
    ("electricity_price", "state_code", "state", "state_code"),
    ("electricity_price", "sector_id", "energy_sector", "sector_id"),
    ("electricity_price", "loaded_run_id", "ingestion_run", "run_id"),
]


def read(folder, name):
    raw = (Path(folder) / f"{name}.csv").read_bytes()
    text = raw.decode("utf-8")  # fails loudly on a non-UTF-8 file
    return raw, list(csv.DictReader(text.splitlines(keepends=True)))


def main(folder):
    problems, data = [], {}
    for name, expected in HEADERS.items():
        path = Path(folder) / f"{name}.csv"
        if not path.exists():
            problems.append(f"{name}.csv: missing")
            continue
        raw, rows = read(folder, name)
        first = raw.split(b"\n", 1)[0]
        if first.endswith(b"\r"):
            problems.append(f"{name}.csv: Windows (CRLF) line endings")
        if first.decode("utf-8").strip() != expected:
            problems.append(f"{name}.csv: header differs\n    got:      {first.decode()}"
                            f"\n    expected: {expected}")  # fmt: skip
        data[name] = rows
        print(f"  {name:22s} {len(rows):>9,} rows")

    for table, limits in MAX_LEN.items():
        for col, limit in limits.items():
            longest = max((len(r[col]) for r in data.get(table, [])), default=0)
            if longest > limit:
                problems.append(f"{table}.{col}: longest value {longest} > VARCHAR({limit})")

    for table, col, lookup, lcol in CODES:
        known = {r[lcol] for r in data.get(lookup, [])}
        unknown = {r[col] for r in data.get(table, []) if r[col]} - known
        if unknown:
            sample = sorted(unknown)[:5]
            problems.append(f"{table}.{col}: {len(unknown)} value(s) not in {lookup}: {sample}")

    st = data.get("station", [])
    checks = [
        ("station.fuel_type_code is ELEC", all(r["fuel_type_code"] == "ELEC" for r in st)),
        ("station.unverified is never empty", all(r["unverified"] for r in st)),
        (
            "station.maximum_vehicle_class in LD/MD/HD",
            all(r["maximum_vehicle_class"] in ("", "LD", "MD", "HD") for r in st),
        ),
        (
            "station.expected_date only on P/T",
            all(not r["expected_date"] or r["status_code"] in ("P", "T") for r in st),
        ),
        (
            "station coordinates in range",
            all(
                (not r["latitude"] or -90 <= float(r["latitude"]) <= 90)
                and (not r["longitude"] or -180 <= float(r["longitude"]) <= 180)
                for r in st
            ),
        ),
        (
            "station_port.port_count 1..65535",
            all(0 < int(r["port_count"]) <= 65535 for r in data.get("station_port", [])),
        ),
        (
            "electricity_price 0 < price <= 100",
            all(0 < float(r["price_cents_kwh"]) <= 100 for r in data.get("electricity_price", [])),
        ),
        (
            "vehicle_registration.year >= 2016",
            all(int(r["year"]) >= 2016 for r in data.get("vehicle_registration", [])),
        ),
        ("51 states", len(data.get("state", [])) == 51),
    ]
    problems += [f"rule failed: {name}" for name, ok in checks if not ok]

    print()
    if problems:
        print(f"PREFLIGHT FAILED ({len(problems)}):")
        for p in problems:
            print(f"  - {p}")
        return 1
    print("PREFLIGHT PASSED: headers, lengths, codes and ranges all fit the schema.")
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    sys.exit(main(sys.argv[1]))
