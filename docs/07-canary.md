# Experiment 7 – Canary Deployment with Metrics-Based Rollback

## 1. Objective
Roll out a new version gradually to a growing share of users, analyse live metrics at every step, and roll back automatically when the metrics breach defined thresholds.

## 2. Implementation

| File | Purpose |
|---|---|
| `k8s/canary/canary.yaml` | Namespace `lab4-canary`. `app-stable` (10 pods) and `app-canary` (0 pods) behind **one** Service selecting both tracks |
| `scripts/canary.sh` | Progressive rollout: 10 % → 30 % → 50 % → 100 %, analysis and automatic rollback/promotion |
| `scripts/loadgen.py` | Generates traffic (~50 req/s) and reports per-version requests, errors and p95 latency |
| `k8s/canary/argo-rollout.yaml` | Production equivalent: Argo Rollouts `setWeight` steps + Prometheus `AnalysisTemplate` |
| `app/app.py` | Exposes `app_requests_total` / `app_errors_total` per version. `ERROR_RATE` injects faults into a bad build |

**Traffic splitting:** weight ≈ canary pods / total pods (10 pods total, so 1 pod = 10 %). As the canary grows, stable shrinks, keeping capacity constant.

**Rollback triggers** (any one aborts the rollout):

| Trigger | Threshold |
|---|---|
| Canary error rate | > 5 % |
| Canary error rate vs stable | > stable + 2 percentage points |
| p95 latency | > 500 ms |
| No traffic reached the canary | 0 requests (analysis would be meaningless) |

Each step runs a 20 s observation window before deciding.

## 3. Procedure
```bash
bash scripts/canary.sh v2 0      # healthy release
bash scripts/canary.sh v3 0.3    # faulty release: 30 % of requests return HTTP 500
```

## 4. Results

### Run A – healthy release v2 → PROMOTED
| Step | Weight | Canary/stable pods | Canary requests | Canary errors | Stable errors | p95 | Decision |
|---|---|---|---|---|---|---|---|
| 1 | 10 % | 1/9 | 57 | 0.00 % | 0.00 % | 47.6 ms | promote |
| 2 | 30 % | 3/7 | 182 | 0.00 % | 0.00 % | 53.2 ms | promote |
| 3 | 50 % | 5/5 | 314 | 0.00 % | 0.00 % | 21.2 ms | promote |
| 4 | 100 % | 10/0 | 606 | 0.00 % | – | 30.4 ms | **promoted – v2 is the new stable** |

The observed share of canary traffic (57/≈600 ≈ 10 %, 182/≈600 ≈ 30 %, 314/≈600 ≈ 52 %) closely tracked the pod ratio.

### Run B – faulty release v3 (30 % injected errors) → ROLLED BACK
| Step | Weight | Canary requests | Canary errors | Stable errors | Decision |
|---|---|---|---|---|---|
| 1 | 10 % | 18 | **33.33 %** | 0.00 % | **ROLLBACK** (`canary_err>5%`, `err_delta_vs_stable`) |

* Rollback restored stable (v2) to 10 pods and scaled the canary to 0 automatically.
* **Blast radius:** only ~10 % of traffic for 20 s saw v3. The other 90 % of users were never affected, and steps 30–100 % never ran.

### Evidence – healthy rollout
<!-- include: docs/evidence/07-canary/canary-v2-fault0.log -->

### Evidence – faulty rollout and automatic rollback
<!-- include: docs/evidence/07-canary/canary-v3-fault0.3.log -->

### Evidence – raw metrics of the failing step
<!-- include: docs/evidence/07-canary/step-v3-10pct.json -->

## 5. Analysis
**Advantages**
* **Limited blast radius:** a bad release affects only the canary share, not everyone (blue-green exposes 100 % at once).
* **Decisions based on real production traffic and metrics**, not just pre-production tests.
* **Automatic, objective rollback** using pre-agreed thresholds.
* **No doubled infrastructure:** total capacity stays constant.

**Limitations and risks**
* **Slower** rollout (4 steps × observation window).
* **Statistical noise at low weights:** at 10 % the canary got 18–57 requests. With low traffic, a few errors swing the rate, causing false rollbacks or missed regressions. Use longer windows or minimum sample sizes.
* **Replica-based weighting is coarse** (10 % granularity, depends on kube-proxy balancing). A service mesh or ingress (Istio, NGINX canary annotations, Argo Rollouts) gives exact percentages, header/cookie targeting and sticky sessions.
* **Two versions run at once:** APIs, DB schemas and message formats must be backward compatible.
* Requires good **observability**. Without metrics a canary is just a slow rollout.

**When to use:** frequent releases to large user bases where real-traffic validation and a small blast radius matter more than rollout speed.

## 6. Conclusion
The healthy v2 release was promoted step by step with 0 % errors at every stage. The faulty v3 release was detected at the first 10 % step (33 % errors vs 0 % on stable) and rolled back automatically, confining the impact to about a tenth of traffic for 20 seconds.
