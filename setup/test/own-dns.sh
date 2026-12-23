#!/bin/bash
# Tests own-dns.sh inside the container of the Dockerfile here: a made-up router that hands out its own DNS,
# and connections stored the way the Pi stores them. Only for GitHub Actions.
set -Eeuo pipefail
trap 'echo "failed at line $LINENO: $BASH_COMMAND" >&2; ip -br address; ip netns exec router ip -br address; journalctl -u NetworkManager --no-pager -o cat | tail -45; tail -25 /tmp/dnsmasq.log' ERR
script=/setup/own-dns.sh
step() { echo; echo "== $*"; }

step "A router, and the two connections"
ip netns add router
ip link add br0 netns router type bridge forward_delay 0
for card in eth0 wlan0; do
    ip link add "$card" type veth peer name "r-$card" netns router
    ip -n router link set "r-$card" master br0 up
done
ip -n router link set lo up
ip -n router link set br0 up
ip -n router address add 192.168.0.1/24 dev br0
ip -n router address add 2001:db8:1::1/64 dev br0 nodad
for server in 9.9.9.9 149.112.112.112; do ip -n router address add "$server/32" dev lo; done
ip netns exec router sysctl -qw net.ipv6.conf.all.forwarding=1
ip netns exec router dnsmasq --no-resolv --no-hosts --no-ping --log-dhcp --log-facility=/tmp/dnsmasq.log --address=/smtp.gmail.com/192.0.2.25 --interface=br0 --interface=lo \
    --dhcp-range=192.168.0.100,192.168.0.200,1h --dhcp-range=2001:db8:1::,ra-stateless --enable-ra \
    "--dhcp-option=option6:dns-server,[2001:db8:1::1]"
connection() { # CARD UUID IPV6
    cat > "/etc/netplan/90-NM-$2.yaml" <<YAML
network:
  version: 2
  ethernets:
    $1:
      renderer: NetworkManager
      match: {name: "$1"}
      dhcp4: true
$3
      networkmanager:
        uuid: "$2"
        name: "netplan-$1"
YAML
    chmod 600 "/etc/netplan/90-NM-$2.yaml"
}
connection eth0 75a1216a-9d1a-30cd-8aca-ace5526ec021 '      dhcp6: true'
connection wlan0 4a452ab9-ee31-3e2a-889b-7df0b034bce7 '      link-local: []'
# Docker lays its own file over this one, and NetworkManager then can't replace it.
umount /etc/resolv.conf
restart_network() { # What a restart of the machine does to the connections.
    systemctl stop NetworkManager
    for card in eth0 wlan0; do ip link set "$card" down; ip address flush dev "$card"; done
    rm -f /etc/resolv.conf
    rm -rf /run/NetworkManager/devices # Which card had which connection. /run is empty after a real start.
    systemctl start NetworkManager
    for _ in $(seq 30); do
        if [ "$(nmcli -g IP4.DNS device show eth0)" ] && [ "$(nmcli -g IP4.DNS device show wlan0)" ] &&
            ip -6 address show dev eth0 scope global | grep -q inet6; then break; fi
        sleep 1
    done
    sleep 2
}
state() { for c in eth0 wlan0; do nmcli -g GENERAL.CONNECTION,IP4.DNS,IP6.DNS device show "$c"; done; cat /etc/resolv.conf; }
netplan generate
# The ones NetworkManager made by itself before that.
systemctl stop NetworkManager
rm -f /run/NetworkManager/system-connections/Wired*
ls -l /run/NetworkManager/system-connections
restart_network
nmcli device
state
# As on the Pi: stored by netplan, and only the wired one has IPv6.
[ "$(nmcli -g GENERAL.CONNECTION device show eth0)" = netplan-eth0 ]
[ "$(nmcli -g GENERAL.CONNECTION device show wlan0)" = netplan-wlan0 ]
[ "$(nmcli -g IP6.DNS device show eth0)" ]
grep -q '^nameserver 192.168.0.1$' /etc/resolv.conf

step "Checking changes nothing"
before=$(state)
status=0; bash "$script" || status=$?
[ "$status" = 3 ]
[ "$(state)" = "$before" ]

step "Apply, twice: saved, with the network as it was"
bash "$script" --apply
bash "$script" --apply
[ "$(state)" = "$before" ]

step "After a restart it uses its own servers and nothing of the router's"
restart_network
state
bash "$script"
[ "$(grep -c '^nameserver' /etc/resolv.conf)" = 2 ]
if grep -E '^nameserver (192|2001)' /etc/resolv.conf; then exit 1; fi

step "Undo"
bash "$script" --undo
restart_network
[ "$(state)" = "$before" ]

step "Servers that don't answer: refused. A failure half-way: the old settings come back"
ip -n router address del 149.112.112.112/32 dev lo
if bash "$script" --apply; then exit 1; fi
ip -n router address add 149.112.112.112/32 dev lo
sed 's/^name=.*/name=nothing.invalid/' "$script" > /tmp/broken.sh
if bash /tmp/broken.sh --apply; then exit 1; fi
restart_network
[ "$(state)" = "$before" ]

echo; echo "ALL PASSED"
