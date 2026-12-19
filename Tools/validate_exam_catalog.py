#!/usr/bin/env python3
"""Validate the app's recorded FIPI 2027 position counts and sources."""
from __future__ import annotations
import json
from pathlib import Path

root = Path(__file__).resolve().parents[1]
sources = json.loads((root / "App/Resources/fipi_sources.json").read_text(encoding="utf-8"))
catalog = json.loads((root / "App/Resources/exam_catalog_2027.json").read_text(encoding="utf-8"))
expected = {
    "oge": {"physics": 22, "russian": 13, "math": 25, "history": 23, "social": 20, "english": 38},
    "ege": {"physics": 26, "russian": 27, "math_profile": 19, "math_basic": 21, "history": 22, "social": 25, "english": 42},
}
if catalog.get("year") != 2027:
    raise SystemExit("Exam catalog year must be 2027")
if sources.get("position_counts_2027") != expected or catalog.get("counts") != expected:
    raise SystemExit("FIPI 2027 position counts do not match the reviewed catalog")
for exam in ("oge", "ege"):
    bank = sources["banks"][exam]
    if not bank.get("default_url", "").startswith("https://"):
        raise SystemExit(f"Missing official {exam.upper()} bank URL")
    for key, url in bank.get("subject_projects", {}).items():
        if not url.startswith("https://") or "fipi.ru/bank/" not in url:
            raise SystemExit(f"Invalid {exam.upper()} subject bank URL: {key}")
for name, url in sources["official_pages"].items():
    if not url.startswith("https://"):
        raise SystemExit(f"Invalid official source URL: {name}")
print("FIPI 2027 exam catalog: OK")
print("OGE positions:", sum(expected["oge"].values()))
print("EGE positions including both maths levels:", sum(expected["ege"].values()))
