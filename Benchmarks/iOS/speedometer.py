#!/usr/bin/env python3
"""Run matched CPU/browser work on an isolated iPad simulator. Requires Xcode and XcodeGen."""
import argparse
import functools
import hashlib
import http.server
import pathlib
import shutil
import subprocess
import tempfile
import threading
import uuid

HERE = pathlib.Path(__file__).resolve().parent
REPO = HERE.parents[1]
REVISION = "1386415be8fef2f6b6bbdbe1828872471c5d802a"
DIGEST = "cfefa818d7789ed2f2b9f3f1bf608cc35e4e8241489eef47049296ce92791313"


class Fixture(http.server.SimpleHTTPRequestHandler):
    extensions_map = {**http.server.SimpleHTTPRequestHandler.extensions_map, ".mjs": "text/javascript"}

    def log_message(self, *args):
        pass


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("simulator", type=uuid.UUID)
    parser.add_argument("--rounds", type=int, default=6)
    parser.add_argument("--archive", type=pathlib.Path, help="local copy of the pinned release source")
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error("choose a positive number of rounds")
    build = REPO / "build"
    build.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="speedometer-", dir=build) as temp:
        root = pathlib.Path(temp)
        archive = args.archive or root / "speedometer.tar.gz"
        if args.archive is None:
            subprocess.run(["curl", "-fsSL", "--retry", "3", "-o", archive,
                            "https://codeload.github.com/WebKit/Speedometer/tar.gz/" + REVISION], check=True)
        if hashlib.sha256(archive.read_bytes()).hexdigest() != DIGEST:
            raise SystemExit("Unexpected archive SHA-256")
        target = root / "web"
        target.mkdir()
        subprocess.run(["tar", "-xzf", archive, "-C", target, "--strip-components", "1"], check=True)
        for name in ("iOS", "Sources/AnglCore", "packaging/AppIcon.icon", "Shared"):
            shutil.copytree(REPO / name, root / name, ignore=shutil.ignore_patterns("*.xcodeproj", "build", "DerivedData"))
        for name in ("LICENSE", "VERSION"):
            shutil.copy2(REPO / name, root / name)
        tests = root / "iOS" / "SupportTests"
        shutil.copy2(HERE / "SpeedometerTests.swift", tests)
        handler = functools.partial(Fixture, directory=str(target))
        with http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
            port = server.server_address[1]
            (tests / "SpeedometerOrigin.swift").write_text(
                'import Foundation\nlet speedometerRoot = URL(string: "http://127.0.0.1:%d/")!\n'
                'let speedometerRounds = %d\n' % (port, args.rounds), encoding="utf-8")
            threading.Thread(target=server.serve_forever, daemon=True).start()
            try:
                subprocess.run(["xcodegen", "generate", "--quiet"], cwd=root / "iOS", check=True)
                subprocess.run(["xcodebuild", "-project", "Angl.xcodeproj", "-scheme", "Angl",
                                "-derivedDataPath", root / "DerivedData", "-configuration", "Release",
                                "-destination", "platform=iOS Simulator,id=" + str(args.simulator).upper(),
                                "ONLY_ACTIVE_ARCH=YES", "ENABLE_TESTABILITY=YES", "-parallel-testing-enabled", "NO",
                                "-only-testing:AnglTests/SpeedometerTests", "test"], cwd=root / "iOS", check=True)
            finally:
                server.shutdown()


if __name__ == "__main__":
    main()
