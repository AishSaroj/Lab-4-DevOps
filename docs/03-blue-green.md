# Experiment 3 – Blue-Green Deployment with Zero-Downtime Switching

## 1. Objective
Run two complete production environments (**blue** = current v1, **green** = new v2), verify green before go-live, switch all traffic atomically with **zero downtime**, and roll back instantly.

## 2. Implementation

| File | Purpose |
|---|---|
| `k8s/blue-green/blue-green.yaml` | Namespace `lab4-bg`, Deployments `app-blue` (v1, 3 pods) and `app-green` (v2, 3 pods) with readiness/liveness probes, Service `app` (production) and `app-preview` (idle colour) |
| `scripts/blue-green.sh` | `demo` (full experiment) and `switch <colour>` (used by the Jenkins pipeline) |
| `scripts/loadgen.py` | In-cluster client sending ~50 req/s and recording status and version per request |
| `scripts/smoke-test.sh` | Pre-switch verification through the preview Service |

**Switching mechanism:** the production Service selects `track: blue`. Going live means patching the selector to `track: green`. Kubernetes updates the endpoints in one step, and the old environment keeps running untouched as an instant rollback target.

```
            ┌──────────── Service "app" (selector track=blue → green) ◄── users
            ▼
  app-blue (v1) x3                      app-green (v2) x3
            ▲
            └──────────── Service "app-preview" (always the idle colour) ◄── testers / pipeline
```

Safety checks in `switch`: the target must have finished rolling out with at least 1 ready pod, otherwise the script aborts.

## 3. Procedure
```bash
bash scripts/blue-green.sh demo     # log -> docs/evidence/03-blue-green/
```
1. Deploy both environments; blue is live.
2. Smoke-test green through `app-preview`, with no user impact.
3. Start a 30 s load test at ~50 req/s; at t≈10 s switch blue → green.
4. Start a 20 s load test; at t≈8 s roll back green → blue.

## 4. Results

| Event | Requests | Failed | Availability | Served by | p95 latency |
|---|---|---|---|---|---|
| Cut-over blue → green | 979 | **0** | **100 %** | v1: 390 → v2: 589 | 14.2 ms |
| Rollback green → blue | 491 | **0** | **100 %** | v2: 172 → v1: 319 | 14.1 ms |
| Switch execution time | ≈ 1 s (selector patch) | | | | |

### Evidence – full demo log
<!-- include: docs/evidence/03-blue-green/blue-green-demo.log -->

### Evidence – per-second traffic during cut-over (version:status=count)
<!-- include: docs/evidence/03-blue-green/loadgen-switch-to-green.log -->

## 5. Analysis

**Advantages**
* **Zero downtime** in practice: 1,470 requests across a switch and a rollback, none failed.
* **Instant rollback:** the previous version is still running, so rollback is a single selector patch (~1 s) with no redeploy.
* **Full pre-production testing** on the real production environment (preview Service) before any user sees the release.
* **Simple mental model:** at any moment 100 % of users are on exactly one version.

**Limitations**
* **2× resources** during the release: both environments run full capacity (6 pods instead of 3).
* **Big-bang exposure:** after the switch, 100 % of users get the new version at once. A bug that only shows under real traffic hits everyone (canary addresses this).
* **Stateful components are hard.** Databases can't simply be duplicated, so schema changes must be backward compatible (expand/contract migrations) so that both colours work with the same DB.
* Long-lived connections (WebSockets, in-flight requests) on the old colour need connection draining.
* Warm-up: caches and JIT on the new colour are cold at switch time.

**When to use:** releases that need a tested, instantly reversible cut-over, such as regulated systems, major version changes or infrastructure upgrades, when the cost of a second environment is acceptable.

## 6. Conclusion
Blue-green switching via a Kubernetes Service selector delivered zero failed requests during both go-live and rollback, at the cost of temporarily doubling capacity and exposing all users at once.
