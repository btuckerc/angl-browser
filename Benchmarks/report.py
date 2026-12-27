#!/usr/bin/env python3
"""Build a portable, offline view of the browser and native-host measurements."""
import argparse
import csv
import gzip
import hashlib
import importlib.util
import json
import math
import statistics
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent


def verify(executable):
    """Recompute the CSVs from their original records in a temporary directory."""
    inputs = [
        ("Windows", "summarize.py", "data/" + name + ".jsonl.gz", name + ".csv")
        for name in ("profiles", "winbox", "speedometer")
    ] + [
        ("WindowsLanguage", "paired.py", "trials.jsonl.gz", "trials.csv"),
        ("iOSLanguage", "summarize.py", "observations.jsonl", "observations.csv")
    ]
    with tempfile.TemporaryDirectory() as scratch:
        for folder, script, raw, output in inputs:
            path = ROOT / folder
            generated = Path(scratch) / output
            subprocess.run([sys.executable, str(path / script), str(path / raw), "--csv", str(generated)],
                           check=True, stdout=subprocess.DEVNULL)
            if generated.read_text() != (path / output).read_text():
                raise ValueError("Observations disagree with " + output)
    digests = set()
    for filename in ("winbox", "speedometer"):
        with gzip.open(ROOT / "Windows" / "data" / (filename + ".jsonl.gz"), "rt") as source:
            rows = [json.loads(line) for line in source]
            (digest,) = {row["sha256"].lower() for row in rows if row["name"] == "angl"}
            digests.add(digest)
    if len(digests) != 1 or (executable and hashlib.sha256(executable.read_bytes()).hexdigest() not in digests):
        raise ValueError("Windows benchmarks must use the same angl executable")
    print("Verified the recorded tables and angl.exe SHA-256", digests.pop())


def module(folder):
    path = ROOT / folder / "summarize.py"
    spec = importlib.util.spec_from_file_location(folder, path)
    report = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(report)
    return report


def csv_rows(name):
    with (ROOT / name).open(newline="", encoding="utf-8") as stream:
        return list(csv.DictReader(stream))


def observations(name):
    return [json.loads(line) for line in (ROOT / name).read_text().splitlines() if line]


def series(samples):
    values = list(map(float, samples))
    if not values or not all(0 < value < math.inf for value in values):
        raise ValueError("Missing or invalid data")
    return {"values": values, "median": statistics.median(values)}


def metric(title, left, right, unit="ms", digits=1):
    a, b = series(left), series(right)
    if len(a["values"]) != len(b["values"]):
        raise ValueError("Unequal sample sizes")
    return {"name": title, "unit": unit, "digits": digits, "data": [a, b]}


def windows(table, phase, column, label, unit="ms", digits=1, names=("angl", "cefclient")):
    groups = [[row for row in table if row["browser"] == name and row["phase"] == phase]
              for name in names]
    for group in groups:
        if [int(row["round"]) for row in group] != list(range(1, len(group) + 1)):
            raise ValueError("Missing or out-of-order trials")
    return metric(label, *[[row[column] for row in group] for group in groups], unit, digits)


def comparisons():
    win = csv_rows("Windows/winbox.csv")
    speed = csv_rows("Windows/speedometer.csv")
    lang = csv_rows("WindowsLanguage/trials.csv")
    ios = observations("iOS/interaction.jsonl")
    ios_speed = observations("iOS/speedometer.jsonl")
    module("iOS").validate(ios + ios_speed)
    native = list(module("iOSLanguage").validate(ROOT / "iOSLanguage/observations.jsonl"))

    def win_lang(phase, column, label, unit="ms", digits=1):
        return windows(lang, phase, column, label, unit, digits, names=("C++", "Rust"))

    def apple_lang(label, key, digits):
        return metric(label, *[[row[key] for row in native if row["language"] == name]
                               for name in ("Swift", "ObjC")], digits=digits)

    return [
        {"labels": ["angl · WebView2", "CEF · cefclient"],
         "context": "Windows 11 on Winbox · Ryzen 9 9950X3D · GeForce RTX 4090",
         "note": "Both use Chromium 158. Fresh starts use empty profiles. Restarts reuse a profile, with angl restoring the tab. Memory sums private commit across the browser processes.",
         "rows": [
             windows(speed, "speedometer", "score", "Speedometer 3.1", "", 2),
             windows(win, "fresh", "to_paint_report_ms", "Fresh launch to paint report"),
             windows(win, "restart", "to_paint_report_ms", "Restart to paint report"),
             windows(win, "warm", "fcp_ms", "Warm page to first contentful paint"),
             windows(win, "warm", "private_mib", "Memory after warm navigation", "MiB")]},
        {"labels": ["angl", "WKWebView"],
         "context": "iPhone and iPad simulators · Apple M2 Max · Optimized builds",
         "note": "The baseline is a plain WKWebView of the same size. The grid test measures time to the second animation callback. These results describe the simulator.",
         "rows": [metric("Speedometer 3.1 · iPad Pro",
                         *[[statistics.fmean(r["scores"]) for r in ios_speed if r["host"] == h]
                           for h in ("angl", "WKWebView")], unit="", digits=2)] +
                 [metric("Grid · " + row["device"], row["angl.renderMs"], row["reference.renderMs"])
                  for row in ios]},
        {"labels": ["C++", "Rust"],
         "context": "Windows 11 on Winbox · Two minimal WebView2 hosts",
         "note": "These tests hold WebView2 and the page workload constant. Each pair reverses which program starts first compared with the previous pair. Launch order affected the results.",
         "rows": [
             win_lang("fresh", "to_paint_report_ms", "Fresh launch to paint report"),
             win_lang("restart", "to_paint_report_ms", "Restart to paint report"),
             win_lang("warm", "fcp_ms", "Warm page to first contentful paint"),
             win_lang("warm", "host_mib", "Host memory after warm navigation", "MiB", 2)]},
        {"labels": ["Swift", "Objective-C"],
         "context": "iPhone 17e simulator · iOS 27 · Two minimal WKWebView hosts",
         "note": "Timing starts after the app scene becomes active. Tab switching measures synchronous view changes. Drawing can continue after the measurement ends.",
         "rows": [
             apple_lang("First page ready", "first_ready_ms", 1),
             apple_lang("Warm navigation", "again_ready_ms", 2),
             apple_lang("Page in a second view", "other_ready_ms", 1),
             apple_lang("Switch between two live views", "switch_median_ms", 3)]}
    ]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--exe", type=Path, help="Also verify the executable from the Windows ZIP")
    args = parser.parse_args()
    verify(args.exe)
    content = json.dumps(comparisons(), separators=(",", ":"), allow_nan=False).replace("<", r"\u003c")
    template = (ROOT / "report.html").read_text()
    if template.count("/*MEASUREMENTS*/[]") != 1:
        raise ValueError("Missing data slot")
    page = template.replace("/*MEASUREMENTS*/[]", content)
    args.output.write_text(page, encoding="utf-8")


if __name__ == "__main__":
    main()
