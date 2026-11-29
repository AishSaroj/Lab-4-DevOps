#!/usr/bin/env bash
# GitOps demo with Argo CD: Git commit -> automatic sync; manual drift -> automatic self-heal;
# git revert -> automatic rollback. Measures reconciliation time for each.
set -euo pipefail
export MSYS_NO_PATHCONV=1
cd "$(dirname "$0")/.."
ROOT="$PWD"
EVID=docs/evidence/04-gitops; mkdir -p "$EVID"
WORK=".gitops-work"                 # local clone a developer would work in (git-ignored)
NS=lab4-gitops
now_ms() { date +%s%3N; }

wait_for() {  # wait_for DESCRIPTION COMMAND EXPECTED  -> prints elapsed seconds
  local desc="$1" cmd="$2" want="$3" t0; t0=$(now_ms)
  for _ in $(seq 1 180); do
    got="$(eval "$cmd" 2>/dev/null || true)"
    if [[ "$got" == "$want" ]]; then
      echo "    reconciled: $desc -> '$got' after $(( ($(now_ms) - t0) ))ms"; return 0
    fi
    sleep 1
  done
  echo "    TIMEOUT waiting for $desc (last='$got')"; return 1
}
app_state() { kubectl -n argocd get application lab4-demo -o jsonpath='{.status.sync.status}/{.status.health.status} rev={.status.sync.revision}' | cut -c1-40; }
# "git push": ship commits as a bundle over kubectl exec (git:// through kubectl port-forward
# is unreliable on Windows). Result is identical - the new commit lands in the server repo.
push() {
  git -C "$WORK" bundle create -q ../.gitops-push.bundle main
  kubectl -n lab4-git exec -i deploy/git-server -- sh -c 'cat > /tmp/push.bundle && git -C /srv/git/lab4-gitops.git fetch -q -f /tmp/push.bundle main:main' < .gitops-push.bundle
  rm -f .gitops-push.bundle
  echo "    pushed $(git -C "$WORK" rev-parse --short HEAD) to git://git-server.lab4-git/lab4-gitops.git"
}

{
echo "### 1. Bootstrap: Git server + Argo CD reconciliation interval 15s (default 180s)"
kubectl apply -f gitops/git-server.yaml | grep -v unchanged || true
kubectl -n lab4-git rollout status deploy/git-server --timeout=180s
kubectl -n argocd patch configmap argocd-cm --type merge -p '{"data":{"timeout.reconciliation":"15s"}}'
kubectl -n argocd rollout restart deploy/argocd-repo-server statefulset/argocd-application-controller >/dev/null
kubectl -n argocd rollout status deploy/argocd-repo-server --timeout=180s >/dev/null
kubectl -n argocd rollout status statefulset/argocd-application-controller --timeout=180s >/dev/null


rm -rf "$WORK"; mkdir -p "$WORK"
cp -r gitops/apps "$WORK/"
git -C "$WORK" init -q -b main
git -C "$WORK" config user.name "lab4-dev"; git -C "$WORK" config user.email "lab4-dev@example.invalid"
git -C "$WORK" add . && git -C "$WORK" commit -qm "Initial desired state: lab4-app v1, 2 replicas"
push
git -C "$WORK" log --oneline

echo; echo "### 2. Register the Application (declarative) - Argo CD performs the first sync"
kubectl apply -f gitops/argocd/application.yaml
wait_for "initial sync" "kubectl -n argocd get application lab4-demo -o jsonpath='{.status.sync.status}/{.status.health.status}'" "Synced/Healthy"
kubectl -n $NS get deploy,svc,pods -o wide

echo; echo "### 3. Change desired state IN GIT: v1 -> v2, replicas 2 -> 3 (no kubectl apply by the developer)"
sed -i 's/image: lab4-app:v1/image: lab4-app:v2/; s/value: v1 }/value: v2 }/; s/replicas: 2/replicas: 3/' "$WORK/apps/demo/deployment.yaml"
git -C "$WORK" commit -qam "Release v2 and scale to 3 replicas" && git -C "$WORK" log --oneline -1
push
wait_for "deployment image from Git" "kubectl -n $NS get deploy lab4-app -o jsonpath='{.spec.template.spec.containers[0].image}/{.spec.replicas}'" "lab4-app:v2/3"
kubectl -n $NS rollout status deploy/lab4-app --timeout=120s
echo "    Argo CD: $(app_state)"

echo; echo "### 4. Drift: someone runs 'kubectl scale --replicas=6' by hand -> selfHeal reverts to Git (3)"
kubectl -n $NS scale deploy lab4-app --replicas=6
wait_for "replicas back to Git value" "kubectl -n $NS get deploy lab4-app -o jsonpath='{.spec.replicas}'" "3"

echo; echo "### 5. Drift: someone edits the live image to an unapproved tag -> reverted"
kubectl -n $NS set image deploy/lab4-app app=lab4-app:v3
wait_for "image back to Git value" "kubectl -n $NS get deploy lab4-app -o jsonpath='{.spec.template.spec.containers[0].image}'" "lab4-app:v2"

echo; echo "### 6. Disaster: someone deletes the Service -> recreated from Git"
kubectl -n $NS delete svc lab4-app
wait_for "service recreated" "kubectl -n $NS get svc lab4-app -o jsonpath='{.metadata.name}'" "lab4-app"

echo; echo "### 7. Rollback = git revert (auditable), Argo CD converges back to v1/2 replicas"
git -C "$WORK" revert --no-edit HEAD >/dev/null && git -C "$WORK" log --oneline -1
push
wait_for "rollback to v1" "kubectl -n $NS get deploy lab4-app -o jsonpath='{.spec.template.spec.containers[0].image}/{.spec.replicas}'" "lab4-app:v1/2"

echo; echo "### 8. Audit trail"
echo "Git history (source of truth):"; git -C "$WORK" log --oneline
echo "Argo CD sync history (revision -> deployedAt):"
kubectl -n argocd get application lab4-demo -o jsonpath='{range .status.history[*]}{.revision}{"  "}{.deployedAt}{"\n"}{end}'
echo "Final: $(app_state)"
kubectl -n argocd get application lab4-demo
} 2>&1 | tee "$EVID/gitops-demo.log"
