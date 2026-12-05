#!/usr/bin/env python3
"""Build small fixture CSVs from a clean snapshot (T1-1).

Reads the 19 clean CSVs from a downloaded snapshot and writes small versions
with the same file names and headers to Scripts/tests/fixtures/clean/.

What is kept:
  * every row of the lookup tables, state (all 51), ingestion_run,
    exclusion_log and vehicle_registration (the "51 states x 12 fuels"
    check needs every row)
  * about N stations, chosen so every state, every status (E, P, T), every
    access code (public / private) and every status x access combination
    appears, plus a few related station pairs and stations with an agency
  * only the ports, connectors, relations (both ends sampled), networks and
    federal agencies of those stations
  * electricity prices for the last 12 months in the snapshot only

Usage (Cloud Shell, from the repo root):
  mkdir -p /tmp/snap
  gcloud storage cp "gs://cnde-ev-raw-group3/clean/2026-11-26/*.csv" /tmp/snap/
  python3 Scripts/tests/make_fixtures.py --src /tmp/snap
"""

from __future__ import annotations

import argparse
import csv
import random
import sys
from collections import defaultdict
from pathlib import Path

csv.field_size_limit(sys.maxsize)

FILES = [
    "access_type",
    "census_division",
    "charging_level",
    "connector_type",
    "electricity_price",
    "energy_sector",
    "ev_network",
    "exclusion_log",
    "federal_agency",
    "ingestion_run",
    "owner_type",
    "state",
    "station",
    "station_connector",
    "station_port",
    "station_relation",
    "station_status",
    "vehicle_fuel_type",
    "vehicle_registration",
]

# Copied whole.
KEEP_ALL = {
    "access_type",
    "census_division",
    "charging_level",
    "connector_type",
    "energy_sector",
    "exclusion_log",
    "ingestion_run",
    "owner_type",
    "state",
    "station_status",
    "vehicle_fuel_type",
    "vehicle_registration",
}

PRICE_MONTHS = 12
MAX_TOTAL_BYTES = 1_000_000


def read_csv(path: Path) -> tuple[list[str], list[list[str]]]:
    with path.open(newline="", encoding="utf-8") as f:
        reader = csv.reader(f)
        header = next(reader)
        rows = list(reader)
    return header, rows


def write_csv(path: Path, header: list[str], rows: list[list[str]]) -> None:
    with path.open("w", newline="", encoding="utf-8") as f:
        writer = csv.writer(f, lineterminator="\n")
        writer.writerow(header)
        writer.writerows(rows)


def col(header: list[str], name: str, table: str) -> int:
    try:
        return header.index(name)
    except ValueError:
        sys.exit(f"ERROR: column '{name}' not found in {table}.csv (header: {header})")


def sample_stations(header, rows, n, rng, relation_rows, rel_header):
    sid = col(header, "station_id", "station")
    state = col(header, "state_code", "station")
    status = col(header, "status_code", "station")
    access = col(header, "access_code", "station")
    agency = col(header, "federal_agency_id", "station")

    by_id = {r[sid]: r for r in rows}
    chosen: set[str] = set()

    def pick(candidates, k=1):
        free = [r for r in candidates if r[sid] not in chosen]
        for r in rng.sample(free, min(k, len(free))):
            chosen.add(r[sid])

    # 1. A few related pairs, so station_relation is not empty in the fixtures.
    a = col(rel_header, "station_id", "station_relation")
    b = col(rel_header, "related_station_id", "station_relation")
    pairs = [r for r in relation_rows if r[a] in by_id and r[b] in by_id]
    for r in rng.sample(pairs, min(5, len(pairs))):
        chosen.update((r[a], r[b]))

    # 2. Cover every state, status, access code and status x access combination.
    groups: dict[tuple, list] = defaultdict(list)
    for r in rows:
        groups[("state", r[state])].append(r)
        groups[("status", r[status])].append(r)
        groups[("access", r[access])].append(r)
        groups[("status_access", r[status], r[access])].append(r)
    for key in sorted(groups):
        members = groups[key]
        if not any(r[sid] in chosen for r in members):
            pick(members)

    # 3. A few stations with a federal agency, so federal_agency is not empty.
    with_agency = [r for r in rows if r[agency].strip()]
    have = sum(1 for s in chosen if by_id[s][agency].strip())
    if have < 3:
        pick(with_agency, 3 - have)

    # 4. Fill up to n at random.
    if len(chosen) < n:
        pick(rows, n - len(chosen))

    return chosen


def main() -> None:
    repo_root = Path(__file__).resolve().parents[2]
    p = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    p.add_argument("--src", type=Path, required=True, help="folder with the 19 snapshot CSVs")
    p.add_argument("--out", type=Path, default=repo_root / "Scripts/tests/fixtures/clean")
    p.add_argument("--stations", type=int, default=200, help="target station count (default 200)")
    p.add_argument(
        "--seed", type=int, default=42, help="random seed, so reruns give the same fixtures"
    )
    args = p.parse_args()

    missing = [f for f in FILES if not (args.src / f"{f}.csv").exists()]
    if missing:
        sys.exit(f"ERROR: missing in {args.src}: {', '.join(m + '.csv' for m in missing)}")

    data = {name: read_csv(args.src / f"{name}.csv") for name in FILES}
    out: dict[str, tuple[list[str], list[list[str]]]] = {}
    rng = random.Random(args.seed)

    for name in KEEP_ALL:
        out[name] = data[name]

    # Stations
    st_h, st_rows = data["station"]
    rel_h, rel_rows = data["station_relation"]
    chosen = sample_stations(st_h, st_rows, args.stations, rng, rel_rows, rel_h)
    sid = col(st_h, "station_id", "station")
    stations = [r for r in st_rows if r[sid] in chosen]  # original order
    out["station"] = (st_h, stations)

    # Child tables of station
    for name in ("station_port", "station_connector"):
        h, rows = data[name]
        i = col(h, "station_id", name)
        out[name] = (h, [r for r in rows if r[i] in chosen])

    a = col(rel_h, "station_id", "station_relation")
    b = col(rel_h, "related_station_id", "station_relation")
    out["station_relation"] = (rel_h, [r for r in rel_rows if r[a] in chosen and r[b] in chosen])

    # Networks and agencies used by the sampled stations
    for name, st_col, own_col in (
        ("ev_network", "network_id", "network_id"),
        ("federal_agency", "federal_agency_id", "agency_id"),
    ):
        used = {r[col(st_h, st_col, "station")] for r in stations}
        h, rows = data[name]
        i = col(h, own_col, name)
        out[name] = (h, [r for r in rows if r[i] in used])

    # Electricity prices: last 12 months present in the snapshot
    pr_h, pr_rows = data["electricity_price"]
    m = col(pr_h, "period_month", "electricity_price")
    months = sorted({r[m] for r in pr_rows})[-PRICE_MONTHS:]
    keep_months = set(months)
    out["electricity_price"] = (pr_h, [r for r in pr_rows if r[m] in keep_months])

    # Write
    args.out.mkdir(parents=True, exist_ok=True)
    total = 0
    print(f"{'file':<26}{'rows':>8}{'bytes':>10}")
    for name in FILES:
        h, rows = out[name]
        path = args.out / f"{name}.csv"
        write_csv(path, h, rows)
        size = path.stat().st_size
        total += size
        print(f"{name + '.csv':<26}{len(rows):>8}{size:>10}")
    print(f"{'TOTAL':<26}{'':>8}{total:>10}")
    if months:
        print(f"electricity_price months: {months[0]} .. {months[-1]}")

    # Quick self-checks
    state_codes = {r[0] for r in out["state"][1]}
    st_state = col(st_h, "state_code", "station")
    missing_states = state_codes - {r[st_state] for r in stations}
    if missing_states:
        print(f"WARNING: no sampled station in: {sorted(missing_states)}")
    if total >= MAX_TOTAL_BYTES:
        sys.exit(f"ERROR: fixtures are {total} bytes, over the 1 MB limit")
    print(f"OK: fixtures written to {args.out}")


if __name__ == "__main__":
    main()
