"""Run the local demo interaction regression on a fresh, installed Apple iPhone simulator."""

from pathlib import Path
import json
import subprocess
import uuid

from ios_simulator import ready_simulator


ROOT = Path(__file__).resolve().parents[1]
TEST = "NEXUSUITests/DemoInteractionTests/testDemoRolesAndModerationNavigation"


def output(*command):
    return subprocess.check_output(command, cwd=ROOT, text=True).strip()


def main():
    (ROOT / "build" / "logs").mkdir(parents=True, exist_ok=True)
    run_id = uuid.uuid4().hex[:10]
    result = ROOT / "build" / ("NEXUS-UI-" + run_id + ".xcresult")
    with ready_simulator(ROOT, ROOT / "build/DerivedData") as (device, _, _):
        native_test = subprocess.run([
            "xcodebuild", "test", "-project", "NEXUS.xcodeproj", "-scheme", "NEXUS", "-configuration", "Debug",
            "-destination", "platform=iOS Simulator,id=" + device, "-derivedDataPath", "build/DerivedData",
            "-resultBundlePath", str(result), "-parallel-testing-enabled", "NO", "-only-testing:" + TEST,
            "NEXUS_ALLOW_LOCAL_EMULATORS=NO", "ARCHS=arm64", "ONLY_ACTIVE_ARCH=NO",
        ], cwd=ROOT, timeout=480, check=False)
        if result.is_dir():
            summary = json.loads(output("xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(result)))
            counts = {key: summary.get(key) for key in ("result", "passedTests", "failedTests", "skippedTests")}
            print("Native interaction result:", json.dumps(counts, sort_keys=True), flush=True)
        else:
            counts = {}
        native_test.check_returncode()
        if counts != dict(result="Passed", passedTests=1, failedTests=0, skippedTests=0):
            raise RuntimeError("Expected one executed, passing interaction test in the Xcode result bundle.")


if __name__ == "__main__":
    main()
