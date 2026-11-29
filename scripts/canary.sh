#!/usr/bin/env bash
# Progressive canary rollout with metric analysis and automatic rollback.
# Usage: canary.sh VERSION [ERROR_RATE]
#   ERROR_RATE injects failures into the canary build (0 = healthy release, 0.3 = 30% of requests fail).
# Rollback triggers (any one aborts):  canary error rate > MAX_ERR (5%)
#                                      canary error rate > stable error rate + MAX_DELTA (2 pts)
#                                      canary p95 latency > MAX_P95_MS
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:?version}"; FAULT="${2:-0}"
NS=lab4-canary; TOTAL=10; STEPS=(1 3 5 10); STEP_SECONDS="${STEP_SECONDS:-20}"
MAX_ERR=0.05; MAX_DELTA=0.02; MAX_P95_MS=500
EVID=docs/evidence/07-canary; mkdir -p "$EVID"
LOG="$EVID/canary-${VERSION}-fault${FAULT}.log"
PY="$(command -v python3 || command -v python)"

{
echo "=== Canary rollout of $VERSION (injected error rate=$FAULT) started $(date '+%F %T') ==="
kubectl apply -f k8s/base/tools.yaml >/dev/null
# Apply the baseline only once - afterwards the live stable track is whatever was last promoted.
kubectl get ns $NS >/dev/null 2>&1 || kubectl apply -f k8s/canary/canary.yaml >/dev/null
echo "Current stable: $(kubectl -n $NS get deploy app-stable -o jsonpath='{.spec.template.spec.containers[0].image}')"
kubectl -n lab4-tools wait pod/loadgen --for=condition=Ready --timeout=120s >/dev/null
kubectl -n $NS scale deploy/app-stable --replicas=$TOTAL >/dev/null
kubectl -n $NS rollout status deploy/app-stable --timeout=180s >/dev/null
kubectl -n $NS set image deploy/app-canary app="lab4-app:$VERSION" >/dev/null
kubectl -n $NS set env deploy/app-canary APP_VERSION="$VERSION" ERROR_RATE="$FAULT" >/dev/null
printf "%-6s %-8s %-10s %-10s %-10s %-10s %-10s %-8s %s\n" STEP WEIGHT "PODS(c/s)" "REQ(c)" "ERR(c)" "ERR(s)" P95ms DECISION NOTE

for canary in "${STEPS[@]}"; do
  stable=$((TOTAL - canary))
  kubectl -n $NS scale deploy/app-canary --replicas=$canary >/dev/null
  kubectl -n $NS rollout status deploy/app-canary --timeout=180s >/dev/null
  # The old version shrinks as the new one grows, keeping total capacity constant.
  kubectl -n $NS scale deploy/app-stable --replicas=$stable >/dev/null
  sleep 3
  raw="$(kubectl -n lab4-tools exec -i loadgen -- python - "http://app.$NS.svc.cluster.local/" "$STEP_SECONDS" 0.02 < scripts/loadgen.py | grep '^SUMMARY ' | cut -d' ' -f2-)"
  echo "$raw" > "$EVID/step-${VERSION}-${canary}0pct.json"
  read -r creq cerr serr p95 decision note < <("$PY" - "$raw" "$VERSION" "$MAX_ERR" "$MAX_DELTA" "$MAX_P95_MS" <<'EOF'
import json, sys
s = json.loads(sys.argv[1]); ver = sys.argv[2]
max_err, max_delta, max_p95 = float(sys.argv[3]), float(sys.argv[4]), float(sys.argv[5])
c = s["by_version"].get(ver, {"requests": 0, "error_rate": 0})
st = {k: v for k, v in s["by_version"].items() if k != ver}
sreq = sum(v["requests"] for v in st.values()); serr_n = sum(v["errors"] for v in st.values())
serr = serr_n / sreq if sreq else 0.0
reasons = []
if c["error_rate"] > max_err: reasons.append(f"canary_err>{max_err:.0%}")
if c["error_rate"] > serr + max_delta: reasons.append("err_delta_vs_stable")
if (s["p95_ms"] or 0) > max_p95: reasons.append("p95_latency")
if c["requests"] == 0: reasons.append("no_canary_traffic")
print(c["requests"], f'{c["error_rate"]:.2%}', f"{serr:.2%}", s["p95_ms"],
      "ROLLBACK" if reasons else "PROMOTE", ",".join(reasons) or "healthy")
EOF
)
  printf "%-6s %-8s %-10s %-10s %-10s %-10s %-10s %-8s %s\n" "$canary/$TOTAL" "$((canary * 10))%" "$canary/$stable" "$creq" "$cerr" "$serr" "$p95" "$decision" "$note"
  if [[ "$decision" == ROLLBACK ]]; then
    t0=$(date +%s%N)
    kubectl -n $NS scale deploy/app-stable --replicas=$TOTAL >/dev/null
    kubectl -n $NS rollout status deploy/app-stable --timeout=180s >/dev/null
    kubectl -n $NS scale deploy/app-canary --replicas=0 >/dev/null
    kubectl -n $NS wait pod -l track=canary --for=delete --timeout=60s >/dev/null 2>&1 || true
    echo "!!! ROLLBACK at $((canary * 10))% weight: $note. Stable restored to $TOTAL pods, canary scaled to 0 in $(( ($(date +%s%N) - t0) / 1000000 )) ms."
    echo "Blast radius: only ~$((canary * 10))% of traffic for ${STEP_SECONDS}s saw $VERSION."
    kubectl -n $NS get deploy -o wide
    echo "RESULT: ROLLED_BACK"
    exit 0
  fi
done

# Promotion: canary becomes the new stable.
kubectl -n $NS set image deploy/app-stable app="lab4-app:$VERSION" >/dev/null
kubectl -n $NS set env deploy/app-stable APP_VERSION="$VERSION" >/dev/null
kubectl -n $NS scale deploy/app-stable --replicas=$TOTAL >/dev/null
kubectl -n $NS rollout status deploy/app-stable --timeout=180s >/dev/null
kubectl -n $NS scale deploy/app-canary --replicas=0 >/dev/null
kubectl -n $NS wait pod -l track=canary --for=delete --timeout=60s >/dev/null 2>&1 || true
echo "=== $VERSION PROMOTED to 100% and is now the stable track ==="
kubectl -n $NS get deploy -o wide
echo "RESULT: PROMOTED"
} 2>&1 | tee "$LOG"
