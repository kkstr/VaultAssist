#!/bin/bash
# shellcheck disable=SC2016,SC2015,SC2053
# Rehearses the third vote with setup/qdevice.sh and setup/qdevice-nodes.sh: two throwaway nodes with Proxmox's own cluster
# software and a throwaway Pi, at the real addresses on a network of their own. Then it switches them off in every order that
# matters. Needs Docker, on amd64, because Proxmox has no other. Only for a throwaway machine such as GitHub's.
set -Eeuo pipefail
trap 'echo "failed at line $LINENO: $BASH_COMMAND" >&2; status_all; for n in pve pve2 raspi; do echo "--- $n"; docker exec $n journalctl -u corosync-qdevice -u corosync-qnetd -u corosync --no-pager -n 25 -o cat; done' ERR
root=$(cd "$(dirname "$0")/../.." && pwd)
summary=()
step() { echo; echo "== $*"; }
fails() { if "$@"; then echo "should have failed: $*" >&2; return 1; fi; }
on() { docker exec "$1" bash -c "$2"; }
pi() { docker exec -u krist -e HOME=/home/krist raspi sudo bash "/r/setup/qdevice.sh" "$@"; }
nodes() { docker exec pve bash /r/setup/qdevice-nodes.sh "$@"; }
votes() { { on "$1" "corosync-quorumtool -s" 2>/dev/null || true; } | awk -F': *' '/^Expected votes/ {e = $2 + 0} /^Total votes/ {t = $2 + 0} /^Quorate/ {q = $2} END {print t " of " e " " q}'; }
status_all() { for n in pve pve2; do echo "$n: $(votes $n)"; done; }
within() { # SECONDS NODE "2 of 3 Yes". The last one may be a pattern. Says how long it took.
    local start=$SECONDS
    until [[ $(votes "$2") = $3 ]]; do
        if [ $((SECONDS - start)) -ge "$1" ]; then echo "$2 has $(votes "$2") and not $3 after $1 s" >&2; return 1; fi
        sleep 0.5
    done
    echo "$2: $(votes "$2"), after $((SECONDS - start)) s"
}
writable() { on "$1" "timeout 5 sh -c 'echo x > /etc/pve/try && rm /etc/pve/try'" 2>/dev/null; }
off() { echo "off: $*"; docker kill "$@" >/dev/null; } # At once, like a power cut.
power() { echo "on:  $*"; docker start "$@" >/dev/null; }
all_well() { within 90 pve "3 of 3 Yes"; within 90 pve2 "3 of 3 Yes"; }
note() { summary+=("$*"); echo "-> $*"; }

# Asks a node 5 times a second whether it has quorum.
watch_quorum() { for n in pve pve2; do docker exec -d "$n" bash -c 'echo $$ > /tmp/watch.pid; exec > /tmp/watch; while :; do corosync-quorumtool -s | awk "/^Quorate/ {print \$2}"; sleep 0.2; done'; done; }
watched() { # Prints how often it was asked, and fails if the answer was ever anything but yes.
    for n in "$@"; do
        on "$n" 'kill $(cat /tmp/watch.pid)'
        note "$n was asked $(on "$n" 'grep -c . /tmp/watch') times, and had no quorum $(on "$n" 'grep -vc Yes /tmp/watch || true') times"
        fails on "$n" 'grep -qv Yes /tmp/watch'
    done
}
guests() { for n in pve pve2; do docker exec -d "$n" kvm infinity; done; }

step "Two nodes in a cluster, and a Pi"
docker rm -f pve pve2 raspi stranger >/dev/null 2>&1 || true
docker network rm home >/dev/null 2>&1 || true
docker network create --subnet 192.168.0.0/24 home >/dev/null
machine() { # NAME ADDRESS IMAGE
    docker run -d --name "$1" --hostname "$1" --privileged --network home --ip "$2" --add-host pve:192.168.0.10 --add-host pve2:192.168.0.11 \
        -v "$root:/r:ro" "$3" >/dev/null
}
machine pve 192.168.0.10 q-node; machine pve2 192.168.0.11 q-node; machine raspi 192.168.0.221 q-pi
docker run -d --name stranger --network home --ip 192.168.0.50 q-pi sleep infinity >/dev/null
sleep 15
for n in pve pve2; do
    on $n 'ssh-keygen -A >/dev/null; mkdir -p -m 700 /root/.ssh; ssh-keygen -q -t rsa -N "" -f /root/.ssh/id_rsa; systemctl restart ssh pve-cluster; cp /bin/sleep /usr/local/bin/kvm'
done
on pve 'cat /root/.ssh/id_rsa.pub' | docker exec -i pve2 sh -c 'cat >> /root/.ssh/authorized_keys'
on pve2 'cat /root/.ssh/id_rsa.pub' | docker exec -i pve sh -c 'cat >> /root/.ssh/authorized_keys'
on pve 'echo "krist ALL=(ALL) NOPASSWD: ALL"' | docker exec -i raspi sh -c 'cat > /etc/sudoers.d/test'
on pve 'pvecm create home --link0 192.168.0.10' >/dev/null
sleep 5
# It ends with an error, because the web pages that it wants to restart aren't here.
on pve2 'ssh-keyscan 192.168.0.10 >> /root/.ssh/known_hosts 2>/dev/null; pvecm add 192.168.0.10 --use_ssh --force' >/dev/null 2>&1 || true
for n in pve pve2; do on $n 'pvecm updatecerts' >/dev/null 2>&1 || true; done
within 60 pve "2 of 2 Yes"; within 60 pve2 "2 of 2 Yes"
guests
docker exec -d raspi python3 -m http.server 3002 # A stand-in for the monitoring.
on pve 'cat /etc/pve/corosync.conf' > /tmp/before.conf

step "Before: one node off, and the other has no quorum"
off pve2; within 60 pve "1 of 2 No"; fails writable pve
note "without a third vote, pve alone: $(votes pve)"
power pve2; within 60 pve "2 of 2 Yes"; within 60 pve2 "2 of 2 Yes"; docker exec -d pve2 kvm infinity

step "Checking changes nothing"
code=0; pi || code=$?; [ "$code" = 3 ]
code=0; nodes || code=$?; [ "$code" = 3 ]
on pve 'cat /etc/pve/corosync.conf' | cmp - /tmp/before.conf
fails on raspi 'test -e /etc/corosync'
fails nodes --request /r/setup/qdevice.sh # The Pi has nothing to reach yet.

step "On the Pi: --apply, twice"
sockets() { on raspi "ss -Hltn | awk '{print \$4}' | grep -v ':5403$' | sort"; }
before=$(sockets)
pi --apply
pi --apply
pi
[ "$(sockets)" = "$before" ]
echo "What it adds: $(on raspi 'systemctl show corosync-qnetd -p MemoryCurrent; ps -o rss=,user= -C corosync-qnetd')"
knock() { docker exec "$1" python3 -c 'import socket; socket.create_connection(("192.168.0.221", 5403), 3)' 2>/dev/null; }
knock pve; knock pve2; fails knock stranger
note "port 5403 on the Pi: open for pve and pve2, closed for another address at home"

step "On pve: --request"
carry() { docker exec "${1%%:*}" cat "${1#*:}" | docker exec -i "${2%%:*}" sh -c 'cat > "$1"' sh "${2#*:}"; } # MACHINE:FILE MACHINE:FILE
carry raspi:/home/krist/qdevice/qnetd-cacert.crt pve:/root/qnetd-cacert.crt
on pve 'mkdir -p /etc/pve/nodes/pve/lxc; printf "lock: migrate\n" > /etc/pve/nodes/pve/lxc/110.conf'
fails nodes --request /root/qnetd-cacert.crt
on pve 'rm /etc/pve/nodes/pve/lxc/110.conf'
watch_quorum
nodes --request /root/qnetd-cacert.crt
for n in pve pve2; do fails on $n 'systemctl is-active corosync-qdevice'; done
on pve 'cat /etc/pve/corosync.conf' | cmp - /tmp/before.conf

step "On the Pi: --sign. Another cluster's request is refused"
on raspi 'openssl req -new -newkey rsa:2048 -nodes -keyout /dev/null -subj /CN=other -outform DER -out /home/krist/other.crq 2>/dev/null'
fails pi --sign /home/krist/other.crq
fails pi --sign /r/setup/qdevice.sh
sign() { carry pve:/root/qdevice/home.crq raspi:/home/krist/home.crq; pi --sign /home/krist/home.crq; carry raspi:/home/krist/qdevice/cluster-home.crt pve:/root/cluster-home.crt; }
sign

step "On pve: --join while the Pi doesn't do its part. It goes back to two votes"
on raspi 'systemctl stop corosync-qnetd'
docker exec -d raspi python3 -m http.server 5403 --bind 192.168.0.221
sleep 2
fails nodes --join /root/cluster-home.crt
status_all
[ "$(votes pve)" = "2 of 2 Yes" ] && [ "$(votes pve2)" = "2 of 2 Yes" ]
fails on pve 'grep -q device /etc/pve/corosync.conf'
no_failed() { for n in pve pve2; do fails on $n 'systemctl is-failed corosync-qdevice'; done; } # The report to the Pi would complain.
no_failed
on raspi 'pkill -f "[h]ttp.server 5403"; systemctl start corosync-qnetd'

step "Once more, from --request"
setup() { nodes --request /root/qnetd-cacert.crt; sign; nodes --join /root/cluster-home.crt; }
setup
watched pve pve2
note "all on: $(votes pve)"
nodes
pi
on pve 'sed -n "/^quorum/,/^}/p" /etc/pve/corosync.conf; pvecm status; corosync-qdevice-tool -s'
on raspi 'corosync-qnetd-tool -l -v' | tee /tmp/clients
[ "$(grep -c 'client certificate verified' /tmp/clients)" = 2 ]
for n in pve pve2; do fails on $n 'find / -xdev -name "*.p12" | grep .'; done
fails nodes --join /root/cluster-home.crt
fails pi --remove

step "An update of the packages"
on raspi 'apt-get install -qy --reinstall corosync-qnetd' >/dev/null 2>&1; all_well
on pve 'apt-get install -qy --reinstall corosync-qdevice' >/dev/null 2>&1; sleep 12
note "after an update of corosync-qdevice on pve: the service is $(on pve 'systemctl is-active corosync-qdevice' || true), pve $(votes pve), pve2 $(votes pve2)"
on pve 'systemctl start corosync-qdevice'; all_well

step "pve2 off"
watch_quorum
off pve2; within 60 pve "2 of 3 Yes"; writable pve
note "pve2 off, pve: $(votes pve), can change guests"
on pve 'kill $(cat /tmp/watch.pid)'; note "pve had no quorum in $(on pve 'grep -vc Yes /tmp/watch || true') of $(on pve 'grep -c . /tmp/watch') answers meanwhile"
on pve 'corosync-quorumtool -s' | tail -8
power pve2; all_well

step "pve off"
off pve; within 60 pve2 "2 of 3 Yes"; writable pve2
note "pve off, pve2: $(votes pve2), can change guests"
power pve; all_well

step "The Pi off"
watch_quorum
off raspi
within 60 pve "2 of 3 Yes"; within 60 pve2 "2 of 3 Yes"
sleep 20
writable pve; writable pve2
watched pve pve2
note "the Pi off: pve $(votes pve), pve2 $(votes pve2), can change guests"
on pve 'corosync-quorumtool -s' | tail -8

step "The Pi and pve2 off. A running guest goes on"
docker exec -d pve kvm infinity; sleep 1; guest=$(on pve 'pgrep -x kvm | head -1')
off pve2; within 60 pve "1 of 3 No"; fails writable pve
[ "$(on pve 'pgrep -x kvm | head -1')" = "$guest" ]
note "the Pi and pve2 off, pve: $(votes pve). Its guest keeps running, but nothing can be started or changed"
on pve 'pvecm expected 1'; sleep 3; fails writable pve
note "pvecm expected 1 changes nothing for pve: $(votes pve)"
power raspi; within 90 pve "2 of * Yes"
fails nodes --alone
off raspi; within 90 pve "1 of * No"
nodes --alone; writable pve
note "after qdevice-nodes.sh --alone, pve: $(votes pve), can change guests"
[ "$(on pve 'pgrep -x kvm | head -1')" = "$guest" ]
fails nodes --together
on pve 'echo alone > /etc/pve/alone.txt'
power pve2; within 90 pve "2 of 3 Yes"
nodes --together
# The cluster's files follow a few seconds after the votes.
on pve2 'for _ in $(seq 30); do grep -qs alone /etc/pve/alone.txt && exit 0; sleep 1; done; exit 1'; on pve 'rm /etc/pve/alone.txt'
power raspi; all_well
on pve 'cmp /etc/pve/corosync.conf /etc/corosync/corosync.conf'

step "A power cut. pve first, then the Pi, then pve2"
off pve pve2 raspi
power pve; within 60 pve "1 of * No"; sleep 20; within 1 pve "1 of * No"
note "after a power cut, pve alone: $(votes pve)"
power raspi; within 90 pve "2 of * Yes"
note "pve and the Pi, without pve2: $(votes pve)"
power pve2; all_well

step "A power cut. The Pi first, then pve"
off pve pve2 raspi
power raspi; sleep 5; power pve; within 90 pve "2 of * Yes"; power pve2; all_well

step "A power cut. Both nodes, and the Pi stays off"
off pve pve2 raspi
power pve pve2; within 90 pve "2 of 3 Yes"; within 90 pve2 "2 of 3 Yes"
note "both nodes without the Pi: $(votes pve)"
power raspi; all_well

step "The nodes don't see each other, but both see the Pi"
on pve 'ip route add blackhole 192.168.0.11/32'; on pve2 'ip route add blackhole 192.168.0.10/32'
sleep 45; status_all
[ "$( (votes pve; votes pve2) | grep -c Yes)" = 1 ]
note "the cable between the nodes cut: pve $(votes pve), pve2 $(votes pve2). Never both"
on pve 'ip route del blackhole 192.168.0.11/32'; on pve2 'ip route del blackhole 192.168.0.10/32'
all_well

step "Remove it"
docker exec -d pve kvm infinity
watch_quorum
nodes --remove
watched pve pve2
note "removed: $(votes pve)"
on pve 'cat /etc/pve/corosync.conf' | grep -v config_version | diff - <(grep -v config_version /tmp/before.conf)
for n in pve pve2; do fails on $n 'systemctl is-enabled corosync-qdevice'; done
no_failed
pi --remove
pi --remove
[ -z "$(on raspi "ss -Hltn 'sport = :5403'")" ]
fails on raspi 'command -v corosync-qnetd || ls /etc/systemd/system/corosync-qnetd.service.d || ls /etc/corosync/qnetd/nssdb'

step "Set it up again. Then pve2 dies for good"
docker exec raspi rm -rf /home/krist/qdevice
pi --apply
carry raspi:/home/krist/qdevice/qnetd-cacert.crt pve:/root/qnetd-cacert.crt
setup
off pve2; within 60 pve "2 of 3 Yes"
fails on pve 'pvecm qdevice remove'
on pve 'pvecm delnode pve2' || true
sleep 5; status_all 2>/dev/null; on pve 'corosync-quorumtool -s | tail -12'
note "pve2 deleted, with the third vote still there, pve: $(votes pve)"
on pve 'pvecm qdevice remove'
within 60 pve "1 of 1 Yes"; writable pve
note "then the third vote removed, pve: $(votes pve)"

echo; echo "ALL PASSED"
printf '%s\n' "${summary[@]}"
