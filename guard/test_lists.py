import contextlib
import http.client
import io
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import guard  # noqa: E402

KINDS = {"ip": "8.8.8.8\n", "cidr": '{"cidr": "8.8.8.0/24"}\n', "domain": "bad.example\n"}
START = 1_800_000_000


class TestThreatLists(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.lists = Path(tmp.name)
        self.clock = START
        self.broken = {}
        self.fetched = []
        self.out = io.StringIO()
        guard._list_retries.clear()
        self.addCleanup(guard._list_retries.clear)
        for patch in (
            mock.patch.object(guard, "LISTS", self.lists),
            mock.patch.object(guard, "LULU_SOURCES", ()),
            mock.patch.object(guard, "now", lambda: self.clock),
            mock.patch.object(guard, "fetch", self.fetch),
            contextlib.redirect_stdout(self.out),
        ):
            patch.__enter__()
            self.addCleanup(patch.__exit__, None, None, None)

    def fetch(self, url):
        name = next(n for n, (_, u) in guard.SOURCES.items() if u == url)
        self.fetched.append(name)
        if name in self.broken:
            if isinstance(self.broken[name], Exception):
                raise self.broken[name]
            return self.broken[name]
        return KINDS[guard.SOURCES[name][0]]

    def age(self, name, seconds):
        path = self.lists / f"{name}.txt"
        path.write_text("8.8.8.8\n")
        os.utime(path, (self.clock - seconds,) * 2)

    def tick(self):
        names = guard.due_lists()
        self.fetched.clear()
        if names:
            guard.update_lists(quiet=True, names=names)
        for name in self.fetched:
            if name not in self.broken:
                os.utime(self.lists / f"{name}.txt", (self.clock,) * 2)
        return list(self.fetched)

    def test_missing_lists_are_all_due(self):
        self.assertEqual(self.tick(), list(guard.SOURCES))
        self.assertEqual(self.tick(), [])

    def test_lists_of_nearly_the_same_age_refresh_together(self):
        for index, name in enumerate(guard.SOURCES):
            self.age(name, guard.LISTS_MAX_AGE + 1 - index * 60)
        self.assertEqual(self.tick(), list(guard.SOURCES))

    def test_eleven_hour_outage_retries_only_the_broken_list(self):
        self.broken["feodo"] = OSError("HTTP Error 503")
        self.assertEqual(self.tick(), list(guard.SOURCES))
        attempts = 0
        for _ in range(11 * 12):
            self.clock += 300
            fetched = self.tick()
            self.assertIn(fetched, ([], ["feodo"]))
            attempts += len(fetched)
        self.assertLessEqual(attempts, 12)
        self.assertGreaterEqual(attempts, 6)
        self.assertIn("list feodo: kept the previous copy (HTTP Error 503), retry in 5 min", self.out.getvalue())

        del self.broken["feodo"]
        self.clock += guard.LISTS_RETRY_MAX
        self.assertIn("feodo", self.tick())
        self.assertIn("list feodo: updated after", self.out.getvalue())
        self.assertEqual(guard._list_retries, {})

    def test_failure_keeps_the_previous_copy(self):
        for broken in (http.client.IncompleteRead(b""), "# empty\n"):
            with self.subTest(broken=broken):
                guard._list_retries.clear()
                self.age("ipsum", guard.LISTS_MAX_AGE + 1)
                self.broken["ipsum"] = broken
                self.assertFalse(guard.update_lists(quiet=True, names=["ipsum"]))
                self.assertEqual((self.lists / "ipsum.txt").read_text(), "8.8.8.8\n")
                self.assertIn("ipsum", guard._list_retries)

    def test_manual_update_ignores_the_retry_wait(self):
        guard._list_retries["feodo"] = (5, self.clock + 7200)
        self.assertTrue(guard.update_lists())
        self.assertEqual(self.fetched, list(guard.SOURCES))

    def test_refresh_does_not_overlap(self):
        watcher = mock.Mock(_lists_thread=mock.Mock())
        with mock.patch.object(guard.threading, "Thread") as thread:
            watcher._lists_thread.is_alive.return_value = True
            guard.Watcher.refresh_lists(watcher)
            thread.assert_not_called()
            watcher._lists_thread.is_alive.return_value = False
            guard.Watcher.refresh_lists(watcher)
            thread.assert_called_once()


if __name__ == "__main__":
    unittest.main()
