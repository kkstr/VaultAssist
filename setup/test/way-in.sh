#!/bin/bash
# Tests setup/way-in.sh with the real Tailscale and Docker, and headscale standing in for Tailscale's own servers.
# A made-up home behind this machine, which plays the Pi, and a device away from home. Only for GitHub Actions.
# shellcheck disable=SC2024 # The output files are meant to belong to the user who runs the test.
set -Eeuo pipefail
[ "${GITHUB_ACTIONS-}" = true ] || { echo "this changes the machine; it is only for GitHub Actions" >&2; exit 1; }
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
script=$here/../way-in.sh
work=$(mktemp -d)
trap 'echo "failed at line $LINENO: $BASH_COMMAND" >&2; sudo tailscale status; away status; sudo iptables -S; sudo iptables -t nat -S; sudo journalctl -u tailscaled --no-pager -o cat | tail -30; tail -30 "$work/headscale.log"; tail -20 "$work/away.log"' ERR

tailscale_version=1.106.6 # The Pi's.
tailscale_sum=76acc25127c51ea02241030e996e986144d8b9e1097140bba84bd37853ed0c28
headscale_version=0.29.9
headscale_sum=06a6bd3a64847786bac16c1ee27a9fbd77e9bdeae2341c53b076e32acf30cea9
route=192.168.0.0/23

step() { echo; echo "== $*"; }
fails() { if "$@"; then echo "should have failed: $*" >&2; return 1; fi; }
until_true() { # SECONDS COMMAND...
    local end=$((SECONDS + $1))
    until "${@:2}" >/dev/null 2>&1; do
        [ $SECONDS -lt $end ] || { echo "waited $1 s in vain for: ${*:2}" >&2; return 1; }
        sleep 0.5
    done
}
in_ns() { sudo ip netns exec "$@"; }
away() { in_ns away "$work/bin/tailscale" --socket="$work/away.sock" "$@"; }
headscale() { sudo "$work/bin/headscale" -c "$work/headscale.yaml" "$@"; }
# Three tries, because Tailscale reopens its sockets now and then when there is no internet, as here, and drops a packet.
reaches() { in_ns away ping -c3 -i0.5 -W2 "$1"; }
page() { in_ns away curl -fsS --max-time 5 --retry 5 --retry-all-errors "http://192.168.0.1/"; }
# Every Tailscale setting but the offered route.
others() { sudo tailscale get --json | python3 -c 'import json, sys; v = json.load(sys.stdin); v.pop("advertise-routes"); print(json.dumps(v, sort_keys=True))'; }
offered() { sudo tailscale get --json | python3 -c 'import json, sys; print(json.load(sys.stdin)["advertise-routes"])'; }
# The firewall rules, to see that the script adds none.
firewall() { sudo iptables -S; sudo iptables -t nat -S; }
way_in() { sudo bash "$script" "$@"; }
status_of() { local status=0; "$@" || status=$?; echo "exit status $status"; [ "$status" = "$want" ]; }

step "Tailscale and headscale, both pinned"
mkdir "$work/bin"
curl -fsSL "https://pkgs.tailscale.com/stable/tailscale_${tailscale_version}_arm64.tgz" -o "$work/tailscale.tgz" &
curl -fsSL "https://github.com/juanfont/headscale/releases/download/v${headscale_version}/headscale_${headscale_version}_linux_arm64" -o "$work/bin/headscale" &
wait
printf '%s  %s\n' "$tailscale_sum" "$work/tailscale.tgz" "$headscale_sum" "$work/bin/headscale" | sha256sum -c
tar -xzf "$work/tailscale.tgz" -C "$work/bin" --strip-components=1
chmod +x "$work/bin/headscale"
sudo install "$work/bin/tailscale" /usr/local/bin/tailscale

step "A home with the modem and another device, reached by two links as the Pi is by cable and Wi-Fi"
sudo ip netns add house
in_ns house ip link add lan type bridge forward_delay 0
in_ns house ip link set lan up
in_ns house ip link set lo up
for address in 192.168.0.1/24 192.168.0.110/24; do in_ns house ip address add "$address" dev lan; done
n=221
for link in home0:100 home1:600; do
    card=${link%:*}
    sudo ip link add "$card" type veth peer name "to-$card" netns house
    in_ns house ip link set "to-$card" master lan up
    sudo ip link set "$card" up
    sudo ip address add "192.168.0.$n/24" dev "$card" metric "${link#*:}"
    sudo sysctl -qw "net.ipv4.conf.$card.rp_filter=2" # As on the Pi.
    n=$((n + 1))
done
# Answers with the address that the request came from.
echo 'from http.server import BaseHTTPRequestHandler as H, ThreadingHTTPServer as S
class P(H):
    def do_GET(s):
        s.send_response(200); s.end_headers(); s.wfile.write(s.client_address[0].encode())
    def log_message(*a): pass
S(("192.168.0.1", 80), P).serve_forever()' >"$work/modem.py"
in_ns house python3 -I "$work/modem.py" &

step "A device away from home. Without Tailscale it has no way in"
sudo ip netns add away
sudo ip link add to-away type veth peer name eth0 netns away
sudo ip address add 10.99.0.1/24 dev to-away
sudo ip link set to-away up
in_ns away ip address add 10.99.0.2/24 dev eth0
in_ns away ip link set eth0 up
in_ns away ip link set lo up
fails reaches 192.168.0.110

step "Both join headscale"
sudo tee "$work/headscale.yaml" >/dev/null <<YAML
server_url: http://10.99.0.1:8080
listen_addr: 0.0.0.0:8080
noise: {private_key_path: $work/noise.key}
prefixes: {v4: 100.64.0.0/10, v6: "fd7a:115c:a1e0::/48"}
database: {type: sqlite, sqlite: {path: $work/db.sqlite}}
derp: {urls: [], paths: [$work/derp.yaml], auto_update_enabled: false}
dns: {magic_dns: false, override_local_dns: false, base_domain: test.invalid}
unix_socket: $work/headscale.sock
disable_check_updates: true
YAML
# A relay that isn't there. The two find each other directly.
printf 'regions:\n  900:\n    regionid: 900\n    regioncode: none\n    regionname: none\n    nodes:\n      - {name: "900a", regionid: 900, hostname: 10.99.0.1, ipv4: 10.99.0.1, derpport: 3340, stunport: -1}\n' >"$work/derp.yaml"
sudo "$work/bin/headscale" -c "$work/headscale.yaml" serve >"$work/headscale.log" 2>&1 &
until_true 30 headscale users list
headscale users create k
key=$(headscale preauthkeys create --user 1 --reusable --expiration 1h)
sudo systemd-run -q --unit=tailscaled -p Environment=TS_NO_LOGS_NO_SUPPORT=true "$work/bin/tailscaled" --statedir="$work/pi-state"
in_ns away env TS_NO_LOGS_NO_SUPPORT=true "$work/bin/tailscaled" --statedir="$work/away-state" --socket="$work/away.sock" >"$work/away.log" 2>&1 &
until_true 30 sudo test -S /var/run/tailscale/tailscaled.sock
until_true 30 sudo test -S "$work/away.sock"
# Settings that are not the usual ones, to see that they stay.
sudo tailscale up --login-server=http://10.99.0.1:8080 --auth-key="$key" --ssh --accept-dns=false --hostname=raspi
away up --login-server=http://10.99.0.1:8080 --auth-key="$key" --accept-dns=false --hostname=away
pi=$(sudo tailscale ip -4)
remote=$(away ip -4)
until_true 60 reaches "$pi"

step "Docker drops what this machine is asked to pass on, as on the Pi"
sudo iptables -S FORWARD | tee "$work/forward"
grep -qx -- '-P FORWARD DROP' "$work/forward"

step "Checking changes nothing"
others >"$work/before"
firewall >"$work/firewall"
cp /etc/resolv.conf "$work/resolv"
want=3 status_of way_in
[ -z "$(offered)" ]
[ ! -e /etc/sysctl.d/60-way-in.conf ]

step "Apply, twice. Only the offered route changes, and nothing gets through before it is approved"
way_in --apply | tee "$work/applied"
grep -q "Nothing gets through yet" "$work/applied"
way_in --apply
[ "$(offered)" = "$route" ]
[ "$(others)" = "$(cat "$work/before")" ]
[ "$(firewall)" = "$(cat "$work/firewall")" ]
cmp /etc/resolv.conf "$work/resolv"
grep -qx 'net.ipv4.ip_forward = 1' /etc/sysctl.d/60-way-in.conf
want=3 status_of way_in
away set --accept-routes
fails reaches 192.168.0.110
away set --accept-routes=false

step "Approved. A Linux device still needs --accept-routes"
node=$(headscale nodes list -o json | python3 -c 'import json, sys; print([n["id"] for n in json.load(sys.stdin) if n["name"] == "raspi"][0])')
headscale nodes approve-routes --identifier "$node" --routes "$route"
want=0
until_true 30 way_in
status_of way_in
fails reaches 192.168.0.110
away set --accept-routes
until_true 30 reaches 192.168.0.110
reaches 192.168.0.1
[ "$(page)" = 192.168.0.221 ]
echo "The modem sees the Pi's address, not the address of the device"

step "A Linux device that is itself at home takes the Tailscale route all the same"
in_ns away ip link add athome type dummy
in_ns away ip link set athome up
in_ns away ip address add 192.168.0.50/24 dev athome
in_ns away ip route get 192.168.0.110 | tee "$work/taken"
grep -q "dev tailscale0" "$work/taken"
in_ns away ip link del athome

step "Something at home that is told to, can also reach into Tailscale through the Pi"
in_ns house ip route add 100.64.0.0/10 via 192.168.0.221
until_true 20 in_ns house ping -c1 -W2 "$remote"
in_ns house ip route del 100.64.0.0/10

step "The cable out: it goes on by the other link"
sudo ip link set home0 down
until_true 30 reaches 192.168.0.110
[ "$(page)" = 192.168.0.222 ]
sudo ip link set home0 up
from_cable() { [ "$(page)" = 192.168.0.221 ]; }
until_true 30 from_cable

step "After Docker and Tailscale restart"
sudo systemctl restart docker
until_true 30 reaches 192.168.0.110
sudo systemctl restart tailscaled
until_true 60 reaches 192.168.0.110
way_in

step "Undo, twice"
way_in --undo
way_in --undo
[ -z "$(offered)" ]
[ "$(others)" = "$(cat "$work/before")" ]
[ ! -e /etc/sysctl.d/60-way-in.conf ]
[ "$(cat /proc/sys/net/ipv4/ip_forward)" = 1 ]
until_true 30 fails reaches 192.168.0.110

step "Refused, with nothing changed: another route is offered, or Tailscale's firewall or address rewriting is off"
sudo tailscale set --advertise-routes=10.1.0.0/24
fails way_in --apply
[ "$(offered)" = 10.1.0.0/24 ]
way_in --undo
[ "$(offered)" = 10.1.0.0/24 ]
sudo tailscale set --advertise-routes=
for wrong in --snat-subnet-routes=false --netfilter-mode=off; do
    sudo tailscale set "$wrong"
    fails way_in --apply
    [ -z "$(offered)" ]
    [ ! -e /etc/sysctl.d/60-way-in.conf ]
    sudo tailscale set --snat-subnet-routes=true --netfilter-mode=on
done

echo; echo "ALL PASSED"
