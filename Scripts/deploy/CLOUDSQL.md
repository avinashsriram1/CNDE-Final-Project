# Cloud SQL (shared MySQL 8.4 dev database)

Shared team instance for day-to-day work in MySQL Workbench. CI and the README
reproduction path use the local `mysql:8.4` container instead; nothing in CI
connects to Cloud SQL.

| Setting | Value |
|---|---|
| Instance | `cnde-ev-oltp` (us-central1, Enterprise, db-f1-micro, zonal, 10 GB SSD) |
| Database | `ev_oltp` (real load) + `scratch_<username>` per person (experiments, DML demos) |
| Project | Lives in its own GCP project, separate from the data bucket |
| Data | `gs://cnde-ev-raw-group3` in the data project; the instance reads it via its service account |
| Access | Public IP, authorized `/32` per person, SSL required |
| Cost | ~$9/month prorated, from the Cloud SQL project owner's GCP trial credit |

## Setup order

Run from the repo root with `bash` (files committed through the GitHub API are not marked executable).

**1. Cloud SQL project owner (Avinash), once:** grant the team access. This also enables the Cloud SQL API.

```bash
gcloud config set project <CLOUDSQL_PROJECT_ID>
bash Scripts/deploy/grant_team_access.sh grant <email1> <email2> <email3>
```

It gives `roles/cloudsql.admin` and `roles/browser` on the project. It deliberately does
not give `roles/owner`. Teammates already read the data bucket through the bucket owner's grant.
After this, **everyone can run every other script themselves.**

**2. Anyone, once:** create the instance (it skips anything that already exists).

```bash
bash Scripts/deploy/create_cloudsql.sh            # prompts for root password; prints public IP
```

It also prints the instance's service account. The bucket owner (Norah) grants it read access:

```bash
gcloud storage buckets add-iam-policy-binding gs://cnde-ev-raw-group3 \
  --member=serviceAccount:<INSTANCE_SERVICE_ACCOUNT> --role=roles/storage.objectViewer
```

**3. Each teammate, on their own machine:**

```bash
gcloud auth login                                  # the same Google account the owner granted
gcloud config set project <CLOUDSQL_PROJECT_ID>
bash Scripts/deploy/authorize_ip.sh add-me         # your current public IP (in Cloud Shell, use add <laptop-ip>)
bash Scripts/deploy/add_db_user.sh <username>      # you type your own password
```

| Script | Who can run it |
|---|---|
| `grant_team_access.sh` | Cloud SQL project owner only (changing IAM needs owner rights) |
| `create_cloudsql.sh`, `authorize_ip.sh`, `add_db_user.sh`, `teardown_cloudsql.sh` | Anyone granted in step 1 |

`authorize_ip.sh` merges into the existing list. Do not use
`gcloud sql instances patch --authorized-networks` by hand: it replaces the whole
list and locks everyone else out. `0.0.0.0/0` is refused. If two people run it at the
same moment, one change can overwrite the other; run `authorize_ip.sh list` afterwards.

## Connecting with MySQL Workbench (each teammate)

1. Your IP must be authorized (step 3 above). If it changes (new Wi-Fi, campus vs.
   home), run `authorize_ip.sh add-me` again.
2. New connection: Hostname = instance public IP (shared privately), Port = 3306,
   Username = your own user, Default Schema = `ev_oltp`.
3. SSL tab: Use SSL = **Require**.
4. Write experiments in `scratch_<username>`, not `ev_oltp`.

If Workbench warns about an unsupported server version, choosing "Continue Anyway"
is generally fine for this use.

## Teardown (after the video is recorded)

```bash
bash Scripts/deploy/teardown_cloudsql.sh          # asks you to type the instance name
```

This deletes the instance and all data. The DDL is in `Scripts/sql/` and the raw data
is in GCS, so it can be rebuilt. Then the Cloud SQL project owner removes teammates' roles
(`bash Scripts/deploy/grant_team_access.sh revoke <emails>`), and the bucket owner removes
the instance service account's binding on the bucket.
