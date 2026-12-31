"""Select and preflight an isolated iPhone for the two NEXUS UI test runners."""

from contextlib import contextmanager
import json
import os
import re
import signal
import subprocess
import tempfile
import time
import uuid


MIGRATION_FAILURE = re.compile(r"Data Migration Failed|\bStatus\s*=\s*3\b", re.I)
UDID = re.compile(r"[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}")


def frame_warnings(text):
    # Some SwiftUI runtime faults have no "warning:" prefix. Keep counts only.
    return len(re.findall(r"(?i)\binvalid frame dimension\b", text))


def simulator_frame_warnings(device):
    """Only the NEXUS process on the freshly created test simulator. Never dump logs."""
    if not UDID.fullmatch(device):
        raise ValueError("Expected a simulator identifier")
    try:
        result = subprocess.run(
            ["xcrun", "simctl", "spawn", device, "log", "show", "--style", "compact",
             "--predicate", 'process == "NEXUS" AND eventMessage CONTAINS[c] "Invalid frame dimension"'],
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, errors="replace", timeout=35)
    except (OSError, subprocess.TimeoutExpired):
        return None
    if result.returncode != 0:
        return None
    # log show can repeat the predicate itself in the preamble.
    return sum(frame_warnings(row) for row in result.stdout.splitlines()
               if "eventmessage" not in row.lower() and "filtering the log" not in row.lower())


class StartupError(RuntimeError):
    """A safe-to-log simulator startup error, with no raw tool output."""


class CommandTimeout(StartupError):
    """The command or the remaining startup budget expired."""


def record(message):
    """Only internal stage names, validated identifiers and timings belong here."""
    line = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()) + " " + message
    print(line, flush=True)
    path = os.environ.get("NEXUS_S3_DIAGNOSTICS")
    if path:
        with open(path, "a", encoding="utf-8") as stream:
            print(line, file=stream)


def stop_process(process):
    # Only signal the session we launched. Never kill CoreSimulator or unrelated jobs.
    if os.name == "posix":
        try:
            os.killpg(process.pid, signal.SIGTERM)
            try:
                process.wait(timeout=3)
            except subprocess.TimeoutExpired:
                pass
            # The direct child can exit before its workers do.
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    else:
        process.kill()
    try:
        process.wait(timeout=3)
    except subprocess.TimeoutExpired:
        record("cleanup: child did not exit within the reap deadline")


def execute(args, *, stage, timeout, cwd=None, env=None, stdout=None, stderr=None):
    """Run one bounded command. Never copy argv, environment or child logs into diagnostics."""
    if timeout <= 0:
        record(f"{stage} skipped: deadline exhausted")
        raise CommandTimeout(f"{stage} deadline exhausted")
    start = time.monotonic()
    record(f"{stage} start (limit {timeout}s)")
    try:
        process = subprocess.Popen(args, cwd=cwd, env=env, stdout=stdout, stderr=stderr,
                                   start_new_session=os.name == "posix")
    except OSError:
        record(f"{stage} could not start")
        raise StartupError(f"Cannot start {stage}") from None
    try:
        code = process.wait(timeout=timeout)
    except subprocess.TimeoutExpired:
        record(f"{stage} timed out after {time.monotonic() - start:.1f}s")
        stop_process(process)
        raise CommandTimeout(f"{stage} timed out after {timeout}s") from None
    except BaseException:
        stop_process(process)
        raise
    record(f"{stage} exit {code} after {time.monotonic() - start:.1f}s")
    return code


def supported_xcode(version):
    """Check the selected developer tools independently of their SDK number."""
    lines = version.splitlines()
    return bool(lines and re.fullmatch(r"Xcode (?:26\.6(?:\.\d+)?|27(?:\.\d+){0,2})", lines[0].strip()))


def check_toolchain(version, sdk, swift):
    compiler = re.search(r"\bApple Swift version (\d+)\.(\d+)\b", swift)
    if not supported_xcode(version):
        raise ValueError("Select the full Xcode 26.6 or 27 installation in Settings > Locations.")
    if not re.fullmatch(r"\d+\.\d+(?:\.\d+)?", sdk) or sdk.split(".")[0] != version.split()[1].split(".")[0] or tuple(map(int,sdk.split("."))) < (26,5):
        raise ValueError("Unexpected iOS Simulator SDK. Xcode 26.6 ships SDK 26.5. Check the selected Xcode.")
    if not compiler or tuple(map(int,compiler.groups())) < (6,3):
        raise ValueError("Check the selected Apple Swift compiler. Expected Swift 6.3 or newer.")


def candidates(runtimes, devices, sdk, *, classroom=False):
    """Rank supported model/runtime pairs, preferring a standard iPhone 17."""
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
            rank = (classroom and not model.endswith(".iPhone-17-Pro"),
                    model != "com.apple.CoreSimulator.SimDeviceType.iPhone-17",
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


def command(root, *args, stage, timeout, deadline=None):
    if deadline is not None:
        timeout = min(timeout, int(deadline - time.monotonic()))
    simctl = args[:2] == ("xcrun", "simctl")
    operation = args[2] if simctl else args[-1]
    label = ("xcrun simctl " + operation) if simctl else (args[0] + " " + operation)
    if operation == "list":
        label += " " + " ".join(args[3:-1])
    stage = stage + " / " + label
    # A descendant holding a pipe open must not delay a completed simctl command.
    # Keep stderr separate from JSON and never publish either stream.
    merge = operation in ("bootstatus", "-showdestinations")
    with tempfile.TemporaryFile() as output:
        try:
            code = execute(args, stage=stage, timeout=timeout, cwd=root, stdout=output,
                           stderr=subprocess.STDOUT if merge else subprocess.DEVNULL)
        except CommandTimeout:
            if operation == "bootstatus":
                output.seek(0)
                if MIGRATION_FAILURE.search(output.read().decode(errors="replace")):
                    raise StartupError("simctl reported Data Migration Failed before timeout") from None
            raise
        output.seek(0)
        text = output.read().decode(errors="replace").strip()
    if operation == "bootstatus":
        check_boot(text, code)
    if code:
        raise StartupError(f"{stage} exited {code}")
    return text


def inventory(root, kind, *, stage, deadline, booted=False):
    options = ["booted" if booted else "available"] if kind == "devices" else []
    result = command(root, "xcrun", "simctl", "list", kind, *options, "--json",
                     stage=stage, deadline=deadline, timeout=60 if kind == "devices" else 45)
    try:
        items = json.loads(result)[kind]
        if not isinstance(items, dict if kind == "devices" else list):
            raise ValueError
        return items
    except (ValueError, KeyError, TypeError):
        raise StartupError(f"Invalid simctl {kind} inventory") from None


def service_ready(root, deadline, stage):
    # Query the service itself before creating or booting anything. In recovery
    # require a fresh response instead of sending more work to a stalled daemon.
    for probe in (1, 2):
        try:
            runtimes = inventory(root, "runtimes", stage=f"{stage} readiness {probe}/2", deadline=deadline)
            if not runtimes:
                raise StartupError("CoreSimulator returned no runtimes")
            devices = inventory(root, "devices", stage=f"{stage} inventory {probe}/2", deadline=deadline)
            return runtimes, devices
        except StartupError as error:
            if probe == 2 or time.monotonic() + 5 >= deadline:
                raise
            record(f"{stage} service probe failed: {error}. Retrying in 5s")
            time.sleep(5)


def preflight(root, derived, runtime, device, *, stage, deadline):
    command(root, "xcrun", "simctl", "bootstatus", device, "-b",
            stage=stage + " boot", timeout=180, deadline=deadline)
    # A successful bootstatus is necessary but not sufficient. Ask the *booted*
    # device's launchd for its identity instead of relisting every available device.
    try:
        live = command(root, "xcrun", "simctl", "getenv", device, "SIMULATOR_UDID",
                       stage=stage + " live identity", timeout=40, deadline=deadline)
    except StartupError as error:
        record(f"{stage} live identity unavailable: {error}")
        live = ""
    if live and live != device:
        raise StartupError("Booted simulator identity mismatch")
    if not live:
        # Some runtimes do not export this variable. Require explicit state,
        # availability and exact UDID on this runtime before accepting a fallback.
        record(f"{stage} checking same device via booted inventory in 4s")
        time.sleep(4)
        devices = inventory(root, "devices", stage=stage + " boot verification",
                            deadline=deadline, booted=True).get(runtime, [])
        if not any(d.get("udid") == device and d.get("isAvailable") and d.get("state") == "Booted"
                   for d in devices):
            raise StartupError("Simulator is not Booted and available on the selected runtime")
    for attempt in range(3):
        if attempt:
            time.sleep(2)
        listing = command(root, "xcodebuild", "-project", "NEXUS.xcodeproj", "-scheme", "NEXUS",
                          "-configuration", "Debug", "-derivedDataPath", str(derived), "-showdestinations",
                          stage=f"{stage} destination {attempt + 1}/3", deadline=deadline,
                          timeout=120 if not attempt else 20)
        if eligible_destination(listing, device):
            return
    raise StartupError("Exact simulator UDID missing from eligible NEXUS destinations after three checks")


def hosted_device(devices, runtime, model):
    # Only borrow a stock, stopped iPhone on an explicitly identified ephemeral Mac.
    if (os.environ.get("GITHUB_ACTIONS") == "true" and os.environ.get("RUNNER_OS") == "macOS"
            and os.environ.get("NEXUS_S3_RUNNER") == "github-hosted"
            and model == "com.apple.CoreSimulator.SimDeviceType.iPhone-17"):
        for item in devices.get(runtime, []):
            if (item.get("name") == "iPhone 17" and item.get("deviceTypeIdentifier") == model
                    and item.get("isAvailable") and item.get("state") == "Shutdown"
                    and UDID.fullmatch(item.get("udid", ""))):
                return item["udid"]
    return None


def cleanup(root, device, created, stage):
    # Never delete an image-provided simulator. Attempt deletion of our own
    # device even if shutdown timed out. Cleanup must not mask the test result.
    for action in (("shutdown", "delete") if created else ("shutdown",)):
        try:
            command(root, "xcrun", "simctl", action, device, stage=stage + " cleanup",
                    timeout=35 if action == "shutdown" else 15)
        except StartupError as error:
            record(f"Simulator cleanup warning: {error}")


@contextmanager
def ready_simulator(root, derived, *, budget=420, classroom=False):
    # Shared wall-clock budget includes service warm-up, registration and recovery.
    deadline = time.monotonic() + min(420, budget)
    sdk_text = command(root, "xcrun", "--sdk", "iphonesimulator", "--show-sdk-version",
                       stage="SDK", timeout=20, deadline=deadline)
    if not re.fullmatch(r"\d+\.\d+(?:\.\d+)?", sdk_text):
        raise StartupError("Cannot determine iOS simulator SDK version")
    sdk = tuple(map(int, sdk_text.split(".")))
    previous = None
    for attempt in (1, 2):
        stage = f"startup {attempt}/2"
        if attempt == 2:
            record("Waiting 5s for CoreSimulator before recovery")
            time.sleep(5)
        runtimes, devices = service_ready(root, deadline, stage)
        pairs = candidates(runtimes, devices, sdk, classroom=classroom)
        runtime, model = next((pair for pair in pairs if pair != previous), pairs[0])
        previous = runtime, model
        # A replacement is always fresh if there is only one compatible pair.
        device = hosted_device(devices, runtime, model) if attempt == 1 else None
        created = False
        record(f"{stage} {model}, {runtime}, SDK {sdk_text}, " + ("hosted stock" if device else "fresh"))
        try:
            try:
                if not device:
                    name = "NEXUS-UI-" + uuid.uuid4().hex[:10]
                    raw = command(root, "xcrun", "simctl", "create", name, model, runtime,
                                  stage=stage, timeout=40, deadline=deadline)
                    if not UDID.fullmatch(raw):
                        raise StartupError("simctl create returned an invalid UDID")
                    device, created = raw, True  # Preserve simctl capitalization.
                preflight(root, derived, runtime, device, stage=stage, deadline=deadline)
            except StartupError as error:
                record(f"{stage} failed: {error}")
                if attempt == 2 or time.monotonic() + 5 >= deadline:
                    raise
                continue
            record(f"{stage} boot and Xcode destination verified")
            # Test failures must never trigger a second test or replace evidence.
            yield device, runtime, model
            return
        finally:
            if device:
                cleanup(root, device, created, stage)
