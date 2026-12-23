#!/bin/bash
# Testa as regras num kernel real, em namespaces de rede isolados (sem root, sem tocar no host).
# Precisa de: unshare, ip, nft, python3 e ansible no PATH.
set -euo pipefail
role=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

for state in observe enforce; do
  ANSIBLE_LOCALHOST_WARNING=False ansible localhost -c local -i localhost, \
    -e "@$role/defaults/main.yml" -e "pod_host_firewall_state=$state" \
    -m ansible.builtin.template -a "src=$role/templates/pod-host.nft.j2 dest=$tmp/$state.nft" >/dev/null
done

unshare -Urnm bash "$role/tests/netns-inner.sh" "$tmp"
