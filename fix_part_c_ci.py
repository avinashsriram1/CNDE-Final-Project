#!/usr/bin/env python3
"""Normalize exported Databricks notebook imports, then enforce repository Ruff checks.

Run this script from the CNDE-Final-Project repository root while checked out to
c/medallion-pipeline. It edits only the two Part C Python notebook exports.
It does not modify source data or run Databricks.
"""

import ast
import shutil
import subprocess
import sys
from pathlib import Path


NOTEBOOKS = {
    "Scripts/databricks/PartC_01_Bronze_Ingestion.py": """import json
import re

from pyspark.sql import functions as F
""",
    "Scripts/databricks/PartC_02_Bronze_to_Silver.py": """from functools import reduce
from operator import or_

from pyspark.sql import functions as F
from pyspark.sql.types import ArrayType, LongType, StringType, StructField, StructType
from pyspark.sql.window import Window
""",
}


def move_imports_to_top(path: Path, import_block: str) -> None:
    original = path.read_text(encoding="utf-8-sig")
    parsed = ast.parse(original, filename=str(path))
    lines = original.splitlines(keepends=True)

    remove_lines: set[int] = set()
    found_imports: list[str] = []
    for node in parsed.body:
        if isinstance(node, (ast.Import, ast.ImportFrom)):
            # No __future__ imports are expected in these notebook exports.
            if isinstance(node, ast.ImportFrom) and node.module == "__future__":
                raise RuntimeError(f"Unexpected __future__ import in {path}")
            found_imports.append("".join(lines[node.lineno - 1 : node.end_lineno]).strip())
            remove_lines.update(range(node.lineno - 1, node.end_lineno))

    if not found_imports:
        raise RuntimeError(f"No top-level imports found: {path}")

    # Verify exact imports expected in these previously inspected notebooks.
    if path.name == "PartC_01_Bronze_Ingestion.py":
        assert any("import json" in i for i in found_imports)
        assert any("import re" in i for i in found_imports)
        assert any("pyspark.sql" in i for i in found_imports)
    else:
        assert any("pyspark.sql.types" in i for i in found_imports)
        assert any("pyspark.sql.window" in i for i in found_imports)
        assert any("functools" in i for i in found_imports)
        assert any("operator" in i for i in found_imports)

    cleaned = "".join(line for idx, line in enumerate(lines) if idx not in remove_lines)
    notebook_marker = "# Databricks notebook source\n"
    if not cleaned.startswith(notebook_marker):
        raise RuntimeError(f"Missing Databricks notebook source marker: {path}")

    rewritten = cleaned.replace(
        notebook_marker,
        notebook_marker + "\n" + import_block.rstrip() + "\n",
        1,
    )

    # Catch structural syntax mistakes before writing.
    ast.parse(rewritten, filename=str(path))
    path.write_text(rewritten, encoding="utf-8")
    print(f"Normalized imports: {path} ({len(found_imports)} original import statements)")


def main() -> int:
    root = Path.cwd()
    for rel in NOTEBOOKS:
        if not (root / rel).is_file():
            print(f"ERROR: File not found: {root / rel}", file=sys.stderr)
            print("Run this script from the CNDE-Final-Project root directory.", file=sys.stderr)
            return 1

    if shutil.which("ruff") is None:
        print("ERROR: Ruff is not installed. Run: python -m pip install ruff", file=sys.stderr)
        return 1

    for rel, import_block in NOTEBOOKS.items():
        move_imports_to_top(root / rel, import_block)

    print("\nAuto-organizing imports and formatting notebook exports...")
    paths = list(NOTEBOOKS)
    subprocess.run(["ruff", "check", "--select", "I", "--fix", *paths], check=True)
    subprocess.run(["ruff", "format", *paths], check=True)

    print("\nChecking the entire repository as GitHub Actions does...")
    subprocess.run(["ruff", "check", "."], check=True)
    subprocess.run(["ruff", "format", "--check", "."], check=True)

    print("\nSUCCESS: Ruff lint and format checks passed.")
    print("Next: git add Scripts/databricks/*.py && git commit && git push")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
