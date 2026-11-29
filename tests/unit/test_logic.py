import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "..", "app"))
import app  # noqa: E402


class ErrorRateTests(unittest.TestCase):
    def test_valid_value(self):
        self.assertEqual(app.parse_error_rate("0.25"), 0.25)

    def test_clamped(self):
        self.assertEqual(app.parse_error_rate("5"), 1.0)
        self.assertEqual(app.parse_error_rate("-1"), 0.0)

    def test_invalid_is_zero(self):
        self.assertEqual(app.parse_error_rate("abc"), 0.0)
        self.assertEqual(app.parse_error_rate(None), 0.0)

    def test_should_fail_uses_threshold(self):
        self.assertTrue(app.should_fail(0.5, rnd=lambda: 0.1))
        self.assertFalse(app.should_fail(0.5, rnd=lambda: 0.9))
        self.assertFalse(app.should_fail(0.0, rnd=lambda: 0.0))


class SecretTests(unittest.TestCase):
    def test_fingerprint_does_not_leak(self):
        fp = app.secret_fingerprint("S3cr3t!")
        self.assertTrue(fp.startswith("sha256:"))
        self.assertNotIn("S3cr3t", fp)

    def test_empty_secret(self):
        self.assertIsNone(app.secret_fingerprint(""))


class NoteValidationTests(unittest.TestCase):
    def test_ok(self):
        self.assertIsNone(app.validate_note({"text": "hello"}))

    def test_rejects_bad_payloads(self):
        self.assertIsNotNone(app.validate_note([]))
        self.assertIsNotNone(app.validate_note({"text": "   "}))
        self.assertIsNotNone(app.validate_note({"text": "x" * 501}))


class MetricsTests(unittest.TestCase):
    def test_render(self):
        out = app.render_metrics({"version": "v2", "color": "green"}, {"requests_total": 3, "errors_total": 1})
        self.assertIn('app_requests_total{version="v2",color="green"} 3', out)
        self.assertIn('app_errors_total{version="v2",color="green"} 1', out)


if __name__ == "__main__":
    unittest.main()
