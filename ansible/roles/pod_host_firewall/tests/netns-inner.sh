#!/bin/bash
# Chamado por netns-test.sh. "host" = este namespace; "pod" entra por cni0; "peer" por tailscale0.
set -euo pipefail
rules=$1
mount -t tmpfs tmpfs /run
ip link set lo up
for pair in "pod cni0 192.168.77" "peer tailscale0 100.64.0"; do
  read -r ns dev net <<<"$pair"
  ip netns add "$ns"
  ip link add "$dev" type veth peer name eth0 netns "$ns"
  ip addr add "$net.1/24" dev "$dev"
  ip link set "$dev" up
  ip -n "$ns" addr add "$net.2/24" dev eth0
  ip -n "$ns" link set eth0 up
  ip -n "$ns" route add default via "$net.1"
done
[ "$(cat /proc/sys/net/ipv4/ip_forward)" = 1 ] || echo 1 >/proc/sys/net/ipv4/ip_forward

server='
import socket, sys, threading, time
def serve(p):
    s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("0.0.0.0", p)); s.listen(64)
    while True: s.accept()[0].close()
for p in map(int, sys.argv[1:]): threading.Thread(target=serve, args=(p,), daemon=True).start()
time.sleep(600)'
python3 -I -c "$server" 22 6443 9100 10250 &
ip netns exec peer python3 -I -c "$server" 443 &
ip netns exec pod python3 -I -c "$server" 8080 &
trap 'kill $(jobs -p) 2>/dev/null || true' EXIT
sleep 1

tcp() { # namespace ip porta -> open|blocked
  local run=()
  [ "$1" = host ] || run=(ip netns exec "$1")
  if "${run[@]}" python3 -I -c "import socket; socket.create_connection(('$2', $3), 1)" 2>/dev/null; then
    echo open
  else
    echo blocked
  fi
}
fail=0
expect() {
  local got
  got=$(tcp "$2" "$3" "$4")
  if [ "$got" = "$1" ]; then echo "ok   $5: $got"; else echo "FAIL $5: $got (expected $1)"; fail=1; fi
}
udp_dropped() {
  local before after
  before=$(count)
  ip netns exec pod python3 -I -c "import socket; socket.socket(type=socket.SOCK_DGRAM).sendto(b'x', ('192.168.77.1', 8472))"
  sleep 0.3
  after=$(count)
  [ "$after" -gt "$before" ]
}
count() { nft list chain inet hinfra_pod_host input | sed -n 's/.*counter packets \([0-9]*\) .*/\1/p'; }

echo "== no table (control)"
expect open pod 192.168.77.1 9100 "pod -> host 9100"

echo "== observe"
nft -f "$rules/observe.nft"
for port in 22 6443 9100 10250; do expect open pod 192.168.77.1 "$port" "pod -> host $port"; done
expect open pod 100.64.0.2 443 "pod -> outside"
out=$(nft list set inet hinfra_pod_host seen_input) # sem pipe: com pipefail o grep -q derruba o nft
grep -q '192.168.77.2 . tcp . 9100' <<<"$out" && echo "ok   seen_input recorded" || { echo "FAIL seen_input"; fail=1; }
out=$(nft list set inet hinfra_pod_host seen_forward) # sem pipe: com pipefail o grep -q derruba o nft
grep -q '192.168.77.2 . 100.64.0.2 . tcp . 443' <<<"$out" && echo "ok   seen_forward recorded" || { echo "FAIL seen_forward"; fail=1; }

echo "== enforce (loaded twice: reload must be clean)"
nft -f "$rules/enforce.nft"
nft -f "$rules/enforce.nft"
expect open pod 192.168.77.1 6443 "pod -> host 6443"
for port in 22 9100 10250; do expect blocked pod 192.168.77.1 "$port" "pod -> host $port"; done
udp_dropped && echo "ok   pod -> host 8472/udp: dropped" || { echo "FAIL 8472/udp"; fail=1; }
for port in 22 9100 10250; do expect open peer 100.64.0.1 "$port" "vpn peer -> host $port"; done
expect open host 192.168.77.2 8080 "host -> pod (replies allowed)"
expect open pod 100.64.0.2 443 "pod -> outside (forward untouched)"

echo "== revert"
nft delete table inet hinfra_pod_host
expect open pod 192.168.77.1 9100 "pod -> host 9100"

echo "== hinfra-pod-host-test (k3s simulated; probes run for real inside the pod namespace)"
ip -n peer addr add 1.1.1.1/32 dev eth0
ip route add 1.1.1.1/32 via 100.64.0.2
printf '127.0.0.1 localhost\n192.168.88.1 kubernetes.default.svc.cluster.local\n1.1.1.1 one.one.one.one\n' >/run/hosts
mount --bind /run/hosts /etc/hosts
# Service "kubernetes": como no cluster, 443 vira 6443 no host antes do filtro.
nft -f - <<'NFT'
table ip fakesvc {
	chain pre {
		type nat hook prerouting priority dstnat;
		ip daddr 192.168.88.1 tcp dport 443 dnat to 192.168.77.1:6443
	}
}
NFT
mkdir /run/bin
cat >/run/bin/k3s <<'STUB'
#!/bin/bash
case " $* " in
  *" get nodes "*) echo -n 192.168.77.1 ;;
  *" exec probe -- "*) while [ "$1" != -- ]; do shift; done; shift; exec ip netns exec pod "$@" ;;
esac
STUB
chmod +x /run/bin/k3s
script() { PATH=/run/bin:$PATH "$(dirname "$0")/../files/hinfra-pod-host-test" "$1" "6443" "22 9100 10250" image; }
nft -f "$rules/enforce.nft"
script enforce && echo "ok   script passes with the filter" || { echo "FAIL script rejected a good filter"; fail=1; }
nft -f "$rules/observe.nft"
script observe && echo "ok   script passes in observe" || { echo "FAIL observe"; fail=1; }
script enforce && { echo "FAIL script accepted an open host"; fail=1; } || echo "ok   script fails when nothing is blocked"

echo "== hinfra-pod-host-ctl (systemctl simulated; nft real)"
cat >/run/bin/systemctl <<'STUB'
#!/bin/bash
# cada unidade "ligada" é um arquivo em /run/units
case "$1" in
  is-active | is-enabled) [ -e "/run/units/$3" ] ;;
  disable) rm -f "/run/units/$3" ;;
esac
STUB
chmod +x /run/bin/systemctl
mkdir -p /run/units /run/hinfra
ctl() { HINFRA_DIR=/run/hinfra PATH=/run/bin:$PATH "$(dirname "$0")/../files/hinfra-pod-host-ctl" "$1"; }
is() { # esperado obtido rótulo
  if [ "$2" = "$1" ]; then echo "ok   $3"; else echo "FAIL $3: $2 (expected $1)"; fail=1; fi
}
nft delete table inet hinfra_pod_host
cp "$rules/observe.nft" /run/hinfra/pod-host.nft
is yes "$(ctl needs-apply)" "first run needs apply"
nft -f /run/hinfra/pod-host.nft
ctl commit
touch /run/units/hinfra-pod-host.service
is no "$(ctl needs-apply)" "nothing to do after commit"
# interrompido depois de gravar as regras novas e antes de carregar
cp "$rules/enforce.nft" /run/hinfra/pod-host.nft
is yes "$(ctl needs-apply)" "interrupted run is not skipped"
touch /run/units/hinfra-pod-host-revert.timer
cp "$rules/observe.nft" /run/hinfra/pod-host.nft
is yes "$(ctl needs-apply)" "pending revert is not skipped"
rm /run/units/hinfra-pod-host-revert.timer
# mudança que falha com enforce em uso: volta às regras anteriores
cp "$rules/enforce.nft" /run/hinfra/pod-host.nft
ctl commit
nft -f "$rules/observe.nft"
ctl revert >/dev/null
expect blocked pod 192.168.77.1 9100 "revert keeps the previous enforce"
# primeira vez que falha: não sobra tabela
rm /run/units/hinfra-pod-host.service /run/hinfra/pod-host.applied.nft
ctl revert >/dev/null
expect open pod 192.168.77.1 9100 "revert on first apply removes the filter"

exit "$fail"
