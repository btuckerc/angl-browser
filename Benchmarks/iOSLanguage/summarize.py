#!/usr/bin/env python3
"""Verify the matched Apple simulator trials and print paired timing summaries."""
import argparse
import csv
import hashlib
import json
import math
from pathlib import Path
from statistics import median, quantiles

ROOT = Path(__file__).resolve().parent
HOSTS = ["Swift", "ObjC"]
PAGES = ["first", "again", "other"]


def require(condition, message):
    if not condition:
        raise ValueError(message)


def validate(path):
    with path.open(encoding="utf-8") as source:
        metadata = json.loads(next(source))
        runs = [json.loads(line) for line in source]
    require(len(set(metadata["executableSHA256"].values())) == 2, "Executables are not distinct")
    for name in ["Host.h", "Host.m", "Host.swift", "Driver.m", "fixture.html", "run.py"]:
        require(hashlib.sha256((ROOT / name).read_bytes()).hexdigest() == metadata["sourceSHA256"][name],
                f"Input has changed since measurements: {name}")
    n = metadata["rounds"]
    require(n >= 2 and n % 2 == 0 and len(runs) == (n + 1) * 2, "Incomplete or unbalanced pairs")
    viewport = None
    for index, run in enumerate(runs):
        number, offset = divmod(index, 2)
        name = (HOSTS if number % 2 else HOSTS[::-1])[offset]
        require((number, offset + 1, name) == (run["round"], run["order"], run["language"]),
                "Unexpected launch order")
        require(run["bundle"] == "dev.btuckerc.angl.hostprobe." + name.lower(), "Unexpected application")
        require(len(run["loads"]) == 3 and len(run["switchMs"]) == 40, "Incomplete run")
        row = dict(pair=number, order=offset + 1, language=name)
        for page, load in zip(PAGES, run["loads"]):
            tag, width, height, scale, layout = load["page"].split("|")
            geometry = (int(width), int(height), int(scale), int(layout))
            if viewport is None:
                viewport = geometry
            require(viewport == geometry and page == tag and geometry[:2] == (run["width"], run["height"])
                    and min(geometry) > 0, "Viewport, page, scale or content height changed")
            issue = load["issueMs"]
            ready = load["readyMs"]
            require(0 < issue < ready < math.inf, "Invalid navigation timing")
            row[page + "_issue_ms"] = issue
            row[page + "_ready_ms"] = ready
        require(all(0 < duration < math.inf for duration in run["switchMs"]), "Invalid switch duration")
        row["switch_median_ms"] = median(run["switchMs"])
        row["switch_p95_ms"] = sorted(run["switchMs"])[37]
        if number:
            yield row


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("trials", type=Path, nargs="?", default=ROOT / "observations.jsonl")
    parser.add_argument("--csv", type=Path)
    args = parser.parse_args()
    rows = list(validate(args.trials))
    if args.csv:
        with args.csv.open("x", encoding="utf-8", newline="") as out:
            writer = csv.DictWriter(out, fieldnames=rows[0], lineterminator="\n")
            writer.writeheader()
            writer.writerows(rows)
    count = len(rows) // 2
    print(f"{count} matched pairs after calibration. Durations in milliseconds.")
    print("metric Swift ObjC paired_Swift_minus_ObjC Q1 Q3 Swift_first ObjC_first Swift_faster_pairs")
    for metric in list(rows[0])[3:]:
        swift, objc = [[item[metric] for item in rows if item["language"] == name] for name in HOSTS]
        delta = [s - o for s, o in zip(swift, objc)]
        q1, _, q3 = quantiles(delta, method="inclusive")
        values = median(swift), median(objc), median(delta), q1, q3, median(delta[::2]), median(delta[1::2])
        print(metric, *(round(value, 4) for value in values), sum(value < 0 for value in delta))


if __name__ == "__main__":
    main()
