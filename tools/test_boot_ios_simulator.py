import importlib.util
from pathlib import Path
import subprocess
import unittest
from unittest.mock import call, patch


spec = importlib.util.spec_from_file_location(
    "boot_ios_simulator", Path(__file__).with_name("boot-ios-simulator.py")
)
simulator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(simulator)


class BootSimulatorTests(unittest.TestCase):
    @patch.object(simulator.subprocess, "run")
    def test_successful_boot_does_not_reset_simulator(self, run):
        simulator.boot_simulator("device")
        self.assertEqual(run.call_args_list, [
            call(["xcrun", "simctl", "boot", "device"], timeout=180, check=False),
            call(["xcrun", "simctl", "bootstatus", "device"], timeout=180, check=True),
        ])

    @patch.object(simulator.subprocess, "run")
    def test_timeout_resets_and_retries(self, run):
        run.side_effect = [
            None, subprocess.TimeoutExpired("bootstatus", 180), None, None, None, None
        ]
        simulator.boot_simulator("device")
        self.assertEqual(run.call_args_list[2:], [
            call(["xcrun", "simctl", "shutdown", "device"], timeout=60, check=False),
            call(["xcrun", "simctl", "erase", "device"], timeout=60, check=True),
            call(["xcrun", "simctl", "boot", "device"], timeout=180, check=False),
            call(["xcrun", "simctl", "bootstatus", "device"], timeout=180, check=True),
        ])

    @patch.object(simulator.subprocess, "run")
    def test_boot_command_timeout_also_retries(self, run):
        run.side_effect = [subprocess.TimeoutExpired("boot", 180), None, None, None, None]
        simulator.boot_simulator("device")
        self.assertEqual(run.call_args_list[1].args[0], ["xcrun", "simctl", "shutdown", "device"])
        self.assertEqual(run.call_args_list[-1].args[0], ["xcrun", "simctl", "bootstatus", "device"])

    @patch.object(simulator.subprocess, "run")
    def test_failed_retry_is_not_suppressed(self, run):
        failure = subprocess.CalledProcessError(1, "bootstatus")
        run.side_effect = [None, failure, None, None, None, failure]
        with self.assertRaises(subprocess.CalledProcessError):
            simulator.boot_simulator("device")
        self.assertEqual(run.call_count, 6)

    @patch.object(simulator.subprocess, "run")
    def test_failed_reset_is_not_suppressed(self, run):
        run.side_effect = [
            None, subprocess.TimeoutExpired("bootstatus", 180), None,
            subprocess.CalledProcessError(1, "erase"),
        ]
        with self.assertRaises(subprocess.CalledProcessError):
            simulator.boot_simulator("device")
        self.assertEqual(run.call_count, 4)


if __name__ == "__main__":
    unittest.main()
