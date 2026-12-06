#!/usr/bin/env python3
"""Patch CNDE Part C branch for independent source-to-Gold reconstruction.

Run from repository root in Codespaces, on branch c/medallion-pipeline.
Makes OPTIONAL old-reference comparisons conditional, loads state from Part A CSV,
separates benchmark Gold reconciliation from independent Gold construction,
and fixes documentation/run ordering. Does NOT claim a fresh-workspace run occurred.
"""
from pathlib import Path
import textwrap

ROOT = Path.cwd()
DT = ROOT / 'Scripts' / 'databricks'
assert (DT / 'PartC_02_Bronze_to_Silver.py').is_file(), 'Run in CNDE-Final-Project repo root'
assert (DT / '06_reference_dimensions.sql').is_file(), 'Missing 06_reference_dimensions.sql'

f = DT / 'PartC_02_Bronze_to_Silver.py'
s = f.read_text(encoding='utf-8')
assert 'workspace.cnde_bronze.bronze_state' in s, 'Already patched or source changed; inspect manually'
assert s.count('spark.table("workspace.cnde_bronze.bronze_state")') == 2

# The 51-state reference is now sourced from dated Part A clean CSV, via 06.
s = s.replace('spark.table(f"{BRONZE}.bronze_state")', 'spark.table("workspace.cnde_silver_rebuilt.state")')
s = s.replace('spark.table("workspace.cnde_bronze.bronze_state")', 'spark.table("workspace.cnde_silver_rebuilt.state")')

# Each stand-alone comparison cell is OPTIONAL and must not prevent fresh execution.
cells = s.split('# COMMAND ----------')
optional = [
    ('# Compare rebuilt data with existing Silver', 'workspace.cnde_silver.vehicle_registration'),
    ('STEP 4 - Electricity Price Reconciliation', 'workspace.cnde_silver.electricity_price'),
    ('STEP 6 - Reconcile Stations and Ports', 'workspace.cnde_silver.station'),
    ('STEP 9 - Validate Station Lookup References', 'workspace.cnde_silver.station'),
]
for marker, ref in optional:
    hits = [i for i, cell in enumerate(cells) if marker in cell]
    assert len(hits) == 1, f'Marker count mismatch for {marker}: {hits}'
    idx = hits[0]
    body = cells[idx].strip('\n')
    cells[idx] = (
        '\n\n# Optional baseline reconciliation; independent reconstruction does not require old tables.\n'
        f'if spark.catalog.tableExists("{ref}"):\n'
        + textwrap.indent(body, '    ')
        + '\nelse:\n'
        + f'    print("SKIP optional reference reconciliation: {ref} not available")\n\n'
    )

# Full station build must not use an old Silver table just to infer its schema.
marker = 'STEP 10 - Full Station Field Reconciliation'
hits = [i for i, cell in enumerate(cells) if marker in cell]
assert len(hits) == 1
idx = hits[0]
cell = cells[idx]
old = 'existing = spark.table("workspace.cnde_silver.station")'
assert cell.count(old) == 1
cell = cell.replace(old, '''has_reference_station = spark.catalog.tableExists("workspace.cnde_silver.station")
existing = spark.table("workspace.cnde_silver.station") if has_reference_station else None''')
old = 'fields = existing.schema.fields'
assert cell.count(old) == 1
cell = cell.replace(old, '''if has_reference_station:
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
        "SELECT " + ", ".join(
            f"CAST(NULL AS {dtype}) AS `{name}`" for name, dtype in station_types
        )
    ).schema.fields''')
key = '# Compare by primary key, field by field'
assert cell.count(key) == 1
pre, comparison = cell.split(key, 1)
cell = (
    pre.rstrip('\n') + '\n\n'
    + 'if has_reference_station:\n'
    + textwrap.indent(key + comparison.rstrip('\n'), '    ')
    + '\nelse:\n'
    + '    print("SKIP optional full-station reconciliation: reference Silver not available")\n\n'
)
cells[idx] = cell
s = '# COMMAND ----------'.join(cells)
assert 'spark.table("workspace.cnde_bronze.bronze_state")' not in s
assert 'spark.table(f"{BRONZE}.bronze_state")' not in s
compile(s, str(f), 'exec')
f.write_text(s, encoding='utf-8')
print('PATCHED', f)

# The Gold build must work without the optional original Gold benchmark.
f = DT / '04_gold_end_to_end_test.sql'
s = f.read_text(encoding='utf-8')
s = s.replace('-- The 51-state lookup still uses the verified bronze_state fixture.\n',
              '-- State and plug-in fuel lookups come from rebuilt Silver reference dimensions.\n')
marker = '-- Full, bidirectional row-level reconciliation with original Gold.'
assert s.count(marker) == 1
base, optional_gold = s.split(marker, 1)
optional_sql = '-- OPTIONAL: Requires the independently established original Gold table.\n' + marker + optional_gold
(DT / '07_optional_gold_reconciliation.sql').write_text(optional_sql, encoding='utf-8')
s = base.rstrip() + '\n\n-- Optional benchmark reconciliation moved to 07_optional_gold_reconciliation.sql.\n'
f.write_text(s, encoding='utf-8')
print('PATCHED Gold build and extracted OPTIONAL benchmark comparison')

# The repeatable Silver/Gold validation suite should not require the original Gold.
f = DT / '05_validation.sql'
s = f.read_text(encoding='utf-8')
s = s.replace('Prerequisites: both Gold tables and the eight cnde_silver_rebuilt tables exist.',
              'Prerequisites: rebuilt Gold and eight core cnde_silver_rebuilt tables exist.')
start = '-- E. Full row-level Gold agreement; 0 / 0 expected'
end = '-- F. Important limitation: matching bridge-table row counts does not establish'
assert start in s and end in s
left, rest = s.split(start, 1)
_, right = rest.split(end, 1)
s = (left + '-- E. Optional benchmark Gold reconciliation is in 07_optional_gold_reconciliation.sql.\n\n'
     + '-- F. Full bridge/lookup reference reconciliation is documented in the validation report.\n'
     + '-- These comparisons use Part A clean CSV snapshots staged in the Volume.\n')
f.write_text(s, encoding='utf-8')
print('PATCHED independent 05_validation.sql')

# Update the run order in published docs. Preserve historical validation evidence.
f = ROOT / 'README.md'
s = f.read_text(encoding='utf-8')
old = ('1. `Scripts/databricks/PartC_01_Bronze_Ingestion.py`\n'
       '2. `Scripts/databricks/PartC_02_Bronze_to_Silver.py`\n'
       '3. `Scripts/databricks/06_reference_dimensions.sql`\n'
       '4. `Scripts/databricks/04_gold_end_to_end_test.sql`\n'
       '5. `Scripts/databricks/05_validation.sql`')
new = ('1. `Scripts/databricks/PartC_01_Bronze_Ingestion.py`\n'
       '2. `Scripts/databricks/06_reference_dimensions.sql`\n'
       '3. `Scripts/databricks/PartC_02_Bronze_to_Silver.py`\n'
       '4. `Scripts/databricks/04_gold_end_to_end_test.sql`\n'
       '5. `Scripts/databricks/05_validation.sql`\n'
       '6. `Scripts/databricks/07_optional_gold_reconciliation.sql` (**optional**, only when the original benchmark Gold exists)')
assert old in s, 'README run-order changed; inspect manually'
s = s.replace(old, new)
s = s.replace('Some Silver validation cells still require preexisting reference tables.',
              'Silver comparisons with previously loaded reference tables are optional.')
s = s.replace('Comparing Gold outputs requires the original reference Gold table.',
              'Optional historical Gold comparison requires the original reference Gold table.')
f.write_text(s, encoding='utf-8')

f = ROOT / 'Docs/part_c_handoff.md'
s = f.read_text(encoding='utf-8')
old = ('2. Run `Scripts/databricks/PartC_01_Bronze_Ingestion.py` to create the three Bronze Delta tables.\n'
       '3. Run `Scripts/databricks/PartC_02_Bronze_to_Silver.py` to rebuild and validate the eight core Silver tables.\n'
       "4. Run `Scripts/databricks/06_reference_dimensions.sql` to create State (51 rows) and Vehicle Fuel Type (12 rows) directly from Part A's clean CSVs.\n"
       '5. Run `Scripts/databricks/04_gold_end_to_end_test.sql` to recalculate the 51-state Gold Gap Score.\n'
       '6. Run `Scripts/databricks/05_validation.sql` to verify the results.')
new = ('2. Run `Scripts/databricks/PartC_01_Bronze_Ingestion.py` to create the three Bronze Delta tables.\n'
       "3. Run `Scripts/databricks/06_reference_dimensions.sql` to create State (51 rows) and Vehicle Fuel Type (12 rows) directly from Part A's clean CSVs.\n"
       '4. Run `Scripts/databricks/PartC_02_Bronze_to_Silver.py` to rebuild and validate the eight core Silver tables. Older reference-table comparisons are optional.\n'
       '5. Run `Scripts/databricks/04_gold_end_to_end_test.sql` to recalculate the 51-state Gold Gap Score.\n'
       '6. Run `Scripts/databricks/05_validation.sql` to verify the results.\n'
       '7. Optionally run `Scripts/databricks/07_optional_gold_reconciliation.sql` when the original benchmark Gold table exists.')
assert old in s, 'Handoff run-order changed; inspect manually'
s = s.replace(old, new)
s = s.replace('The Gold comparison requires the existing original Gold table, and some Silver validation cells reference preexisting Silver tables.',
              'Only the optional benchmark comparisons require existing reference tables.')
s = s.replace('Remaining work is to verify a completely fresh-workspace execution and remove validation dependencies on preexisting reference tables.',
              'Remaining work is to verify a completely fresh-workspace execution; old reference-table comparisons are optional.')
s = s.replace('- `Scripts/databricks/05_validation.sql`',
              '- `Scripts/databricks/05_validation.sql`\n- `Scripts/databricks/06_reference_dimensions.sql`\n- `Scripts/databricks/07_optional_gold_reconciliation.sql`')
f.write_text(s, encoding='utf-8')

f = ROOT / 'Docs/part_c_architecture.md'
s = f.read_text(encoding='utf-8')
old = ('4. Run `Scripts/databricks/PartC_02_Bronze_to_Silver.py` to reconstruct and validate eight core Silver tables (312,252 total rows).\n'
       '5. Run `Scripts/databricks/06_reference_dimensions.sql` to create the State (51 rows) and Vehicle Fuel Type (12 rows) reference dimensions.\n'
       '6. Run `Scripts/databricks/04_gold_end_to_end_test.sql` to rebuild the 51-state Gold analytical mart.\n'
       '7. Run `Scripts/databricks/05_validation.sql`. Expected final bidirectional Gold reconciliation: 0 differences in both directions.')
new = ('4. Run `Scripts/databricks/06_reference_dimensions.sql` to create the State (51 rows) and Vehicle Fuel Type (12 rows) reference dimensions.\n'
       '5. Run `Scripts/databricks/PartC_02_Bronze_to_Silver.py` to reconstruct and validate eight core Silver tables (312,252 total rows). Old reference-table comparisons are optional.\n'
       '6. Run `Scripts/databricks/04_gold_end_to_end_test.sql` to build the 51-state Gold analytical mart.\n'
       '7. Run `Scripts/databricks/05_validation.sql` to independently validate the rebuilt output.\n'
       '8. Optionally run `Scripts/databricks/07_optional_gold_reconciliation.sql` if the original reference Gold exists (historically 0/0).')
assert old in s, 'Architecture run-order changed; inspect manually'
s = s.replace(old, new)
s = s.replace('Some Silver comparison checks and the final Gold reconciliation still depend on preexisting reference tables.',
              'Historical benchmark comparisons are optional and require existing reference tables.')
s = s.replace('    SI --> GO[Gold Delta: state_gap_score_rebuilt, 51 states]',
              '    SI --> GO[Gold Delta: state_gap_score_rebuilt, 51 states]')
f.write_text(s, encoding='utf-8')

f = ROOT / 'Docs/part_c_validation_report.md'
s = f.read_text(encoding='utf-8')
needle = '- `Scripts/databricks/06_reference_dimensions.sql` — state and vehicle fuel type dimensions sourced from Part A clean CSVs.'
assert needle in s
s = s.replace(needle, needle + '\n- `Scripts/databricks/07_optional_gold_reconciliation.sql` — optional historical benchmark comparison when the original Gold exists.')
f.write_text(s, encoding='utf-8')

# Correct a double file extension without changing the underlying screenshot.
shot = ROOT / 'Docs/screenshots/part_c_bridge_reconciliation.png.png'
if shot.exists():
    target = shot.with_suffix('')
    assert not target.exists(), f'Rename target already exists: {target}'
    shot.rename(target)
    print('RENAMED', target)

print('\nSource patch complete. Next: run lint/tests, commit, then verify Databricks.\n'
      'NOTE: No claim of a successfully verified fresh workspace is made.')
