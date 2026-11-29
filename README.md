# Lab 4 – Advanced Deployment Strategies & Enterprise DevOps

Resilient, secure DevOps deployment toolkit on Kubernetes: CI test gates, blue-green, canary, GitOps (Argo CD), secret management (HashiCorp Vault), and disaster recovery. Every experiment was run on a local minikube cluster, and its logs are in `docs/evidence/`.

| # | Experiment | Report | Run it |
|---|---|---|---|
| 1 | Disaster recovery (backup, restore, failover, RTO/RPO) | [docs/01-disaster-recovery.md](docs/01-disaster-recovery.md) | `bash scripts/dr.sh demo` |
| 2 | Automated testing as CI/CD gates | [docs/02-ci-automated-testing.md](docs/02-ci-automated-testing.md) | `bash scripts/ci-local.sh v1` (`BREAK_TEST=1` for a failing run) |
| 3 | Blue-green, zero-downtime switching | [docs/03-blue-green.md](docs/03-blue-green.md) | `bash scripts/blue-green.sh demo` |
| 4 | GitOps delivery with Argo CD | [docs/04-gitops.md](docs/04-gitops.md) | `bash scripts/gitops-demo.sh` |
| 5 | Advanced deployment strategies report | [docs/05-advanced-deployment-strategies-report.md](docs/05-advanced-deployment-strategies-report.md) | – |
| 6 | Secret management with Vault | [docs/06-secret-management.md](docs/06-secret-management.md) | `bash scripts/secrets-demo.sh` |
| 7 | Canary rollout with metric-based rollback | [docs/07-canary.md](docs/07-canary.md) | `bash scripts/canary.sh v2 0` / `bash scripts/canary.sh v3 0.3` |

## Repository layout
```
app/                 demo service (Python stdlib): version, /health, /metrics, /notes, /secret-check
tests/unit|integration   unittest suites used as pipeline gates
Dockerfile           multi-stage; the test stage blocks the image if tests fail
ci/Jenkinsfile       Jenkins pipeline: gitleaks → unit → integration → build → Trivy → staging → approval → rollout
.github/workflows/   GitHub Actions equivalent
k8s/blue-green/      blue + green Deployments, production and preview Services
k8s/canary/          stable + canary Deployments (replica-weighted), Argo Rollouts variant
gitops/              Argo CD Applications, desired-state manifests, in-cluster git server
secrets/             Vault deployment, least-privilege policy, app with Vault init container
dr/                  primary / standby / entry-point manifests, backups/
scripts/             demo + automation scripts, in-cluster load generator
docs/                reports and evidence logs
```

## Prerequisites
Docker Desktop, minikube, kubectl, bash (Git Bash on Windows), Python 3.

```bash
minikube start
for v in v1 v2 v3; do docker build --build-arg APP_VERSION=$v -t lab4-app:$v . && minikube image load lab4-app:$v; done
kubectl create namespace argocd
kubectl apply -n argocd --server-side -f https://raw.githubusercontent.com/argoproj/argo-cd/v2.13.2/manifests/install.yaml
```
