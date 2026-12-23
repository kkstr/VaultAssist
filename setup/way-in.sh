#!/bin/bash
# Makes the Pi the backup way into the home network: it passes Tailscale traffic on to the devices at home, so that they can
# be reached when the Dell is off. Claude's proposal. Read "The backup way in" in README.md first. It is safe to run twice.
#
# Run these on the Pi, logged in to it:
#   sudo bash ~/VaultAssist/setup/way-in.sh            check only, changes nothing (the default)
#   sudo bash ~/VaultAssist/setup/way-in.sh --apply    offer the route to Tailscale
#   sudo bash ~/VaultAssist/setup/way-in.sh --undo     take it back
#
# After --apply, nothing gets through until the route is approved in Tailscale's admin page.
# It changes one Tailscale setting (the offered route) and one kernel setting (IPv4 forwarding, in its own file). It does not
# touch SSH, the firewall rules, the Pi's DNS or the router. Tailscale's own firewall rules are left to Tailscale.
# Exit status: 0 all is as it should be, 3 something is missing (check only), 1 refused or failed.
set -euo pipefail
export LC_ALL=C
export PATH="$PATH:/usr/local/sbin:/usr/sbin:/sbin"
umask 022

# The home network is 192.168.0.0/24. The offered route is twice as wide on purpose: a computer at home has its own /24 for
# these addresses, and the narrower of two routes wins. With the same width, Windows would send home traffic through the Pi.
home_start=192.168.0.
route=192.168.0.0/23
sysctl_file=/etc/sysctl.d/60-way-in.conf

fail() { echo "refused: $*" >&2; exit 1; }
usage() { echo "On the Pi:" >&2; sed -n '6,8s/^# *//p' "$0" >&2; exit 2; }
case "$#:${1-}" in
    0:) mode=check ;;
    1:--apply) mode=apply ;;
    1:--undo) mode=undo ;;
    *) usage ;;
esac

problems=0
result() { if [ "$1" = yes ]; then echo "ok:      $2"; else echo "MISSING: $2"; problems=$((problems + 1)); fi; }
yes_if() { if "$@" >/dev/null 2>&1; then echo yes; else echo no; fi; }
# One setting of Tailscale, as text: "true", "false" or the value.
setting() {
    tailscale get --json | python3 -I -c 'import json, sys
v = json.load(sys.stdin)[sys.argv[1]]
print(str(v).lower() if isinstance(v, bool) else v)' "$1"
}
signed_in() { tailscale status --json | python3 -I -c 'import json, sys; sys.exit(json.load(sys.stdin)["BackendState"] != "Running")'; }
approved() {
    tailscale status --json | python3 -I -c 'import json, sys; sys.exit(sys.argv[1] not in (json.load(sys.stdin)["Self"].get("AllowedIPs") or []))' "$route"
}
at_home() { ip -4 -o address show | grep -F " inet $home_start" >/dev/null; }
is() { [ "$(setting "$1")" = "$2" ]; }
# Routes that someone else set up, which --advertise-routes would replace.
no_other_routes() { local now; now=$(setting advertise-routes) && { [ -z "$now" ] || [ "$now" = "$route" ]; }; }
forwarding() { [ "$(cat /proc/sys/net/ipv4/ip_forward)" = 1 ]; }
kept() { [ "$(sed -n 's/^net\.ipv4\.ip_forward *= *//p' "$sysctl_file")" = 1 ]; }
# Tailscale's own rules. They let the traffic past Docker, which drops everything else that the Pi is asked to pass on.
lets_through() { iptables -C FORWARD -j ts-forward && iptables -t nat -S ts-postrouting | grep MASQUERADE >/dev/null; }

preconditions() {
    local command
    for command in tailscale python3 ip sysctl iptables; do result "$(yes_if command -v "$command")" "the command $command is here"; done
    [ "$problems" -eq 0 ] || return 0
    result "$(yes_if signed_in)" "Tailscale is running and signed in"
    result "$(yes_if at_home)" "this machine has an address in $home_start*"
    result "$(yes_if is netfilter-mode on)" "Tailscale manages its firewall rules (netfilter-mode on)"
    result "$(yes_if is snat-subnet-routes true)" "Tailscale puts the Pi's address on what it passes on, so that answers find their way back"
    result "$(yes_if no_other_routes)" "Tailscale offers no other routes, which would be replaced"
}
works() {
    result "$(yes_if kept)" "IPv4 forwarding is set in $sysctl_file"
    result "$(yes_if forwarding)" "and is on now"
    result "$(yes_if is advertise-routes "$route")" "Tailscale offers the route $route"
    result "$(yes_if lets_through)" "Tailscale's firewall rules let it through"
}
approval_text="approve it in Tailscale's admin page: https://login.tailscale.com/admin/machines, the menu beside raspi, Edit route settings"

[ "$(id -u)" -eq 0 ] || fail "this needs sudo"

case $mode in
    check)
        preconditions
        [ "$problems" -eq 0 ] && { works; result "$(yes_if approved)" "the route is approved ($approval_text)"; }
        echo "Nothing was changed."
        [ "$problems" -eq 0 ] || exit 3
        exit 0
        ;;
    undo)
        command -v tailscale >/dev/null || fail "tailscale is not here"
        now=$(setting advertise-routes) || fail "Tailscale does not answer. Nothing was changed"
        # Only our route. Any other one stays.
        rest=$(tr ',' '\n' <<<"$now" | grep -vxF "$route" | paste -sd, - || true)
        if [ "$rest" != "$now" ]; then tailscale set "--advertise-routes=$rest"; fi
        rm -f "$sysctl_file"
        echo "The route is taken back. Nothing gets through the Pi any more."
        echo "IPv4 forwarding is left on for now, because Docker needs it. At the next restart, whatever else wants it decides."
        exit 0
        ;;
esac

preconditions
[ "$problems" -eq 0 ] || fail "see MISSING above. Nothing was changed"
had_route=$(setting advertise-routes)
had_file=no
if [ -e "$sysctl_file" ]; then had_file=yes; fi
done_well=no
finish() {
    [ "$done_well" = no ] || return 0
    echo "It failed. Putting back what this run changed." >&2
    tailscale set "--advertise-routes=$had_route" || true
    [ "$had_file" = yes ] || rm -f "$sysctl_file"
}
trap finish EXIT
trap 'exit 1' INT TERM

printf '# Written by VaultAssist/setup/way-in.sh, so that the Pi can pass Tailscale traffic on to the home network.\nnet.ipv4.ip_forward = 1\n' >"$sysctl_file"
sysctl -qp "$sysctl_file"
# "set" changes this one setting. "up" would put every setting that isn't named back to its default.
tailscale set "--advertise-routes=$route"
works
[ "$problems" -eq 0 ] || fail "not everything is as it should be"
done_well=yes
echo
if approved; then
    echo "Done. The route is offered and approved."
else
    echo "Done on the Pi. Nothing gets through yet: now $approval_text."
    echo "Tick $route there. Then check here: sudo bash $0"
fi
