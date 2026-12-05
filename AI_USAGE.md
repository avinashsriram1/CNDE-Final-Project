# AI Usage Log

Final-project AI policy is pending confirmation with the instructor/TA (open item). Until then we log every material use here and disclose it in the README. We are responsible for verifying everything AI produced.

| Date | Member (Part) | Tool | What it helped with | How we verified it |
|---|---|---|---|---|
| 2026-11-18 | _name_ (D) | Claude | Generated the K2 repo scaffold: folder structure, `.gitignore`, CI workflow, repo-hygiene tests, PR template, GitHub setup script, doc templates | Ran ruff and pytest locally; CI green on the scaffold PR; reviewed by Part A |
| 2026-11-24 | Norah (A) | Claude | Wrote ingestion modules, scheduled workflow, and tests | Reviewed code; ran in GitHub Actions; checked manifest row counts |
| 2026-11-24 | Norah (A) | Claude | Wrote cleaning rules, key checks, profiling script, and tests | Ran in Colab on real data; checked counts and exclusion log |
| 2026-11-25 | Norah (A) | Claude | Added loaded_run_id lineage, expected_date rule, and the EDA notebook | Ran in Colab on real data; checked charts and findings |
| 2026-12-02 | Avinash (B) | Claude | Wrote the Cloud SQL deploy scripts (create instance, authorize IPs, add users, team IAM grants, teardown) and runbook | bash -n and shellcheck clean; IP add/remove logic tested against a stubbed gcloud; ruff and pytest pass; first real run by Part A |
| 2026-12-02 | Avinash (B) | Claude | Wrote the MySQL DDL from the OLTP ERD, staging tables, GCS import script, staging-to-OLTP load, and assertions | Ran 01-04 end to end on MySQL 8 (strict mode, GTID on) with CSVs from build_clean.py; checked every station field against the CSV; reload byte-identical; 5 failure cases each stop the load |
| 2026-12-02 | Avinash (B) | Claude | Drafted the OLTP load report, decisions D-004/D-005, and the Part B handoff guide with teammate prompts | Numbers checked against the Workbench count and assertion grids from the real load; reviewed before merge |
| 2026-12-05 | Zhehao (Jack) Zhang (B1/B3) | ChatGPT (OpenAI) | Assisted in preparing and reviewing `05_dml_demo.sql`, `06_analytics.sql`, architecture trade-offs, Part B README updates, validation summaries, and screenshot organization | Cross-checked against team DDL, loader, decisions and handoff; manually executed DML and Q1-Q5 in MySQL Workbench, observed expected CHECK/FK/UNIQUE errors 3819/1452/1062, verified unchanged station/port/connector counts and zero residual demo rows; full Part C 51-state reconciliation remains pending |
| 2026-12-05 | Marwa (B) | Claude | T1-1 to T1-6: fixture generator, `load_local.sh`, `mysql:8.4` compose service, CI `oltp-load` job with broken-fixture tests, `07_reconciliation.sql` | Fixtures pass preflight; full load exits 0 on mysql:8.4 in Cloud Shell and fails on 5 broken copies; reconciliation totals cross-checked against the CSVs in Python; ruff and pytest pass; CI green |
