# Restore do k3s com secrets-encryption ligado

Desde 2026-12-19 o k3s roda com `secrets-encryption: true`. Os Secrets dentro do `state.db` ficam cifrados (AES-CBC).

## O que o backup leva (e o que nao leva)

| Item | No backup local/R2 (`k3s-backup.sh`)? |
|---|---|
| `state.db` (datastore SQLite, Secrets cifrados) | Sim |
| `/var/lib/rancher/k3s/server/cred/encryption-config.json` (chaves AES) | **Nao** |
| `/var/lib/rancher/k3s/server/cred/encryption-state.json` (estagio da rotacao) | **Nao** |
| `/var/lib/rancher/k3s/server/token` (token do servidor) | **Nao** (so uma copia local em `/var/backups/k3s/token.*`, no mesmo host) |

Sem `encryption-config.json` o `state.db` restaurado **nao decifra os Secrets**. A chave NUNCA vai para o R2 junto do backup (anularia a criptografia). Ela fica fora do host e fora do R2: **1Password (vault Infra)**.

## Guardar a chave no 1Password (passo a passo, feito pelo dono)

Pre-requisitos no seu computador: `ssh` com acesso a VPS e o CLI do 1Password (`op`) logado. O material nao passa por tela, chat, log nem Git: vai por pipe direto para o 1Password.

```bash
ssh deploy@100.86.241.1 \
  'sudo tar -czf - -C /var/lib/rancher/k3s/server cred/encryption-config.json cred/encryption-state.json token' \
  | op document create - --title "k3s-secrets-encryption-keys" --file-name k3s-keys.tgz --vault Infra
```

Conferir sem expor conteudo: `op document get "k3s-secrets-encryption-keys" --vault Infra | tar -tzf -` deve listar os 3 arquivos.

Sem o CLI `op`: no host, gere um pacote cifrado com age para uma chave publica que so voce tem e baixe so o `.age`:
`sudo tar -czf - -C /var/lib/rancher/k3s/server cred/encryption-config.json cred/encryption-state.json token | age -r <SUA_CHAVE_PUBLICA> > /tmp/k3s-keys.tgz.age`
(depois `sudo shred -u /tmp/k3s-keys.tgz.age`).

## Quando atualizar (obrigatorio)

A chave ativa muda a cada `k3s secrets-encrypt rotate-keys` (ela e o nome `aescbckey-<data>`). **Apos cada rotacao, repita o passo acima e substitua o documento no 1Password** (`op document edit` ou apague o antigo). Chave antiga no cofre = backup novo que nao restaura.

Rotacao atual: `aescbckey-2026-12-19T02:01:33Z`.

## Restore (node novo ou recuperacao)

1. Instalar o k3s com os mesmos flags do role Ansible `k3s_server` e **parar** (`systemctl stop k3s`).
2. Baixar o backup mais recente do R2 (`rclone ... copy r2:infra-backups/k3s/<host>/state-<data>.db.gz`) e descompactar para `/var/lib/rancher/k3s/server/db/state.db` (parado).
3. Recuperar do 1Password `k3s-secrets-encryption-keys` e extrair `cred/encryption-config.json`, `cred/encryption-state.json` e `token` em `/var/lib/rancher/k3s/server/` (modo 0600, dono root). O `token` deve ser o mesmo para os agents conseguirem entrar.
4. Garantir `/etc/rancher/k3s/config.yaml` com `secrets-encryption: true` (o role Ansible faz isso).
5. `systemctl start k3s`, esperar `/readyz` e conferir `k3s secrets-encrypt status` (Enabled, hashes iguais) e que os pods/Applications sobem. Ler um Secret (`kubectl -n argocd get secret ... -o name`) confirma que decifra.

Rollback da propria criptografia: remover a flag, `k3s secrets-encrypt disable`, reiniciar o k3s e `reencrypt`.

## Gate de go-live da prod

Teste de restore completo (este procedimento, com `state.db` do R2 e a chave do 1Password, em um k3s descartavel) deve passar **antes** do primeiro cliente. Nao feito ainda (decisao 2026-12-19: adiar para o gate de go-live).
