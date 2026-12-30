#!/usr/bin/env python3
"""Build the Sprint 2 simulator app, launch it on two selected devices and optionally zip it."""
import argparse
import hashlib
import json
import platform
import plistlib
import re
import subprocess
import tempfile
import uuid
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BUNDLE_ID = "BP.NEXUS.Sprint2"
CLIP_IDS = ("rl-backboard", "val-retake", "ow-peel", "apex-ring")


def require(condition, message):
    if not condition:
        raise ValueError(message)


def device_pair(inventory, iphone, ipad):
    selected = []
    for udid, family in ((iphone, "iPhone"), (ipad, "iPad")):
        canonical = str(uuid.UUID(udid)).upper()
        match = next(((runtime, device) for runtime, entries in inventory["devices"].items()
                      for device in entries if device["udid"].upper() == canonical), None)
        require(match, f"Cannot find available simulator {udid}.")
        runtime, device = match
        model = device["deviceTypeIdentifier"].split(".")[-1]
        require(device["isAvailable"] and model.startswith(family + "-"),
                f"{udid} must identify an available {family} simulator.")
        selected.append((canonical, device["name"], runtime))
    return selected


def bundle_contents(app, *, hosted=False):
    with (app / "Info.plist").open("rb") as handle:
        info = plistlib.load(handle)
    if hosted:
        require(info.get("NexusAllowLocalEmulators") == "NO", "Hosted archive must disable loopback Firebase.")
    require(info.get("CFBundleIdentifier") == BUNDLE_ID, "Unexpected bundle identifier.")
    require(info.get("CFBundleExecutable") == "NEXUS", "Unexpected bundle executable.")
    require(info.get("MinimumOSVersion") == "26.0", "Check the changed minimum OS.")
    require(set(info.get("UIDeviceFamily", [])) == {1, 2}, "Both iPhone and iPad must be supported.")
    require(info.get("NSMicrophoneUsageDescription", "").strip(), "Missing microphone purpose string.")
    with (app / "PrivacyInfo.xcprivacy").open("rb") as handle:
        privacy = plistlib.load(handle)
    require(any(row.get("NSPrivacyAccessedAPIType") == "NSPrivacyAccessedAPICategoryUserDefaults"
                and "CA92.1" in row.get("NSPrivacyAccessedAPITypeReasons", [])
                for row in privacy.get("NSPrivacyAccessedAPITypes", [])),
            "Missing app-owned UserDefaults declaration.")
    require(info.get("UILaunchScreen", {}).get("UIImageName") == "NexusLaunchLogo", "Missing branded launch.")
    require(info.get("FIREBASE_ANALYTICS_COLLECTION_ENABLED") is False, "Unsafe analytics default.")
    require(info.get("NSLocalNetworkUsageDescription", "").strip(), "Missing direct voice network purpose.")
    files = ["NEXUS", "Info.plist", "PrivacyInfo.xcprivacy", "Assets.car", "lounge-voice.html"]
    files.extend("nexus-voice-" + icon + ".svg" for icon in ("mic", "mic-off", "headphones", "leave", "confirm-leave"))
    for stem in CLIP_IDS:
        for name in (stem + ".mp4", stem + "-poster.jpg"):
            relative = name if (app / name).is_file() else "Media/" + name
            files.append(relative)
    for name in files:
        require((app / name).is_file() and (app / name).stat().st_size > 0, f"Missing or empty {name}")
    return files


def run(*args):
    subprocess.run(args, check=True, cwd=ROOT)


def output(*args):
    return subprocess.check_output(args, text=True, cwd=ROOT)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("iphone", help="available iPhone simulator UDID")
    parser.add_argument("ipad", help="available iPad simulator UDID")
    parser.add_argument("--package", action="store_true", help="also write and verify a local ZIP")
    args = parser.parse_args()
    require(platform.system() == "Darwin" and platform.machine() == "arm64",
            "Run in a native Terminal on an Apple silicon Mac with full Xcode.")
    scheme = ROOT / "NEXUS.xcodeproj/xcshareddata/xcschemes/NEXUS.xcscheme"
    require(scheme.is_file() and (ROOT / "NEXUS/PrivacyInfo.xcprivacy").is_file(),
            "Expected the Sprint 2 source tree and shared NEXUS scheme.")
    devices = device_pair(json.loads(output("xcrun", "simctl", "list", "devices", "available", "-j")),
                          args.iphone, args.ipad)
    build = ROOT / "build"
    build.mkdir(exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix="simulator-", dir=build))
    print(f"Local verification directory: {work}", flush=True)
    run("xcodebuild", "-version")
    run("xcrun", "swift", "--version")
    run("xcrun", "swift", "test", "--disable-automatic-resolution", "--scratch-path", work / "SwiftPM")
    derived = work / "DerivedData"
    run("xcodebuild", "-project", "NEXUS.xcodeproj", "-scheme", "NEXUS", "-configuration", "Debug",
        "-destination", "generic/platform=iOS Simulator", "-derivedDataPath", derived,
        "CODE_SIGNING_ALLOWED=NO", "ARCHS=arm64", "ONLY_ACTIVE_ARCH=NO",
        *(["NEXUS_ALLOW_LOCAL_EMULATORS=NO"] if args.package else []), "build")
    app = derived / "Build/Products/Debug-iphonesimulator/NEXUS.app"
    expected = bundle_contents(app, hosted=args.package)
    binary = app / "NEXUS"
    require("arm64" in output("xcrun", "lipo", "-archs", binary).split(), "Missing ARM64 executable.")
    build_info = output("xcrun", "vtool", "-show-build", binary)
    require(re.search(r"^\s*platform\s+IOSSIMULATOR\s*$", build_info, re.MULTILINE),
            f"Expected an iOS Simulator executable. Mach-O build information:\n{build_info}")
    print(build_info, flush=True)
    for udid, name, runtime in devices:
        print(f"Launching on {name} ({runtime}, {udid})", flush=True)
        run("xcrun", "simctl", "bootstatus", udid, "-b")
        run("xcrun", "simctl", "install", udid, app)
        run("xcrun", "simctl", "launch", "--terminate-running-process", udid, BUNDLE_ID)
    if args.package:
        archive = work / "NEXUS-Sprint2-simulator.zip"
        run("ditto", "-c", "-k", "--norsrc", "--keepParent", app, archive)
        with zipfile.ZipFile(archive) as zipped:
            packaged = set(zipped.namelist())
            require(all(f"NEXUS.app/{item}" in packaged for item in expected),
                    "An expected app resource is missing from the ZIP.")
            require(zipped.testzip() is None, "ZIP integrity check failed.")
        digest = hashlib.sha256()
        with archive.open("rb") as handle:
            for chunk in iter(lambda: handle.read(1024 * 1024), b""):
                digest.update(chunk)
        print(f"{digest.hexdigest()}  {archive.name}")
    print(f"Launch commands succeeded. Continue both interactive walkthroughs. Artifacts: {work}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError, zipfile.BadZipFile) as error:
        raise SystemExit(f"Verification stopped: {error}") from None
