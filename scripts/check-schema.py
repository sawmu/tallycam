"""Independent Draft 2020-12 verification of the portable frame corpus."""
import json
from pathlib import Path

from jsonschema import Draft202012Validator, FormatChecker

root = Path(__file__).resolve().parents[1] / "protocol/v1"
schema = json.loads((root / "schema.json").read_text())
Draft202012Validator.check_schema(schema)
validator = Draft202012Validator(schema, format_checker=FormatChecker())
count = 0
for case in json.loads((root / "fixtures/frames.json").read_text()):
    if "frame" not in case:
        continue  # Raw byte/lexical constraints precede JSON Schema.
    expected = case.get("schemaValid", case["expected"] == "accept")
    if validator.is_valid(case["frame"]) != expected:
        raise ValueError(f"Unexpected structural result for {case['name']}")
    count += 1
print(f"Draft 2020-12 schema and {count} structured frame fixtures passed")
