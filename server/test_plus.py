"""Uncreate+ protocol tests. Uses a new disposable project for every test."""
from pathlib import Path
import json
import sqlite3
import tempfile
import unittest

from plus import Project, Refused, ROLES


class ProjectTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.directory = Path(self.temp.name)
        self.keys = {role: role + "-test" for role in ROLES}
        self.start()
        self.addCleanup(lambda: self.p.db.close())
        self.users = {}
        self.join("Owner")
        token = self.call("Owner", "POST /snap/begin", base=0)["token"]
        self.call("Owner", "POST /snap/commit", {
            "v": 2, "chunks": [], "index": [
                ["a", "@Workspace", "Map", "Model"],
                ["b", "a", "Plate", "Part"],
            ]}, token=token, chunks=0)

    def start(self):
        self.p = Project(self.directory, self.keys, keep=3)

    def join(self, who):
        sid = "test-session-name-" + who
        h = self.p.request("POST /hello", {"name": who}, b"", self.keys[who], sid, "")
        self.users[who] = (sid, h["client"], h["epoch"])
        return h

    def call(self, who, route, body=None, **args):
        sid, cid, epoch = self.users[who]
        return self.p.request(route, dict(client=cid, **args), json.dumps(body).encode(),
                              self.keys[who], sid, epoch)

    def edit(self, who, seq=1, key="Anchored"):
        return self.call(who, "POST /ops", [{"t": "set", "id": "b", "k": key, "v": True}], seq=seq)

    def test_roles_and_hierarchical_lock(self):
        for who in ROLES[1:]:
            self.join(who)
            with self.assertRaises(Refused):
                self.call(who, "POST /backup")
        with self.assertRaises(Refused):
            self.edit("Viewer")
        with self.assertRaises(Refused):
            self.edit("Builder", key="Source")
        self.call("Developer", "POST /lock", {"id": "a", "lock": True})
        with self.assertRaisesRegex(Refused, "Locked by Developer"):
            self.edit("Builder")
        self.call("Developer", "POST /bye")
        self.assertEqual(self.edit("Builder")["rev"], 1)
        self.assertEqual(self.call("Viewer", "GET /history")["events"][0]["path"], "Workspace.Map.Plate.Anchored")

    def test_retry_after_restarting_server(self):
        first = self.edit("Owner")
        old = self.users["Owner"]
        self.p.db.close()
        self.start()
        self.join("Owner")
        self.assertEqual(old, self.users["Owner"])
        retry = self.edit("Owner")
        self.assertTrue(retry["replay"])
        self.assertEqual(first["rev"], retry["rev"])
        self.join("Developer")
        self.assertEqual(len(self.call("Developer", "GET /poll", since=0)["b"]), 1)

    def test_duplicate_index_rolls_back_whole_batch(self):
        with self.assertRaises(sqlite3.IntegrityError):
            self.call("Owner", "POST /ops", [
                {"t": "set", "k": "Name", "v": "Broken", "id": "a"},
                {"t": "new", "p": "a", "id": "b", "b": "dummy",
                 "index": [["b", "a", "Plate", "Part"]]}], seq=1)
        self.assertEqual(self.p.chain("b")[1], "Workspace.Map.Plate")
        self.assertEqual(self.p.state()["rev"], 0)

    def test_restore_guard_and_automatic_backup(self):
        backup = self.call("Owner", "POST /backup")["file"]
        self.edit("Owner")
        self.p.next_save = 0
        self.p.tick()
        self.assertTrue(any("-auto-" in p.name for p in self.p.files()))
        data = {"file": backup, "rev": 0}
        with self.assertRaisesRegex(Refused, "Project changed"):
            self.call("Owner", "POST /restore", data)
        data["rev"] = 1
        self.join("Viewer")
        with self.assertRaisesRegex(Refused, "disconnect"):
            self.call("Owner", "POST /restore", data)
        self.call("Viewer", "POST /bye")
        self.assertTrue(self.call("Owner", "POST /restore", data)["ok"])
        self.assertTrue(any("-before-" in p.name for p in self.p.files()))
        with self.assertRaisesRegex(Refused, "Stale project"):
            self.edit("Owner", seq=2)
        self.assertEqual(self.join("Owner")["rev"], 0)


if __name__ == "__main__":
    unittest.main()
