"""Lab 4 demo service: a tiny stdlib-only HTTP app used by every experiment.

Behaviour is driven by environment variables so the *same image* can play
blue/green/stable/canary roles:

  APP_VERSION   version string reported by the API (default "v1")
  APP_COLOR     deployment colour/track label (default "blue")
  ERROR_RATE    fraction 0..1 of requests to "/" that return HTTP 500 (canary fault injection)
  DATA_DIR      directory holding notes.json (persistent data for disaster recovery)
  SECRET_FILE   file containing a DB password injected from Vault (never echoed back)
  PORT          listen port (default 8080)
"""
import hashlib
import json
import os
import random
import socket
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

_lock = threading.Lock()
METRICS = {"requests_total": 0, "errors_total": 0}


def config():
    return {
        "version": os.getenv("APP_VERSION", "v1"),
        "color": os.getenv("APP_COLOR", "blue"),
        "error_rate": parse_error_rate(os.getenv("ERROR_RATE", "0")),
        "data_dir": os.getenv("DATA_DIR", "/tmp/lab4-data"),
        "secret_file": os.getenv("SECRET_FILE", "/vault/secrets/db-password"),
    }


def parse_error_rate(raw):
    """Clamp ERROR_RATE to [0, 1]; invalid values mean 0."""
    try:
        value = float(raw)
    except (TypeError, ValueError):
        return 0.0
    return min(max(value, 0.0), 1.0)


def should_fail(error_rate, rnd=random.random):
    return rnd() < error_rate


def secret_fingerprint(secret):
    """Return a non-reversible fingerprint so we can prove a secret is loaded without leaking it."""
    if not secret:
        return None
    return "sha256:" + hashlib.sha256(secret.encode()).hexdigest()[:12]


def validate_note(payload):
    if not isinstance(payload, dict):
        return "body must be a JSON object"
    text = payload.get("text")
    if not isinstance(text, str) or not text.strip():
        return "'text' is required"
    if len(text) > 500:
        return "'text' must be <= 500 characters"
    return None


def render_metrics(cfg, metrics):
    labels = f'version="{cfg["version"]}",color="{cfg["color"]}"'
    return (
        "# TYPE app_requests_total counter\n"
        f"app_requests_total{{{labels}}} {metrics['requests_total']}\n"
        "# TYPE app_errors_total counter\n"
        f"app_errors_total{{{labels}}} {metrics['errors_total']}\n"
    )


def _notes_path(cfg):
    return os.path.join(cfg["data_dir"], "notes.json")


def load_notes(cfg):
    try:
        with open(_notes_path(cfg), encoding="utf-8") as fh:
            return json.load(fh)
    except (FileNotFoundError, json.JSONDecodeError):
        return []


def save_note(cfg, text):
    os.makedirs(cfg["data_dir"], exist_ok=True)
    with _lock:
        notes = load_notes(cfg)
        notes.append({"id": len(notes) + 1, "text": text})
        tmp = _notes_path(cfg) + ".tmp"
        with open(tmp, "w", encoding="utf-8") as fh:
            json.dump(notes, fh)
        os.replace(tmp, _notes_path(cfg))  # atomic write -> crash-consistent backups
    return notes[-1]


class Handler(BaseHTTPRequestHandler):
    server_version = "lab4-app"

    def log_message(self, fmt, *args):  # keep container logs compact
        print(f"{self.address_string()} {fmt % args}", flush=True)

    def _send(self, code, body, ctype="application/json"):
        data = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        cfg = config()
        if self.path == "/health" or self.path == "/ready":
            return self._send(200, {"status": "ok"})
        if self.path == "/metrics":
            return self._send(200, render_metrics(cfg, METRICS).encode(), "text/plain; version=0.0.4")
        if self.path == "/notes":
            return self._send(200, load_notes(cfg))
        if self.path == "/secret-check":
            try:
                with open(cfg["secret_file"], encoding="utf-8") as fh:
                    secret = fh.read().strip()
            except FileNotFoundError:
                secret = os.getenv("DB_PASSWORD", "")
            return self._send(200, {"secret_loaded": bool(secret), "fingerprint": secret_fingerprint(secret)})
        if self.path == "/":
            with _lock:
                METRICS["requests_total"] += 1
            if should_fail(cfg["error_rate"]):
                with _lock:
                    METRICS["errors_total"] += 1
                return self._send(500, {"error": "injected failure", "version": cfg["version"]})
            return self._send(200, {"app": "lab4", "version": cfg["version"], "color": cfg["color"],
                                    "host": socket.gethostname()})
        return self._send(404, {"error": "not found"})

    def do_POST(self):
        if self.path != "/notes":
            return self._send(404, {"error": "not found"})
        length = int(self.headers.get("Content-Length", 0))
        try:
            payload = json.loads(self.rfile.read(length) or b"null")
        except json.JSONDecodeError:
            return self._send(400, {"error": "invalid JSON"})
        err = validate_note(payload)
        if err:
            return self._send(400, {"error": err})
        return self._send(201, save_note(config(), payload["text"].strip()))


def make_server(port=None):
    return ThreadingHTTPServer(("0.0.0.0", int(port if port is not None else os.getenv("PORT", "8080"))), Handler)


if __name__ == "__main__":
    srv = make_server()
    print(f"lab4 app {config()['version']} ({config()['color']}) listening on {srv.server_address[1]}", flush=True)
    srv.serve_forever()
