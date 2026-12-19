"""Offline tests of simulator selection and startup only. No XCTest results or images."""

from contextlib import redirect_stdout
import io
import subprocess
import unittest
from unittest.mock import patch

import ios_simulator as sim


PHONE = "com.apple.CoreSimulator.SimDeviceType.iPhone-"
RUNTIME = "com.apple.CoreSimulator.SimRuntime.iOS-"
FIRST = "AAAAAAAA-1234-1234-1234-123456789ABC"
SECOND = "BBBBBBBB-1234-1234-1234-123456789ABC"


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
                patch.object(sim.time, "sleep"):
            with self.assertRaisesRegex(sim.StartupError, "Booted"):
                sim.preflight(".", "dd", "os", FIRST)
            devices["os"][0]["state"] = "Booted"
            cmd.side_effect = ["", "", destinations(FIRST)]
            sim.preflight(".", "dd", "os", FIRST)
            cmd.side_effect = ["", "", "", ""]
            with self.assertRaisesRegex(sim.StartupError, "UDID"):
                sim.preflight(".", "dd", "os", FIRST)

    def test_timeout_hides_raw_output(self):
        timeout = subprocess.TimeoutExpired("private", 10, output=b"private")
        with patch.object(sim.subprocess, "run", side_effect=timeout), self.assertRaises(sim.StartupError) as error:
            sim.command(".", "xcrun", "simctl", "bootstatus", FIRST, "-b", timeout=10)
        self.assertEqual(str(error.exception), "xcrun bootstatus timed out after 10s")

    def test_failure_after_startup_never_retries(self):
        inventory = [[runtime("27.0", "17")], {}]
        with patch.object(sim, "inventory", side_effect=inventory), patch.object(sim, "command") as cmd, \
                patch.object(sim, "preflight"), redirect_stdout(io.StringIO()):
            cmd.side_effect = ["27.1", FIRST, "", ""]
            with self.assertRaisesRegex(sim.StartupError, "downstream"):
                with sim.ready_simulator(".", "dd") as (device, _, _):
                    self.assertEqual(device, FIRST)
                    raise sim.StartupError("downstream")
            self.assertEqual([c.args[3] for c in cmd.call_args_list[1:]], ["create", "shutdown", "delete"])

    def test_retry_only_startup_and_clean_both_fresh_devices(self):
        for second_error in (None, sim.StartupError("second boot failed")):
            inventory = [[runtime("27.0", "17", "16")], {}]
            outcomes = [sim.StartupError("Data Migration Failed"), second_error]
            with patch.object(sim, "inventory", side_effect=inventory), patch.object(sim, "command") as cmd, \
                    patch.object(sim, "preflight", side_effect=outcomes), redirect_stdout(io.StringIO()) as log:
                cmd.side_effect = ["27.1", FIRST, "", "", SECOND, "", ""]
                with self.assertRaisesRegex(sim.StartupError, "second boot failed" if second_error else "downstream"):
                    with sim.ready_simulator(".", "dd") as (device, _, model):
                        self.assertEqual((device, model), (SECOND, PHONE + "16"))
                        raise sim.StartupError("downstream")
                self.assertIn("Data Migration Failed", log.getvalue())
                calls = [call.args[3:] for call in cmd.call_args_list[1:]]
                self.assertEqual([c[0] for c in calls], ["create", "shutdown", "delete"] * 2)
                self.assertEqual([c[1] for c in calls if c[0] != "create"], [FIRST, FIRST, SECOND, SECOND])


if __name__ == "__main__":
    unittest.main()
