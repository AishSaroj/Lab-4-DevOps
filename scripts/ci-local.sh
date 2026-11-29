#!/usr/bin/env bash
# Runs the same gates as ci/Jenkinsfile locally and stops at the first failing gate.
# Usage: scripts/ci-local.sh [VERSION]       (set BREAK_TEST=1 to inject a failing test)
set -uo pipefail
export MSYS_NO_PATHCONV=1   # stop Git Bash on Windows rewriting container paths
cd "$(dirname "$0")/.."
VERSION="${1:-v2}"
LOG_DIR="docs/evidence/02-ci"
mkdir -p "$LOG_DIR"
STAMP="$(date +%Y%m%d-%H%M%S)"
LOG="$LOG_DIR/pipeline-${STAMP}${BREAK_TEST:+-broken}.log"

if [[ -n "${BREAK_TEST:-}" ]]; then
  cat > tests/unit/test_injected_failure.py <<'EOF'
import unittest
class InjectedRegression(unittest.TestCase):
    def test_regression(self):
        self.assertEqual(1 + 1, 3, "simulated regression introduced by a developer")
EOF
  trap 'rm -f tests/unit/test_injected_failure.py' EXIT
fi

gate() {
  local name="$1"; shift
  echo "=== [$(date +%T)] GATE: $name ===" | tee -a "$LOG"
  local t0=$SECONDS
  if "$@" >>"$LOG" 2>&1; then
    echo "    PASS ($((SECONDS - t0))s)" | tee -a "$LOG"
  else
    echo "    FAIL ($((SECONDS - t0))s) -> pipeline stopped, deployment BLOCKED" | tee -a "$LOG"
    echo "RESULT: FAILED at gate '$name'" | tee -a "$LOG"
    exit 1
  fi
}

PY="$(command -v python3 || command -v python)"
echo "Pipeline run $STAMP version=$VERSION" | tee "$LOG"
gate "1 secret scan (gitleaks)" docker run --rm -v "$PWD:/repo" ghcr.io/gitleaks/gitleaks:v8.21.2 detect --source /repo --no-git --no-banner --redact
gate "2 unit tests"            "$PY" -m unittest discover -s tests/unit -v
gate "3 integration tests"     "$PY" -m unittest discover -s tests/integration -v
gate "4 docker build (+tests in test stage)" docker build --build-arg APP_VERSION="$VERSION" -t "lab4-app:$VERSION" .
gate "5 image scan (trivy CRITICAL)" docker run --rm -v /var/run/docker.sock:/var/run/docker.sock aquasec/trivy:0.58.1 image --exit-code 1 --severity CRITICAL --ignore-unfixed "lab4-app:$VERSION"
gate "6 load image into cluster" minikube image load "lab4-app:$VERSION"
echo "RESULT: ALL GATES PASSED - lab4-app:$VERSION is eligible for deployment" | tee -a "$LOG"
