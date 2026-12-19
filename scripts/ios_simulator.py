"""Select and preflight a disposable iPhone for the two NEXUS UI test runners."""

from contextlib import contextmanager
import json
import re
import subprocess
import time
import uuid


MIGRATION_FAILURE = re.compile(r"Data Migration Failed|\bStatus\s*=\s*3\b", re.I)


class StartupError(RuntimeError):
    """A safe-to-log simulator startup error, with no raw tool output."""


def candidates(runtimes, devices, sdk):
    """Rank supported model/runtime pairs. Use a fresh device even for installed models."""
    ranked = {}
    for runtime in runtimes:
        rid = runtime.get("identifier", "")
        # Excludes device-specific images such as iOS-27-2-iPhone19-4.
        match = re.fullmatch(r"com\.apple\.CoreSimulator\.SimRuntime\.iOS-(\d+)-(\d+)(?:-(\d+))?", rid)
        if not match or not runtime.get("isAvailable") or runtime.get("isInternal") or runtime.get("isBeta"):
            continue
        if runtime.get("supportedArchitectures") and "arm64" not in runtime["supportedArchitectures"]:
            continue
        release = runtime.get("version", "")
        if (not re.fullmatch(r"iOS \d+(?:\.\d+){0,2}", runtime.get("name", "iOS " + release))
                or release and not re.fullmatch(r"\d+(?:\.\d+){0,2}", release)):
            continue
        version = tuple(int(n or 0) for n in match.groups())
        if not 26 <= version[0] <= sdk[0]:
            continue
        installed = {d.get("deviceTypeIdentifier") for d in devices.get(rid, []) if d.get("isAvailable")}
        supported = {m.get("identifier") for m in runtime.get("supportedDeviceTypes") or []}
        for model in supported or installed:
            phone = re.fullmatch(r"com\.apple\.CoreSimulator\.SimDeviceType\.iPhone-(\d+)(-Pro-Max|-Pro|-Plus|e)?", model or "")
            if not phone:
                continue
            rank = (model != "com.apple.CoreSimulator.SimDeviceType.iPhone-17",
                    version[:2] > sdk[:2], model not in installed, tuple(-n for n in version),
                    phone[2] is not None, -int(phone[1]), model)
            ranked[rid, model] = rank
    if not ranked:
        raise StartupError("No available standard iOS 26+ runtime with a supported iPhone.")
    return sorted(ranked, key=ranked.get)


def check_boot(text, code):
    # simctl can exit zero after reporting a terminal migration failure.
    if MIGRATION_FAILURE.search(text):
        raise StartupError("simctl reported Data Migration Failed (status 3)")
    if code or re.search(r"\bfailed\b|\bfailure\b", text, re.I):
        raise StartupError(f"simctl bootstatus failed (exit {code})")
    if not re.search(r"^\s*Finished\.?\s*$", text, re.I | re.M):
        raise StartupError("simctl bootstatus did not confirm completion")


def eligible_destination(text, udid):
    """Ignore requested destinations, placeholders, error rows and incompatible sections."""
    eligible = False
    for line in text.splitlines():
        line = line.strip()
        if line.endswith(":") and "destinations" in line.lower():
            eligible = line.lower().startswith(("available destinations", "destinations compatible"))
        elif eligible and line.startswith("{") and line.endswith("}"):
            fields = dict(re.findall(r"(\w+):\s*([^,}]+)", line))
            if (fields.get("platform", "").strip() == "iOS Simulator"
                    and fields.get("id", "").strip() == udid and "error" not in fields
                    and fields.get("arch", "arm64").strip() == "arm64"):
                return True
    return False


def command(root, *args, timeout=20):
    operation = args[2] if args[:2] == ("xcrun", "simctl") else args[-1]
    stderr = subprocess.STDOUT if operation in ("bootstatus", "-showdestinations") else subprocess.PIPE
    try:
        result = subprocess.run(args, cwd=root, text=True, errors="replace", stdout=subprocess.PIPE,
                                stderr=stderr, timeout=timeout)
    except subprocess.TimeoutExpired as error:
        if operation == "bootstatus" and error.stdout:
            partial = error.stdout.decode(errors="replace") if isinstance(error.stdout, bytes) else error.stdout
            if MIGRATION_FAILURE.search(partial):
                raise StartupError("simctl reported Data Migration Failed before timeout") from None
        raise StartupError(f"{args[0]} {operation} timed out after {timeout}s") from None
    except OSError:
        raise StartupError(f"Cannot start {args[0]}") from None
    if operation == "bootstatus":
        check_boot(result.stdout, result.returncode)
    if result.returncode:
        raise StartupError(f"{args[0]} {operation} exited {result.returncode}")
    return result.stdout.strip()


def inventory(root, kind):
    options = ["available"] if kind == "devices" else []
    try:
        return json.loads(command(root, "xcrun", "simctl", "list", kind, *options, "--json"))[kind]
    except (ValueError, KeyError, TypeError):
        raise StartupError(f"Invalid simctl {kind} inventory") from None


def preflight(root, derived, runtime, device):
    command(root, "xcrun", "simctl", "bootstatus", device, "-b", timeout=150)
    devices = inventory(root, "devices").get(runtime, [])
    if not any(d.get("udid") == device and d.get("isAvailable") and d.get("state") == "Booted" for d in devices):
        raise StartupError("Simulator is not Booted and available on the selected runtime")
    # Give Xcode a short registration window. The first query can resolve Swift packages.
    for attempt in range(3):
        if attempt:
            time.sleep(2)
        listing = command(root, "xcodebuild", "-project", "NEXUS.xcodeproj", "-scheme", "NEXUS",
                          "-configuration", "Debug", "-derivedDataPath", str(derived),
                          "-showdestinations", timeout=120 if not attempt else 20)
        if eligible_destination(listing, device):
            return
    raise StartupError("Exact simulator UDID missing from eligible NEXUS destinations after three checks")


@contextmanager
def ready_simulator(root, derived):
    sdk_text = command(root, "xcrun", "--sdk", "iphonesimulator", "--show-sdk-version")
    if not re.fullmatch(r"\d+\.\d+(?:\.\d+)?", sdk_text):
        raise StartupError("Cannot determine iOS simulator SDK version")
    sdk = tuple(map(int, sdk_text.split(".")))
    pairs = candidates(inventory(root, "runtimes"), inventory(root, "devices"), sdk)
    # If only one model/runtime is installed, recovery still creates a different device.
    attempts = pairs[:2] if len(pairs) > 1 else pairs * 2
    for attempt, (runtime, model) in enumerate(attempts, 1):
        print(f"Simulator startup {attempt}/2: {model}, {runtime}, SDK {sdk_text}", flush=True)
        device = None
        try:
            try:
                name = "NEXUS-UI-" + uuid.uuid4().hex[:10]
                raw = command(root, "xcrun", "simctl", "create", name, model, runtime, timeout=40)
                if not re.fullmatch(r"[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}", raw):
                    raise StartupError("simctl create returned an invalid UDID")
                device = raw  # UUID string conversion would lowercase the destination.
                preflight(root, derived, runtime, device)
            except StartupError as error:
                print(f"Startup {attempt}/2 failed: {error}", flush=True)
                if attempt == 2:
                    raise
                continue
            print(f"Boot and Xcode destination verified: {device}", flush=True)
            # Test failures must never trigger a second test or replace evidence.
            yield device, runtime, model
            return
        finally:
            if device:
                for action in ("shutdown", "delete"):
                    try:
                        command(root, "xcrun", "simctl", action, device)
                    except StartupError as error:
                        print(f"Simulator {action} warning: {error}", flush=True)
