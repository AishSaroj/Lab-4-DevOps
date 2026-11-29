"""Integration tests: boot the real HTTP server on a free port and exercise it over the network."""
import json
import os
import sys
import tempfile
import threading
import unittest
import urllib.error
import urllib.request

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "..", "app"))
import app  # noqa: E402


class ApiTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        secret_path = os.path.join(cls.tmp.name, "db-password")
        with open(secret_path, "w") as fh:
            fh.write("integration-secret")
        os.environ.update({"APP_VERSION": "v9", "APP_COLOR": "green", "ERROR_RATE": "0",
                           "DATA_DIR": cls.tmp.name, "SECRET_FILE": secret_path})
        cls.srv = app.make_server(0)
        cls.base = f"http://127.0.0.1:{cls.srv.server_address[1]}"
        threading.Thread(target=cls.srv.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.srv.shutdown()
        cls.tmp.cleanup()

    def get(self, path):
        with urllib.request.urlopen(self.base + path, timeout=5) as r:
            return r.status, r.read().decode()

    def post(self, path, body):
        req = urllib.request.Request(self.base + path, data=json.dumps(body).encode(),
                                     headers={"Content-Type": "application/json"}, method="POST")
        try:
            with urllib.request.urlopen(req, timeout=5) as r:
                return r.status, json.loads(r.read())
        except urllib.error.HTTPError as e:
            return e.code, json.loads(e.read())

    def test_health(self):
        self.assertEqual(self.get("/health")[0], 200)

    def test_root_reports_version_and_color(self):
        status, body = self.get("/")
        data = json.loads(body)
        self.assertEqual(status, 200)
        self.assertEqual((data["version"], data["color"]), ("v9", "green"))

    def test_notes_roundtrip_persists_to_disk(self):
        status, note = self.post("/notes", {"text": "backup me"})
        self.assertEqual(status, 201)
        _, body = self.get("/notes")
        self.assertIn("backup me", body)
        self.assertTrue(os.path.exists(os.path.join(self.tmp.name, "notes.json")))

    def test_invalid_note_rejected(self):
        self.assertEqual(self.post("/notes", {"text": ""})[0], 400)

    def test_secret_check_never_returns_plaintext(self):
        _, body = self.get("/secret-check")
        self.assertIn('"secret_loaded": true', body)
        self.assertNotIn("integration-secret", body)

    def test_metrics_exposed(self):
        self.get("/")
        _, body = self.get("/metrics")
        self.assertIn('app_requests_total{version="v9",color="green"}', body)

    def test_unknown_path_404(self):
        with self.assertRaises(urllib.error.HTTPError) as ctx:
            self.get("/nope")
        self.assertEqual(ctx.exception.code, 404)


if __name__ == "__main__":
    unittest.main()
