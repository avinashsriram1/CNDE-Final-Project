#!/usr/bin/env bash
# Give teammates the GCP roles they need to run the Cloud SQL scripts themselves,
# so day-to-day changes (adding your IP, creating your DB user) don't wait on the owner.
# Run by the owner of the Cloud SQL project, once. Re-running is safe: IAM bindings are idempotent.
# This is the only script teammates can't run: changing IAM needs owner rights, by design.
#
# Usage:  bash Scripts/deploy/grant_team_access.sh grant  a@uchicago.edu b@uchicago.edu ...
#         bash Scripts/deploy/grant_team_access.sh revoke a@uchicago.edu ...   (final teardown)
#
# Deliberately NOT roles/owner: owner can change IAM, delete the project, and remove the
# bucket and the ingestion workflow's identity. These roles cover only what the scripts need:
#   roles/cloudsql.admin        on the project: instances, authorized networks, DB users
#   roles/browser               on the project: see it in the console project picker
#   roles/storage.objectViewer  on BUCKET, only if BUCKET is set and lives in a project you own.
#     The raw-data bucket is in the data owner's project, so its owner grants that access separately.
set -euo pipefail

PROJECT_ID="${PROJECT_ID:-$(gcloud config get-value project 2>/dev/null || true)}"
BUCKET="${BUCKET:-}"   # e.g. BUCKET=cnde-ev-raw-group3, only if you own it
PROJECT_ROLES=(roles/cloudsql.admin roles/browser)
BUCKET_ROLES=(roles/storage.objectViewer)

ACTION="${1:-}"
shift || true
if [[ "${ACTION}" != "grant" && "${ACTION}" != "revoke" ]] || (( $# == 0 )); then
  echo "Usage: $0 {grant|revoke} <email> [<email> ...]" >&2; exit 1
fi
if [[ -z "${PROJECT_ID}" ]]; then
  echo "ERROR: set PROJECT_ID or run 'gcloud config set project <id>'." >&2; exit 1
fi

for email in "$@"; do
  if ! [[ "${email}" =~ ^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$ ]]; then
    echo "ERROR: '${email}' is not an email address." >&2; exit 1
  fi
done

if [[ "${ACTION}" == "grant" ]]; then
  VERB=add
  # Enabling an API needs owner rights, so do it here, once, so that any teammate can
  # run create_cloudsql.sh afterwards.
  echo "Enabling the Cloud SQL Admin API on ${PROJECT_ID} (no-op if already on)."
  gcloud services enable sqladmin.googleapis.com --project="${PROJECT_ID}" --quiet
else
  VERB=remove
fi

for email in "$@"; do
  echo "${ACTION}: ${email}"
  for role in "${PROJECT_ROLES[@]}"; do
    # --condition=None avoids an interactive prompt if the project has conditional bindings.
    gcloud projects "${VERB}-iam-policy-binding" "${PROJECT_ID}" \
      --member="user:${email}" --role="${role}" --condition=None --quiet >/dev/null \
      || { [[ "${VERB}" == remove ]] && echo "  (${role} was not bound)" && continue; exit 1; }
    echo "  ${role} on project ${PROJECT_ID}"
  done
  [[ -n "${BUCKET}" ]] || continue
  for role in "${BUCKET_ROLES[@]}"; do
    gcloud storage buckets "${VERB}-iam-policy-binding" "gs://${BUCKET}" \
      --member="user:${email}" --role="${role}" --quiet >/dev/null \
      || { [[ "${VERB}" == remove ]] && echo "  (${role} was not bound)" && continue; exit 1; }
    echo "  ${role} on gs://${BUCKET}"
  done
done
echo "Done. Changes usually take effect within a few minutes."
