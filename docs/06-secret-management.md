# Experiment 6 – Secret Management with HashiCorp Vault

## 1. Objective
Store pipeline and application credentials in a **secure secret store** (HashiCorp Vault), deliver them to workloads without exposing them in Git, manifests, environment variables or logs, enforce least privilege, support rotation, and block committed secrets in CI.

## 2. Implementation

| File | Purpose |
|---|---|
| `secrets/vault.yaml` | Vault 1.18 in namespace `lab4-vault`. Its root token is generated randomly at runtime and stored only as a K8s Secret. RBAC `system:auth-delegator` for TokenReview |
| `secrets/lab4-app-policy.hcl` | Least-privilege policy: `read` on `secret/data/lab4/db` only |
| `secrets/app-with-vault.yaml` | App whose **init container** logs in to Vault with its ServiceAccount JWT (Kubernetes auth), reads the secret into a **tmpfs** volume (mode 0400), then **revokes its token** |
| `scripts/secrets-demo.sh` | End-to-end demo and safety checks |
| `ci/Jenkinsfile` | `withVault` (AppRole) + `withCredentials`: secrets exist only inside the step that needs them and are masked in logs |
| `.github/workflows/ci.yml` | gitleaks gate + environment-scoped secrets |

```
 Pod (SA lab4-app) ── JWT ──► Vault auth/kubernetes/login ──► TokenReview (K8s API) ✔
        │                         │ role lab4-app → policy lab4-app-read (TTL 5m)
        │◄──── short-lived token ─┘
        │── read secret/lab4/db ──► value written to tmpfs /vault/secrets/db-password (0400)
        └── token revoked; app reads the file; /secret-check exposes only a SHA-256 fingerprint
```

## 3. Results

| Check | Result |
|---|---|
| Secret delivered to pods from Vault | ✔ `secret_loaded: true`, fingerprint matched the value written to Vault |
| Secret in container env vars | **NO** |
| Secret in pod spec / manifests | **NO** |
| Secret in application or init-container logs | **NO** (init log: "value not logged") |
| Secret in any repository file | **NO** |
| Storage of secret in pod | `tmpfs` (memory only), permissions `-r--------` |
| Unauthorised ServiceAccount (`intruder`) logs in | **Denied** – `403 service account name not authorized` |
| App token reads another path | **Denied** – `403 permission denied` |
| App token tries to overwrite the secret | **Denied** – `403 permission denied` |
| Rotation (new value in Vault + rollout restart) | ✔ new fingerprint served, no Git change, KV version incremented |
| Hard-coded AWS key committed | **Blocked** – gitleaks rule `aws-access-token`, exit code 1 fails the pipeline |

### Evidence – demo log
<!-- include: docs/evidence/06-secrets/secrets-demo.log -->

## 4. Safe-handling practices demonstrated
1. **No secrets in Git.** Even the Vault bootstrap token is generated at runtime. gitleaks enforces this in CI.
2. **Identity-based access.** Pods authenticate with their Kubernetes identity, so there is no static "secret zero" to distribute.
3. **Least privilege.** One read-only path per application, and other identities are denied.
4. **Short-lived credentials.** Vault token TTL is 5 minutes and is revoked right after use.
5. **Memory-only delivery.** The secret file lives in tmpfs, never on node disk, and is not exposed as an env var (env vars leak via `/proc`, crash dumps and `kubectl describe`).
6. **Proof without disclosure.** The app exposes only a truncated SHA-256 fingerprint.
7. **Rotation without redeploying code.** Update Vault, restart pods (or use Vault Agent for live reload).
8. **Pipeline secrets.** Jenkins uses `withVault`/`withCredentials`, which scopes and masks the values. GitHub Actions uses environment-scoped secrets.

## 5. Comparison of secret-management options

| Option | Encryption at rest | Rotation | Audit | GitOps-friendly | Notes |
|---|---|---|---|---|---|
| Plain K8s Secret | base64 only (etcd encryption optional) | manual | limited | ✘ (can't commit) | baseline |
| Sealed Secrets | ✔ (asymmetric) | manual re-seal | Git history | ✔ | simple, cluster-bound key |
| External Secrets Operator + Vault/cloud KMS | ✔ | automatic sync | ✔ | ✔ | good GitOps fit |
| **Vault (used here)** | ✔ | ✔ + dynamic secrets | ✔ full audit log | ✔ via ESO / agent | most capable, most operational effort |

## 6. Limitations
The lab runs Vault in **dev mode** (in-memory, unsealed, no TLS). Production needs HA Raft storage, TLS, auto-unseal via cloud KMS, audit devices enabled, and the root token revoked after bootstrap. Restarting pods for rotation is simple but disruptive; Vault Agent sidecars or dynamic DB credentials avoid that.

## 7. Conclusion
Credentials were delivered from Vault to authorised pods only, never appeared in Git, manifests, environment variables or logs, were rotated without code changes, and a committed credential was automatically blocked by the pipeline.
