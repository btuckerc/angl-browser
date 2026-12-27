#!/usr/bin/env python3
"""Build two simulator-only apps, provision a new simulator and time alternating pairs."""
import argparse
import hashlib
import http.server
import json
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import threading
import time
import uuid

ROOT = Path(__file__).resolve().parent
NAMES = ("Swift", "ObjC")
DEVICE = "com.apple.CoreSimulator.SimDeviceType.iPhone-17e"
RUNTIME = "com.apple.CoreSimulator.SimRuntime.iOS-27-0"
BASE_ID = "dev.btuckerc.angl.hostprobe."


def command(*args, env=None, timeout=180):
    return subprocess.check_output(args, env=env, timeout=timeout, cwd=ROOT, text=True).strip()


def sim(*args, **kwargs):
    return command("xcrun", "simctl", *args, **kwargs)


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def build(temp):
    sdk = command("xcrun", "--sdk", "iphonesimulator", "--show-sdk-path")
    target = "arm64-apple-ios18.0-simulator"
    objc = ["xcrun", "--sdk", "iphonesimulator", "clang", "-target", target, "-isysroot", sdk, "-O2", "-fobjc-arc",
            "-Wall", "-Werror", "-fmodules", "-fmodules-cache-path=" + str(temp / "modules")]
    frameworks = [item for f in ("Foundation", "UIKit", "WebKit", "QuartzCore") for item in ("-framework", f)]
    driver = temp / "Driver.o"
    command(*objc, "-c", "Driver.m", "-o", driver)
    digest = {}
    for name in NAMES:
        app = temp / (name + ".app")
        app.mkdir()
        info = dict(CFBundleIdentifier=BASE_ID + name.lower(), CFBundleName=name,
                    CFBundleVersion="1", CFBundleShortVersionString="1.0", CFBundlePackageType="APPL",
                    CFBundleExecutable="Probe", UIDeviceFamily=[1], MinimumOSVersion="18.0",
                    LSRequiresIPhoneOS=True, UILaunchScreen={},
                    UISupportedInterfaceOrientations=["UIInterfaceOrientationPortrait"],
                    NSAppTransportSecurity={"NSAllowsLocalNetworking": True},
                    UIApplicationSceneManifest={"UIApplicationSupportsMultipleScenes": False,
                                                "UISceneConfigurations": {}})
        (app / "Info.plist").write_bytes(plistlib.dumps(info))
        exe = app / "Probe"
        if name == "Swift":
            command("xcrun", "--sdk", "iphonesimulator", "swiftc", "-target", target, "-sdk", sdk, "-module-name", "SwiftHost",
                    "-module-cache-path", temp / "modules", "-O", "-swift-version", "6",
                    "-whole-module-optimization", "-parse-as-library", "-import-objc-header",
                    "Host.h", "Host.swift", driver, *frameworks, "-o", exe)
        else:
            command(*objc, "Host.m", driver, *frameworks, "-o", exe)
        if "IOSSIMULATOR" not in command("xcrun", "vtool", "-show-build", exe):
            raise RuntimeError("Expected an iOS simulator executable")
        command("codesign", "-s", "-", "--force", app)
        command("codesign", "--verify", "--strict", app)
        digest[name] = sha256(exe)
    return digest


class Page(http.server.BaseHTTPRequestHandler):
    fixture = (ROOT / "fixture.html").read_bytes()

    def do_GET(self):
        if self.path not in ("/first", "/again", "/other"):
            self.send_error(404)
            return
        self.server.pages.append(self.path)
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(self.fixture)))
        self.end_headers()
        self.wfile.write(self.fixture)

    def log_message(self, *args):
        pass


def run(device, server, name):
    bundle = BASE_ID + name.lower()
    container = Path(sim("get_app_container", device, bundle, "data"))
    record = container / "Documents" / "result.json"
    record.unlink(missing_ok=True)
    server.pages.clear()
    env = dict(os.environ, SIMCTL_CHILD_PAIR_ORIGIN=f"http://127.0.0.1:{server.server_port}/")
    sim("launch", device, bundle, env=env)
    until = time.monotonic() + 50
    while not record.exists():
        if time.monotonic() > until:
            raise RuntimeError(f"Timed out waiting for {name}, requests {server.pages!r}")
        time.sleep(0.1)
    row = json.loads(record.read_text())
    if "failure" in row:
        raise RuntimeError(f"{name} trial failed: {row['failure']}")
    if server.pages != ["/first", "/again", "/other"]:
        raise RuntimeError(f"Expected exactly three page loads for {name}, got {server.pages!r}")
    sim("terminate", device, bundle)
    time.sleep(0.5)
    return row


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--rounds", type=int, default=12, help="positive even count of measured pairs")
    parser.add_argument("--output", type=Path, default=Path("observations.jsonl"))
    args = parser.parse_args()
    if args.rounds < 2 or args.rounds % 2:
        parser.error("rounds must be even, at least 2")
    with tempfile.TemporaryDirectory(prefix="angl-pair-") as folder, args.output.open("x") as output:
        temp = Path(folder)
        hashes = build(temp)
        metadata = dict(xcode=command("xcodebuild", "-version"), clang=command("xcrun", "clang", "--version").splitlines()[0],
                        swift=command("xcrun", "swiftc", "--version").splitlines()[0],
                        chip=command("sysctl", "-n", "machdep.cpu.brand_string"), macOS=command("sw_vers", "-productVersion"),
                        device=DEVICE, runtime=RUNTIME, executableSHA256=hashes, rounds=args.rounds,
                        sourceSHA256={n: sha256(ROOT / n) for n in ["Host.h", "Host.m", "Host.swift", "Driver.m",
                                                                  "fixture.html", "run.py"]})
        print(json.dumps(metadata, sort_keys=True), file=output, flush=True)
        device = sim("create", "angl-host-pair-" + uuid.uuid4().hex[:10], DEVICE, RUNTIME)
        print("Disposable simulator", device, flush=True)
        try:
            uuid.UUID(device)
            sim("bootstatus", device, "-b", timeout=300)
            for name in NAMES:
                sim("install", device, temp / (name + ".app"))
            with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Page) as server:
                server.pages = []
                threading.Thread(target=server.serve_forever, daemon=True).start()
                for number in range(args.rounds + 1):
                    for position, name in enumerate(NAMES if number % 2 else NAMES[::-1], 1):
                        row = run(device, server, name)
                        row.update(round=number, order=position, language=name)
                        print(json.dumps(row, sort_keys=True), file=output, flush=True)
                        print("Pair", number, name, "first-ready ms", round(row["loads"][0]["readyMs"], 2), flush=True)
                server.shutdown()
        finally:
            try:
                subprocess.run(["xcrun", "simctl", "shutdown", device], timeout=90, check=False)
            finally:
                sim("delete", device)


if __name__ == "__main__":
    main()
