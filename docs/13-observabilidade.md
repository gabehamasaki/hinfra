# 13 — Observabilidade

Alertas 24/7 e dashboards na **camada de plataforma**, visíveis no **ArgoCD** (`platform-root` → Application `monitoring`). Não fica no repo `hinfra-workloads`.

## O que roda no cluster

| Componente | Namespace | Função |
| --- | --- | --- |
| kube-prometheus-stack | `monitoring` | Prometheus, Alertmanager, Grafana, exporters |
| alertmanager-discord | `monitoring` | Converte webhooks do Alertmanager para Discord |
| Argo CD notifications | `argocd` | Degraded / sync failed / Unknown → Discord |

**Grafana:** `https://grafana.<infra_domain>` — só tailnet (middleware Traefik, mesmo modelo do ArgoCD).

**ArgoCD** continua em `https://argocd.<infra_domain>`.

## Pré-requisitos no vault

Em `ansible/group_vars/all/vault.yml` (ver `vault.yml.example`):

- `vault_alertmanager_discord_webhook_url` — obrigatório (Alertmanager + ArgoCD + falha de backup)
- `vault_grafana_admin_password` — obrigatório para o Grafana
- `vault_alertmanager_critical_webhook_url` — opcional (rota `severity=critical` no Alertmanager)
- `vault_k3s_backup_healthcheck_url` — opcional (ping após backup diário bem-sucedido)

DNS: registro `grafana` na zona `<infra_domain>` apontando para o IP Tailscale do node (igual `argocd`).

## Ver no ArgoCD

No console (`argocd.<infra_domain>`), filtre por label **`hinfra.layer=platform`** ou abra o App of Apps **`platform-root`**. Filhos típicos:

| Application | O que sincroniza |
| --- | --- |
| `monitoring` | Kustomize em `platform/observability/` — middleware tailnet, alertmanager-discord, PodMonitor do cert-manager |

### Por que o chart não está no ArgoCD

O `kube-prometheus-stack` é instalado pelo **Helm via Ansible**, não pelo Application.

O `helm pull` precisa do `index.yaml` do `prometheus-community` (6,3 MB) antes de pegar o chart. Desta VPS o GitHub Pages entrega a ~126 KB/s, então só o índice leva ~50 s; somado ao tarball, passa do timeout de 120 s do helm embutido no repo-server e o Application trava em `Unknown` com `context deadline exceeded`. O mesmo `helm pull` contra `ghcr.io` leva 3 s — é a rota até o Pages que é lenta, não o cluster.

Para trazer o chart de volta ao GitOps, escolha uma origem que não dependa do `index.yaml`: espelhar o chart no seu GHCR como OCI, ou versionar o chart em `platform/observability/charts/` (6,7 MB, 321 arquivos).

O `argocd-cm` mantém `kustomize.buildOptions: --enable-helm` para paths que usem `helmCharts` no Kustomize.

Cert-manager, Sealed Secrets, KEDA e o próprio ArgoCD **continuam só no Ansible** (dependências do GitOps) — não aparecem como Applications.

## Instalar ou atualizar

1. **Secrets** (uma vez ou ao rotacionar): role `observability_secrets` no playbook Ansible.
2. **Chart e values**: `ansible/playbooks/platform-observability.yml` aplica o `kube-prometheus-stack` com [`platform/observability/values.yaml`](../platform/observability/values.yaml).
3. **Manifests extras**: commit no repo `hinfra` → o ArgoCD sincroniza (~3 min).

```bash
cd ansible
script -qec "ansible-playbook -i inventory/hosts.ini site.yml \
  --private-key ../.secrets/vps-1_deploy_ed25519" /dev/null
```

Alterar thresholds ou recursos: edite [`platform/observability/values.yaml`](../platform/observability/values.yaml) e rode o playbook de novo.

## Canais de alerta

| Origem | Exemplo |
| --- | --- |
| Prometheus / Alertmanager | Node com disco cheio, pod em CrashLoop, certificado expirando |
| Argo CD | Application Degraded, sync Failed, status Unknown |
| Backup k3s (systemd) | Falha no script; sucesso opcional via healthchecks.io |
| Externo (recomendado) | Uptime em URLs públicas `*.<apps_domain>` — não substitui alertas in-cluster |

Prometheus usa scrape de **60s** e retention de **7 dias** para caber em 4 vCPU (CPU segue sendo o limite real).

## Testar alertas

**Alertmanager (Discord):**

```bash
kubectl port-forward -n monitoring svc/kube-prometheus-stack-alertmanager 9093:9093
# Em outro terminal, dispare um alerta de teste (amtool ou UI em :9093)
```

**Argo CD:** force um Application Unhealthy ou use o trigger de teste documentado no [upstream](https://argo-cd.readthedocs.io/en/stable/operator-manual/notifications/).

**Backup:**

```bash
ssh vps 'sudo /usr/local/bin/k3s-backup.sh'   # deve pingar healthcheck se configurado
```

## Silenciar ruído

No Grafana (Alerting) ou via `kubectl edit alertmanager` no namespace `monitoring` — prefira ajustar thresholds em `platform/observability/values.yaml` e sync do Application `monitoring` em vez de editar à mão (o ArgoCD reconcilia).

## Worker novo

O `node-exporter` é DaemonSet: ao adicionar um agent k3s, confira:

```bash
kubectl get pods -n monitoring -l app.kubernetes.io/name=prometheus-node-exporter -o wide
```

## Verificação pós-deploy

```bash
kubectl get pods -n monitoring
kubectl get prometheusrule -n monitoring
kubectl top pods -n monitoring
curl -sk -o /dev/null -w "%{http_code}\n" https://grafana.<infra_domain>  # na tailnet, 200 ou 302
```

## Plano B (CPU apertada)

Se o node passar a recusar pods por requests de CPU: aumentar `scrapeInterval` / reduzir `retention` em `platform/observability/values.yaml`, ou migrar para Grafana Alloy + Grafana Cloud (remote_write) mantendo só exporters no cluster — ver comentário no plano de arquitetura.
