"""Preflight the simulator first, then run the evidence test inside emulators:exec."""

import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
import zlib


SOURCE = "2f7a8cfe2104cc9a0924bfcbf491f1ef4f154e56"
TEST = "NEXUSUITests/Sprint3EvidenceTests/testConnectedLoungeReport"
IMAGES = ("01-leave-confirmation", "02-report-participant", "03-private-receipt", "04-proposed-suspension")
HERE = Path(__file__).resolve().parent
ROOT = Path(os.environ.get("SOURCE_DIR", HERE.parents[1])).resolve()
sys.path.insert(0, str(ROOT / "scripts"))
from ios_simulator import StartupError, execute, ready_simulator, record


class EvidenceError(RuntimeError):
    """Only fixed validation messages and allowlisted labels, never raw tool output."""


def require(condition, message):
    if not condition:
        raise EvidenceError(message)


def remaining(limit, reserve=0):
    return min(limit, int(os.environ["NEXUS_S3_END"]) - int(time.time()) - reserve)


def checked(stage, args, limit, *, reserve=30, **kwargs):
    code = execute(args, stage=stage, timeout=remaining(limit, reserve), **kwargs)
    require(code == 0, f"{stage} exited {code}")


def output(stage, *args):
    with tempfile.TemporaryFile() as stream:
        checked(stage, args, 90, stdout=stream, stderr=subprocess.DEVNULL)
        stream.seek(0)
        return stream.read().decode().strip()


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
    raise EvidenceError("Missing final PNG chunk")


def extract(root, result, counts, runtime, model):
    directory = root / "attachments"
    checked("xcresulttool export attachments",
            ["xcrun", "xcresulttool", "export", "attachments", "--path", result, "--output-path", directory],
            90, stdout=subprocess.DEVNULL)
    record("Validating named attachments and matching native receipt")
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
        "xcode": output("xcodebuild version", "xcodebuild", "-version"), "runtime": runtime, "device": model,
        "backend": "demo-nexus Firebase emulators on simulator host",
        "peer": "Seeded participant joined with its own token through the Realtime Database API",
        "report": report, "screenPixels": dimensions.pop(), "sha256": hashes,
    }
    verified = root / "verified"
    verified.mkdir()
    for stem in IMAGES:
        shutil.copyfile(files[stem], verified / (stem + ".png"))
    (verified / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    record("Four original PNGs verified. Native receipt matched one pending report.")


def diagnostics(log):
    # Only allowlisted locations, markers and error classes. XCTest logs can include
    # typed values, UI hierarchies, session data and the generated test source.
    text = log.read_text(errors="replace")
    locations = re.findall(r"\bSprint3EvidenceTests\.swift:\d+(?::\d+)?: error:", text)
    stages = re.findall(r"\bNEXUS_STAGE_(?:PLAYER_LOGIN|LOUNGE|LEAVE|REPORT|RECEIPT|SWITCH|MODERATOR|PROPOSAL|CANCEL)\b", text)
    record("Xcode failure locations: " + str(locations[-6:]) + " Last stage: " +
           (stages[-1] if stages else "before UI or unknown"))
    for phrase in ("Unable to find a destination", "Unable to find a device matching the provided destination",
                   "Data Migration Failed", "CodeSign failed", "Failed to boot",
                   "Failed to launch", "Failed to install", "Failed to get matching snapshot",
                   "Multiple matching elements", "Expected visible content", "Expected screen did not load",
                   "Keyboard obscures screenshot", "Missing multiline field", "Missing login submit button",
                   "TEST BUILD FAILED", "TEST FAILED"):
        if phrase.lower() in text.lower():
            record("Xcode diagnostic: " + phrase)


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
    record("Running " + TEST)
    try:
        with log.open("wb") as stream:
            code = execute(command, stage="xcodebuild test", cwd=root, stdout=stream, stderr=subprocess.STDOUT,
                           timeout=remaining(900, reserve=120))
    except RuntimeError:
        diagnostics(log)
        raise
    if code or not result.is_dir():
        diagnostics(log)
    require(result.is_dir(), "Xcode produced no result bundle")
    summary = json.loads(output("xcresulttool test summary", "xcrun", "xcresulttool", "get",
                                "test-results", "summary", "--path", result))
    counts = {key: summary.get(key) for key in ("result", "passedTests", "failedTests", "skippedTests")}
    record("Validating native test summary and emulator-only application configuration")
    require(code == 0, f"xcodebuild test exited {code}")
    require(counts == dict(result="Passed", passedTests=1, failedTests=0, skippedTests=0),
            "Expected exactly one passing native UI test")
    app = root / "DerivedData/Build/Products/Debug-iphonesimulator/NEXUS.app"
    info = plistlib.loads((app / "Info.plist").read_bytes())
    require(info.get("NexusAllowLocalEmulators") == "YES" and "iPhoneSimulator" in info["CFBundleSupportedPlatforms"]
            and not any(info.get(key) for key in ("NexusFirebaseProjectID", "NexusFirebaseWebAPIKey",
                                                  "NexusFirebaseDatabaseURL", "NexusCloudinaryCloud")),
            "Expected the emulator-only Debug simulator configuration")
    return counts


def connected_test(root):
    for key, port in (("FIREBASE_AUTH_EMULATOR_HOST", 9099), ("FIRESTORE_EMULATOR_HOST", 8080),
                      ("FIREBASE_DATABASE_EMULATOR_HOST", 9000)):
        require(os.environ.get(key) == f"127.0.0.1:{port}", "Missing loopback emulator for " + key)
    device, runtime, model = json.loads(os.environ.pop("NEXUS_S3_SIMULATOR"))
    fixture = ["node", str(HERE / "fixture.mjs")]
    checked("fixture ready", [*fixture, "ready"], 75)
    checked("npm run demo:seed", ["npm", "run", "demo:seed"], 120)
    checked("fixture prepare", [*fixture, "prepare"], 60)
    result = root / "Evidence.xcresult"
    counts = native_test(root, device, result)
    checked("fixture verify", [*fixture, "verify"], 60)
    extract(root, result, counts, runtime, model)


def main():
    root = Path(os.environ["SOURCE_DIR"]).resolve()
    require(sys.platform == "darwin" and root == ROOT and Path.cwd().resolve() == root / "backend"
            and os.environ["SOURCE_SHA"] == SOURCE and not (root / "Configuration/Local.xcconfig").exists(),
            "Use the isolated, pinned macOS workflow")
    require(not (root / "backend/.runtime").exists(), "Expected a fresh seed directory")
    for key in list(os.environ):
        if key.startswith(("NEXUS_FIREBASE_", "NEXUS_CLOUDINARY_", "CLOUDINARY_")):
            del os.environ[key]
    if sys.argv[1:] == ["--connected"]:
        connected_test(root)
        return
    require(not sys.argv[1:], "Unexpected evidence arguments")
    # Keep simulator initialization out of the Firebase JVM startup window.
    # Only the nested process gets emulator hosts. No retry encloses the test.
    with ready_simulator(root, root / "DerivedData", budget=remaining(420, reserve=180)) as simulator:
        child_env = dict(os.environ, NEXUS_S3_SIMULATOR=json.dumps(simulator))
        checked("firebase emulators:exec",
                ["./node_modules/.bin/firebase", "emulators:exec", "--only", "auth,firestore,database",
                 "--project", "demo-nexus", 'python3 -u "$HARNESS/run.py" --connected'],
                1320, reserve=0, env=child_env)
        require((root / "verified/manifest.json").is_file(), "No verified evidence manifest")


if __name__ == "__main__":
    try:
        main()
    except (StartupError, EvidenceError) as error:
        record(f"Evidence failed: {error}")
        raise SystemExit(1) from None
    except Exception as error:
        record("Evidence failed (" + type(error).__name__ + "). See the last recorded stage.")
        raise SystemExit(1) from None
