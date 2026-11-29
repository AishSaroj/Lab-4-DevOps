# Experiment 1 – Disaster Recovery: Backup, Restore and Failover

## 1. Objective
Design and demonstrate a disaster recovery (DR) mechanism covering **backup, restore and failover**, define recovery objectives (RTO/RPO), and measure whether they are met.

## 2. Recovery objectives

| Objective | Target | How it is achieved |
|---|---|---|
| **RTO** (Recovery Time Objective): max acceptable downtime | ≤ 5 min (300 s) | Automated health-check failover to a pre-provisioned standby |
| **RPO** (Recovery Point Objective): max acceptable data loss window | ≤ 15 min (900 s) | Off-cluster backup every 15 min (scheduled job running `scripts/dr.sh backup`) |
| **Backup integrity** | 100 % verified | SHA-256 checksums are written at backup time and checked before every restore |
| **Detection (MTTD)** | ≤ 30 s | 1 s probes; 3 consecutive failures = disaster |

## 3. Architecture (pilot-light DR)

```
             clients ──► app.lab4-dr.svc  (ExternalName = stable entry point)
                               │  (re-pointed on failover)
               ┌───────────────┴────────────────┐
               ▼                                ▼
   lab4-dr-primary (LIVE)            lab4-dr-standby (PILOT LIGHT)
   Deployment x1 + PVC app-data      same spec, replicas: 0, empty PVC
               │                                ▲
               └── scripts/dr.sh backup ──► dr/backups/<timestamp>/  ── restore ──┘
                    (manifests.yaml, data.tar.gz, SHA256SUMS, metadata.json – stored OFF the cluster)
```

| File | Purpose |
|---|---|
| `dr/primary.yaml` | Live site: Deployment (Recreate strategy, RWO volume), PVC, Service |
| `dr/standby.yaml` | Recovery site: identical spec scaled to 0 (no running cost) |
| `dr/entrypoint.yaml` | `ExternalName` Service clients always use; failover changes its target |
| `scripts/dr.sh` | `backup`, `restore`, `failover`, `demo` (full drill with timings) |
| `dr/backups/*` | Backup sets produced during the drill (data archives are git-ignored) |

## 4. Procedure
```bash
bash scripts/dr.sh demo        # full drill, log -> docs/evidence/01-dr/dr-demo.log
bash scripts/dr.sh backup      # ad-hoc / scheduled backup
bash scripts/dr.sh restore lab4-dr-standby dr/backups/<ts>
```
Drill steps:
1. **Tier-1 resilience:** delete the running pod. Kubernetes reschedules it and data on the PersistentVolume survives.
2. **Backup:** 5 notes (business records) exist. A backup is taken, then 2 more notes are written. These 2 are deliberately "at risk".
3. **Disaster:** the whole primary namespace (pods **and** volume) is deleted with a forced, non-graceful pod kill, while a client generates traffic every 200 ms.
4. **Automated failover:** a monitor detects 3 failed probes, verifies backup checksums, starts the standby, restores data and re-points the entry point.
5. **Verification:** count restored records, check client-side availability, and compute RTO/RPO.
6. **Failback:** rebuild the primary, back up the standby, restore to the primary, switch traffic back, and return the standby to pilot light.

## 5. Results (measured)

| Metric | Result | Target | Status |
|---|---|---|---|
| Pod self-heal (crash) | 3.1 s, 0 records lost | – | ✔ |
| Detection time (MTTD) | 8.6 s | ≤ 30 s | ✔ |
| Recovery after detection | 5.5 s | – | – |
| **RTO achieved** | **14.0 s** | ≤ 300 s | **MET** |
| **RPO achieved** (backup → disaster) | **10.0 s** (worst case = 15 min schedule) | ≤ 900 s | **MET** |
| Records restored | 5 / 5 in backup (integrity check passed) | 100 % | ✔ |
| Records lost | 2 (written after last backup, as RPO predicts) | ≤ RPO window | ✔ |
| Client availability during drill | 90.1 % over 75 s (34 of 345 requests failed, all inside the outage window) | – | – |

### Evidence – drill log
<!-- include: docs/evidence/01-dr/dr-demo.log -->

### Evidence – client view (per-second buckets; `CONN_ERR` = outage)
<!-- include: docs/evidence/01-dr/loadgen-during-disaster.log -->

## 6. Observations
* **RTO is dominated by detection, not restore.** 8.6 s of the 14 s went to deciding it was really a disaster (3 probes). Tighter probes cut RTO but risk false failovers, for example during a network blip.
* **RPO equals the backup interval.** The two notes written after the backup were lost exactly as predicted. Reducing RPO requires more frequent backups or continuous replication (DB streaming replication, volume snapshots, Velero with CSI snapshots).
* **Off-cluster storage matters.** Deleting the namespace also deleted the PVC. Only the copy in `dr/backups/` survived. Backups must live outside the failure domain.
* **Checksums prevent restoring corrupted data.** The restore refuses to proceed if `sha256sum -c` fails.
* A stable **entry point** (ExternalName / DNS / global load balancer) lets clients fail over without reconfiguration.
* **Failback** is a planned, reverse DR operation and was rehearsed as well. Untested failback is a common real-world gap.

## 7. DR strategy comparison

| Strategy | RTO | RPO | Cost | Used here |
|---|---|---|---|---|
| Backup & restore (cold) | hours | hours | lowest | backup layer |
| **Pilot light** | minutes | backup interval | low | **yes – standby at 0 replicas** |
| Warm standby | seconds–minutes | seconds–minutes | medium | – |
| Multi-site active/active | ~0 | ~0 | highest | – |

## 8. Conclusion
The pilot-light design met both objectives with a large margin (RTO 14 s vs 300 s; RPO within the 15-minute window), was fully automated, and verified data integrity before restoring. In production the same pattern would use Velero/CSI snapshots to object storage in another region, a scheduled CronJob for backups, and DNS-level failover.
