# Experiment 5 – Advanced Deployment Strategies Report

**Lab 4: Advanced Deployment Strategies & Enterprise DevOps**
Repository: https://github.com/diksha12345612/lab4

## 1. Executive summary
An enterprise-style DevOps toolkit was built and **executed on a real Kubernetes cluster** (minikube v1.37, containerd). The toolkit combines CI test gates, blue-green and canary deployments, GitOps delivery with Argo CD, secret management with HashiCorp Vault, and a disaster-recovery mechanism. Every strategy was measured under live traffic generated inside the cluster:

| Practice | Key measured result |
|---|---|
| CI test gates | Regression blocked at gate 2 in ~3 s. A clean build passed 6 gates (secret scan, 9 unit + 7 integration tests, build, CVE scan) |
| Blue-green | **0 failed requests out of 1,470** across switch and rollback. Switch ≈ 1 s |
| Canary | Healthy v2 promoted 10→30→50→100 % with 0 % errors. Faulty v3 **auto-rolled back at 10 %** (33 % errors), blast radius ≈ 10 % of traffic for 20 s |
| GitOps (Argo CD) | Git commit → cluster in 18.6 s. Manual drift reverted in **1.7–6.4 s**. Rollback by `git revert` in 15.3 s |
| Secret management (Vault) | Secret never present in Git/env/manifests/logs. Unauthorised identities denied (403). Rotation without code change. Leaked key blocked by CI |
| Disaster recovery | Whole primary site destroyed → **RTO 14.0 s** (target 300 s), RPO within the 15-min backup window, 100 % of backed-up records restored with checksum verification |

## 2. Environment and toolchain

| Layer | Tool |
|---|---|
| Orchestration | Kubernetes (minikube, docker driver) |
| CI | Jenkins declarative pipeline (`ci/Jenkinsfile`), GitHub Actions (`.github/workflows/ci.yml`), local runner `scripts/ci-local.sh` |
| Testing | Python `unittest` (unit + integration), Docker multi-stage test stage |
| Security scanning | gitleaks 8.21 (secrets), Trivy 0.58 (image CVEs) |
| GitOps | Argo CD v2.13.2 |
| Secrets | HashiCorp Vault 1.18 (Kubernetes auth, KV v2) |
| DR | Off-cluster backup/restore scripts, pilot-light standby, ExternalName failover |
| Traffic and metrics | `scripts/loadgen.py` (in-cluster, per-version status, error rate, p50/p95) |

## 3. Integrated enterprise workflow

```
 Developer ─► git push ─► CI: G1 gitleaks ─► G2 unit ─► G3 integration ─► build (tests again) ─► G4 Trivy
                                                                                   │
                         Vault ◄── short-lived creds (AppRole / K8s auth) ─────────┤
                                                                                   ▼
                 Git (gitops/apps/…)  ◄── CI commits new image tag (no cluster creds in CI)
                         │
                         ▼ pull + reconcile + self-heal
                      Argo CD ─► staging ─► smoke tests ─► approval ─► production rollout:
                                                             ├─ Canary (default): 10→30→50→100 %, auto-rollback on metrics
                                                             └─ Blue-Green: preview test, atomic switch, instant rollback
                         │
   DR layer (always on): scheduled off-cluster backups ─► checksum-verified restore ─► automated failover
```

## 4. Comparison of approaches

### 4.1 Deployment strategies

| Criterion | Rolling update (baseline) | **Blue-Green** | **Canary** |
|---|---|---|---|
| Downtime | none if probes are correct | **none (measured 0/1,470 failures)** | none |
| Users exposed to a bad release | grows to 100 % during rollout | **100 % at switch** | **only the canary share (10 % measured)** |
| Rollback speed | minutes (roll back pod by pod) | **~1 s (selector flip)** | seconds (scale canary to 0; ~7–57 s here incl. waiting for stable pods) |
| Extra infrastructure | ~0 (surge pods) | **2× during release** | ~0 (constant total) |
| Validation with real traffic | no | no (only preview / synthetic) | **yes – metrics drive promotion** |
| Release duration | fast | fast | slow (steps × observation window) |
| Complexity | low | medium | high (needs metrics, analysis, ideally a mesh) |
| DB / schema compatibility needed | yes | yes | yes (two versions live together) |
| Best for | routine low-risk changes | big-bang releases that need instant revert | frequent releases to large user bases |

### 4.2 Delivery, security and resilience practices

| Criterion | **GitOps** | **Secret management** | **Disaster recovery** |
|---|---|---|---|
| Problem solved | configuration drift, manual changes, no audit trail | credential leakage, over-privileged access, stale secrets | loss of a site, cluster or data |
| Mechanism here | Argo CD auto-sync + selfHeal + prune | Vault, K8s auth, least-privilege policy, tmpfs delivery, gitleaks | off-cluster backup + checksums, pilot-light standby, health-check failover |
| Measured effect | drift reverted in 1.7–6.4 s; every change is a commit | 0 exposures in env/spec/logs/repo; 3/3 unauthorised attempts denied | RTO 14 s, RPO ≤ backup interval, 5/5 records restored |
| Main cost | discipline: *every* change (even hotfixes) via Git | operating Vault (HA, unseal, audit) | storage, standby resources, regular drills |
| Complements | blue-green/canary manifests live in Git | GitOps can't hold plaintext secrets, so Vault/ESO fill the gap | GitOps re-creates *config* quickly; DR restores *data* |

## 5. Risk analysis

Likelihood/Impact: L = low, M = medium, H = high.

| # | Risk | Strategy affected | L | I | Mitigation implemented / recommended | Evidence |
|---|---|---|---|---|---|---|
| R1 | Regression reaches production | all | M | H | CI gates with unit + integration tests, test stage in Dockerfile, staging smoke test | Exp 2: broken build blocked |
| R2 | Bad release affects all users | blue-green | M | H | Preview-service testing; instant rollback; prefer canary for risky changes | Exp 3: rollback in ~1 s, 0 errors |
| R3 | Canary misses a regression (low sample) | canary | M | M | Minimum request count trigger, longer windows at low weight, multiple metrics (errors, latency) | Exp 7: 18–57 canary requests at 10 % |
| R4 | False rollback from noise | canary | M | L | Error *delta vs stable* not only absolute; repeated samples (Argo Rollouts `count`/`failureLimit`) | `argo-rollout.yaml` |
| R5 | Doubled cost / capacity exhaustion | blue-green | M | M | Scale idle colour down after bake time; quotas | 6 vs 3 pods |
| R6 | Schema incompatibility between versions | blue-green, canary | M | H | Expand/contract migrations; backward-compatible APIs | design guideline |
| R7 | Manual hotfix silently overwritten | GitOps | M | M | Hotfixes via Git PR; selfHeal makes drift visible and short-lived | Exp 4: drift reverted |
| R8 | Git / Argo CD outage blocks deploys | GitOps | L | M | Running workloads are unaffected; HA Argo CD; mirrored repo | – |
| R9 | Credential committed to Git | secrets | M | H | gitleaks gate fails the build; pre-commit hooks; rotate if leaked | Exp 6: exit code 1 |
| R10 | Over-privileged workload reads other secrets | secrets | L | H | Per-app Vault role + read-only policy; token TTL 5 min, revoked after use | Exp 6: 403 ×3 |
| R11 | Vault unavailable at pod start | secrets | L | H | HA Vault (Raft), init-container retries, cached secret via Agent | – |
| R12 | Data loss on site failure | DR | L | H | Off-site backups, checksums; RPO = backup frequency → snapshots/replication for lower RPO | Exp 1: 2 records lost = predicted |
| R13 | Failover never tested / fails when needed | DR | M | H | Automated, repeatable drills incl. failback | Exp 1: drill + failback executed |
| R14 | False failover (split brain) | DR | L | H | Consecutive-failure threshold; single writer (RWO + Recreate); fence the primary before failback | 3-probe rule |

## 6. Evidence index

| Experiment | Report | Logs / artefacts |
|---|---|---|
| 1 Disaster recovery | `docs/01-disaster-recovery.md` | `docs/evidence/01-dr/`, `dr/backups/` |
| 2 CI automated testing | `docs/02-ci-automated-testing.md` | `docs/evidence/02-ci/` |
| 3 Blue-green | `docs/03-blue-green.md` | `docs/evidence/03-blue-green/` |
| 4 GitOps | `docs/04-gitops.md` | `docs/evidence/04-gitops/` |
| 6 Secret management | `docs/06-secret-management.md` | `docs/evidence/06-secrets/` |
| 7 Canary | `docs/07-canary.md` | `docs/evidence/07-canary/` |

Key excerpts:

**Blue-green cut-over summary**
```
SUMMARY {"total": 979, "ok": 979, "http_errors": 0, "conn_errors": 0,
         "by_version": {"v1": {"requests": 390}, "v2": {"requests": 589}}, "p95_ms": 14.2, "availability": 1.0}
```
**Canary faulty release**
```
1/10   10%   1/9   18   33.33%   0.00%   119.9   ROLLBACK canary_err>5%,err_delta_vs_stable
```
**GitOps drift**
```
kubectl scale --replicas=6   -> reconciled: replicas back to Git value -> '3' after 1651ms
kubectl set image ... :v3    -> reconciled: image back to Git value -> 'lab4-app:v2' after 6408ms
```
**Vault least privilege**
```
intruder SA login     -> Code: 403  * service account name not authorized
app token, other path -> Code: 403  * permission denied
```
**DR objectives**
```
RTO achieved : 14.0 s (objective <= 300 s) MET
RPO achieved : 10.0 s (objective <= 900 s) MET
```

## 7. Effectiveness and trade-offs
1. **Blue-green vs canary is a trade between exposure and speed/cost.** Blue-green gave the fastest, cleanest rollback (1 s, zero errors) but exposes everyone at once and doubles capacity. Canary caught a real fault while exposing only 10 % of traffic, but is slower and only as good as its metrics and sample size.
2. **GitOps turns deployments into data.** Both strategies become simple Git changes (image tag, replica counts, Rollout steps). Argo CD enforces them and reverts drift, which made the cluster provably match the repository.
3. **GitOps and secret management are interdependent.** Git must never contain secrets, so Vault (or Sealed Secrets / External Secrets) is required to make GitOps complete. The CI gitleaks gate enforces the boundary.
4. **DR covers what deployment strategies can't.** Blue-green and canary protect against *bad releases*. DR protects against *losing the platform or data*. GitOps rebuilds configuration quickly, but only backups restore data, and RPO is set by backup frequency.
5. **Automation is what made each practice effective.** Every rollback, failover and reconciliation in this lab happened without human intervention, within seconds, with measurable thresholds.

## 8. Recommendations
* **Default release path:** CI gates → GitOps → **canary** with Argo Rollouts + Prometheus analysis. Keep **blue-green** for releases needing atomic cut-over (major/infrastructure changes) or where traffic is too low for canary statistics.
* Add a **service mesh or ingress-based weighting** for precise canary percentages and header-based targeting.
* Run Vault in HA with auto-unseal, adopt **External Secrets Operator** for GitOps-native secret sync, and use dynamic DB credentials.
* Move DR to **Velero + CSI snapshots** in another region, schedule backups as a CronJob, run **quarterly DR drills**, and track RTO/RPO as SLOs.
* Use Git webhooks to cut GitOps sync latency from minutes to seconds.

## 9. Conclusion
All six practices were implemented, integrated into one workflow, and validated with measurements under live traffic. Blue-green achieved zero-downtime switching, canary contained a faulty release to 10 % of traffic with automatic rollback, GitOps kept the cluster continuously consistent with Git, Vault delivered credentials without exposure and enforced least privilege, CI gates blocked both a code regression and a leaked credential, and the DR mechanism recovered a destroyed site in 14 seconds. Together they cover the main release risks (bad code, bad configuration, leaked secrets, platform loss) for an enterprise DevOps pipeline.
