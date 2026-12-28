"""Test memory diagnostics with synthetic Linux process and journal data."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import zedlink_manager as manager


class MemoryReportTests(unittest.TestCase):
    def test_pressure_and_process_scope(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "meminfo").write_text(
                "MemTotal: 16384000 kB\nMemAvailable: 814080 kB\nSwapTotal: 9216000 kB\nSwapFree: 0 kB\n")
            for pid, name in enumerate(["zed", "zedlink-gateway", "unrelated", "zed"], start=1):
                task = root / str(pid)
                task.mkdir()
                (task / "comm").write_text(name + "\n")
                if pid != 4:
                    (task / "status").write_text("VmRSS:\t 2048 kB\nVmSwap: 1024 kB\nVmHWM: 4096 kB\n")
            report = "\n".join(manager.memory_report(root))
            self.assertIn("795/16000 MiB", report)
            self.assertIn("WARN", report)
            self.assertIn("zed PID 1 resident 2 MiB, swap 1 MiB, peak resident 4 MiB", report)
            self.assertIn("zedlink-gateway PID 2", report)
            self.assertNotIn("unrelated", report)
            self.assertNotIn("PID 4", report)
            (root / "meminfo").write_text(
                "MemTotal: 16384000 kB\nMemAvailable: 8192000 kB\nSwapTotal: 0 kB\nSwapFree: 0 kB\n")
            self.assertFalse(any(line.startswith("WARN") for line in manager.memory_report(root)))
        self.assertIn("unavailable", manager.memory_report(root)[0])

    @patch("zedlink_manager.subprocess.run")
    def test_journal_only_returns_timestamp_and_pid(self, run):
        run.return_value = subprocess.CompletedProcess([], 0, stdout=(
            "2026-12-27T15:55:34-05:00 host nohang[779]:   PID: 900687, name: zed, state: R, private details\n"
            "2026-12-27T15:55:34-05:00 host nohang[779]:   PID: 900686, name: other, state: R\n"))
        self.assertEqual(manager.recent_zed_memory_events(), [
            "WARN  2026-12-27T15:55:34-05:00 nohang selected Zed PID 900687 under memory pressure"])
        run.side_effect = subprocess.TimeoutExpired("journalctl", 3)
        self.assertEqual(manager.recent_zed_memory_events(), [])


if __name__ == "__main__":
    unittest.main()
