#!/usr/bin/env python3
"""Validate XCTest JSON observations and print paired per-device medians."""
import argparse
import json
import math
import statistics
from decimal import Decimal
from pathlib import Path


def validate_numbers(values, count, allow_zero=False):
    if len(values) != count or not all(math.isfinite(x) and (x >= 0 if allow_zero else x > 0) for x in values):
        raise ValueError(f"Expected {count} valid observations")


def validate(rows):
    if not rows:
        raise ValueError("No observations")
    devices = set()
    pairs = []
    configuration = None
    for row in rows:
        if "scores" in row:
            validate_numbers(row["scores"], 10)
            width, height, scale = row["size"]
            current = (row["size"], row["userAgent"])
            if (width < 850 or height < 650 or scale <= 0 or row["suites"] != 20 or
                    not row["userAgent"] or (configuration and configuration != current)):
                raise ValueError("Incomplete benchmark, unmatched viewport or different user agent")
            configuration = current
            mean = statistics.fmean(row["scores"])
            displayed = Decimal(row["displayed"])
            if not displayed.is_finite() or not math.isclose(
                    mean, float(displayed), abs_tol=0.5 * 10 ** displayed.as_tuple().exponent):
                raise ValueError("Score disagrees with the benchmark's own rounded result")
            pairs.append((row["round"], row["host"], mean))
            continue
        device = row["device"]
        if device in devices:
            raise ValueError(f"Repeated device {device}")
        devices.add(device)
        for key in ("angl.renderMs", "reference.renderMs", "angl.mutationMs", "reference.mutationMs", "angl.switch30Ms"):
            validate_numbers(row[key], 40 if "switch" in key else 12, allow_zero="mutation" in key)
        print(device, "page ms, angl then WKWebView", round(statistics.median(row["angl.renderMs"]), 3),
              round(statistics.median(row["reference.renderMs"]), 3), "switch ms",
              round(statistics.median(row["angl.switch30Ms"]), 3))
    if pairs:
        if len(pairs) % 2:
            raise ValueError("Unpaired benchmark")
        for i, (number, host, _) in enumerate(pairs):
            if (number, host) != (i // 2 + 1, "angl" if i % 4 in (0, 3) else "WKWebView"):
                raise ValueError("Incomplete, repeated or out-of-order pair")
        for host in ("angl", "WKWebView"):
            means = [mean for _, name, mean in pairs if host == name]
            print("Speedometer 3.1", host, "median", round(statistics.median(means), 2),
                  "runs", [round(m, 2) for m in means])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("observations", nargs="+", type=Path)
    args = parser.parse_args()
    validate([json.loads(line) for path in args.observations for line in path.read_text().splitlines() if line])


if __name__ == "__main__":
    main()
