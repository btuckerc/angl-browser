"""Validate the paired WebView2 host trial and summarize Rust minus C++."""

import argparse
import csv
import gzip
import json
import sys
from pathlib import Path
from statistics import median, quantiles

# Reuse the rendering, visibility, cache, checksum and memory accounting checks.
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Windows"))
from summarize import read_trials  # noqa: E402

# Compare's two-host mode always labels its first and second paths this way.
# Both hosts in this experiment use the unnamed profile.
HOSTS = {"default": ("C++", "bare"), "named": ("Rust", "bare-rust")}
PHASES = ("fresh", "warm", "restart")


def measured(path):
    with (gzip.open if path.suffix == ".gz" else open)(path, "rt", encoding="utf8") as f:
        trials = list(map(json.loads, f))
    rounds = len(trials) // 2 - 1
    if rounds < 2 or rounds % 2 or len(trials) != 2 * (rounds + 1):
        raise ValueError("Expected calibration, then an even number of pairs")
    host_commit = {}
    for index, trial in enumerate(trials):
        number, position = divmod(index, 2)
        name = list(HOSTS)[position if number % 2 else 1 - position]
        if (trial["round"], trial["name"]) != (number, name):
            raise ValueError("Unmatched pair or order imbalance")
        if tuple(r["page"]["phase"] for r in trial["rows"]) != PHASES:
            raise ValueError("Incomplete set of phases")
        for row in trial["rows"]:
            processes = row["memory"]["processes"]
            own = [p["commit"] for p in processes if p["name"] == HOSTS[name][1]]
            if len(own) != 1 or not any(p["name"] == "msedgewebview2" for p in processes):
                raise ValueError("Expected the selected host and a WebView2 process")
            host_commit[number, name, row["page"]["phase"]] = own[0]
    rows = list(read_trials(path))
    for row in rows:
        name = row["browser"]
        own = host_commit[row["round"], name, row["phase"]]
        row["host_mib"] = round(own / (2 ** 20), 3)
        row["browser"] = HOSTS[name][0]
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("trials", type=Path, help="Compare JSONL or JSONL.GZ")
    parser.add_argument("--csv", type=Path, help="Write validated trials with language labels")
    args = parser.parse_args()
    rows = measured(args.trials)
    if args.csv:
        with args.csv.open("x", encoding="utf8", newline="") as f:
            writer = csv.DictWriter(f, fieldnames=rows[0], lineterminator="\n")
            writer.writeheader()
            writer.writerows(rows)
    print("phase metric pairs C++ Rust paired_delta delta_Q1 delta_Q3 Rust_lower",
          "delta_C++_first delta_Rust_first")
    for phase in PHASES:
        for field in ("to_paint_report_ms", "fcp_ms", "host_mib", "private_mib"):
            if phase == "warm" and field == "to_paint_report_ms":
                continue
            cpp, rust = ([r[field] for r in rows if r["phase"] == phase and r["browser"] == language]
                         for language, _ in HOSTS.values())
            delta = [r - c for c, r in zip(cpp, rust, strict=True)]
            q1, _, q3 = quantiles(delta, n=4, method="inclusive")
            print(phase, field, len(delta),
                  *(round(x, 3) for x in (median(cpp), median(rust), median(delta), q1, q3)),
                  sum(d < 0 for d in delta),
                  round(median(delta[::2]), 3), round(median(delta[1::2]), 3))


if __name__ == "__main__":
    main()
