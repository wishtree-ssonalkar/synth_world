"""Fail if gold_scn1's authorized-routine list has drifted.

Dataset access is not visible in INFORMATION_SCHEMA, so this cannot be a SQL
check. Run it after any migration that creates or replaces a routine:

    python -I bigquery/migrations/check_gold_access.py

Exits 0 when the live access list matches EXPECTED exactly, 1 otherwise.

Why this exists: on 3 Dec 2026 gold_scn1 was found authorizing only 6 of its
13 routines. The seven method procedures had lost their grants at some point
after 2 Dec. Nothing caught it, because an authorized routine still works for
a caller who holds gold rights of their own -- every human account here does.
It would have failed the first time ai-agent-scn1 ran a method.
"""
import json
import subprocess
import sys

DATASET = "agentic-sales-515705:gold_scn1"

EXPECTED = {
    "proc_checks",
    "proc_m1_reconcile",
    "proc_m3_gtn",
    "proc_m4_pareto",
    "proc_m5_entry_event",
    "proc_m7_contract",
    "proc_m8_cohort",
    "proc_m11_service",
    "proc_m14_exit",
    "proc_m15_business_unit",
    "proc_m9_cost_fx",
    "proc_metric_value",
    "proc_record_not_tested",
    "proc_record_not_tested_with_scope",
    "tvf_base",
    "tvf_entities",
    "tvf_findings",
    "tvf_periods",
}


def main():
    r = subprocess.run(
        ["bq.cmd", "show", "--format=prettyjson", DATASET],
        capture_output=True,
        text=True,
    )
    start = r.stdout.find("{")
    if start < 0:
        print("could not read dataset:\n" + (r.stderr or r.stdout)[:500])
        return 1

    access = json.loads(r.stdout[start:]).get("access", [])
    live = {a["routine"]["routineId"] for a in access if "routine" in a}

    missing = sorted(EXPECTED - live)
    extra = sorted(live - EXPECTED)

    print("access entries   : %d" % len(access))
    print("routines expected: %d" % len(EXPECTED))
    print("routines live    : %d" % len(live))

    if not missing and not extra:
        print("OK - gold_scn1 authorization matches")
        return 0

    if missing:
        print("MISSING (these routines cannot read gold on their own grant):")
        for m in missing:
            print("  - " + m)
    if extra:
        print("UNEXPECTED (authorized but not listed in EXPECTED):")
        for e in extra:
            print("  + " + e)

    print(
        "\nRepair: dump the dataset with"
        "\n  bq show --format=prettyjson %s > ds.json"
        "\nadd the missing entries to .access as"
        '\n  {"routine": {"projectId": "agentic-sales-515705",'
        ' "datasetId": "engine_scn1", "routineId": "<name>"}}'
        "\nthen\n  bq update --source=ds.json %s" % (DATASET, DATASET)
    )
    return 1


if __name__ == "__main__":
    sys.exit(main())
