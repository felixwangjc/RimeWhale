"""Score exact target matches with fallback and keep coverage/control cases separate."""
import argparse
import itertools
import json
import math
import statistics
from collections import defaultdict
from pathlib import Path


def decision(row):
    return row.get("suggestion", row["base"])


def summarize(rows):
    scored = [r for r in rows if r["scoring"] == "accuracy"]
    controls = [r for r in rows if r["scoring"] == "retain_order_control"]
    names = [r for r in rows if r["scoring"] == "coverage_only"]
    covered = [r for r in scored if r["target"] in r["candidates"]]
    times = sorted(r.get("model_ms", r.get("request_ms")) for r in rows if "model_ms" in r or "request_ms" in r)
    groups = defaultdict(list)
    for row in scored:
        groups[row["pinyin"]].append(row)
    pairs = [(a, b) for group in groups.values() for a, b in itertools.combinations(group, 2)
             if a["target"] != b["target"]]
    by_category = {}
    for kind in sorted({r["category"] for r in scored}):
        samples = [r for r in scored if r["category"] == kind]
        by_category[kind] = [len(samples), sum(r["base"] == r["target"] for r in samples),
                             sum(decision(r) == r["target"] for r in samples)]
    return {
        "total": len(rows), "scored": len(scored), "covered": len(covered),
        "base_hits": sum(r["base"] == r["target"] for r in scored),
        "policy_hits": sum(decision(r) == r["target"] for r in scored),
        "covered_hits": sum(decision(r) == r["target"] for r in covered),
        "fixed": sum(decision(r) == r["target"] != r["base"] for r in scored),
        "regressed": sum(decision(r) != r["target"] == r["base"] for r in scored),
        "changed_hints": sum(decision(r) != r["base"] for r in scored),
        "abstained": sum(bool(r.get("abstained")) for r in rows),
        "model_unavailable": sum(bool(r.get("model_unavailable")) for r in rows),
        "controls_no_change": [sum(decision(r) == r["base"] for r in controls), len(controls)],
        "name_coverage": [sum(r["target"] in r["candidates"] for r in names), len(names)],
        "contrasting_pairs_both_right": [sum(decision(a) == a["target"] and decision(b) == b["target"] for a, b in pairs), len(pairs)],
        "time_count": len(times), "median_ms": round(statistics.median(times), 1) if times else None,
        "p95_ms": round(times[math.ceil(0.95 * len(times)) - 1], 1) if times else None,
        "categories_total_base_policy": by_category,
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("results", type=Path, nargs="+")
    for result in parser.parse_args().results:
        rows = [json.loads(line) for line in result.read_text().splitlines()]
        if len({row["id"] for row in rows}) != len(rows):
            parser.error(f"Duplicate IDs in {result}")
        print(result.name, json.dumps(summarize(rows), ensure_ascii=False, indent=2))
