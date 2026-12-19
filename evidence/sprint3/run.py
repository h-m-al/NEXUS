"""Run only inside firebase emulators:exec, from the isolated backend directory."""

import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import uuid
import zlib


SOURCE = "2f7a8cfe2104cc9a0924bfcbf491f1ef4f154e56"
TEST = "NEXUSUITests/Sprint3EvidenceTests/testConnectedLoungeReport"
IMAGES = ("01-leave-confirmation", "02-report-participant", "03-private-receipt", "04-proposed-suspension")
HERE = Path(__file__).resolve().parent


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def output(*args):
    return subprocess.check_output(args, text=True, timeout=90).strip()


def attachments(directory):
    """Only explicitly named XCTest attachments may leave the temporary runner."""
    groups = json.loads((directory / "manifest.json").read_text())
    files = {}
    for group in groups:
        for entry in group["attachments"]:
            suggested = entry.get("suggestedHumanReadableName") or entry["exportedFileName"]
            for stem in (*IMAGES, "native-report-id"):
                # Xcode may append a timestamp or index to a named attachment.
                if not re.match(re.escape(stem) + r"(?=[._ ]|$)", suggested):
                    continue
                path = directory / entry["exportedFileName"]
                require(not entry.get("isAssociatedWithFailure") and not path.is_symlink()
                        and path.resolve().parent == directory.resolve() and path.is_file()
                        and stem not in files and path not in files.values(),
                        "Missing, ambiguous or unsafe attachment for " + stem)
                files[stem] = path
    require(len(files) == len(IMAGES) + 1, "Missing named attachments. Found " + ", ".join(files))
    return files


def png_size(data):
    """Check the original screen bytes in place, including every PNG chunk checksum."""
    require(data.startswith(b"\x89PNG\r\n\x1a\n") and data[8:16] == b"\0\0\0\rIHDR", "Missing PNG header")
    size = tuple(int.from_bytes(data[i:i+4], "big") for i in (16, 20))
    require(min(size) > 0, "Empty PNG image")
    offset, pixels = 8, False
    while offset + 12 <= len(data):
        length = int.from_bytes(data[offset:offset+4], "big")
        end = offset + 12 + length
        kind = data[offset+4:offset+8]
        require(end <= len(data) and zlib.crc32(data[offset+4:end-4]) == int.from_bytes(data[end-4:end], "big"),
                "Invalid PNG chunk or checksum")
        if kind == b"IEND":
            require(length == 0 and pixels and end == len(data), "Incomplete PNG or trailing data")
            return size
        pixels |= kind == b"IDAT" and length > 0
        offset = end
    raise RuntimeError("Missing final PNG chunk")


def extract(root, result, counts, runtime, model):
    print("Exporting named XCTest attachments")
    directory = root / "attachments"
    subprocess.run(["xcrun", "xcresulttool", "export", "attachments", "--path", result,
                    "--output-path", directory], check=True, timeout=90, stdout=subprocess.DEVNULL)
    files = attachments(directory)
    report = json.loads((root / "backend/.runtime/verified.json").read_text())
    require(files["native-report-id"].read_text().strip() == report["reportID"],
            "The native receipt and the moderator's Firestore record differ")
    hashes = {}
    dimensions = set()
    for stem in IMAGES:
        data = files[stem].read_bytes()
        dimensions.add(png_size(data))
        hashes[stem + ".png"] = hashlib.sha256(data).hexdigest()
    require(len(dimensions) == 1, "Unexpected change in screenshot resolution")
    require(len(set(hashes.values())) == len(IMAGES), "Duplicate screenshots")
    manifest = {
        "source": SOURCE, "harness": os.environ["GITHUB_SHA"], "run": os.environ["GITHUB_RUN_ID"],
        "attempt": os.environ["GITHUB_RUN_ATTEMPT"], "test": TEST, "summary": counts,
        "xcode": output("xcodebuild", "-version"), "runtime": runtime, "device": model,
        "backend": "demo-nexus Firebase emulators on simulator host",
        "peer": "Seeded participant joined with its own token through the Realtime Database API",
        "report": report, "screenPixels": dimensions.pop(), "sha256": hashes,
    }
    verified = root / "verified"
    verified.mkdir()
    for stem in IMAGES:
        shutil.copyfile(files[stem], verified / (stem + ".png"))
    (verified / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print("Four original PNGs verified. Native receipt matched one pending report.", flush=True)


def diagnostics(log):
    # Only allowlisted locations, markers and error classes. XCTest logs can include
    # typed values, UI hierarchies, session data and the generated test source.
    text = log.read_text(errors="replace")
    locations = re.findall(r"[\w.-]+\.swift:\d+(?::\d+)?: error:", text)
    stages = re.findall(r"NEXUS_STAGE_[A-Z_]+", text)
    print("Xcode failure locations:", locations[-6:], "Last stage:", stages[-1:] or ["before UI or unknown"])
    for phrase in ("Unable to find a destination", "CodeSign failed", "Failed to boot",
                   "Failed to launch", "Failed to install", "Failed to get matching snapshot",
                   "Multiple matching elements", "Expected visible content", "Expected screen did not load",
                   "Keyboard obscures screenshot", "Missing multiline field", "Missing login submit button",
                   "TEST BUILD FAILED", "TEST FAILED"):
        if phrase.lower() in text.lower():
            print("Xcode diagnostic:", phrase)


def native_test(root, device, result):
    # Keep full test logs, keyboard input and automatic screenshots off the artifact allowlist.
    log = root / "xcodebuild.log"
    command = [
        "xcodebuild", "test", "-project", "NEXUS.xcodeproj", "-scheme", "NEXUS",
        "-configuration", "Debug", "-destination", "platform=iOS Simulator,id=" + device,
        "-derivedDataPath", str(root / "DerivedData"), "-resultBundlePath", str(result),
        "-parallel-testing-enabled", "NO", "-only-testing:" + TEST,
        "NEXUS_ALLOW_LOCAL_EMULATORS=YES", "NEXUS_FIREBASE_PROJECT_ID=",
        "NEXUS_FIREBASE_WEB_API_KEY=", "NEXUS_FIREBASE_DATABASE_URL=", "NEXUS_CLOUDINARY_CLOUD=",
    ]
    print("Running " + TEST, flush=True)
    try:
        with log.open("w") as stream:
            build = subprocess.run(command, cwd=root, stdout=stream, stderr=subprocess.STDOUT, timeout=900)
    except subprocess.TimeoutExpired:
        diagnostics(log)
        raise RuntimeError("Xcode timed out after 15 minutes") from None
    if build.returncode or not result.is_dir():
        diagnostics(log)
    require(result.is_dir(), "Xcode produced no result bundle")
    summary = json.loads(output("xcrun", "xcresulttool", "get", "test-results", "summary", "--path", result))
    counts = {key: summary.get(key) for key in ("result", "passedTests", "failedTests", "skippedTests")}
    print("Native test summary", counts, flush=True)
    build.check_returncode()
    require(counts == dict(result="Passed", passedTests=1, failedTests=0, skippedTests=0),
            "Expected exactly one passing native UI test")
    app = root / "DerivedData/Build/Products/Debug-iphonesimulator/NEXUS.app"
    info = plistlib.loads((app / "Info.plist").read_bytes())
    require(info.get("NexusAllowLocalEmulators") == "YES" and "iPhoneSimulator" in info["CFBundleSupportedPlatforms"]
            and not any(info.get(key) for key in ("NexusFirebaseProjectID", "NexusFirebaseWebAPIKey",
                                                  "NexusFirebaseDatabaseURL", "NexusCloudinaryCloud")),
            "Expected the emulator-only Debug simulator configuration")
    return counts


def main():
    root = Path(os.environ["SOURCE_DIR"]).resolve()
    require(sys.platform == "darwin" and Path.cwd().resolve() == root / "backend"
            and os.environ["SOURCE_SHA"] == SOURCE and not (root / "Configuration/Local.xcconfig").exists(),
            "Use the isolated, pinned macOS workflow")
    for key, port in (("FIREBASE_AUTH_EMULATOR_HOST", 9099), ("FIRESTORE_EMULATOR_HOST", 8080),
                      ("FIREBASE_DATABASE_EMULATOR_HOST", 9000)):
        require(os.environ.get(key) == f"127.0.0.1:{port}", "Missing loopback emulator for " + key)
    require(not (root / "backend/.runtime").exists(), "Expected a fresh seed directory")
    for key in list(os.environ):
        if key.startswith(("NEXUS_FIREBASE_", "NEXUS_CLOUDINARY_", "CLOUDINARY_")):
            del os.environ[key]
    fixture = ["node", str(HERE / "fixture.mjs")]
    print("Checking all three emulator APIs before seeding")
    subprocess.run([*fixture, "ready"], check=True, timeout=75)
    subprocess.run(["npm", "run", "demo:seed"], check=True, timeout=120)
    subprocess.run([*fixture, "prepare"], check=True, timeout=60)

    # Reuse the published runtime selector, without invoking the offline regression.
    sys.path.insert(0, str(root / "scripts"))
    from test_demo_interactions import simulator_pair
    runtimes = json.loads(output("xcrun", "simctl", "list", "runtimes", "--json"))["runtimes"]
    devices = json.loads(output("xcrun", "simctl", "list", "devices", "available", "--json"))["devices"]
    runtime, model = simulator_pair(runtimes, devices)
    print("Creating a fresh simulator", runtime, model, flush=True)
    device = str(uuid.UUID(output("xcrun", "simctl", "create", "NEXUS-S3-" + uuid.uuid4().hex[:8], model, runtime)))
    try:
        subprocess.run(["xcrun", "simctl", "bootstatus", device, "-b"], check=True, timeout=180)
        result = root / "Evidence.xcresult"
        counts = native_test(root, device, result)
        subprocess.run([*fixture, "verify"], check=True, timeout=60)
        extract(root, result, counts, runtime, model)
    finally:
        subprocess.run(["xcrun", "simctl", "shutdown", device], check=False)
        subprocess.run(["xcrun", "simctl", "delete", device], check=False)


if __name__ == "__main__":
    main()
