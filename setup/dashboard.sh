#!/bin/bash
# Installs or updates the monitoring dashboard (dashboard/) on the Pi, and checks that it works. It is safe to run twice.
# Gatus has to be there first: setup/gatus.sh. Run these on the Pi, logged in to it:
#
#   sudo bash ~/VaultAssist/setup/dashboard.sh                     check only, changes nothing (the default)
#   sudo bash ~/VaultAssist/setup/dashboard.sh --apply             install, or bring up to date
#   sudo bash ~/VaultAssist/setup/dashboard.sh --apply --new-keys  the same, and ask for Pi-hole's app password and Kuma's key again
#   sudo bash ~/VaultAssist/setup/dashboard.sh --undo              remove it
#
# Both keys are typed at the keyboard, are not shown, and can be skipped. They are only in files that root can read.
# Exit status: 0 all is as it should be, 3 something is missing (check only), 1 refused or failed.
set -euo pipefail
export LC_ALL=C
export PATH="$PATH:/usr/local/sbin:/usr/sbin:/sbin"
umask 022

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source=$here/../dashboard
etc=/etc/vaultassist
keys=$etc/dashboard
program=/usr/local/lib/vaultassist-dashboard
units=/etc/systemd/system

fail() { echo "refused: $*" >&2; exit 1; }
usage() { echo "On the Pi:" >&2; sed -n '5,8s/^# *//p' "$0" >&2; exit 2; }
new_keys=no
case "$#:$*" in
    0:) mode=check ;;
    1:--apply) mode=apply ;;
    "2:--apply --new-keys") mode=apply new_keys=yes ;;
    1:--undo) mode=undo ;;
    *) usage ;;
esac

# The two addresses are written in dashboard.socket only.
mapfile -t addresses < <(sed -n 's/^ListenStream=//p' "$source/dashboard.socket")

problems=0
result() { if [ "$1" = yes ]; then echo "ok:      $2"; else echo "MISSING: $2"; problems=$((problems + 1)); fi; }
yes_if() { if "$@" >/dev/null 2>&1; then echo yes; else echo no; fi; }
has_address() { ip -4 -o address show | grep -F " inet $1/" >/dev/null; }
listening() { # ADDRESS:PORT: something listens there, or on all addresses.
    ss -Hltn "sport = :${1##*:}" | awk -v a="$1" -v p="${1##*:}" '{ l = $4; sub(/%[^:]*:/, ":", l) } l == a || l == "0.0.0.0:"p || l == "*:"p || l == "[::]:"p { f = 1 } END { exit !f }'
}
free_or_ours() { ! listening "$1" || systemctl is-active --quiet dashboard.socket; }
has_yaml() { python3 -I -c 'import yaml'; }
same() { cmp -s "$1" "$2"; }
up_to_date() {
    local f
    for f in dashboard.py index.html style.css app.js pihole.crt; do same "$source/$f" "$program/$f" || return 1; done
    same "$source/dashboard.service" "$units/dashboard.service" && same "$source/dashboard.socket" "$units/dashboard.socket"
}
private() { [ -e "$1" ] && [ "$(stat -c %a:%u "$1")" = 600:0 ]; }
answers() { curl -fs --max-time 5 "http://$1/status.json" | grep '"cards"' >/dev/null; }

preconditions() {
    local command address
    for command in python3 curl ss ip; do result "$(yes_if command -v "$command")" "the command $command is here"; done
    result "$(yes_if has_yaml)" "Python can read Gatus's settings (package python3-yaml)"
    result "$(yes_if test -r "$etc/gatus/config.yaml")" "Gatus is installed (setup/gatus.sh)"
    for address in "${addresses[@]}"; do
        result "$(yes_if has_address "${address%:*}")" "this machine has the address ${address%:*}"
        result "$(yes_if free_or_ours "$address")" "$address is free, or held by our dashboard"
    done
}
works() {
    local address
    result "$(yes_if up_to_date)" "what is installed is what is in this folder"
    result "$(yes_if private "$keys/pihole-password")" "the file for Pi-hole's app password is there, for root only"
    result "$(yes_if private "$keys/kuma-key")" "and the one for Uptime Kuma's key"
    result "$(yes_if systemctl is-active --quiet dashboard.service)" "the dashboard is running"
    result "$(yes_if systemctl is-enabled --quiet dashboard.service dashboard.socket)" "and starts with the machine"
    for address in "${addresses[@]}"; do result "$(yes_if answers "$address")" "it answers on http://${address%:80}"; done
    [ -s "$keys/pihole-password" ] || echo "note:    without an app password, Pi-hole's own numbers are not shown"
    [ -s "$keys/kuma-key" ] || echo "note:    without a key, Uptime Kuma's monitors are not counted"
}

[ "$(id -u)" -eq 0 ] || fail "this needs sudo"

if [ "$mode" = check ]; then
    preconditions
    if [ -e "$program" ]; then works; else result no "the dashboard is installed"; fi
    echo "Nothing was changed."
    [ "$problems" -eq 0 ] || exit 3
    exit 0
fi

remove() {
    systemctl disable --now dashboard.service dashboard.socket 2>/dev/null || true
    rm -rf "$program" "$keys" "$units/dashboard.service" "$units/dashboard.socket"
    systemctl daemon-reload
    systemctl reset-failed dashboard.service dashboard.socket 2>/dev/null || true
    rmdir "$etc" 2>/dev/null || true
}
if [ "$mode" = undo ]; then
    remove
    echo "Removed, with both keys. Gatus and Uptime Kuma are as they were."
    echo "Now also delete the key in Uptime Kuma, and the app password in Pi-hole if nothing else uses it."
    exit 0
fi

preconditions
[ "$problems" -eq 0 ] || fail "see MISSING above. Nothing was changed"
ask=$new_keys
[ -e "$keys/kuma-key" ] || ask=yes
if [ "$ask" = yes ] && ! { : </dev/tty; } 2>/dev/null; then
    fail "the two keys have to be typed. Log in to the Pi and run this there"
fi

first_time=yes
if [ -e "$program" ]; then first_time=no; fi
done_well=no
trial=
finish() {
    { stty echo </dev/tty; } 2>/dev/null || true
    [ -z "$trial" ] || rm -rf "$trial"
    [ "$done_well" = no ] || return 0
    if [ "$first_time" = yes ]; then
        echo "It failed. Taking down what this run made." >&2
        remove
    else
        echo "It was here before and is left as it is now. See: journalctl -u dashboard" >&2
    fi
}
trap finish EXIT
trap 'exit 1' INT TERM

if [ "$ask" = yes ]; then
    trial=$(mktemp -d) # Only root can open it.
    get() { # FILE SOURCE PROMPT
        local typed
        while true; do
            # Off before a prompt is shown, so that nothing pasted straight after it can appear.
            stty -echo </dev/tty
            printf '%s (it is not shown; Enter to skip): ' "$3" >/dev/tty
            IFS= read -r typed </dev/tty
            stty echo </dev/tty
            echo >/dev/tty
            (umask 077; printf '%s' "$typed" >"$trial/$1")
            [ -n "$typed" ] || return 0
            # Tried before it is kept. This prints why it doesn't work.
            if CREDENTIALS_DIRECTORY=$trial python3 -I "$source/dashboard.py" --try "$2" >/dev/tty; then return 0; fi
        done
    }
    get pihole-password pihole "Pi-hole's app password"
    get kuma-key kuma "Uptime Kuma's API key"
    install -d -m 755 "$etc"
    install -d -m 700 "$keys"
    install -m 600 "$trial/pihole-password" "$trial/kuma-key" "$keys/"
fi

install -d -m 755 "$program"
install -m 644 "$source"/{dashboard.py,index.html,style.css,app.js,pihole.crt} "$program/"
install -m 644 "$source/dashboard.service" "$source/dashboard.socket" "$units/"
systemctl daemon-reload
systemctl enable -q dashboard.socket dashboard.service
systemctl stop dashboard.service dashboard.socket
systemctl start dashboard.socket dashboard.service
for _ in $(seq 20); do
    if answers "${addresses[0]}"; then break; fi
    sleep 1
done
works
[ "$problems" -eq 0 ] || fail "not everything is as it should be. Its last lines:
$(journalctl -u dashboard -n 10 --no-pager -o cat)"
done_well=yes
echo
echo "Done. The dashboard: http://${addresses[0]%:80} at home, http://${addresses[1]%:80} or http://raspi with Tailscale on."
