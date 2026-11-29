# Experiment 2 – Automated Testing as CI/CD Pipeline Gates

## 1. Objective
Integrate unit and integration tests into a CI/CD pipeline as **hard gates**: no artefact is built or deployed unless every test stage passes.

## 2. Application and tests
* `app/app.py`: stdlib-only Python HTTP service (version/colour endpoint, `/health`, `/metrics`, persistent `/notes`, `/secret-check`). The same image is reused by every experiment.
* `tests/unit/test_logic.py`: **9 unit tests** covering error-rate parsing and clamping, fault injection, secret fingerprinting (no plaintext leakage), input validation and Prometheus metric rendering.
* `tests/integration/test_api.py`: **7 integration tests** that boot the real HTTP server on a random port and test it over the network: health, version, notes persisting to disk, input rejection, secret endpoint never returning plaintext, metrics, and 404 handling.

## 3. Pipeline design (`ci/Jenkinsfile`, mirrored in `.github/workflows/ci.yml`)

```
Checkout ─► G1 Secret scan ─► G2 Unit tests ─► G3 Integration tests ─► Build image
         (gitleaks)                                                 (Dockerfile "test" stage
                                                                      re-runs all tests)
   ─► G4 Image scan (Trivy, fail on CRITICAL) ─► Deploy staging ─► G5 Smoke tests on staging
   ─► Manual approval (main only) ─► Production rollout (blue-green | canary, Vault-issued creds)
```

| Gate | Tool | Fails the build when |
|---|---|---|
| G1 | gitleaks | any credential pattern is found in the repo |
| G2 | unittest | any unit test fails |
| G3 | unittest | any integration test fails |
| Build | Docker multi-stage | tests fail inside the `test` stage, so the image is never produced |
| G4 | Trivy | the image contains a fixable CRITICAL CVE |
| G5 | `scripts/smoke-test.sh` | the staging deployment doesn't answer or reports the wrong version |

Design points:
* Stages run sequentially (`needs:` in GitHub Actions), so a red gate stops everything after it.
* The **Dockerfile test stage** makes the gate impossible to bypass. Even a manual `docker build` runs the tests.
* `disableConcurrentBuilds`, a timeout, and archived test logs give an audit trail.
* Production needs a manual approval and uses short-lived credentials from Vault (see Experiment 6).

## 4. Demonstration
`scripts/ci-local.sh` executes the same gates locally against the minikube cluster. Two runs were recorded:

1. **Broken build:** `BREAK_TEST=1` injects a regression test (`assertEqual(1+1, 3)`).
2. **Clean build:** all gates pass, and the image is loaded into the cluster for deployment.

### Evidence – broken build (deployment BLOCKED at gate 2)
<!-- include: docs/evidence/02-ci/pipeline-20261129-195818-broken.log -->

### Evidence – clean build (all gates passed)
<!-- include: docs/evidence/02-ci/pipeline-20261129-195822.log -->

## 5. Results

| Run | Gate 1 | Gate 2 | Gate 3 | Build | Gate 4 | Deploy | Outcome |
|---|---|---|---|---|---|---|---|
| Broken (regression) | PASS | **FAIL** | skipped | skipped | skipped | skipped | release blocked in ~3 s |
| Clean | PASS (2 s) | PASS (1 s, 9 tests) | PASS (2 s, 7 tests) | PASS (10 s) | PASS (272 s*) | image loaded | eligible for deployment |

\* the first Trivy run downloads its vulnerability DB. Later runs take seconds.

## 6. Observations
* **Fail fast:** cheap gates (secret scan, unit tests) run first, so a regression was rejected in about 3 seconds without spending time on builds or scans.
* Integration tests caught a class of bugs unit tests can't, for example verifying the notes file is really written to disk, which the DR experiment depends on.
* Security checks (secret scan, image scan) are part of the same gate chain ("shift-left"), not a separate manual step.
* Trade-off: every gate adds pipeline time. Trivy dominated the clean run. Caching the DB, or running scans in parallel with integration tests, keeps feedback fast.

## 7. Conclusion
Tests act as enforceable quality gates: the deliberately broken change never produced an image and never reached the cluster, while the clean change flowed through all gates automatically to a deployable state.
