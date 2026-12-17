"""Exercise diagnostic orchestration without a simulator or LLDB installation."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import Mock, patch

SPEC = importlib.util.spec_from_file_location('native_fault', Path(__file__).with_name('ci-native-fault.py'))
fault = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(fault)


class NativeFaultTests(unittest.TestCase):
    def test_uses_independent_pid_and_on_crash_dump(self):
        calls = []

        def run(argv, timeout, output):
            calls.append(argv)
            if argv[:3] == ['xcrun', 'simctl', 'launch']:
                output.write('com.leaflow.app: 12345\n')
            else:
                output.write('Simulated debugger output for orchestration test only\n')
            return 0

        with tempfile.TemporaryDirectory() as directory, patch.object(fault, 'bounded_run', side_effect=run):
            original = Path(directory) / 'out-1.log'
            original.write_text('Original smoke evidence')
            fault.capture('device-id', 'com.leaflow.app', directory, '1')
            self.assertIn('--wait-for-debugger', calls[0])
            self.assertIn('--terminate-running-process', calls[0])
            self.assertEqual(calls[1][calls[1].index('-p') + 1], '12345')
            self.assertIn('-k', calls[1])
            self.assertIn('command source -e false', calls[1][-1])
            self.assertEqual(original.read_text(), 'Original smoke evidence')
            self.assertIn('remains FAILED', (Path(directory) / 'lldb-1.log').read_text())

    def test_failed_relaunch_does_not_attach_to_unrelated_pid(self):
        with tempfile.TemporaryDirectory() as directory, patch.object(fault, 'bounded_run', return_value=1) as run:
            fault.capture('device-id', 'com.leaflow.app', directory, '1')
            self.assertEqual(run.call_count, 1)
            self.assertIn('no native stack captured', (Path(directory) / 'lldb-1.log').read_text())

    def test_timeout_retains_partial_log_and_reaps_debugger(self):
        process = Mock(pid=12345)
        process.wait.side_effect = [subprocess.TimeoutExpired('lldb', 1), 0]
        with tempfile.TemporaryDirectory() as directory:
            with (Path(directory) / 'timeout.log').open('w+') as output:
                with patch.object(fault.subprocess, 'Popen', return_value=process), patch.object(fault.os, 'killpg', create=True) as kill:
                    self.assertEqual(fault.bounded_run(['lldb'], 1, output), 124)
                    kill.assert_called_once_with(12345, fault.signal.SIGTERM)
                    self.assertEqual(process.wait.call_count, 2)
                output.seek(0)
                self.assertIn('retaining partial LLDB output', output.read())


if __name__ == '__main__':
    unittest.main()
