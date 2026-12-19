#!/usr/bin/env bash
# Enable k3s secrets-encryption-at-rest on the single-node cluster.
# Run on the VPS as root (sudo). Aborts BEFORE any restart if the datastore backup fails.
# Pods keep running during the restart; only the API server is down for about 30-60s.
# Rollback: see bottom of file.
set -euo pipefail
CFG=/etc/rancher/k3s/config.yaml
BK=/var/backups/k3s
START=$(date +%s)

echo "[1/6] datastore backup"
/usr/local/bin/k3s-backup.sh
NEW=$(find "$BK" -type f -newermt "@$START" | head -1)
[ -n "$NEW" ] && [ -s "$NEW" ] || { echo "BACKUP FAILED, not restarting"; exit 1; }
echo "backup ok: $NEW ($(du -h "$NEW" | cut -f1))"
cp -a /var/lib/rancher/k3s/server/token "$BK/token.$START" 2>/dev/null || true

echo "[2/6] config"
touch "$CFG"; cp -a "$CFG" "$CFG.bak.$START"
grep -q "^secrets-encryption:" "$CFG" || echo "secrets-encryption: true" >> "$CFG"

echo "[3/6] restart k3s"
T0=$(date +%s)
systemctl restart k3s
until k3s kubectl get --raw /readyz >/dev/null 2>&1; do sleep 2; done
echo "API back after $(( $(date +%s) - T0 ))s"

echo "[4/6] status (retry: the server answers 500 until the runtime core is ready)"
for i in $(seq 1 30); do k3s secrets-encrypt status && break; sleep 5; done

echo "[5/6] reencrypt existing secrets"
k3s secrets-encrypt rotate-keys
until k3s secrets-encrypt status | grep -q "reencrypt_finished"; do sleep 3; done
k3s secrets-encrypt status

echo "[6/6] done. Now compare pods and ArgoCD apps against the baseline."
# ROLLBACK: cp "$CFG.bak.$START" "$CFG"; k3s secrets-encrypt disable (then restart k3s,
# secrets-encrypt reencrypt); worst case restore the datastore snapshot in $BK.
