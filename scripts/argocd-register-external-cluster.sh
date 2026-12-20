#!/usr/bin/env bash
# Registra um cluster k3s standalone no ArgoCD da vps-1 como cluster externo.
# Gera SÓ um SealedSecret (nada em claro sai de /dev/shm, que é apagado ao final).
# Não aplica nada na vps-1: o SealedSecret gerado é commitado no repo privado de workloads.
#
# Uso: KUBECONFIG=<kubeconfig da vps-1> scripts/argocd-register-external-cluster.sh \
#        <nome-do-cluster> <ssh-alvo> <url-da-api> <arquivo-sealed-saida>
set -euo pipefail
umask 077
NAME=$1; TARGET=$2; SERVER=$3; OUT=$4
D=$(mktemp -d /dev/shm/argoreg.XXXXXX); trap 'rm -rf "$D"' EXIT

ssh -o BatchMode=yes "$TARGET" 'sudo k3s kubectl apply -f -' <<'YAML'
apiVersion: v1
kind: ServiceAccount
metadata: {name: argocd-manager, namespace: kube-system}
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata: {name: argocd-manager}
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: ClusterRole, name: cluster-admin}
subjects: [{kind: ServiceAccount, name: argocd-manager, namespace: kube-system}]
---
apiVersion: v1
kind: Secret
metadata:
  name: argocd-manager-token
  namespace: kube-system
  annotations: {kubernetes.io/service-account.name: argocd-manager}
type: kubernetes.io/service-account-token
YAML

sleep 3
TOKEN=$(ssh -o BatchMode=yes "$TARGET" "sudo k3s kubectl -n kube-system get secret argocd-manager-token -o jsonpath='{.data.token}'" | base64 -d)
CA=$(ssh -o BatchMode=yes "$TARGET" "sudo k3s kubectl -n kube-system get secret argocd-manager-token -o jsonpath='{.data.ca\\.crt}'")
[ -n "$TOKEN" ] && [ -n "$CA" ] || { echo "token/CA vazios" >&2; exit 1; }

# Secret de cluster do ArgoCD, montado só em memória/tmpfs.
# O token vai por variavel de ambiente (nunca em argv, que aparece no ps).
NAME="$NAME" SERVER="$SERVER" CA="$CA" TOKEN="$TOKEN" python3 - > "$D/s.yaml" <<'PY'
import json,os
n,s,ca,t=(os.environ[k] for k in ("NAME","SERVER","CA","TOKEN"))
cfg=json.dumps({"bearerToken":t,"tlsClientConfig":{"insecure":False,"caData":ca}})
print(json.dumps({"apiVersion":"v1","kind":"Secret",
 "metadata":{"name":"cluster-"+n,"namespace":"argocd","labels":{"argocd.argoproj.io/secret-type":"cluster"}},
 "type":"Opaque","stringData":{"name":n,"server":s,"config":cfg}}))
PY
kubeseal --controller-name sealed-secrets --controller-namespace kube-system -o yaml < "$D/s.yaml" > "$OUT"
echo "SealedSecret escrito em $OUT"
