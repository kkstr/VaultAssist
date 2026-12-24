#!/bin/bash
# The Pi's part of the third vote for the Proxmox cluster "home": corosync-qnetd, from Debian's own packages. qdevice/README.md
# has all steps in order. The two nodes have their own script, setup/qdevice-nodes.sh.
#
# Run these on the Pi, logged in to it:
#   sudo bash ~/VaultAssist/setup/qdevice.sh                check only, changes nothing (the default)
#   sudo bash ~/VaultAssist/setup/qdevice.sh --apply        install it, listening for the two nodes only
#   sudo bash ~/VaultAssist/setup/qdevice.sh --sign FILE    sign the cluster's certificate request
#   sudo bash ~/VaultAssist/setup/qdevice.sh --remove       take it away. The nodes must have let go of it first
#
# It opens port 5403 on the home address. Only the two nodes and the Pi itself get through, and only with a certificate that
# was signed here. That limit belongs to this one service: the firewall, SSH, Tailscale and Docker are not touched.
# Exit status: 0 all is as it should be, 3 something is missing (check only), 1 refused or failed.
set -euo pipefail
export LC_ALL=C
export PATH="$PATH:/usr/local/sbin:/usr/sbin:/sbin"
export DEBIAN_FRONTEND=noninteractive
umask 022

cluster=home
address=192.168.0.221
nodes="192.168.0.10 192.168.0.11"
port=5403
unit=corosync-qnetd.service
drop_in=/etc/systemd/system/$unit.d/vaultassist.conf
certificates=/etc/corosync/qnetd/nssdb

fail() { echo "refused: $*" >&2; exit 1; }
case "$#:${1-}" in
    0:) mode=check ;;
    1:--apply) mode=apply ;;
    2:--sign) mode=sign request=$2 ;;
    1:--remove) mode=remove ;;
    *) echo "usage, on the Pi: sudo bash ~/VaultAssist/setup/qdevice.sh [--apply | --sign FILE | --remove]" >&2; exit 2 ;;
esac

# The manual says "-s required", but the program only knows "req".
wanted() {
    cat <<UNIT
# Written by VaultAssist/setup/qdevice.sh.
[Unit]
# Keep trying, for example when the network comes up late.
StartLimitIntervalSec=0

[Service]
ExecStart=
ExecStart=/usr/bin/corosync-qnetd -f -4 -l $address -p $port -s req -c on -m 8
Restart=on-failure
RestartSec=5
IPAddressDeny=any
IPAddressAllow=$nodes $address
NoNewPrivileges=yes
ProtectSystem=full
ProtectHome=yes
UNIT
}

problems=0
result() { if [ "$1" = yes ]; then echo "ok:      $2"; else echo "MISSING: $2"; problems=$((problems + 1)); fi; }
yes_if() { if "$@" >/dev/null 2>&1; then echo yes; else echo no; fi; }
has_package() { [ "$(dpkg-query -W -f '${Status}' corosync-qnetd 2>/dev/null)" = "install ok installed" ]; }
set_right() { [ "$(cat "$drop_in" 2>/dev/null)" = "$(wanted)" ]; }
runs() { systemctl is-active --quiet "$unit" && systemctl is-enabled --quiet "$unit"; }
listens() { [ "$(ss -Hltn "sport = :$port" | awk '{print $4}')" = "$address:$port" ]; }
connect() { # FROM. Whether a connection from this address of the Pi gets through.
    python3 -c 'import socket, sys
socket.create_connection((sys.argv[1], int(sys.argv[2])), 3, (sys.argv[3], 0)).close()' "$address" "$port" "$1" 2>/dev/null
}
others_blocked() { connect "$address" && ! connect 127.0.0.1; }
connected() { corosync-qnetd-tool -l -c "$cluster" 2>/dev/null | grep -c '^ *Node ID ' || true; }
works() {
    result "$(yes_if has_package)" "the package corosync-qnetd is installed"
    result "$(yes_if set_right)" "it is set to use $address only, with certificates"
    result "$(yes_if runs)" "it runs, and starts with the Pi"
    result "$(yes_if listens)" "it listens on $address:$port and nowhere else"
    result "$(yes_if others_blocked)" "an address that isn't one of the nodes doesn't get through"
}
fingerprint() { sha256sum "$1" | cut -c1-64; }
# Files for the nodes go to the user's own folder, written as that user. Nothing secret is among them.
hand_over() { # FILE NAME
    # shellcheck disable=SC2016 # Filled in by the user's shell.
    runuser -u "$SUDO_USER" -- sh -c 'mkdir -p "$HOME/qdevice" && cat > "$HOME/qdevice/$1"' sh "$2" <"$1"
    echo "For the nodes: ~/qdevice/$2, SHA-256 $(fingerprint "$1")"
}
[ "$(id -u)" -eq 0 ] || fail "this needs sudo"

case $mode in
    check)
        works
        echo "note:    $(connected) of 2 nodes are connected"
        echo "Nothing was changed."
        [ "$problems" -eq 0 ] || exit 3
        ;;
    apply)
        [ -n "${SUDO_USER-}" ] || fail "run it with sudo, as an ordinary user"
        grep -qx 'ID=debian' /etc/os-release || fail "this is only for the Pi's Debian"
        ip -4 -o address show | grep -qF " $address/" || fail "this machine doesn't have the address $address"
        if ! has_package; then
            [ -z "$(ss -Hltn "sport = :$port")" ] || fail "something else uses port $port"
            apt-get update -q >/dev/null || fail "the package lists could not be fetched"
            plan=$(apt-get install -s --no-install-recommends corosync-qnetd) || fail "corosync-qnetd can't be installed"
            surprise=$(awk '/^(Inst|Remv) / && $0 !~ /^Inst (corosync-qnetd|libnss3-tools) \(/' <<<"$plan")
            [ -z "$surprise" ] || fail "installing it would change more than expected. Nothing was changed: $surprise"
        fi
        # Written first, so that it never runs with wider settings.
        install -d -m 755 "${drop_in%/*}"
        wanted >"$drop_in"
        if ! has_package; then
            apt-get install -qy --no-install-recommends corosync-qnetd >/dev/null || fail "corosync-qnetd could not be installed"
        fi
        systemctl daemon-reload
        systemctl enable -q "$unit"
        systemctl restart "$unit" || true # The checks below say what is wrong.
        for _ in 1 2 3 4 5; do if listens; then break; fi; sleep 1; done
        works
        [ "$problems" -eq 0 ] || fail "it doesn't work as meant. Take it away again with --remove"
        hand_over "$certificates/qnetd-cacert.crt" qnetd-cacert.crt
        echo "Done. Next: qdevice-nodes.sh --request on pve, which makes the file for --sign."
        ;;
    sign)
        [ -n "${SUDO_USER-}" ] || fail "run it with sudo, as an ordinary user"
        has_package || fail "run --apply first"
        [ -f "$request" ] || fail "there is no file $request"
        copy=$(mktemp)
        trap 'rm -f "$copy"' EXIT
        cat "$request" >"$copy"
        name=$(openssl req -inform DER -in "$copy" -noout -subject -nameopt RFC2253 2>/dev/null) || fail "$request is not a certificate request"
        [ "$name" = "subject=CN=$cluster" ] || fail "the request is not for the cluster $cluster: $name"
        echo "The request's SHA-256, which must be the one that pve showed: $(fingerprint "$copy")"
        corosync-qnetd-certutil -s -c "$copy" -n "$cluster" >/dev/null
        hand_over "$certificates/cluster-$cluster.crt" "cluster-$cluster.crt"
        echo "Done. Next: qdevice-nodes.sh --join on pve."
        ;;
    remove)
        [ "$(connected)" = 0 ] || fail "$(connected) nodes still use it. First, on pve: pvecm qdevice remove"
        if has_package; then
            systemctl disable -q --now "$unit"
            apt-get purge -qy corosync-qnetd >/dev/null
        fi
        rm -f "$drop_in"
        rmdir "${drop_in%/*}" 2>/dev/null || true
        systemctl daemon-reload
        echo "Removed, with its certificates. Left behind, both harmless: the package libnss3-tools and the user coroqnetd."
        ;;
esac
