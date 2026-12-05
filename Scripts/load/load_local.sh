#!/usr/bin/env bash
# Load a folder of clean CSVs into a local MySQL 8.4 the same way Cloud SQL does (T1-3).
#
#   01_ddl.sql -> 02_staging.sql -> LOAD DATA LOCAL INFILE per file -> 03_load.sql -> 04_assertions.sql
#
# Usage (repo root):
#   DB_HOST=127.0.0.1 DB_PORT=3306 DB_USER=root DB_PASSWORD=... \
#     bash Scripts/load/load_local.sh Scripts/tests/fixtures/clean
#
# Exits 0 only if every step succeeds. A missing file, a SQL error, a header mismatch in
# 03_load.sql or a failed error-level check in 04_assertions.sql exits non-zero.
#
# Why the LOAD DATA looks like this: `gcloud sql import csv` (import_clean_from_gcs.sh)
# makes Cloud SQL run
#   LOAD DATA LOCAL INFILE ... CHARACTER SET 'utf8mb4'
#   FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '"' ESCAPED BY '"'
#   LINES TERMINATED BY '\n'
# with no IGNORE 1 LINES and no column list: columns load by position, the header row
# is kept as data, and empty fields arrive as ''. 03_load.sql relies on all three
# (it checks and then deletes the header rows, and uses NULLIF(x, '')), so this script
# copies that statement exactly instead of using mysqlimport or IGNORE 1 LINES.
set -euo pipefail

log() { printf '[load_local] %s\n' "$*"; }
die() { printf '[load_local] ERROR: %s\n' "$*" >&2; exit 1; }

CSV_DIR="${1:-}"
[[ -n "${CSV_DIR}" && -d "${CSV_DIR}" ]] || die "usage: $0 <csv_folder>   (folder with the 19 clean CSVs)"
: "${DB_HOST:?set DB_HOST (e.g. 127.0.0.1)}"
: "${DB_USER:?set DB_USER}"
: "${DB_PASSWORD?set DB_PASSWORD (may be empty)}"
DB_PORT="${DB_PORT:-3306}"

command -v mysql >/dev/null 2>&1 || die "mysql client not found (apt-get install mysql-client)"

SQL_DIR="$(cd "$(dirname "$0")/../sql" && pwd)"
CSV_DIR="$(cd "${CSV_DIR}" && pwd)"

# Same list and order as import_clean_from_gcs.sh: one CSV per staging table stg_<name>.
TABLES=(station_status access_type owner_type charging_level connector_type vehicle_fuel_type
        energy_sector census_division state ingestion_run ev_network federal_agency station
        station_port station_connector station_relation vehicle_registration electricity_price
        exclusion_log)

# Password through the environment, so it never shows in `ps` or the CI log.
export MYSQL_PWD="${DB_PASSWORD}"
MYSQL=(mysql --protocol=TCP --host="${DB_HOST}" --port="${DB_PORT}" --user="${DB_USER}"
       --local-infile=1 --default-character-set=utf8mb4 --batch)

# Fail before touching the database if a file is missing.
missing=0
for t in "${TABLES[@]}"; do
  [[ -f "${CSV_DIR}/${t}.csv" ]] || { echo "  MISSING: ${CSV_DIR}/${t}.csv" >&2; missing=1; }
done
(( missing == 0 )) || die "CSV folder incomplete; nothing loaded."

"${MYSQL[@]}" -e 'SELECT 1' >/dev/null \
  || die "cannot connect to MySQL at ${DB_HOST}:${DB_PORT} as ${DB_USER}"

# LOAD DATA LOCAL needs local_infile=ON on the server (off by default in MySQL 8.4).
if [[ "$("${MYSQL[@]}" --skip-column-names -e 'SELECT @@GLOBAL.local_infile')" != "1" ]]; then
  "${MYSQL[@]}" -e 'SET GLOBAL local_infile = 1' 2>/dev/null \
    || die "server has local_infile=OFF; start mysqld with --local-infile=1"
fi

run_sql() {
  log "Running $1"
  "${MYSQL[@]}" --table < "${SQL_DIR}/$1"
}

run_sql 01_ddl.sql
run_sql 02_staging.sql

n=0
for t in "${TABLES[@]}"; do
  n=$((n + 1))
  path="${CSV_DIR}/${t}.csv"
  path_sql="${path//\\/\\\\}"; path_sql="${path_sql//\'/\'\'}"
  log "[${n}/${#TABLES[@]}] ${t}.csv -> ev_stage.stg_${t}"
  "${MYSQL[@]}" ev_stage -e "
    LOAD DATA LOCAL INFILE '${path_sql}'
    INTO TABLE stg_${t}
    CHARACTER SET 'utf8mb4'
    FIELDS TERMINATED BY ',' OPTIONALLY ENCLOSED BY '\"' ESCAPED BY '\"'
    LINES TERMINATED BY '\n';"
done

run_sql 03_load.sql
run_sql 04_assertions.sql
log "OK: ${CSV_DIR} loaded into ev_oltp and all error-level assertions passed."
