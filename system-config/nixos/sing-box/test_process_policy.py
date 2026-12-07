"""process-policy.py must detach its hooks by id and leave no pins that block the next start."""

import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "process-policy.py"
# State files in the working directory: "hook" = a program of ours is attached, "fail-detach", "fail-load".
BPFTOOL = """#!/bin/sh
echo "$*" >> calls
case "$*" in
  *"cgroup show"*) [ -e hook ] && echo '[{"id":7,"name":"connect4"},{"id":8,"name":"sd_fw_egress"}]' || echo '[]' ;;
  *"cgroup detach"*) [ ! -e fail-detach ] && rm -f hook ;;
  *"prog loadall"*) if [ -e fail-load ]; then touch hook; exit 1; fi ;;
esac
"""


class LoaderTest(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.tmp = Path(self.directory.name)
        self.addCleanup(self.directory.cleanup)
        (self.tmp / "bpftool").write_text(BPFTOOL)
        (self.tmp / "bpftool").chmod(0o755)
        (self.tmp / "rules").write_text("{}")
        (self.tmp / "object").touch()

    def run_loader(self, action):
        command = [sys.executable, "-B", "-I", str(SCRIPT), "--bpftool", str(self.tmp / "bpftool")]
        command += ["--cgroup", "/cg", "--pin-directory", str(self.tmp / "pin")]
        command += ["--object", str(self.tmp / "object"), "--rules", str(self.tmp / "rules"), action]
        return subprocess.run(command, cwd=self.tmp, capture_output=True, text=True, check=False)

    def calls(self):
        return (self.tmp / "calls").read_text()

    def test_failed_detach_on_stop_still_removes_the_pins(self):
        (self.tmp / "pin" / "programs").mkdir(parents=True)
        (self.tmp / "hook").touch()
        (self.tmp / "fail-detach").touch()
        self.assertNotEqual(self.run_loader("stop").returncode, 0)
        self.assertFalse((self.tmp / "pin").exists())

    def test_start_detaches_a_leftover_hook_by_id_even_without_pins(self):
        (self.tmp / "hook").touch()
        result = self.run_loader("start")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("cgroup detach /cg connect4 id 7", self.calls())
        self.assertNotIn("id 8", self.calls())

    def test_start_stops_when_a_leftover_hook_cannot_be_detached(self):
        (self.tmp / "hook").touch()
        (self.tmp / "fail-detach").touch()
        self.assertNotEqual(self.run_loader("start").returncode, 0)
        self.assertNotIn("prog loadall", self.calls())

    def test_start_recovers_from_pins_of_a_start_that_died(self):
        (self.tmp / "pin" / "maps").mkdir(parents=True)
        result = self.run_loader("start")
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_failed_rollback_keeps_the_original_error(self):
        (self.tmp / "fail-detach").touch()
        (self.tmp / "fail-load").touch()
        result = self.run_loader("start")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("loadall", result.stderr)
        self.assertIn("process-policy: some process policy hooks could not be detached", result.stderr)


if __name__ == "__main__":
    unittest.main()
