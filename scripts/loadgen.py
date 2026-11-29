"""In-cluster traffic generator used to prove zero downtime and measure canary metrics.

Run inside the `loadgen` pod:  kubectl -n lab4-tools exec -i loadgen -- python - URL SECONDS [INTERVAL] < scripts/loadgen.py
Prints one line per second, then a JSON summary with per-version request/error counts.
"""
import json
import sys
import time
import urllib.error
import urllib.request

url = sys.argv[1]
duration = float(sys.argv[2]) if len(sys.argv) > 2 else 30
interval = float(sys.argv[3]) if len(sys.argv) > 3 else 0.05

summary = {"url": url, "total": 0, "ok": 0, "http_errors": 0, "conn_errors": 0, "by_version": {}}
latencies = []
start = time.time()
bucket_start, bucket = start, {}

while time.time() - start < duration:
    t0 = time.time()
    version, status = "unknown", None
    try:
        with urllib.request.urlopen(url, timeout=2) as r:
            status = r.status
            version = json.loads(r.read()).get("version", "unknown")
    except urllib.error.HTTPError as e:
        status = e.code
        try:
            version = json.loads(e.read()).get("version", "unknown")
        except Exception:
            pass
    except Exception:
        status = "CONN_ERR"
    latencies.append((time.time() - t0) * 1000)

    summary["total"] += 1
    v = summary["by_version"].setdefault(version, {"requests": 0, "errors": 0})
    v["requests"] += 1
    if status == 200:
        summary["ok"] += 1
    elif status == "CONN_ERR":
        summary["conn_errors"] += 1
        v["errors"] += 1
    else:
        summary["http_errors"] += 1
        v["errors"] += 1
    key = f"{version}:{status}"
    bucket[key] = bucket.get(key, 0) + 1

    if time.time() - bucket_start >= 1:
        print(f"t+{int(time.time() - start):>3}s " + " ".join(f"{k}={n}" for k, n in sorted(bucket.items())), flush=True)
        bucket_start, bucket = time.time(), {}
    time.sleep(interval)

latencies.sort()
summary["p50_ms"] = round(latencies[len(latencies) // 2], 1) if latencies else None
summary["p95_ms"] = round(latencies[int(len(latencies) * 0.95) - 1], 1) if latencies else None
for v in summary["by_version"].values():
    v["error_rate"] = round(v["errors"] / v["requests"], 4) if v["requests"] else 0
summary["availability"] = round(summary["ok"] / summary["total"], 5) if summary["total"] else 0
print("SUMMARY " + json.dumps(summary), flush=True)
