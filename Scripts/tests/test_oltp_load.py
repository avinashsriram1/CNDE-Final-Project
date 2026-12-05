"""OLTP load tests against a live MySQL 8.4 (Part B2, T1-5).

These run in the CI job `oltp-load`, which starts a mysql:8.4 service container and sets
DB_HOST / DB_PORT / DB_USER / DB_PASSWORD. Without DB_HOST (for example in lint-and-test
or on a laptop with no database) they are skipped.

Each test copies the committed fixtures, breaks one thing on purpose, and asserts that
Scripts/load/load_local.sh exits non-zero with the expected message. The happy path
(clean fixtures load and every error-level assertion passes) is the job's previous step.
"""

import csv
import os
import shutil
import subprocess
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
FIXTURES = REPO_ROOT / "Scripts/tests/fixtures/clean"
LOADER = REPO_ROOT / "Scripts/load/load_local.sh"

pytestmark = pytest.mark.skipif(
    not os.environ.get("DB_HOST"), reason="needs a MySQL server (DB_HOST not set)"
)


def run_loader(csv_dir: Path) -> subprocess.CompletedProcess:
    return subprocess.run(
        ["bash", str(LOADER), str(csv_dir)],
        capture_output=True,
        text=True,
        timeout=600,
    )


@pytest.fixture
def fixture_copy(tmp_path: Path) -> Path:
    dst = tmp_path / "clean"
    shutil.copytree(FIXTURES, dst)
    return dst


def rewrite(path: Path, transform) -> None:
    with path.open(newline="", encoding="utf-8") as f:
        rows = list(csv.reader(f))
    rows = transform(rows)
    with path.open("w", newline="", encoding="utf-8") as f:
        csv.writer(f, lineterminator="\n").writerows(rows)


def test_swapped_columns_fail_header_check(fixture_copy: Path):
    # state.csv with state_code and state_name swapped: the import loads by position.
    rewrite(fixture_copy / "state.csv", lambda rows: [[r[1], r[0], *r[2:]] for r in rows])
    result = run_loader(fixture_copy)
    assert result.returncode != 0
    assert "Header check failed" in result.stderr


def test_unknown_lookup_code_fails(fixture_copy: Path):
    # One station with a status code that has no row in station_status.
    def bad_status(rows):
        col = rows[0].index("status_code")
        rows[1][col] = "X"
        return rows

    rewrite(fixture_copy / "station.csv", bad_status)
    result = run_loader(fixture_copy)
    assert result.returncode != 0
    assert "Unmapped codes" in result.stderr


def test_truncated_registrations_fail_assertions(fixture_copy: Path):
    # Keep only the first 100 registration rows: breaks "51 states x 12 fuels" per year.
    rewrite(fixture_copy / "vehicle_registration.csv", lambda rows: rows[:101])
    result = run_loader(fixture_copy)
    assert result.returncode != 0
    assert "error-level checks failed" in result.stderr


def test_missing_file_fails_before_loading(fixture_copy: Path):
    (fixture_copy / "electricity_price.csv").unlink()
    result = run_loader(fixture_copy)
    assert result.returncode != 0
    assert "CSV folder incomplete" in result.stderr
