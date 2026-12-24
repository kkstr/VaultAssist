#!/bin/bash
# The nodes' part of the third vote for the Proxmox cluster "home". It does what Proxmox's "pvecm qdevice setup" does, but without
# root's SSH on the Pi: the files are carried by hand. qdevice/README.md has all steps in order.
#
# Run these on pve, logged in as root:
#   bash qdevice-nodes.sh                   check only, changes nothing (the default)
#   bash qdevice-nodes.sh --request FILE    install corosync-qdevice on both nodes and make the certificate request.
#                                           FILE is the Pi's qnetd-cacert.crt. No votes change
#   bash qdevice-nodes.sh --join FILE       use the third vote. FILE is the Pi's cluster-home.crt
#   bash qdevice-nodes.sh --remove          back to two votes, with both nodes on
# Only in an emergency, on the node that is left, when the Pi AND the other node are off. "pvecm expected 1" doesn't help then:
#   bash qdevice-nodes.sh --alone           this node goes on by itself, so that its guests can start
#   bash qdevice-nodes.sh --together        afterwards, on the same node, once the other node is back
#
# It never restarts corosync or a guest. If --join doesn't reach three votes, it goes back to two by itself.
# Exit status: 0 all is as it should be, 3 something is missing (check only), 1 refused or failed.
set -euo pipefail
export LC_ALL=C

cluster=home
pi=192.168.0.221
here=$(hostname)
declare -A addresses=([pve]=192.168.0.10 [pve2]=192.168.0.11)
store=/etc/corosync/qdevice/net/nssdb
work=/root/qdevice

fail() { echo "refused: $*" >&2; exit 1; }
file=${2-}
case "$#:${1-}" in
    0:) mode=check ;;
    2:--request) mode=request ;;
    2:--join) mode="join" ;;
    1:--remove) mode=remove ;;
    1:--alone) mode=alone ;;
    1:--together) mode=together ;;
    *) echo "usage, on pve: bash qdevice-nodes.sh [--request FILE | --join FILE | --remove | --alone | --together]" >&2; exit 2 ;;
esac

on() { # NODE COMMAND. The same way in as Proxmox's own.
    if [ "$1" = "$here" ]; then bash -c "$2"; else
        ssh -o BatchMode=yes -o ConnectTimeout=10 -o "HostKeyAlias=$1" -o "UserKnownHostsFile=/etc/pve/nodes/$1/ssh_known_hosts" \
            -o GlobalKnownHostsFile=none "root@${addresses[$1]}" "$2"
    fi
}
votes() { # NODE. Such as "2 of 2": the votes there are, and the votes expected.
    on "$1" "corosync-quorumtool -s" 2>/dev/null | awk -F': *' '/^Expected votes/ {e = $2 + 0} /^Total votes/ {t = $2 + 0} END {print t " of " e}'
}
both_have() { [ "$(votes pve)" = "$1" ] && [ "$(votes pve2)" = "$1" ]; }
until_both_have() { for _ in $(seq 45); do if both_have "$1"; then return 0; fi; sleep 2; done; return 1; }
has_device() { grep -q '^ *device *{' /etc/pve/corosync.conf; }
# What must be the same afterwards: corosync itself, and every running virtual machine and container.
running() { for n in pve pve2; do echo "$n: $(on "$n" "pgrep -x 'corosync|kvm|lxc-start' | paste -sd ' ' -")"; done; }
problems=0
result() { if [ "$1" = yes ]; then echo "ok:      $2"; else echo "MISSING: $2"; problems=$((problems + 1)); fi; }
yes_if() { if "$@" >/dev/null 2>&1; then echo yes; else echo no; fi; }
fingerprint() { sha256sum "$1" | cut -c1-64; }

[ "$(id -u)" -eq 0 ] && [ -n "${addresses[$here]-}" ] || fail "run this as root on pve"
case $mode in alone | together) ;; *) [ "$here" = pve ] || fail "run this on pve" ;; esac
grep -q "^ *cluster_name: $cluster\$" /etc/pve/corosync.conf || fail "this isn't the cluster $cluster"

if [ "$mode" = check ]; then
    for n in pve pve2; do
        result "$(yes_if on "$n" "systemctl is-active -q corosync-qdevice && systemctl is-enabled -q corosync-qdevice")" "$n: corosync-qdevice runs, and starts with the node"
        result "$(yes_if on "$n" "corosync-qdevice-tool -s | grep -q '^State:.*Connected'")" "$n: it is connected to the Pi"
        result "$(yes_if test "$(votes "$n")" = "3 of 3")" "$n: three votes (it has $(votes "$n"))"
    done
    echo "Nothing was changed."
    [ "$problems" -eq 0 ] || exit 3
    exit 0
fi

# Only this node's own copy of the setting changes, because the shared one can't be written without quorum. Guests aren't touched.
mine=/etc/corosync/corosync.conf
answers() { timeout 5 bash -c "exec 3<>/dev/tcp/$1/$2" 2>/dev/null; }
if [ "$mode" = alone ]; then
    [[ $(votes "$here") = 1\ of\ * ]] || fail "this node isn't on its own. It has $(votes "$here") votes"
    for n in pve pve2; do
        [ "$n" = "$here" ] || ! { answers "${addresses[$n]}" 22 || ping -c 1 -W 2 "${addresses[$n]}" >/dev/null 2>&1; } || fail "$n answers. Look there first"
    done
    ! answers "$pi" 5403 || fail "the Pi's vote answers. This node should get it by itself in a moment"
    systemctl stop corosync-qdevice
    new=$(awk '/^ *device *\{/ {inside = 1} inside {n += gsub(/\{/, "{") - gsub(/\}/, "}"); if (n == 0) inside = 0; next} 1' "$mine")
    printf '%s\n' "$new" >"$mine"
    corosync-cfgtool -R >/dev/null
    pvecm expected 1
    for _ in 1 2 3 4 5; do if [ "$(votes "$here")" = "1 of 1" ]; then break; fi; sleep 1; done
    [ "$(votes "$here")" = "1 of 1" ] || fail "it didn't work: it has $(votes "$here") votes"
    echo "This node decides alone until it restarts. Guests that start at boot start now, others with: qm start NUMBER"
    echo "When the other node is back: bash qdevice-nodes.sh --together. After a restart before that: --alone again."
    exit 0
fi
if [ "$mode" = together ]; then
    has_device || fail "the cluster has no third vote to go back to"
    [[ $(votes "$here") = [23]\ of\ * ]] || fail "the other node isn't back yet"
    cat /etc/pve/corosync.conf >"$mine"
    corosync-cfgtool -R >/dev/null
    sleep 2
    systemctl start corosync-qdevice
    echo "This node uses the third vote again. Check in a minute, on pve: bash qdevice-nodes.sh"
    exit 0
fi

before=$(running)
unchanged() {
    [ "$(running)" = "$before" ] || { echo "WARNING: corosync or a guest is not the same process as before:" >&2; printf 'before: %s\nnow: %s\n' "$before" "$(running)" >&2; exit 1; }
    echo "ok:      corosync and every guest kept running"
}
# The service stops first. In pvecm's own order it notices the missing setting, restarts until it gives up, and stays "failed".
# Without its vote there are 2 of 3 meanwhile, which is enough.
remove() {
    local n
    for n in pve pve2; do on "$n" "systemctl disable -q --now corosync-qdevice; systemctl reset-failed corosync-qdevice 2>/dev/null || true"; done
    pvecm qdevice remove >/dev/null 2>&1 && until_both_have "2 of 2"
}
if [ "$mode" = remove ]; then
    has_device || fail "there is no third vote"
    remove || fail "it could not be removed: see qdevice/README.md"
    echo "Two votes again. The package corosync-qdevice stays, switched off."
    unchanged
    exit 0
fi

# Both nodes must be there, and nothing else may be going on.
if has_device; then fail "there is a third vote already"; fi
both_have "2 of 2" || fail "the nodes must have 2 of 2 votes. pve has $(votes pve), pve2 has $(votes pve2)"
[ "$(on pve "dpkg-query -W corosync")" = "$(on pve2 "dpkg-query -W corosync")" ] || fail "the nodes have different versions of corosync"
if [ -s /etc/pve/ha/resources.cfg ]; then fail "high availability is in use, so a node without votes would restart itself. Not planned for here"; fi
busy=$(grep -ls '^lock:' /etc/pve/nodes/*/*/*.conf || true)
[ -z "$busy" ] || fail "something is being done to a guest. Wait for it: $busy"
for n in pve pve2; do
    on "$n" "timeout 5 bash -c 'exec 3<>/dev/tcp/$pi/5403'" 2>/dev/null || fail "$n can't reach the Pi's port 5403"
done
[ -s "$file" ] || fail "there is no file $file"
openssl x509 -in "$file" -noout 2>/dev/null || openssl x509 -inform DER -in "$file" -noout 2>/dev/null || fail "$file is not a certificate"
install -d -m 700 "$work"

case $mode in
    request)
        for n in pve pve2; do
            if on "$n" "test -e $store"; then fail "$n has certificates from an earlier try. Look, then: rm -r /etc/corosync/qdevice"; fi
            plan=$(on "$n" "apt-get update -q >/dev/null && apt-get install -s --no-install-recommends corosync-qdevice") || fail "corosync-qdevice can't be installed on $n"
            surprise=$(awk '/^(Inst|Remv) / && $0 !~ /^Inst (corosync-qdevice|libnss3-tools) \(/' <<<"$plan")
            [ -z "$surprise" ] || fail "on $n, installing it would change more than expected. Nothing was changed there: $surprise"
        done
        echo "The Pi's certificate, SHA-256, which must be the one that the Pi showed: $(fingerprint "$file")"
        for n in pve pve2; do
            on "$n" "DEBIAN_FRONTEND=noninteractive apt-get install -qy --no-install-recommends corosync-qdevice >/dev/null"
            on "$n" "umask 077; f=\$(mktemp); cat >\$f; said=\$(corosync-qdevice-net-certutil -i -c \$f 2>&1); s=\$?; rm \$f; [ \$s = 0 ] || { echo \"\$said\" >&2; exit 1; }" <"$file"
            echo "ok:      $n has the package and the Pi's certificate"
        done
        corosync-qdevice-net-certutil -r -n "$cluster" >/dev/null 2>&1
        install -m 600 "$store/qdevice-net-node.crq" "$work/$cluster.crq"
        both_have "2 of 2" || fail "the votes changed, which this step should not do"
        unchanged
        echo "For the Pi: $work/$cluster.crq, SHA-256 $(fingerprint "$work/$cluster.crq")"
        echo "Done. Next, on the Pi: qdevice.sh --sign with that file."
        ;;
    join)
        for n in pve pve2; do on "$n" "test -e $store" || fail "$n has no certificates. Run --request first"; done
        corosync-qdevice-net-certutil -M -c "$file" >/dev/null 2>&1 || fail "the certificate doesn't fit the request"
        # The cluster's own certificate with its key. It only goes from node to node, and isn't left lying about.
        key=$store/qdevice-net-node.p12
        on pve2 "umask 077; f=\$(mktemp); cat >\$f; corosync-qdevice-net-certutil -m -c \$f >/dev/null; s=\$?; rm \$f; exit \$s" <"$key"
        rm "$key"
        echo "ok:      both nodes have the cluster's certificate"

        back() {
            trap - EXIT
            echo "It failed. Going back to two votes." >&2
            if has_device; then remove >&2 || echo "That failed too: see qdevice/README.md" >&2; fi
            exit 1
        }
        trap back EXIT
        cp /etc/pve/corosync.conf "$work/corosync.conf.before"
        # As pvecm does it: under the cluster's lock, with the version one higher. Only "required" is stricter than its "on".
        perl -MPVE::Cluster -MPVE::Corosync -e '
            PVE::Cluster::cfs_update();
            PVE::Cluster::cfs_lock_file("corosync.conf", 10, sub {
                my $conf = PVE::Cluster::cfs_read_file("corosync.conf");
                my $quorum = $conf->{main}->{quorum};
                die "there is a device already\n" if defined($quorum->{device});
                $quorum->{device} = { model => "net", votes => 1,
                    net => { tls => "required", host => $ARGV[0], algorithm => "ffsplit" } };
                PVE::Corosync::atomic_write_conf($conf);
            });
            die $@ if $@;' "$pi"
        # The cluster's files tell corosync themselves, a moment later. Started before that, the service would fail.
        for n in pve pve2; do
            on "$n" "for _ in \$(seq 30); do corosync-cmapctl -g quorum.device.model >/dev/null 2>&1 && exit 0; sleep 1; done; exit 1"
        done
        for n in pve pve2; do on "$n" "systemctl enable -q corosync-qdevice; systemctl start corosync-qdevice"; done
        until_both_have "3 of 3"
        trap - EXIT
        echo "ok:      both nodes have 3 of 3 votes"
        unchanged
        echo "Done. The configuration from before is in $work/corosync.conf.before."
        ;;
esac
