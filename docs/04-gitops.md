# Experiment 4 – GitOps Delivery with Argo CD

## 1. Objective
Make a Git repository the **single source of truth** for declarative deployments, and demonstrate that Argo CD automatically reconciles the cluster with Git: deploying new commits, reverting manual drift, and rolling back via `git revert`.

## 2. Implementation

| File | Purpose |
|---|---|
| `gitops/apps/demo/` | Desired state (Kustomize): Deployment + Service for namespace `lab4-gitops` |
| `gitops/argocd/application.yaml` | Argo CD `Application` with `automated: {prune: true, selfHeal: true}`, `CreateNamespace`, retry/backoff |
| `gitops/argocd/application-github.yaml` | Same Application sourced from this GitHub repository (`gitops/apps/demo`) |
| `gitops/git-server.yaml` | In-cluster git-daemon so the demo is self-contained |
| `scripts/gitops-demo.sh` | Automated demo that measures reconciliation time for each scenario |
| `.github/workflows/ci.yml` (job `deploy-staging`) | CI only **commits an image-tag bump** to Git. It never runs `kubectl` against the cluster |

**Pull-based model:** CI has no cluster credentials. Argo CD (inside the cluster) pulls from Git and applies the changes. Argo CD v2.13.2 was installed from the official manifests, and its reconciliation interval was set to 15 s (default 180 s) to speed up the demo.

```
 developer ──git commit/push──► Git repo (desired state) ◄──poll / webhook── Argo CD ──apply/heal──► cluster
                                    ▲                                          │
                                    └────────── audit trail (git log) ─────────┘   compares live vs desired continuously
```

## 3. Procedure
```bash
kubectl apply -n argocd --server-side -f https://raw.githubusercontent.com/argoproj/argo-cd/v2.13.2/manifests/install.yaml
bash scripts/gitops-demo.sh          # log -> docs/evidence/04-gitops/gitops-demo.log
```

## 4. Results

| # | Scenario | Trigger | Reconciled to | Time |
|---|---|---|---|---|
| 1 | Initial sync | `kubectl apply application.yaml` | v1, 2 replicas – Synced/Healthy | 11.8 s |
| 2 | Release via Git | commit "Release v2 and scale to 3 replicas" | `lab4-app:v2`, 3 replicas | 18.6 s |
| 3 | Drift: manual scale to 6 | `kubectl scale --replicas=6` | back to **3** (Git value) | **1.7 s** |
| 4 | Drift: unapproved image | `kubectl set image … :v3` | back to **v2** | 6.4 s |
| 5 | Resource deleted | `kubectl delete svc lab4-app` | Service recreated | 5.9 s |
| 6 | Rollback | `git revert HEAD` | v1, 2 replicas | 15.3 s |

Git history after the demo (this *is* the deployment audit log):
```
9cfb3e6 Revert "Release v2 and scale to 3 replicas"
c868aa5 Release v2 and scale to 3 replicas
f1e2ed9 Initial desired state: lab4-app v1, 2 replicas
```

### Evidence – demo log
<!-- include: docs/evidence/04-gitops/gitops-demo.log -->

## 5. Observations
* **Drift is reverted within seconds** because Argo CD watches live resources: selfHeal undid manual `kubectl` edits in 1.7–6.4 s. Nobody can permanently change production outside Git.
* **Git-driven changes** take one polling interval (15 s here, 3 min by default). A Git webhook makes this near-instant.
* **Rollback = `git revert`:** reviewed, auditable, and identical to any other change. No special tooling.
* `prune: true` means deleting a file from Git removes the resource from the cluster, so Git is the complete truth.
* **Security benefit:** CI never holds cluster-admin credentials (pull vs push).
* **Caveats:** secrets can't be stored in Git in plain text (Experiment 6: Vault / Sealed Secrets / External Secrets); emergency hotfixes must also go through Git, or selfHeal will undo them; and the Git server becomes critical infrastructure.

## 6. Conclusion
With Argo CD the cluster continuously converged to the state declared in Git: new commits were deployed automatically, every form of manual drift was reverted within seconds, and rollback was a normal `git revert`, giving a fully auditable, declarative delivery process.
