#!/usr/bin/env python3
"""Validate matching trials, optionally save one row per workload, and print medians."""

import argparse
import csv
import gzip
import json
import math
import re
from collections import defaultdict
from decimal import Decimal
from pathlib import Path
from statistics import fmean, median


def percentile(values, p):
    return sorted(values)[math.ceil(len(values) * p / 100) - 1]


def read_trials(path):
    opener = gzip.open if path.suffix == ".gz" else open
    with opener(path, "rt", encoding="utf-8", newline="") as stream:
        if path.suffix == ".csv":
            yield from csv.DictReader(stream)
            return

        versions, checksums, renderers = set(), set(), set()
        hashes, probes, measured = {}, set(), set()
        for sample in map(json.loads, stream):
            name, number = sample["name"], sample["round"]
            if number > 0:
                measured.add(name)
            if sample["sha256"] != hashes.setdefault(name, sample["sha256"]):
                raise ValueError("Executable changed during comparison")
            phases = ["speedometer" if "scores" in r else r["page"]["phase"] for r in sample["rows"]]
            if phases not in (["fresh", "warm", "restart"], ["speedometer"]):
                raise ValueError("Incomplete or out-of-order phases")
            for row in sample["rows"]:
                if "scores" in row:
                    valid = (row["width"], row["height"], row["suites"]) == (1024, 768, 20)
                    if not valid or len(row["scores"]) != 10 or not all(0 < s < math.inf for s in row["scores"]):
                        raise ValueError("Invalid Speedometer run")
                    score = fmean(row["scores"])
                    displayed = Decimal(row["displayed"])
                    # The client rounds to a variable number of significant figures.
                    tolerance = 0.5 * 10 ** displayed.as_tuple().exponent
                    if not math.isclose(score, float(displayed), abs_tol=tolerance):
                        raise ValueError("Score differs from Speedometer's own result")
                    yield {"round": number, "browser": name, "phase": "speedometer",
                           "score": round(score, 3)}
                    continue
                p, memory = row["page"], row["memory"]
                versions.add(re.search(r"Chrome/(\d+)", p["ua"]).group(1))
                checksums.add((p["check"], p["digest"]))
                if not number:
                    if "renderer" in p:
                        probes.add(name)
                        renderers.add(p["renderer"])
                        print(name, sample["sha256"], p["renderer"])
                    continue
                if (p["startWidth"], p["startHeight"], p["width"], p["height"], p["scale"]) != (784, 485, 784, 485, 1):
                    raise ValueError("Viewport changed")
                if p["initiallyVisible"] != "visible" or p["changedVisibility"] or p["fcp"] <= 0:
                    raise ValueError("Page did not remain visible and paint")
                if (p["phase"] == "fresh") != (p["tileTransfer"] > 0):
                    raise ValueError("Unexpected HTTP cache state")
                if len(p["updates"]) != 60 or len(p["intervals"]) != 60:
                    raise ValueError("Incomplete workload")
                if sum(x["commit"] for x in memory["processes"]) != memory["bytes"]:
                    raise ValueError("Bad memory sample")
                yield {
                    "round": number, "browser": name, "phase": p["phase"],
                    "to_request_ms": "" if p["phase"] == "warm" else round(row["requestTime"], 2),
                    "to_paint_report_ms": "" if p["phase"] == "warm" else round(row["paintTime"], 2),
                    "dom_ready_ms": round(p["domReady"], 2), "fcp_ms": p["fcp"],
                    "ranking_ms": round(p["rankTime"], 2),
                    "edit_ms": round(median(p["updates"]), 2),
                    "edit_p95_ms": round(percentile(p["updates"], 95), 2),
                    "frame_ms": round(median(p["intervals"]), 2),
                    "frame_p95_ms": round(percentile(p["intervals"], 95), 2),
                    "private_mib": round(memory["bytes"] / 2**20, 2),
                    "process_count": len(memory["processes"]),
                }
        if measured != set(hashes):
            raise ValueError("Missing measured rounds")
        if versions and (len(versions) != 1 or len(checksums) != 1 or len(renderers) != 1 or probes != measured):
            raise ValueError("Engine major, workload checksum or graphics adapter differs")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", type=Path, help="Raw .jsonl, .jsonl.gz or compact .csv")
    parser.add_argument("--csv", type=Path, help="Save validated per-trial records")
    args = parser.parse_args()
    rows = list(read_trials(args.input))
    by_group = defaultdict(list)
    for row in rows:
        by_group[row["browser"], row["phase"]].append(row)
    phases = {p for _, p in by_group}
    if phases not in ({"fresh", "warm", "restart"}, {"speedometer"}):
        raise ValueError("Missing phase")
    n = max(int(row["round"]) for row in rows)
    for name in {row["browser"] for row in rows}:
        for phase in phases:
            if [int(row["round"]) for row in by_group[name, phase]] != list(range(1, n + 1)):
                raise ValueError("Incomplete or out-of-order comparison")
    if args.csv:
        with args.csv.open("x", encoding="utf-8", newline="") as stream:
            writer = csv.DictWriter(stream, fieldnames=rows[0], lineterminator="\n")
            writer.writeheader()
            writer.writerows(rows)
    if phases == {"speedometer"}:
        for (name, _), group in sorted(by_group.items()):
            scores = [float(r["score"]) for r in group]
            print(name, "median", round(median(scores), 2), "from", scores)
        return
    fields = list(rows[0])[3:]
    print("browser phase n", *fields, "to_paint_report_p90_ms")
    for (name, phase), group in sorted(by_group.items()):
        columns = [[float(row[field]) for row in group if row[field] != ""] for field in fields]
        p90 = percentile(columns[1], 90) if columns[1] else "-"
        print(name, phase, n, *(round(median(values), 2) if values else "-" for values in columns), p90)


if __name__ == "__main__":
    main()
