#!/usr/bin/env bash
# Smoke test a Service from inside the cluster. Usage: smoke-test.sh NAMESPACE SERVICE [EXPECTED_VERSION]
set -euo pipefail
NS="$1"; SVC="$2"; EXPECT="${3:-}"
URL="http://${SVC}.${NS}.svc.cluster.local"
for path in /health /; do
  out="$(kubectl -n lab4-tools exec loadgen -- python -c "import urllib.request;print(urllib.request.urlopen('${URL}${path}',timeout=3).read().decode())")"
  echo "GET ${URL}${path} -> ${out}"
done
if [[ -n "$EXPECT" && "$out" != *"\"version\": \"$EXPECT\""* ]]; then
  echo "SMOKE FAIL: expected version $EXPECT"; exit 1
fi
echo "SMOKE PASS"
