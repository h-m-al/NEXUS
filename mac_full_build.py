"""Build the unmodified Xcode project with its pinned Firebase dependencies in a clean folder."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile

from review_mac import BASE, MANIFEST, PBX, require, verified
from scripts.verify_simulator import bundle_contents

APP = "NEXUS.app"
DIAGNOSTIC = re.compile(r"(?i)\b(warning|error|fatal error):\s")


def inputs():
    files = verified()
    project = files[PBX].decode("utf-8")
    require("NEXUS_LOCAL_QA" not in project and "version = 12.6.0;" in project and
            "productName = FirebaseAnalyticsCore;" in project and "productName = FirebaseCore;" in project,
            "Check that the original Firebase package references are present.")
    return files


def command(configuration, products):
    return ["xcodebuild", "-project", "NEXUS.xcodeproj", "-scheme", "NEXUS",
            "-destination", "generic/platform=iOS Simulator", "-configuration", configuration,
            "-derivedDataPath", str(products), "build"]


def inspect_product(app):
    plist = plistlib.loads((app / "Info.plist").read_bytes())
    require(plist["CFBundleIdentifier"] == "BP.NEXUS.Sprint2" and
            (app / "NEXUS").is_file(), "Expected a built NEXUS Simulator application.")
    require(plist.get("DTPlatformName") == "iphonesimulator" or
            "iPhoneSimulator" in plist.get("CFBundleSupportedPlatforms", []), "Wrong build platform.")
    require({1, 2} <= set(plist.get("UIDeviceFamily", [])), "Expected iPhone and iPad support.")
    require(plist.get("MinimumOSVersion") == "26.0", "Expected an iOS 26.0 deployment target.")
    require(bool(plist.get("NSMicrophoneUsageDescription")), "Microphone usage description missing.")
    return {k:plist.get(k) for k in ("CFBundleIdentifier", "MinimumOSVersion", "UIDeviceFamily")}


def check_log(log, rc):
    warnings, errors, success = 0, 0, False
    with log.open(encoding="utf-8", errors="replace") as stream:
        for line in stream:
            if "** BUILD SUCCEEDED **" in line:
                success = True
            message = DIAGNOSTIC.search(line)
            if message and message.group(1).lower() == "warning":
                warnings += 1
            elif message:
                errors += 1
    return dict(return_code=rc, warning_lines=warnings, error_lines=errors, build_success_marker=success,
                clean=rc == 0 and success and warnings == 0 and errors == 0)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check-only",action="store_true",help="Check inputs only without running Xcode")
    args = parser.parse_args()
    files = inputs()
    source_hash = hashlib.sha256(MANIFEST.read_bytes()).hexdigest()
    if args.check_only:
        print("Full project inputs verified. No native build executed.",source_hash[:12])
        return
    require(sys.platform == "darwin", "Run on the class Mac with Xcode installed.")
    require(not os.getenv("XCODE_XCCONFIG_FILE"), "Clear external Xcode build overrides and try again.")
    os.umask(0o077)
    version = subprocess.check_output(["xcodebuild", "-version"],text=True,timeout=30).strip()
    from scripts.ios_simulator import supported_xcode
    require(supported_xcode(version), "Select Xcode 26.6 or 27 in Settings > Locations.")
    root = Path(tempfile.mkdtemp(prefix="NEXUS-Full-"+source_hash[:12]+"-", dir=BASE.parent))
    print("Private build results",root,flush=True)
    workspace = root/"Project"
    for key,data in files.items():
        workfile = workspace/key
        workfile.parent.mkdir(parents=True,exist_ok=True)
        workfile.write_bytes(data)
    result = {"xcode":version,"manifest_sha256":source_hash,"target":"generic iOS Simulator",
              "scope":"Full SDK build only. No launch, UI, hosted connection or Analytics event tested.",
              "configurations":{}}
    for name in ["Debug","Release"]:
        print("Building",name,"with the full Firebase package",flush=True)
        log = root/(name+".log")
        with log.open("xb") as handle:
            rc = subprocess.run(command(name,root/"DerivedData"),cwd=workspace,
                                stdout=handle,stderr=subprocess.STDOUT,timeout=2400).returncode
        report = check_log(log,rc)
        if rc == 0:
            try:
                app = root/"DerivedData"/"Build"/"Products"/(name+"-iphonesimulator")/APP
                report["product"] = inspect_product(app)
                report["bundle_files_checked"] = len(bundle_contents(app))
            except (OSError,KeyError,TypeError,ValueError,plistlib.InvalidFileException):
                report.update(clean=False, product_check="Check the product path and built Info.plist.")
        result["configurations"][name] = report
        print(name,"clean" if report["clean"] else "needs review",report["warning_lines"],"warning lines,",
              report["error_lines"],"error lines",flush=True)
        (root/"Summary.json").write_text(json.dumps(result,indent=2)+"\n")
        if rc != 0:
            break
    require(all((workspace/key).read_bytes()==data for key,data in files.items()),
            "Build inputs changed during compilation. Inspect the private logs.")
    require(len(result["configurations"])==2 and all(r["clean"] for r in result["configurations"].values()),
            "Full build needs attention. Inspect the first warning or error in the private build folder.")
    print("Both full Simulator configurations built without detected diagnostics. Test actual devices separately.")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        sys.exit(str(error))
