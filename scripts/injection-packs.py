#!/usr/bin/env python3
"""Refresh the two Blood streams, or verify the copies staged for signing."""
import argparse
from pathlib import Path
import os
import struct
import subprocess
import tempfile
import zlib

ROOT = Path(__file__).resolve().parents[1]
INPUT = ROOT / "Resources/web/inject"
PACKS = ROOT / "packaging/inject"
NAMES = ("adguard-scriptlets.js", "darkreader.js")
LIMIT = 1024 * 1024


def verify(name, data, raw):
    if not 0 < len(raw) <= LIMIT or not 4 < len(data) <= LIMIT:
        raise ValueError(f"{name}: invalid script or pack size")
    raw.decode("utf-8")
    stream = zlib.decompressobj()
    if (data[:4] != struct.pack("<I", len(raw))
            or stream.decompress(data[4:], LIMIT + 1) != raw
            or not stream.eof or stream.unused_data):
        raise ValueError(f"{name}: corrupt or stale pack, run scripts/injection-packs.py --refresh")


def refresh(tmp):
    compiler = Path.home() / ".local/opt/blood-0.0.23/blood"
    binary = tmp / "pack-bin"
    subprocess.run([compiler, "--db", tmp / "db", "build", "--release", "--opt", "z", "-o", binary],
                   cwd=ROOT / "scripts/pack", env=dict(os.environ, BLOOD_TOOLCHAIN="local"), check=True)
    PACKS.mkdir(exist_ok=True)
    for name in NAMES:
        raw = (INPUT / name).read_bytes()
        body = subprocess.check_output([binary], input=raw)
        data = struct.pack("<I", len(raw)) + b"\x78\xda" + body + struct.pack(">I", zlib.adler32(raw))
        verify(name, data, raw)
        (PACKS / (name + ".blood")).write_bytes(data)


def check(resources):
    for name in NAMES:
        packed = name + ".blood"
        path = resources / "web/inject" / packed
        if list(resources.rglob(name)) or list(resources.rglob(packed)) != [path]:
            raise ValueError(f"{name}: expected only {path}")
        verify(name, path.read_bytes(), (INPUT / name).read_bytes())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--refresh", action="store_true")
    mode.add_argument("--check", type=Path, metavar="RESOURCES")
    args = parser.parse_args()
    if args.refresh:
        with tempfile.TemporaryDirectory() as directory:
            refresh(Path(directory))
    else:
        check(args.check)
