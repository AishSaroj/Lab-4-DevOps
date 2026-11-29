#!/usr/bin/env bash
# Disaster recovery toolkit: backup, restore, failover - with measured RTO / RPO.
#   dr.sh backup  [NAMESPACE]            back up manifests + data off-cluster to dr/backups/<timestamp>/
#   dr.sh restore NAMESPACE [BACKUP_DIR] verify checksums, start app, restore data
#   dr.sh failover                       detect primary outage, restore latest backup to standby, re-point traffic
#   dr.sh demo                           end-to-end disaster drill with timings
# Objectives (documented in docs/01-disaster-recovery.md): RTO <= 5 min, RPO <= 15 min (backup every 15 min).
set -euo pipefail
export MSYS_NO_PATHCONV=1
cd "$(dirname "$0")/.."
BACKUPS=dr/backups
EVID=docs/evidence/01-dr; mkdir -p "$EVID" "$BACKUPS"
PY="$(command -v python3 || command -v python)"
ts() { date '+%T.%3N'; }
now() { date +%s%3N; }
incluster() { kubectl -n lab4-tools exec loadgen -- python -c "$1"; }
healthy() { incluster "import urllib.request;urllib.request.urlopen('http://$1/health',timeout=1)" >/dev/null 2>&1; }
notes_count() { incluster "import urllib.request,json;print(len(json.load(urllib.request.urlopen('http://$1/notes',timeout=2))))"; }
add_note() { incluster "import urllib.request,json;urllib.request.urlopen(urllib.request.Request('http://$1/notes',data=json.dumps({'text':'$2'}).encode(),method='POST',headers={'Content-Type':'application/json'}),timeout=2)" >/dev/null; }

backup() {
  local ns="${1:-lab4-dr-primary}" dir
  dir="$BACKUPS/$(date +%Y%m%d-%H%M%S)"; mkdir -p "$dir"
  kubectl -n "$ns" get deploy,svc,pvc,configmap -o yaml > "$dir/manifests.yaml"
  kubectl -n "$ns" exec deploy/app -- sh -c 'tar czf - -C /data . | base64 -w0' | base64 -d > "$dir/data.tar.gz"
  local n; n="$(notes_count "app.$ns.svc")"
  (cd "$dir" && sha256sum manifests.yaml data.tar.gz > SHA256SUMS)
  printf '{"namespace":"%s","created":"%s","created_ms":%s,"notes":%s}\n' "$ns" "$(date -Iseconds)" "$(now)" "$n" > "$dir/metadata.json"
  echo "[$(ts)] BACKUP OK -> $dir ($n notes, $(stat -c %s "$dir/data.tar.gz") bytes, checksums recorded)"
}

restore() {
  local ns="$1" dir="${2:-$(ls -d $BACKUPS/*/ | sort | tail -1)}"
  dir="${dir%/}"
  echo "[$(ts)] RESTORE $dir -> $ns"
  (cd "$dir" && sha256sum -c --quiet SHA256SUMS) && echo "[$(ts)]   integrity check passed (sha256)"
  kubectl -n "$ns" scale deploy/app --replicas=1 >/dev/null
  kubectl -n "$ns" rollout status deploy/app --timeout=180s >/dev/null
  echo "[$(ts)]   target app running in $ns"
  base64 -w0 "$dir/data.tar.gz" | kubectl -n "$ns" exec -i deploy/app -- sh -c 'rm -rf /tmp/restore && mkdir /tmp/restore && base64 -d | tar xzf - -C /tmp/restore && cp -r /tmp/restore/. /data/'
  echo "[$(ts)]   data restored: $(notes_count "app.$ns.svc") notes (backup had $(grep -o '"notes":[0-9]*' "$dir/metadata.json" | cut -d: -f2))"
}

point_traffic() {
  kubectl -n lab4-dr patch svc app -p "{\"spec\":{\"externalName\":\"app.$1.svc.cluster.local\"}}" >/dev/null
  echo "[$(ts)] TRAFFIC -> $1"
}

failover() {
  local fails=0
  echo "[$(ts)] failover monitor: probing primary every 1s (3 consecutive failures = disaster)"
  while :; do
    if healthy app.lab4-dr-primary.svc; then fails=0; else fails=$((fails + 1)); echo "[$(ts)]   primary probe failed ($fails/3)"; fi
    [[ $fails -ge 3 ]] && break
    sleep 1
  done
  T_DETECT=$(now); echo "[$(ts)] DISASTER DECLARED - starting recovery"
  restore lab4-dr-standby
  point_traffic lab4-dr-standby
  until healthy app.lab4-dr.svc; do sleep 0.5; done
  T_RECOVERED=$(now); echo "[$(ts)] SERVICE RECOVERED via stable endpoint app.lab4-dr.svc"
}

demo() {
  echo "### 0. Setup primary (live), standby (pilot light, 0 replicas) and stable entry point"
  kubectl apply -f k8s/base/tools.yaml -f dr/primary.yaml -f dr/standby.yaml -f dr/entrypoint.yaml | grep -v unchanged || true
  kubectl -n lab4-dr-standby scale deploy/app --replicas=0 >/dev/null
  point_traffic lab4-dr-primary
  kubectl -n lab4-tools wait pod/loadgen --for=condition=Ready --timeout=120s >/dev/null
  kubectl -n lab4-dr-primary rollout status deploy/app --timeout=180s
  kubectl get deploy,pvc -n lab4-dr-primary; kubectl get deploy,pvc -n lab4-dr-standby
  kubectl -n lab4-dr get svc app

  echo; echo "### 1. Tier-1 resilience: pod crash is self-healed by Kubernetes (data on PV survives)"
  for i in 1 2 3; do add_note app.lab4-dr.svc "order-$i"; done
  echo "notes before pod kill: $(notes_count app.lab4-dr.svc)"
  t0=$(now); kubectl -n lab4-dr-primary delete pod -l app=lab4-dr --wait=false >/dev/null
  sleep 2; until healthy app.lab4-dr-primary.svc; do sleep 0.5; done
  echo "pod replaced and serving in $(( $(now) - t0 )) ms; notes after: $(notes_count app.lab4-dr.svc)"

  echo; echo "### 2. Scheduled backup (simulating the 15-minute backup job)"
  for i in 4 5; do add_note app.lab4-dr.svc "order-$i"; done
  backup lab4-dr-primary
  T_BACKUP=$(date +%s%3N)
  for i in 6 7; do add_note app.lab4-dr.svc "order-$i-after-backup"; done
  echo "notes on primary now: $(notes_count app.lab4-dr.svc) (2 written after last backup -> at risk)"
  ls -l "$(ls -d $BACKUPS/*/ | sort | tail -1)"; cat "$(ls -d $BACKUPS/*/ | sort | tail -1)/SHA256SUMS"

  echo; echo "### 3. DISASTER: entire primary namespace (app + volume) destroyed, with live client traffic"
  kubectl -n lab4-tools exec -i loadgen -- python - "http://app.lab4-dr.svc/" 75 0.2 < scripts/loadgen.py > "$EVID/loadgen-during-disaster.log" 2>&1 &
  LG=$!
  sleep 5
  T_DISASTER=$(now); echo "[$(ts)] kubectl delete namespace lab4-dr-primary"
  kubectl delete namespace lab4-dr-primary --wait=false
  kubectl -n lab4-dr-primary delete pod --all --grace-period=0 --force >/dev/null 2>&1 || true   # hard crash, no graceful drain

  echo; echo "### 4. Automated failover"
  failover
  wait $LG || true

  echo; echo "### 5. Verification"
  echo "Notes served after recovery: $(notes_count app.lab4-dr.svc)"
  incluster "import urllib.request;print(urllib.request.urlopen('http://app.lab4-dr.svc/').read().decode())"
  incluster "import urllib.request;print(urllib.request.urlopen('http://app.lab4-dr.svc/notes').read().decode())"
  echo "Client view during the drill (per-second buckets, CONN_ERR = outage):"
  grep -E "CONN_ERR|^SUMMARY" "$EVID/loadgen-during-disaster.log" | head -40

  echo; echo "### 6. Recovery objectives - measured"
  "$PY" - "$T_BACKUP" "$T_DISASTER" "$T_DETECT" "$T_RECOVERED" <<'EOF'
import sys
b, d, det, r = map(int, sys.argv[1:])
print(f"  Detection time (MTTD)      : {(det - d)/1000:6.1f} s")
print(f"  Recovery after detection   : {(r - det)/1000:6.1f} s")
print(f"  RTO achieved               : {(r - d)/1000:6.1f} s   (objective <= 300 s)  {'MET' if r - d <= 300000 else 'MISSED'}")
print(f"  RPO achieved (data window) : {(d - b)/1000:6.1f} s   (objective <= 900 s)  {'MET' if d - b <= 900000 else 'MISSED'}")
print("  Data lost                  : 2 notes written after the last backup (order-6, order-7)")
EOF

  echo; echo "### 7. Failback plan (executed): rebuild primary, back up standby, restore to primary, switch back"
  kubectl apply -f dr/primary.yaml >/dev/null    # standby keeps serving traffic during the rebuild
  kubectl -n lab4-dr-primary rollout status deploy/app --timeout=180s >/dev/null
  backup lab4-dr-standby
  restore lab4-dr-primary
  point_traffic lab4-dr-primary
  kubectl -n lab4-dr-standby scale deploy/app --replicas=0 >/dev/null
  echo "Primary serving again with $(notes_count app.lab4-dr.svc) notes; standby back to pilot light."
}

case "${1:-demo}" in
  backup) backup "${2:-lab4-dr-primary}" ;;
  restore) restore "$2" "${3:-}" ;;
  failover) failover ;;
  demo) demo 2>&1 | tee "$EVID/dr-demo.log" ;;
  *) echo "usage: $0 backup|restore|failover|demo"; exit 2 ;;
esac
