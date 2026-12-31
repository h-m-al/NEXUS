"""Run the local demo interaction regression on disposable devices without erasing an installation."""

from pathlib import Path
import json
import subprocess
import uuid
import os
import time
import re
import sys
from contextlib import contextmanager

from ios_simulator import ready_simulator, service_ready, command, UDID, cleanup, preflight


ROOT = Path(__file__).resolve().parents[1]
TESTS = (
    "NEXUSUITests/DemoInteractionTests/testDemoRolesAndModerationNavigation",
    "NEXUSUITests/DemoInteractionTests/testPlayerSavesHighlightAndJoinsMutedSquad",
    "NEXUSUITests/DemoInteractionTests/testPracticeCommonsBeforeAndAfterRelaunch",
    "NEXUSUITests/DemoInteractionTests/testSharedCoachingRequestSurvivesRoleChanges",
    "NEXUSUITests/DemoInteractionTests/testAccessibleDemoEntryAndRoleTargets",
)


def output(*args):
    return subprocess.check_output(args, cwd=ROOT, timeout=100, text=True).strip()


def verify_cases(summary, tree, expected):
    found = []
    def visit(value):
        if isinstance(value, list):
            for item in value:
                visit(item)
        elif isinstance(value, dict):
            if value.get("nodeType") == "Test Case":
                case = value.get("nodeIdentifier", "").removesuffix("()")
                if case.count("/") == 1:
                    case = "NEXUSUITests/" + case
                if value.get("result") != "Passed":
                    raise ValueError("Unexpected non-passing test node")
                found.append(case)
            for item in value.values():
                visit(item)
    visit(tree["testNodes"])
    if (summary.get("result") != "Passed" or summary.get("passedTests") != len(expected)
            or summary.get("failedTests") != 0 or summary.get("skippedTests") != 0
            or summary.get("expectedFailures", 0) != 0 or sorted(found) != sorted(expected)):
        raise ValueError("The named methods did not each execute and pass exactly once")
    return found


def run_step(device, name, selected=None):
    result = ROOT / "build" / (name + "-" + uuid.uuid4().hex[:10] + ".xcresult")
    args = ["xcodebuild", "build" if selected is None else "test",
            "-project", "NEXUS-Class.xcodeproj", "-scheme", "NEXUS", "-configuration", "Debug",
            "-destination", "platform=iOS Simulator,id=" + device + ",arch=arm64", "-derivedDataPath", "build/DerivedData",
            "-resultBundlePath", str(result), "-parallel-testing-enabled", "NO", "-skipPackageUpdates",
            "NEXUS_ALLOW_LOCAL_EMULATORS=NO", "ARCHS=arm64", "ONLY_ACTIVE_ARCH=NO"]
    if selected and len(selected) == 1:
        args.append("-only-testing:" + selected[0])
    print("Checking", result.stem, flush=True)
    job = subprocess.run(args, cwd=ROOT, timeout=1200, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                         text=True, errors="replace")
    # Keep a small, location-only diagnostic. Raw xcresults stay on the private Mac.
    issues = re.findall(r"(?mi)^.*?\b(warning|error):", job.stdout)
    print("Exit", job.returncode, "warnings", issues.count("warning"), "errors", issues.count("error"), flush=True)
    for path, line, kind in re.findall(r"(?mi)([\w.-]+\.swift):(\d+)(?::\d+)?: (warning|error):", job.stdout):
        print(path, "line", line, kind)
    if job.returncode or not result.is_dir():
        raise RuntimeError("Native step failed. Inspect the private result bundle before continuing.")
    if selected:
        def read(kind):
            return json.loads(output("xcrun", "xcresulttool", "get", "test-results", kind, "--path", str(result)))
        executed = verify_cases(read("summary"), read("tests"), selected)
        print("Executed", *executed, flush=True)
    return len(issues)


def tablet_choice(models, installed):
    def preference(model):
        normalized = re.sub("[^a-z0-9]", "", model.lower())
        return (not normalized.endswith("ipadair11inchm4"), model not in installed,
                "11inch" not in normalized, model)
    return min(models, key=preference)


@contextmanager
def tablet(runtime, derived):
    deadline = time.monotonic() + 420
    runtimes, devices = service_ready(ROOT, deadline, "tablet")
    info = next(item for item in runtimes if item["identifier"] == runtime)
    installed = {d.get("deviceTypeIdentifier") for d in devices.get(runtime, []) if d.get("isAvailable")}
    supported = {d.get("identifier") for d in info.get("supportedDeviceTypes") or []}
    models = [m for m in (supported or installed) if (m or "").startswith("com.apple.CoreSimulator.SimDeviceType.iPad-")]
    if not models:
        raise RuntimeError("No compatible iPad device type on the verified runtime")
    model = tablet_choice(models, installed)
    device = command(ROOT, "xcrun", "simctl", "create", "NEXUS-QA-" + uuid.uuid4().hex[:10], model, runtime,
                     stage="tablet create", timeout=45, deadline=deadline)
    if not UDID.fullmatch(device):
        raise RuntimeError("Unexpected simulator identifier")
    try:
        preflight(ROOT, derived, runtime, device, stage="tablet", deadline=deadline)
        print("Verified", model, runtime, flush=True)
        yield device
    finally:
        cleanup(ROOT, device, True, "tablet")


def main():
    if sys.platform != "darwin" or os.getenv("CI") or os.getenv("GITHUB_ACTIONS"):
        raise RuntimeError("Private local Mac required")
    os.environ.pop("NEXUS_S3_DIAGNOSTICS", None)
    (ROOT / "build").mkdir(exist_ok=True)
    derived = ROOT / "build/DerivedData"
    issues = 0
    with ready_simulator(ROOT, derived) as (phone, runtime, _):
        issues += run_step(phone, "phone-build")
        for n in (1, 2):
            issues += run_step(phone, f"phone-full-{n}", TESTS)
        # A list of -only-testing flags does not guarantee order. Run each
        # selector alone on the same device in both explicit sequences.
        for order in (TESTS, TESTS[::-1]):
            for method in order:
                issues += run_step(phone, "phone-" + method.split("/")[-1], (method,))
    with tablet(runtime, derived) as pad:
        issues += run_step(pad, "tablet-build")
        issues += run_step(pad, "tablet-full", TESTS)
    if issues:
        raise RuntimeError("Build diagnostics require review before claiming a clean run")
    print(f"Verified {len(TESTS)} native demo methods in both orders, two full phone passes and one tablet pass.")


if __name__ == "__main__":
    main()
