from concurrent.futures import ThreadPoolExecutor
import importlib.util
from pathlib import Path
import sqlite3
import sys
import tempfile
from unittest.mock import patch
import unittest


MODULE = Path(__file__).resolve().parents[1] / "music-studio" / "keeper_access.py"
spec = importlib.util.spec_from_file_location("music_keeper_access", MODULE)
access = importlib.util.module_from_spec(spec)
with patch.object(sys, "path", [str(MODULE.parent), *sys.path]):
    spec.loader.exec_module(access)


class MusicKeeperAccessTest(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name) / "음악 ?#" / "projects"
        self.store = access.KeeperAccess(self.root)

    def test_private_until_granted_and_immediately_revocable(self):
        observer = access.KeeperAccess(self.root)
        self.assertFalse(observer.allows("song", "bass"))
        self.assertEqual(observer.projects("bass")["items"], [])
        self.assertEqual(observer.keepers("song")["items"], [])
        with self.assertRaises(ValueError):
            self.store.set_access("song", "bass", "false")
        self.assertFalse(self.root.parent.exists())

        self.store.set_access("song", "bass", True)
        self.store.set_access("song", "bass", True)
        self.store.set_access("song", "drums", True)
        self.store.set_access("second", "bass", True)
        self.assertTrue(observer.allows("song", "bass"))
        self.assertFalse(observer.allows("song", "' OR 1=1 --"))
        self.assertFalse(observer.allows("second", "drums"))
        self.assertEqual(observer.keepers("song")["items"], ["bass", "drums"])
        self.store.set_access("song", "bass", False)
        self.assertFalse(observer.allows("song", "bass"))
        self.assertTrue(observer.allows("song", "drums"))
        self.assertEqual(observer.projects("bass")["items"], ["second"])
        self.assertFalse(self.root.exists())

    def test_concurrent_grants_survive_reopen_and_page_in_order(self):
        ids = [f"song-{i:03}" for i in range(access.PAGE_SIZE + 3)]

        def grant(project):
            access.KeeperAccess(self.root).set_access(project, "편곡", True)

        with ThreadPoolExecutor(max_workers=4) as workers:
            list(workers.map(grant, reversed(ids)))

        first = self.store.projects("편곡")
        second = self.store.projects("편곡", first["next_offset"])
        self.assertEqual(first["total"], len(ids))
        self.assertEqual(first["items"], ids[:access.PAGE_SIZE])
        self.assertEqual(second, {"total": len(ids), "offset": access.PAGE_SIZE, "next_offset": None,
                                  "items": ids[access.PAGE_SIZE:]})
        self.assertEqual(self.store.projects("편곡", len(ids) + 1)["items"], [])

    def test_damaged_database_reports_unavailable(self):
        self.store.set_access("song", "bass", True)
        self.store.path.write_bytes(b"not a database")
        with self.assertRaises(sqlite3.DatabaseError):
            self.store.allows("song", "bass")
        with self.assertRaises(sqlite3.DatabaseError):
            self.store.projects("bass")
        with self.assertRaises(sqlite3.DatabaseError):
            self.store.set_access("song", "drums", True)
