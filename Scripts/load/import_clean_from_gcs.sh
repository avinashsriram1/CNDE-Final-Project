#!/usr/bin/env bash
# Import one dated snapshot of Part A's clean CSVs from GCS into ev_stage on Cloud SQL.
# The import runs server-side as the instance's service account, which the bucket
# owner granted roles/storage.objectViewer on gs://cnde-ev-raw-group3.
#
# Order:  Workbench: Scripts/sql/01_ddl.sql (first time only), then 02_staging.sql
#         Cloud Shell: bash Scripts/load/import_clean_from_gcs.sh 2026-12-06
#         Workbench: Scripts/sql/03_load.sql, then 04_assertions.sql
#
# Always a dated folder (clean/YYYY-MM-DD/), never clean/latest/, so a load can be
# reproduced exactly. Run 02_staging.sql before every import: imports append.
set -euo pipefail
source "$(dirname "$0")/../deploy/_cloudsql_common.sh"

SNAPSHOT="${1:-}"
if ! [[ "${SNAPSHOT}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
  echo "Usage: $0 YYYY-MM-DD   (a dated folder under gs://<bucket>/clean/, not 'latest')" >&2
  exit 1
fi
BUCKET="${BUCKET:-cnde-ev-raw-group3}"
STAGE_DB="${STAGE_DB:-ev_stage}"
PREFIX="gs://${BUCKET}/clean/${SNAPSHOT}"

# One CSV per staging table (stg_<name>); order does not matter for staging.
TABLES=(station_status access_type owner_type charging_level connector_type vehicle_fuel_type
        energy_sector census_division state ingestion_run ev_network federal_agency station
        station_port station_connector station_relation vehicle_registration electricity_price
        exclusion_log)

require_instance

# Fail before importing anything if a file is missing (your own account reads the bucket).
log "Checking ${#TABLES[@]} files under ${PREFIX}/"
missing=0
for t in "${TABLES[@]}"; do
  if ! gcloud storage ls "${PREFIX}/${t}.csv" >/dev/null 2>&1; then
    echo "  MISSING: ${PREFIX}/${t}.csv" >&2; missing=1
  fi
done
(( missing == 0 )) || { echo "ERROR: snapshot incomplete; nothing imported." >&2; exit 1; }

# Cloud SQL runs one import at a time, so these go one after another.
n=0
for t in "${TABLES[@]}"; do
  n=$((n + 1))
  log "[${n}/${#TABLES[@]}] ${t}.csv -> ${STAGE_DB}.stg_${t}"
  "${GCLOUD[@]}" sql import csv "${INSTANCE}" "${PREFIX}/${t}.csv" \
    --database="${STAGE_DB}" --table="stg_${t}"
done
log "Done. Next: run Scripts/sql/03_load.sql in Workbench, then 04_assertions.sql."
log "If an import failed with a permission error, the instance service account needs"
log "roles/storage.objectViewer on gs://${BUCKET} (bucket owner grants it; allow a few minutes)."
