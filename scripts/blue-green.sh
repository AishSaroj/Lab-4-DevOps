#!/usr/bin/env bash
# Blue-Green switch with live traffic to prove zero downtime.
#   blue-green.sh demo        full demo: deploy both, test green via preview, switch under load, roll back under load
#   blue-green.sh switch COLOR   point production Service at COLOR (blue|green)
set -euo pipefail
cd "$(dirname "$0")/.."
NS=lab4-bg
EVID=docs/evidence/03-blue-green
mkdir -p "$EVID"

live() { kubectl -n $NS get svc app -o jsonpath='{.spec.selector.track}'; }

switch() {
  local color="$1" other
  [[ "$color" == blue ]] && other=green || other=blue
  kubectl -n $NS rollout status deploy/app-"$color" --timeout=120s
  ready="$(kubectl -n $NS get deploy app-"$color" -o jsonpath='{.status.readyReplicas}')"
  [[ "${ready:-0}" -ge 1 ]] || { echo "ABORT: $color has no ready pods"; exit 1; }
  echo "[$(date +%T.%3N)] switching production: $(live) -> $color"
  kubectl -n $NS patch svc app -p "{\"spec\":{\"selector\":{\"app\":\"lab4\",\"track\":\"$color\"}}}"
  kubectl -n $NS patch svc app-preview -p "{\"spec\":{\"selector\":{\"app\":\"lab4\",\"track\":\"$other\"}}}"
  echo "[$(date +%T.%3N)] production now -> $(live)"
}

loadgen() {  # loadgen SECONDS LOGFILE  (runs in background)
  kubectl -n lab4-tools exec -i loadgen -- python - "http://app.$NS.svc.cluster.local/" "$1" 0.02 \
    < scripts/loadgen.py > "$2" 2>&1 &
}

case "${1:-demo}" in
  switch) switch "$2" ;;
  demo)
    {
    echo "### Applying blue (v1) + green (v2) environments"
    kubectl apply -f k8s/base/tools.yaml -f k8s/blue-green/blue-green.yaml
    kubectl -n lab4-tools wait pod/loadgen --for=condition=Ready --timeout=120s
    kubectl -n $NS rollout status deploy/app-blue --timeout=120s
    kubectl -n $NS rollout status deploy/app-green --timeout=120s
    kubectl -n $NS get deploy,svc,endpoints -o wide

    echo; echo "### Pre-release verification of GREEN through the preview service (no user impact)"
    bash scripts/smoke-test.sh $NS app-preview v2

    echo; echo "### Cut-over BLUE -> GREEN under continuous load (50 req/s for 30s)"
    loadgen 30 "$EVID/loadgen-switch-to-green.log"
    sleep 10; switch green; wait
    cat "$EVID/loadgen-switch-to-green.log"

    echo; echo "### Instant rollback GREEN -> BLUE under load"
    loadgen 20 "$EVID/loadgen-rollback-to-blue.log"
    sleep 8; switch blue; wait
    cat "$EVID/loadgen-rollback-to-blue.log"

    echo; echo "### Final state"
    kubectl -n $NS get svc app app-preview -o custom-columns=SERVICE:.metadata.name,SELECTOR:.spec.selector.track
    kubectl -n $NS get endpoints app -o wide
    } 2>&1 | tee "$EVID/blue-green-demo.log"
    ;;
  *) echo "usage: $0 demo | switch blue|green"; exit 2 ;;
esac
