"""Prepare a private Xcode project for real Firebase, without an emulator fallback.
Never open or distribute the private project as the public submission source.
"""
import argparse
import json
import importlib.util
import os
from pathlib import Path
import platform
import plistlib
import re
import subprocess
import sys
import tempfile
import classroom
from scripts.configure_hosted_simulator import client_settings, media_setting, write_overlay

CLIENT_PIN = "Configuration/HostedDefaults.xcconfig"
SERVER_PIN = "backend/hosted/media-origin.json"


def check(condition, problem):
    if not condition:
        raise ValueError(problem)


def media_origin(host):
    if host == "":
        return "https://nexus-media.test:9443"
    check(isinstance(host, str) and len(host) <= 253 and
          re.fullmatch(r"(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}", host) and
          not re.search(r"\.(?:test|example|invalid|internal|localhost|local)$", host) and
          not re.search(r"(?:^|\.)example\.(?:org|com|net)$",host),
          "Invalid pinned media host. Do not install.")
    return "https://" + host


def pinned_origin(files):
    # The full project, private launcher and server must agree before installation.
    check(CLIENT_PIN in files and SERVER_PIN in files, "Missing gateway pin.")
    record = json.loads(files[SERVER_PIN])
    check(isinstance(record, dict) and set(record) == {"host"}, "Invalid media record.")
    origin = media_origin(record["host"])
    lines = [line.strip() for line in files[CLIENT_PIN].decode().splitlines()
             if line.strip() and not line.lstrip().startswith("//")]
    check(lines == [
        "NEXUS_FIREBASE_PROJECT_ID =", "NEXUS_FIREBASE_WEB_API_KEY =",
        "NEXUS_FIREBASE_DATABASE_URL =", "NEXUS_CLOUDINARY_CLOUD =",
        '#include? "Hosted.xcconfig"', "NEXUS_ALLOW_LOCAL_EMULATORS = NO",
        "NEXUS_APPROVED_MEDIA_URL = " + media_setting(origin),
        "NEXUS_HIGHLIGHT_MEDIA_URL = $(NEXUS_APPROVED_MEDIA_URL)"
    ], "Client defaults and server media destination disagree.")
    return origin


def settings(original, files=None):
    # No interactive arbitrary endpoint and no Cloudinary API credentials.
    module_path = classroom.ROOT / "Build-Media.py"
    spec = importlib.util.spec_from_file_location("nexus_media", module_path)
    media = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(media)
    check(classroom.digest((classroom.ROOT / "classroom.py").read_bytes()) == media.PIN, "Changed classroom helper.")
    origin = pinned_origin(files if files is not None else classroom.inputs()[1])
    check(set(original) == set(classroom.FIELDS) and not original["NEXUS_HIGHLIGHT_MEDIA_URL"]
          and not original["NEXUS_CLOUDINARY_CLOUD"] and original["NEXUS_FIREBASE_DATABASE_URL"],
          "Use the original private Firebase client settings.")
    config = client_settings(dict(original,
        NEXUS_FIREBASE_DATABASE_URL=original["NEXUS_FIREBASE_DATABASE_URL"].replace("$()", ""),
        NEXUS_HIGHLIGHT_MEDIA_URL=origin))
    check({k for k in config if config[k] != original[k]} == {"NEXUS_HIGHLIGHT_MEDIA_URL"}
          and config["NEXUS_ALLOW_LOCAL_EMULATORS"] == "NO"
          and config["NEXUS_HIGHLIGHT_MEDIA_URL"].replace("$()", "") == origin,
          "Unexpected service configuration.")
    return config


def layout(files):
    pinned_origin(files)
    full = files["NEXUS.xcodeproj/project.pbxproj"].decode()
    check(full.count("baseConfigurationReference = 471000000000000000000001;") == 2
          and full.count("INFOPLIST_KEY_NSMicrophoneUsageDescription = ") == 3
          and full.count("PRODUCT_BUNDLE_IDENTIFIER = BP.NEXUS.Sprint2;") == 2
          and full.count("TARGETED_DEVICE_FAMILY = \"1,2\";") >= 2
          and "path = Configuration/HostedDefaults.xcconfig;" in full
          and "NEXUS_" not in full
          and b"#include" not in files["Configuration/Sprint2.xcconfig"]
          and not any(name.startswith("NEXUS.xcodeproj/") and name.endswith("NEXUS-Emulator.xcscheme")
                      for name in files)
          and "NEXUS_LOCAL_QA" not in full, "Check Xcode app configuration.")
    info = plistlib.loads(files["Configuration/Info.plist"])
    check(info.get("NexusApprovedMediaURL") == "$(NEXUS_APPROVED_MEDIA_URL)" and
          info.get("NSLocalNetworkUsageDescription") and
          not info.get("NSAppTransportSecurity", {}).get("NSAllowsArbitraryLoads") and
          all(info.get(field) == "$(" + key + ")" for key, field in classroom.FIELDS.items()),
          "Missing privacy description or incorrect Info.plist substitution.")


def stage(destination, files, values):
    layout(files)
    check(values["NEXUS_HIGHLIGHT_MEDIA_URL"] == media_setting(pinned_origin(files))
          and values["NEXUS_ALLOW_LOCAL_EMULATORS"] == "NO", "Inconsistent private settings.")
    check(not destination.exists() and not destination.resolve().is_relative_to(classroom.ROOT),
          "Destination must be new and outside the source tree.")
    destination.mkdir(mode=0o700)
    for name, data in files.items():
        if not name.startswith(("Configuration/", "NEXUS/", "NEXUSUITests/", "NEXUS.xcodeproj/")):
            continue
        if name.endswith("/NEXUS-Emulator.xcscheme"):
            continue
        target = destination / name
        target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        with target.open("xb") as output:
            output.write(data)
        check(target.read_bytes() == data, "Staging copy failed verification.")
    # Keep the private file in its original six-field format. The Xcode base
    # configuration sets the approved URL after reading this optional include.
    write_overlay(destination / "Configuration/Hosted.xcconfig",
                  dict(values, NEXUS_HIGHLIGHT_MEDIA_URL=""), classroom.SOURCE)
    return destination / "NEXUS.xcodeproj"


def verify_product(app, values, physical):
    info = plistlib.loads((app / "Info.plist").read_bytes())
    check(info.get("CFBundleIdentifier") == "BP.NEXUS.Sprint2" and (app / "NEXUS").is_file()
          and info.get("DTPlatformName") == ("iphoneos" if physical else "iphonesimulator")
          and {1, 2} <= set(info.get("UIDeviceFamily", []))
          and info.get("MinimumOSVersion") == "26.0"
          and info.get("NSMicrophoneUsageDescription") and info.get("NSLocalNetworkUsageDescription"),
          "Wrong platform or invalid app permissions.")
    check(info.get("NexusApprovedMediaURL") == values["NEXUS_HIGHLIGHT_MEDIA_URL"].replace("$()", "") and
          all(info.get(field, "") == values[k].replace("$()", "") for k, field in classroom.FIELDS.items()),
          "Built settings mismatch. Do not install.")
    classroom.verify_analytics_product(app, info, None)


def build_command(project, derived, variant, physical):
    check(project.name == "NEXUS.xcodeproj" and variant in ("Debug", "Release"),
          "Use the private full project and a known configuration.")
    destination = "generic/platform=iOS" if physical else "generic/platform=iOS Simulator"
    options = ["CODE_SIGNING_ALLOWED=NO"] if physical else ["ARCHS=arm64", "ONLY_ACTIVE_ARCH=NO"]
    return ["xcodebuild", "-project", project.name, "-scheme", "NEXUS",
            "-destination", destination, "-configuration", variant,
            "-derivedDataPath", str(derived), *options, "build"]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("operation", choices=("check", "prepare", "open", "compile-device", "compile-simulators"))
    parser.add_argument("--config", type=Path, default=Path.home() / "NEXUS-Private/Hosted.xcconfig")
    args = parser.parse_args()
    full, files = classroom.inputs()
    layout(files)
    config = classroom.config(args.config)
    values = settings(config, files)
    if pinned_origin(files) == media_origin(""):
        print("Media mode: classroom gateway only. Firebase sign-in can be tested without it.")
        print("Cloudinary requires the operator, network and certificate until an approved HTTPS host is pinned.")
    else:
        print("Media mode: configured external HTTPS gateway. Upload and playback still need a live test.")
    print("Checked private Firebase settings, device inputs and HTTPS destination. No service contacted.")
    if args.operation == "check":
        return
    check(sys.platform == "darwin" and platform.machine() == "arm64", "Use an Apple silicon Mac.")
    check(not any(k in os.environ for k in ["CI", "GITHUB_ACTIONS", "XCODE_XCCONFIG_FILE",
                                             "NEXUS_APPROVED_MEDIA_URL", "NEXUS_CLASSROOM_EMULATOR", *classroom.FIELDS]),
          "Remove inherited build overrides.")
    from scripts.ios_simulator import supported_xcode
    check(supported_xcode(subprocess.check_output(["xcodebuild", "-version"], text=True, timeout=30)),
          "Use Xcode 26.6 or 27 for this handoff.")
    os.umask(0o077)
    directory = Path(tempfile.mkdtemp(prefix="NEXUS-Private-", dir=Path.home()))
    project = stage(directory / "Project", files, values)
    check(classroom.config(args.config) == config, "The external input changed.")
    print("Private working copy only. Never publish this folder.")
    print(project)
    if args.operation == "open":
        subprocess.run(["/usr/bin/open", "-a", "Xcode", str(project)], check=True, timeout=45)
        print("Opened the private project. Select NEXUS and a fresh simulator. Check the Firebase project on the login screen.")
        return
    if args.operation == "prepare":
        print("Open this project in Xcode, use the NEXUS scheme and select a destination.")
        return
    physical = args.operation == "compile-device"
    platform_name = "iphoneos" if physical else "iphonesimulator"
    for variant in (["Debug"] if physical else ["Debug", "Release"]):
        derived = directory / "DerivedData"
        log = directory / f"private-{platform_name}-{variant}.log"
        command = build_command(project, derived, variant, physical)
        with log.open("xb") as stream:
            result = subprocess.run(command, cwd=project.parent, stdout=stream, stderr=subprocess.STDOUT, timeout=2400)
        summary = full.check_log(log, result.returncode)
        print(variant, platform_name, "warnings", summary["warning_lines"], "errors", summary["error_lines"])
        check(summary["clean"], "Inspect the private build log. No clean build recorded.")
        product = derived / f"Build/Products/{variant}-{platform_name}/NEXUS.app"
        verify_product(product, values, physical)
        if not physical:
            classroom.product(product, values, full)
    if not physical:
        print("Both simulator builds checked. No UI tests or sign-in were performed.")
        return
    print("Unsigned device compilation only. Pairing, signing, installation and voice still require the real device.")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, KeyError, subprocess.SubprocessError):
        raise SystemExit("Stopped. Check the archive and private overlay, Xcode 26.6 or 27, device SDK and private log if created.") from None
