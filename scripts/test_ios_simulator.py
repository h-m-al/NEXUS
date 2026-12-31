"""Offline tests of simulator selection and startup only. No XCTest results or images."""

from contextlib import ExitStack, redirect_stdout
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, call, patch

import ios_simulator as sim


PHONE = "com.apple.CoreSimulator.SimDeviceType.iPhone-"
RUNTIME = "com.apple.CoreSimulator.SimRuntime.iOS-"
FIRST = "AAAAAAAA-1234-1234-1234-123456789ABC"
SECOND = "BBBBBBBB-1234-1234-1234-123456789ABC"
HOSTED = dict(GITHUB_ACTIONS="true", RUNNER_OS="macOS", NEXUS_S3_RUNNER="github-hosted")


def runtime(version, *models):
    return dict(identifier=RUNTIME + version.replace(".", "-"), version=version, isAvailable=True,
                supportedDeviceTypes=[dict(identifier=PHONE + model) for model in models])


def destinations(device):
    return ('Available destinations for the "NEXUS" scheme:\n'
            f'  {{ platform:iOS Simulator, arch:arm64, id:{device}, OS:27.0, name:NEXUS-UI }}')


class SimulatorTests(unittest.TestCase):
    def test_standard_17_on_supported_runtime_preferred(self):
        options = [runtime("27.2", "17"), runtime("27.0", "17-Pro-Max", "17", "Duo"),
                   dict(runtime("27.2", "Duo", "17"), identifier=RUNTIME + "27-2-iPhone19-4"),
                   runtime("18.5", "17"), runtime("28.0", "17"),
                   dict(runtime("26.0", "17"), isAvailable=False), dict(runtime("26.1", "17"), isBeta=True),
                   dict(runtime("26.2", "17"), name="iOS 26.2 beta"),
                   dict(runtime("26.3", "17"), supportedArchitectures=["x86_64"])]
        self.assertEqual(sim.candidates(options, {}, (27, 1)), [
            (RUNTIME + "27-0", PHONE + "17"), (RUNTIME + "27-2", PHONE + "17"),
            (RUNTIME + "27-0", PHONE + "17-Pro-Max")])
        with self.assertRaises(sim.StartupError):
            sim.candidates(options[2:], {}, (27, 1))

    def test_invalid_frame_diagnostics_without_a_warning_prefix(self):
        fault = "Invalid frame dimension (negative or non-finite)."
        self.assertEqual(sim.frame_warnings("\n".join([fault]*4)), 4)
        self.assertEqual(sim.frame_warnings("frame preview finished"), 0)
        with patch.object(sim.subprocess, "run") as call_log:
            banner = 'Filtering the log data using "eventMessage CONTAINS Invalid frame dimension"\n'
            call_log.return_value = subprocess.CompletedProcess([],0,banner+fault)
            self.assertEqual(sim.simulator_frame_warnings(FIRST), 1)
            self.assertIn(FIRST,call_log.call_args.args[0])
            self.assertIn('process == "NEXUS"',call_log.call_args.args[0][-1])
            call_log.return_value = subprocess.CompletedProcess([],0,banner)
            self.assertEqual(sim.simulator_frame_warnings(FIRST), 0)
            call_log.return_value = subprocess.CompletedProcess([],1,"")
            self.assertIsNone(sim.simulator_frame_warnings(FIRST))
            call_log.side_effect = subprocess.TimeoutExpired("log", 35)
            self.assertIsNone(sim.simulator_frame_warnings(FIRST))
            with self.assertRaises(ValueError):
                sim.simulator_frame_warnings("booted")

    def test_course_runtime_and_model(self):
        options = [runtime("27.0", "17-Pro"),runtime("26.5","17","17-Pro","17-Pro-Max")]
        pairs = sim.candidates(options, {}, (26,5), classroom=True)
        self.assertEqual(pairs[0], (RUNTIME+"26-5", PHONE+"17-Pro"))
        self.assertEqual(pairs[1], (RUNTIME+"26-5", PHONE+"17"))
        self.assertFalse(any(r == RUNTIME+"27-0" for r,_ in pairs))
        self.assertEqual(sim.candidates(options, {}, (27,0), classroom=True)[0],
                         (RUNTIME+"27-0", PHONE+"17-Pro"))

    def test_installed_device_type_when_supported_types_missing(self):
        devices = {RUNTIME + "27-0": [dict(isAvailable=True, deviceTypeIdentifier=PHONE + "17")]}
        self.assertEqual(sim.candidates([runtime("27.0")], devices, (27, 1)), [(RUNTIME + "27-0", PHONE + "17")])

    def test_migration_failure_wins_even_with_exit_zero(self):
        for text in ("Status=3, isTerminal=YES, Elapsed=00:44.", "Data Migration Failed\nFinished"):
            with self.assertRaisesRegex(sim.StartupError, "Data Migration Failed"):
                sim.check_boot(text, 0)
        for text, code in [("Waiting on Data Migration", 0), ("Finished", 1), ("Boot failed\nFinished", 0)]:
            with self.assertRaises(sim.StartupError):
                sim.check_boot(text, code)
        sim.check_boot("Status=4294967295, isTerminal=YES\n\tFinished\n", 0)

    def test_destination_must_be_exact_and_eligible(self):
        good = destinations(FIRST)
        self.assertTrue(sim.eligible_destination(good, FIRST))
        for bad in [good.lower(), good.splitlines()[-1], good.replace("Available", "Ineligible"),
                    good.replace("arm64", "x86_64"), good.replace("iOS Simulator", "iOS"),
                    good.replace("name:", "error:"), destinations(SECOND) + "\nDestinations incompatible:\n" +
                    good.splitlines()[-1]]:
            self.assertFalse(sim.eligible_destination(bad, FIRST))

    def test_booted_state_and_registration_required(self):
        devices = {"os": [dict(udid=FIRST, state="Shutdown", isAvailable=True)]}
        with patch.object(sim, "inventory", return_value=devices), patch.object(sim, "command") as cmd, \
                patch.object(sim.time, "sleep"), redirect_stdout(io.StringIO()):
            def check():
                sim.preflight(".", "dd", "os", FIRST, stage="check", deadline=sim.time.monotonic() + 420)
            cmd.side_effect = ["", ""]
            with self.assertRaisesRegex(sim.StartupError, "Booted"):
                check()
            devices["os"][0]["state"] = "Booted"
            cmd.side_effect = ["", "", "", destinations(FIRST)]
            check()
            cmd.side_effect = ["", FIRST, "", "", ""]
            with self.assertRaisesRegex(sim.StartupError, "UDID"):
                check()
            cmd.side_effect = ["", SECOND]
            with self.assertRaisesRegex(sim.StartupError, "identity mismatch"):
                check()

    def test_timeout_hides_raw_output_and_reaps_child(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "diagnostics.log"
            start = subprocess.Popen
            children = []

            def launch(*args, **kwargs):
                children.append(start(*args, **kwargs))
                return children[-1]

            with patch.dict(os.environ, NEXUS_S3_DIAGNOSTICS=str(path)), redirect_stdout(io.StringIO()), \
                    patch.object(sim.subprocess, "Popen", side_effect=launch) as popen:
                # A real local process exercises the timeout path without Apple tools.
                with self.assertRaises(sim.CommandTimeout):
                    sim.execute([sys.executable, "-c", "import time; time.sleep(30)", "PRIVATE"],
                                stage="preflight test", timeout=0.1)
                self.assertIsNotNone(children[0].poll())
                self.assertEqual(popen.call_args.kwargs["start_new_session"], os.name == "posix")
            log = path.read_text()
            self.assertRegex(log, r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ preflight test start")
            self.assertIn("preflight test timed out", log)
            self.assertNotIn("PRIVATE", log)

    def test_posix_timeout_terminates_only_owned_group_and_reaps(self):
        process = Mock(pid=7654)
        process.wait.side_effect = [subprocess.TimeoutExpired("private", 3), -9]
        with patch.object(sim.os, "name", "posix"), patch.object(sim.os, "killpg", create=True) as kill, \
                patch.object(sim.signal, "SIGKILL", 9, create=True):
            sim.stop_process(process)
            self.assertEqual(kill.call_args_list, [call(7654, sim.signal.SIGTERM), call(7654, 9)])
            self.assertEqual(process.wait.call_count, 2)

    def test_timed_out_inventory_records_stage_without_partial_output(self):
        def blocked(args, **kwargs):
            kwargs["stdout"].write(b"private account and device data")
            process = Mock()
            process.wait.side_effect = subprocess.TimeoutExpired(args, 60)
            return process

        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "diagnostics.log"
            with patch.dict(os.environ, NEXUS_S3_DIAGNOSTICS=str(path)), redirect_stdout(io.StringIO()), \
                    patch.object(sim.subprocess, "Popen", side_effect=blocked), \
                    patch.object(sim, "stop_process") as stop, self.assertRaises(sim.CommandTimeout):
                sim.inventory(".", "devices", stage="startup 2/2 boot verification",
                              deadline=sim.time.monotonic() + 120, booted=True)
            stop.assert_called_once()
            text = path.read_text()
            self.assertIn("startup 2/2 boot verification / xcrun simctl list devices booted timed out", text)
            self.assertNotIn("private", text)

    def test_migration_failure_in_partial_output(self):
        def slow(args, **kwargs):
            kwargs["stdout"].write(b"private\nData Migration Failed")
            raise sim.CommandTimeout("bootstatus timed out")
        with patch.object(sim, "execute", side_effect=slow), self.assertRaisesRegex(sim.StartupError, "Migration"):
            sim.command(".", "xcrun", "simctl", "bootstatus", FIRST, "-b", stage="boot", timeout=180)

    def test_deadline_prevents_another_process(self):
        with patch.object(sim.subprocess, "Popen") as popen, self.assertRaises(sim.CommandTimeout):
            sim.inventory(".", "devices", stage="expired", deadline=sim.time.monotonic() - 1)
        popen.assert_not_called()


class StartupTests(unittest.TestCase):
    """Exercise the real selector, command parsing, retries and cleanup at the process boundary."""

    def setUp(self):
        self.started = []
        self.devices = {}
        self.ids = iter([FIRST, SECOND])
        self.current = None
        self.outcomes = {}
        self.trace = io.StringIO()
        stack = ExitStack()
        self.addCleanup(stack.close)
        stack.enter_context(patch.dict(os.environ, NEXUS_S3_RUNNER="", NEXUS_S3_DIAGNOSTICS=""))
        stack.enter_context(patch.object(sim.time, "sleep"))
        stack.enter_context(redirect_stdout(self.trace))
        stack.enter_context(patch.object(sim, "execute", side_effect=self.tool))

    def tool(self, args, *, stdout, stage, timeout, **kwargs):
        self.assertGreater(timeout, 0)
        op = args[2] if args[:2] == ("xcrun", "simctl") else args[-1]
        if op == "list":
            op = " ".join(args[2:-1])
        self.started.append((op, stage, timeout, args))
        if self.outcomes.get(op):
            value = self.outcomes[op].pop(0)
            if isinstance(value, Exception):
                raise value
        elif op == "--show-sdk-version":
            value = "27.1"
        elif op == "list runtimes":
            value = json.dumps(dict(runtimes=[runtime("27.0", "17"), runtime("27.2", "17")]))
        elif op == "list devices available":
            value = json.dumps(dict(devices=self.devices))
        elif op == "create":
            value = next(self.ids)
        elif op == "bootstatus":
            self.current = args[3]
            value = "Status=4294967295, isTerminal=YES\nFinished"
        elif op == "getenv":
            self.assertEqual(args[3:], (self.current, "SIMULATOR_UDID"))
            value = self.current
        elif op == "-showdestinations":
            value = destinations(self.current)
        elif op in ("shutdown", "delete"):
            value = ""
        else:
            self.fail("Unexpected operation " + op)
        stdout.write(value.encode())
        return 0

    def calls(self, op):
        return [entry for entry in self.started if entry[0] == op]

    def test_transient_inventory_timeout_retries_before_any_boot(self):
        self.outcomes["list devices available"] = [sim.CommandTimeout("xcrun list timed out after 20s")]
        with sim.ready_simulator(".", "dd") as (device, _, _):
            self.assertEqual(device, FIRST)
        listings = self.calls("list devices available")
        self.assertEqual([row[2] for row in listings], [60, 60])
        self.assertEqual(len(self.calls("bootstatus")), 1)
        self.assertLess(self.started.index(listings[-1]), self.started.index(self.calls("bootstatus")[0]))
        self.assertFalse(self.calls("list devices booted"))

    def test_service_stays_unresponsive_no_device_is_created(self):
        self.outcomes["list runtimes"] = [sim.CommandTimeout("unresponsive")] * 2
        with self.assertRaises(sim.CommandTimeout), sim.ready_simulator(".", "dd"):
            self.fail("Test must never start")
        self.assertEqual(len(self.calls("list runtimes")), 2)
        self.assertFalse(self.calls("create"))

    def test_live_probe_timeout_checks_same_booted_device(self):
        self.outcomes["getenv"] = [sim.CommandTimeout("getenv timeout")]
        self.outcomes["list devices booted"] = [json.dumps(dict(devices={
            RUNTIME + "27-0": [dict(udid=FIRST, isAvailable=True, state="Booted")]}))]
        with sim.ready_simulator(".", "dd") as (device, _, _):
            self.assertEqual(device, FIRST)
        self.assertEqual(len(self.calls("create")), 1)
        self.assertEqual(len(self.calls("list devices available")), 1)
        self.assertIn("boot verification", self.calls("list devices booted")[0][1])

    def test_repeated_post_boot_list_and_shutdown_timeouts_fail_closed(self):
        self.outcomes["getenv"] = ["", ""]
        self.outcomes["list devices booted"] = [sim.CommandTimeout("xcrun list timed out after 20s")] * 2
        self.outcomes["shutdown"] = [sim.CommandTimeout("xcrun shutdown timed out after 20s")] * 2
        with self.assertRaisesRegex(sim.CommandTimeout, "list timed out"), sim.ready_simulator(".", "dd"):
            self.fail("Unverified device must not reach a test")
        self.assertEqual([row[3][-1] for row in self.calls("create")], [RUNTIME + "27-0", RUNTIME + "27-2"])
        self.assertEqual([row[3][-1] for row in self.calls("delete")], [FIRST, SECOND])
        self.assertEqual(len(self.calls("list runtimes")), 2)
        self.assertEqual(len(self.calls("shutdown")), 2)
        self.assertFalse(self.calls("-showdestinations"))
        self.assertIn("cleanup warning", self.trace.getvalue())

    def test_recover_once_following_migration_and_hung_shutdown(self):
        self.outcomes["bootstatus"] = ["Status=3, isTerminal=YES\nData Migration Failed"]
        self.outcomes["shutdown"] = [sim.CommandTimeout("shutdown timeout")]
        with sim.ready_simulator(".", "dd") as (device, runtime_id, _):
            self.assertEqual((device, runtime_id), (SECOND, RUNTIME + "27-2"))
        self.assertIn("Data Migration Failed", self.trace.getvalue())
        self.assertEqual([row[3][-1] for row in self.calls("delete")], [FIRST, SECOND])
        self.assertLess(self.started.index(self.calls("delete")[0]), self.started.index(self.calls("list runtimes")[1]))

    def test_failure_after_startup_never_retries(self):
        self.outcomes["shutdown"] = [sim.CommandTimeout("shutdown timeout")]
        with self.assertRaisesRegex(sim.StartupError, "downstream"):
            with sim.ready_simulator(".", "dd"):
                raise sim.StartupError("downstream")
        self.assertEqual(len(self.calls("create")), 1)
        self.assertEqual(len(self.calls("delete")), 1)

    def test_reuse_only_stopped_stock_phone_on_ephemeral_host_never_delete(self):
        item = dict(name="iPhone 17", deviceTypeIdentifier=PHONE + "17", isAvailable=True,
                    state="Shutdown", udid=SECOND)
        self.devices = {RUNTIME + "27-0": [item]}
        def borrowed():
            return sim.hosted_device(self.devices, RUNTIME + "27-0", PHONE + "17")
        with patch.dict(os.environ, HOSTED):
            with patch.dict(os.environ, NEXUS_S3_RUNNER="self-hosted"):
                self.assertIsNone(borrowed())
            for override in [dict(state="Booted"), dict(name="personal"), dict(isAvailable=False),
                             dict(udid="bogus"), dict(deviceTypeIdentifier=PHONE + "Duo")]:
                with patch.dict(item, override):
                    self.assertIsNone(borrowed())
            with sim.ready_simulator(".", "dd") as (device, _, _):
                self.assertEqual(device, SECOND)
            self.assertEqual(len(self.calls("shutdown")), 1)
            self.assertFalse(self.calls("create"))
            self.assertFalse(self.calls("delete"))


if __name__ == "__main__":
    unittest.main()
