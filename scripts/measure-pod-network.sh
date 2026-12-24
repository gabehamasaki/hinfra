#!/bin/sh
# Só leitura: mostra regras, portas e para onde os pods falam. Não muda nada no host nem no cluster.
# Uso:  sudo sh measure-pod-network.sh [segundos]   (padrão 600)
# Não lê Secrets nem variáveis de ambiente. É amostragem: chamada rara (cron, e-mail) pode escapar.
set -u
seconds=${1:-600}
pod_prefix=${POD_PREFIX:-10.42.}
k() { k3s kubectl "$@"; }

echo "== versao";            k3s --version | head -1
echo "== INPUT";             iptables -S INPUT
echo "== NWPLCY-DEFAULT";    iptables -S KUBE-NWPLCY-DEFAULT
echo "== cadeias com marca"; iptables -S | grep -c -- "set-xmark 0x20000\|set mark to ACCEPT"
echo "== escutando";         ss -Hltnup | awk '{print $1, $5, $7}'
echo "== networkpolicies";   k get networkpolicy -A
echo "== pods";              k get pods -A -o custom-columns=NS:.metadata.namespace,POD:.metadata.name,IP:.status.podIP,HOSTNET:.spec.hostNetwork
echo "== services";          k get services -A

# Fonte preferida: a tabela de conexões do kernel. Sem ela, os sockets de cada pod
# (aí o destino aparece como o IP do Service, antes do NAT: cruze com a lista acima).
if [ -r /proc/net/nf_conntrack ]; then
  source_name=nf_conntrack
  dump() { cat /proc/net/nf_conntrack; }
elif command -v conntrack >/dev/null 2>&1; then
  source_name=conntrack
  dump() { conntrack -L 2>/dev/null; }
else
  source_name=sockets
  dump() { :; }
fi

from_conntrack() {
  # o segundo par src/sport da linha é o destino real, depois do NAT do Service
  dump | awk -v p="$pod_prefix" '
    {
      proto = ""; ns = 0; np = 0; first = ""; real = ""; port = ""
      for (i = 1; i <= NF; i++) {
        if (proto == "" && ($i == "tcp" || $i == "udp")) proto = $i
        if ($i ~ /^src=/) { ns++; if (ns == 1) first = substr($i, 5); if (ns == 2) real = substr($i, 5) }
        if ($i ~ /^sport=/) { np++; if (np == 2) port = substr($i, 7) }
      }
      if (proto != "" && index(first, p) == 1 && real != "") print first, proto, real, port
    }'
}

from_sockets() {
  for netns in $(ip netns list | awk '{print $1}'); do
    addr=$(ip -n "$netns" -4 -o addr show eth0 2>/dev/null | awk '{split($4, a, "/"); print a[1]; exit}')
    [ -n "$addr" ] || continue
    listening=$(ip netns exec "$netns" ss -Hltun | awk '{n = split($5, a, ":"); printf "%s/%s ", $1, a[n]}')
    # conexão cuja porta local está em escuta é entrada, não saída
    ip netns exec "$netns" ss -Htun state connected | awk -v s="$addr" -v l=" $listening" '
      {
        local_addr = $(NF - 1); peer = $NF
        n = split(local_addr, a, ":"); if (index(l, " " $1 "/" a[n] " ")) next
        n = split(peer, b, ":"); port = b[n]
        sub(/:[^:]*$/, "", peer); gsub(/\[|\]|::ffff:/, "", peer)
        if (peer != "127.0.0.1" && peer != "::1") print s, $1, peer, port
      }'
  done
}

echo "== saidas dos pods (${seconds}s, fonte: $source_name): origem protocolo destino porta"
seen=$(mktemp)
trap 'rm -f "$seen"' EXIT
end=$(($(date +%s) + seconds))
while [ "$(date +%s)" -lt "$end" ]; do
  if [ "$source_name" = sockets ]; then from_sockets >>"$seen"; else from_conntrack >>"$seen"; fi
  sort -u -o "$seen" "$seen"
  sleep 2
done
cat "$seen"
echo "== fim"
