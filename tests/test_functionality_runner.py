import contextlib
import importlib.util
import io
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock


ACCEPT = Path(__file__).resolve().parents[1] / "scripts/accept"
sys.path.insert(0, str(ACCEPT))
spec = importlib.util.spec_from_file_location("functionality", ACCEPT / "functionality.py")
runner = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runner)


class FunctionalityRunnerTests(unittest.TestCase):
    def test_real_output_is_forwarded_before_exit_and_retained(self):
        """The child cannot finish until its first line has been forwarded, however slowly it starts."""
        with tempfile.TemporaryDirectory() as directory:
            gate = Path(directory) / "first-line-forwarded"
            class Output(io.StringIO):
                def write(self, text):
                    written = super().write(text)
                    if "verified first\n" in self.getvalue():
                        gate.touch()
                    return written
            output = Output()
            script = ("import pathlib,time; print('verified first')\n"
                      f"while not pathlib.Path({str(gate)!r}).exists(): time.sleep(.01)\n"
                      "print('verified last')")
            with contextlib.redirect_stdout(output):
                # Output held back until exit never opens the gate and ends in TimeoutExpired.
                result = runner.run_harness([sys.executable, "-u", "-c", script], env=dict(os.environ), timeout=30)
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stdout, "verified first\nverified last\n")
        self.assertEqual(output.getvalue(), result.stdout)

    def test_timeout_stops_the_actual_descendant_and_does_not_wait_for_its_pipe(self):
        with tempfile.TemporaryDirectory() as directory:
            pid_file = Path(directory) / "child.pid"
            released = Path(directory) / "descendant-ended-by-itself"
            # The descendant holds the shared pipe. A runner that waits for it returns only after this marker.
            descendant = f"import time; time.sleep(60); open({str(released)!r},'w').close()"
            script = ("import subprocess,sys,time; "
                      f"p=subprocess.Popen([sys.executable,'-c',{descendant!r}]); "
                      f"open({str(pid_file)!r},'w').write(str(p.pid)); time.sleep(60)")
            real, started, expired = time.monotonic, time.monotonic(), []

            def clock():
                """The deadline passes once the descendant exists, not after a guess at interpreter start-up."""
                if not expired and (pid_file.exists() and pid_file.stat().st_size or real() - started > 30):
                    expired.append(True)
                return 1. if expired else 0.
            with contextlib.redirect_stdout(io.StringIO()), self.assertRaises(subprocess.TimeoutExpired), \
                    mock.patch.object(runner.time, "monotonic", clock):
                runner.run_harness([sys.executable, "-u", "-c", script], env=dict(os.environ), timeout=.7)
            self.assertFalse(released.exists(), "The runner waited for the descendant's pipe")
            pid = int(pid_file.read_text())
            state = subprocess.run(["/bin/ps", "-p", str(pid), "-o", "stat="], text=True,
                                   stdout=subprocess.PIPE).stdout.strip()
            self.assertTrue(not state or state.startswith("Z"), state)


if __name__ == "__main__":
    unittest.main()
