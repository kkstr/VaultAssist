#!/bin/bash
# Gives the Pi its own DNS servers, so that it can still send its alert emails when Pi-hole is down.
# Needed because the modem hands out Pi-hole to every device. It is safe to run twice.
#
# Run these on the Pi, logged in to it:
#   bash ~/VaultAssist/setup/own-dns.sh                 check only, changes nothing (the default)
#   sudo bash ~/VaultAssist/setup/own-dns.sh --apply    set it on the wired and the Wi-Fi connection
#   sudo bash ~/VaultAssist/setup/own-dns.sh --undo     take DNS from the router again
#
# The settings are only saved. They count from the next restart: once saved, NetworkManager won't apply them to a
# connection that is up. Tailscale's settings are not touched.
# Exit status: 0 all is as it should be, 3 something is missing (check only), 1 refused or failed.
set -euo pipefail
export LC_ALL=C
export PATH="$PATH:/usr/local/sbin:/usr/sbin:/sbin"

servers=9.9.9.9,149.112.112.112
name=smtp.gmail.com
fail() { echo "refused: $*" >&2; exit 1; }
case "$#:${1-}" in
    0:) mode=check ;;
    1:--apply) mode=apply ;;
    1:--undo) mode=undo ;;
    *) echo "usage, on the Pi: [sudo] bash ~/VaultAssist/setup/own-dns.sh [--apply | --undo]" >&2; exit 2 ;;
esac

# Only the real network cards, and not Docker's or Tailscale's.
devices=() ids=()
for device in eth0 wlan0; do
    id=$(nmcli -g GENERAL.CON-UUID device show "$device" 2>/dev/null || true)
    if [ -n "$id" ]; then devices+=("$device"); ids+=("$id"); fi
done
[ "${#ids[@]}" -gt 0 ] || fail "neither eth0 nor wlan0 is connected"

setting() { nmcli -g "$2" connection show "$1"; }
in_use() { nmcli -g IP4.DNS,IP6.DNS device show "$1" | tr '|' '\n' | tr -d ' \\' | sed '/^$/d' | sort | paste -sd, -; }
wanted=$(tr ',' '\n' <<<"$servers" | sort | paste -sd, -)
saved_right() {
    [ "$(setting "$1" ipv4.dns | tr -d ' ')" = "$servers" ] &&
        [ "$(setting "$1" ipv4.ignore-auto-dns)" = yes ] && [ "$(setting "$1" ipv6.ignore-auto-dns)" = yes ]
}
problems=0
result() { if [ "$1" = yes ]; then echo "ok:      $2"; else echo "MISSING: $2"; problems=$((problems + 1)); fi; }
yes_if() { if "$@" >/dev/null 2>&1; then echo yes; else echo no; fi; }
check() {
    local i
    for i in "${!ids[@]}"; do
        result "$(yes_if saved_right "${ids[i]}")" "${devices[i]} is set to use only $servers"
        if [ "$mode" = check ]; then
            result "$(yes_if test "$(in_use "${devices[i]}")" = "$wanted")" "and does so now (it has $(in_use "${devices[i]}"))"
        fi
    done
    result "$(yes_if getent ahosts "$name")" "$name resolves"
}

if [ "$mode" = check ]; then
    check
    echo "Nothing was changed."
    [ "$problems" -eq 0 ] || exit 3
    exit 0
fi
[ "$(id -u)" -eq 0 ] || fail "--$mode needs sudo"

put() { # ID SERVERS IGNORE4 IGNORE6
    nmcli connection modify "$1" ipv4.dns "$2" ipv4.ignore-auto-dns "$3" ipv6.ignore-auto-dns "$4"
}
# Only a checksum of the Wi-Fi password, to see that saving kept it.
password() { nmcli -s -g 802-11-wireless-security.psk connection show "$1" 2>/dev/null | sha256sum; }
if [ "$mode" = undo ]; then
    for id in "${ids[@]}"; do put "$id" "" no no; done
    echo "Done. DNS comes from the router again after a restart. Here on the Pi: sudo reboot"
    exit 0
fi

for server in ${servers//,/ }; do
    timeout 5 bash -c "exec 3<>/dev/tcp/$server/53" 2>/dev/null || fail "$server doesn't answer. Nothing was changed"
done
old=() passwords=()
for id in "${ids[@]}"; do
    old+=("$(setting "$id" ipv4.dns | tr -d ' ')|$(setting "$id" ipv4.ignore-auto-dns)|$(setting "$id" ipv6.ignore-auto-dns)")
    passwords+=("$(password "$id")")
done
put_back() {
    local i dns ignore4 ignore6
    echo "It failed. Putting the old settings back." >&2
    for i in "${!ids[@]}"; do
        IFS='|' read -r dns ignore4 ignore6 <<<"${old[i]}"
        put "${ids[i]}" "$dns" "$ignore4" "$ignore6" || true
    done
}
trap put_back EXIT
for id in "${ids[@]}"; do put "$id" "$servers" yes yes; done
check
for i in "${!ids[@]}"; do
    result "$(yes_if test "$(password "${ids[i]}")" = "${passwords[i]}")" "${devices[i]} kept its password, if it has one"
done
[ "$problems" -eq 0 ] || exit 1
trap - EXIT
echo "Saved. It counts after a restart. Here on the Pi: sudo reboot"
echo "Then log in to the Pi again and check it: bash $0"
