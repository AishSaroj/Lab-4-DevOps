#!/usr/bin/env bash
# Secret management demo with HashiCorp Vault + Kubernetes auth.
# Proves: (1) secret delivered to pods from Vault, (2) not in Git / manifests / env / logs,
# (3) least-privilege policy denies other identities, (4) rotation without touching Git,
# (5) CI secret scanning blocks a committed credential.
set -euo pipefail
export MSYS_NO_PATHCONV=1
cd "$(dirname "$0")/.."
EVID=docs/evidence/06-secrets; mkdir -p "$EVID"
PY="$(command -v python3 || command -v python)"
rand() { "$PY" -c "import secrets;print(secrets.token_urlsafe(24))"; }
vault() { kubectl -n lab4-vault exec -i deploy/vault -- env VAULT_TOKEN="$ROOT" VAULT_ADDR=http://127.0.0.1:8200 vault "$@"; }

{
echo "### 1. Deploy Vault (bootstrap token generated at runtime, stored only as a K8s Secret)"
kubectl apply -f secrets/vault.yaml | grep -v unchanged || true
if ! kubectl -n lab4-vault get secret vault-bootstrap >/dev/null 2>&1; then
  kubectl -n lab4-vault create secret generic vault-bootstrap --from-literal=root-token="$(rand)"
fi
ROOT="$(kubectl -n lab4-vault get secret vault-bootstrap -o jsonpath='{.data.root-token}' | base64 -d)"
kubectl -n lab4-vault rollout status deploy/vault --timeout=180s

echo; echo "### 2. Configure Vault: KV secret, least-privilege policy, Kubernetes auth role"
DB_PASS="$(rand)"
vault kv put secret/lab4/db username=lab4 password="$DB_PASS" >/dev/null && echo "secret/lab4/db written (value not printed)"
vault policy write lab4-app-read - < secrets/lab4-app-policy.hcl
vault auth enable kubernetes 2>/dev/null || echo "kubernetes auth already enabled"
vault write auth/kubernetes/config kubernetes_host=https://kubernetes.default.svc:443
vault write auth/kubernetes/role/lab4-app bound_service_account_names=lab4-app \
  bound_service_account_namespaces=lab4-secure policies=lab4-app-read ttl=5m
echo "Expected fingerprint of current secret: sha256:$(printf %s "$DB_PASS" | sha256sum | cut -c1-12)"

echo; echo "### 3. Deploy app - init container logs in with its ServiceAccount JWT and fetches the secret"
kubectl apply -f k8s/base/tools.yaml -f secrets/app-with-vault.yaml | grep -v unchanged || true
kubectl -n lab4-secure rollout restart deploy/app >/dev/null
kubectl -n lab4-secure rollout status deploy/app --timeout=180s
POD="$(kubectl -n lab4-secure get pod -l app=lab4-secure -o jsonpath='{.items[0].metadata.name}')"
echo "init container log: $(kubectl -n lab4-secure logs "$POD" -c vault-fetch | tail -1)"
kubectl -n lab4-tools wait pod/loadgen --for=condition=Ready --timeout=120s >/dev/null
bash scripts/smoke-test.sh lab4-secure app >/dev/null
echo "GET /secret-check -> $(kubectl -n lab4-tools exec loadgen -- python -c "import urllib.request;print(urllib.request.urlopen('http://app.lab4-secure.svc/secret-check').read().decode())")"

set +o pipefail   # the checks below expect non-zero exits (no match / permission denied)
echo; echo "### 4. Safe-handling checks"
leak() { if grep -qF -- "$DB_PASS"; then echo "YES - LEAK"; else echo "NO"; fi; }
echo -n "Secret in container env?        "; kubectl -n lab4-secure exec "$POD" -c app -- env | leak
echo -n "Secret in pod spec?             "; kubectl -n lab4-secure get pod "$POD" -o yaml | leak
echo -n "Secret in app/init logs?        "; { kubectl -n lab4-secure logs "$POD" -c app; kubectl -n lab4-secure logs "$POD" -c vault-fetch; } | leak
echo -n "Secret in any repo file?        "; grep -rF --exclude-dir=.git -- "$DB_PASS" . | leak
echo -n "Secret file mount type:         "; kubectl -n lab4-secure exec "$POD" -c app -- sh -c "grep /vault/secrets /proc/mounts | cut -d' ' -f1-3"
echo -n "Secret file permissions:        "; kubectl -n lab4-secure exec "$POD" -c app -- ls -l /vault/secrets/db-password | cut -d' ' -f1,3

echo; echo "### 5. Least privilege - an unauthorised ServiceAccount is denied"
kubectl -n lab4-secure delete pod intruder --ignore-not-found --wait >/dev/null
kubectl -n lab4-secure run intruder --image=hashicorp/vault:1.18 --image-pull-policy=IfNotPresent \
  --overrides='{"spec":{"serviceAccountName":"intruder"}}' --restart=Never --env=VAULT_ADDR=http://vault.lab4-vault.svc:8200 \
  --command -- sh -c 'vault write auth/kubernetes/login role=lab4-app jwt="$(cat /var/run/secrets/kubernetes.io/serviceaccount/token)" 2>&1 | tail -3' >/dev/null
kubectl -n lab4-secure wait pod/intruder --for=jsonpath='{.status.phase}'=Succeeded --timeout=90s >/dev/null || true
kubectl -n lab4-secure logs intruder
echo "App token trying to read a path outside its policy:"
APP_TOKEN="$(vault write -field=token auth/kubernetes/login role=lab4-app jwt="$(kubectl -n lab4-secure create token lab4-app)")"
kubectl -n lab4-vault exec deploy/vault -- env VAULT_TOKEN="$APP_TOKEN" VAULT_ADDR=http://127.0.0.1:8200 vault kv get secret/lab4/admin 2>&1 | grep -E "permission denied|Code" | head -2
kubectl -n lab4-vault exec deploy/vault -- env VAULT_TOKEN="$APP_TOKEN" VAULT_ADDR=http://127.0.0.1:8200 vault kv put secret/lab4/db password=hacked 2>&1 | grep -E "permission denied|Code" | head -2

echo; echo "### 6. Rotation - change the secret in Vault only, restart pods, no Git change"
NEW_PASS="$(rand)"
vault kv put secret/lab4/db username=lab4 password="$NEW_PASS" >/dev/null
echo "New expected fingerprint: sha256:$(printf %s "$NEW_PASS" | sha256sum | cut -c1-12)"
kubectl -n lab4-secure rollout restart deploy/app >/dev/null
kubectl -n lab4-secure rollout status deploy/app --timeout=180s
sleep 2
echo "GET /secret-check -> $(kubectl -n lab4-tools exec loadgen -- python -c "import urllib.request;print(urllib.request.urlopen('http://app.lab4-secure.svc/secret-check').read().decode())")"
vault kv metadata get secret/lab4/db | grep -E "current_version|updated_time"

echo; echo "### 7. CI gate - gitleaks blocks a hard-coded credential"
LT="$PWD/.leak-test"; mkdir -p "$LT"   # git-ignored scratch folder (Docker Desktop cannot mount Git Bash /tmp)
printf 'aws_access_key_id = "AKIA%s"
aws_secret_access_key = "%s"
' "QYLPMN5HHHFPZAM2" "1tUm636uS1yOEcfP5pvfqJ/ml36mF7AkyHsEU0IU" > "$LT/leaked_config.py"
docker run --rm -v "$LT:/scan" ghcr.io/gitleaks/gitleaks:v8.21.2 detect --source /scan --no-git --no-banner --redact -v 2>&1 | grep -E "RuleID|File:|Secret:|leaks found" || true
rc=0; docker run --rm -v "$LT:/scan" ghcr.io/gitleaks/gitleaks:v8.21.2 detect --source /scan --no-git --no-banner >/dev/null 2>&1 || rc=$?; echo "gitleaks exit code on leaked file: $rc (non-zero = pipeline gate FAILS, build blocked)"
rm -f "$LT/leaked_config.py"
docker run --rm -v "$PWD:/repo" ghcr.io/gitleaks/gitleaks:v8.21.2 detect --source /repo --no-git --no-banner 2>&1 | tail -1 | sed 's/^/clean repo scan: /'
} 2>&1 | tee "$EVID/secrets-demo.log"
