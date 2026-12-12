"""Run the local demo interaction regression on a fresh, installed Apple iPhone simulator."""

from pathlib import Path
import json
import subprocess
import uuid


ROOT = Path(__file__).resolve().parents[1]
TEST = "NEXUSUITests/DemoInteractionTests/testDemoRolesAndModerationNavigation"


def output(*command):
    return subprocess.check_output(command, cwd=ROOT, text=True).strip()


def simulator_pair(runtimes, devices):
    """Choose an installed iOS runtime, with an iPhone type compatible with that runtime."""
    candidates = []
    for runtime in runtimes:
        identifier = runtime["identifier"]
        if not runtime.get("isAvailable") or ".SimRuntime.iOS-" not in identifier:
            continue
        version = tuple(int(part) for part in runtime["version"].split("."))
        if version[0] < 26:
            continue
        models = [model for model in runtime.get("supportedDeviceTypes", [])
                  if model.get("name", "").startswith("iPhone")]
        if not models:
            # A preconfigured device is also proof that the model belongs to this runtime.
            models = [dict(name=item.get("name", ""), identifier=item["deviceTypeIdentifier"])
                      for item in devices.get(identifier, [])
                      if item.get("isAvailable") and ".iPhone-" in item.get("deviceTypeIdentifier", "")]
        if models:
            preferred = sorted(models, key=lambda model: ("Pro Max" not in model["name"], model["name"]))[0]
            candidates.append((version, identifier, preferred["identifier"]))
    if not candidates:
        raise RuntimeError("The selected Xcode needs an installed iOS 26+ runtime with a compatible iPhone.")
    return max(candidates)[1:]


def main():
    runtimes = json.loads(output("xcrun", "simctl", "list", "runtimes", "--json"))["runtimes"]
    devices = json.loads(output("xcrun", "simctl", "list", "devices", "available", "--json"))["devices"]
    runtime, model = simulator_pair(runtimes, devices)
    (ROOT / "build" / "logs").mkdir(parents=True, exist_ok=True)
    run_id = uuid.uuid4().hex[:10]
    result = ROOT / "build" / ("NEXUS-UI-" + run_id + ".xcresult")
    print(f"Native demo interaction test using {runtime} and {model}", flush=True)
    device = str(uuid.UUID(output("xcrun", "simctl", "create", "NEXUS-UI-" + run_id, model, runtime)))
    try:
        subprocess.run(["xcrun", "simctl", "bootstatus", device, "-b"], cwd=ROOT, timeout=180, check=True)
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
    finally:
        # Restrict cleanup to the fresh simulator created by this invocation.
        subprocess.run(["xcrun", "simctl", "shutdown", device], cwd=ROOT, check=False)
        subprocess.run(["xcrun", "simctl", "delete", device], cwd=ROOT, check=False)


if __name__ == "__main__":
    main()
