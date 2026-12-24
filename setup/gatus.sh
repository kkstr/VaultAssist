#!/bin/bash
# Installs or updates Gatus (gatus/) and home-watch (home-watch/) on the Pi, and checks that they work. It is safe to run twice.
# Run these on the Pi, logged in to it:
#   sudo bash ~/VaultAssist/setup/gatus.sh                     check only, changes nothing (the default)
#   sudo bash ~/VaultAssist/setup/gatus.sh --apply             install, or bring up to date
#   sudo bash ~/VaultAssist/setup/gatus.sh --apply --new-mail  the same, and ask for the Gmail address and app password again
#   sudo bash ~/VaultAssist/setup/gatus.sh --test-email        have Gatus send one test email
#   sudo bash ~/VaultAssist/setup/gatus.sh --show-report-token  show the token that vault, pve and pve2 report with, to paste there
#   sudo bash ~/VaultAssist/setup/gatus.sh --undo              remove it all, except the list of known devices
#
# The app password is typed at the keyboard and not shown. It and the tokens are only in files that root can read.
# It needs Docker, and doesn't restart it. Uptime Kuma, Tailscale, SSH and the Pi's DNS are not touched.
# Exit status: 0 all is as it should be, 3 something is missing (check only), 1 refused or failed.
set -euo pipefail
export LC_ALL=C
export PATH="$PATH:/usr/local/sbin:/usr/sbin:/sbin"
unset COMPOSE_FILE COMPOSE_PROJECT_NAME COMPOSE_PROFILES
umask 022

# The same two addresses are in gatus/compose.yaml.
export PI_HOME_ADDRESS=${PI_HOME_ADDRESS:-192.168.0.221}
export PI_TAILSCALE_ADDRESS=${PI_TAILSCALE_ADDRESS:-100.98.174.6}
port=3002
addresses=(127.0.0.1 "$PI_HOME_ADDRESS" "$PI_TAILSCALE_ADDRESS")

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source=$here/..
etc=/etc/vaultassist
secrets=$etc/gatus.env
pi_token=$etc/pi-token
folder=$etc/gatus
program=/usr/local/bin/home-watch
units=/etc/systemd/system
# Lets Docker open the ports at boot before Tailscale has its address. Without this, the container stays down for good.
sysctl_file=/etc/sysctl.d/60-gatus.conf

fail() { echo "refused: $*" >&2; exit 1; }
usage() { sed -n '3,9s/^# *//p' "$0" >&2; exit 2; }
new_mail=no
case "$#:$*" in
    0:) mode=check ;;
    1:--apply) mode=apply ;;
    "2:--apply --new-mail") mode=apply new_mail=yes ;;
    1:--test-email) mode=email ;;
    1:--show-report-token) mode=token ;;
    1:--undo) mode=undo ;;
    *) usage ;;
esac

problems=0
result() { if [ "$1" = yes ]; then echo "ok:      $2"; else echo "MISSING: $2"; problems=$((problems + 1)); fi; }
yes_if() { if "$@" >/dev/null 2>&1; then echo yes; else echo no; fi; }
compose() { docker compose -f "$folder/compose.yaml" "$@"; }
has_docker() { docker compose version && systemctl is-active --quiet docker; }
exists() { docker container inspect gatus >/dev/null 2>&1; }
ours() { [ "$(docker container inspect -f '{{index .Config.Labels "com.docker.compose.project"}}' gatus 2>/dev/null)" = gatus ]; }
running() { [ "$(docker container inspect -f '{{.State.Running}}' gatus 2>/dev/null)" = true ]; }
has_address() { ip -4 -o address show | grep -F " inet $1/" >/dev/null; }
listening() { # ADDRESS: something listens on our port there, or on all addresses.
    ss -Hltn "sport = :$port" | awk -v a="$1" -v p="$port" '{ l = $4; sub(/%[^:]*:/, ":", l) } l == a":"p || l == "0.0.0.0:"p || l == "*:"p || l == "[::]:"p { f = 1 } END { exit !f }'
}
free_or_ours() { ! listening "$1" || { ours && docker port gatus 8080/tcp | grep -xF "$1:$port" >/dev/null; }; }
enough_disk() { [ "$(df -Pk /var/lib | awk 'NR==2 {print $4}')" -ge 1048576 ]; }
healthy() { curl -fs --max-time 5 "http://$1:$port/health" | grep '"UP"' >/dev/null; }
private() { [ -s "$1" ] && [ "$(stat -c %a:%u "$1")" = 600:0 ]; }
same() { cmp -s "$1" "$2"; }
up_to_date() {
    same "$source/gatus/compose.yaml" "$folder/compose.yaml" && same "$source/gatus/config.yaml" "$folder/config.yaml" &&
        same "$source/home-watch/home-watch.py" "$program" &&
        same "$source/home-watch/home-watch.service" "$units/home-watch.service" &&
        same "$source/home-watch/home-watch.timer" "$units/home-watch.timer"
}
kept_at_boot() { [ "$(cat /proc/sys/net/ipv4/ip_nonlocal_bind)" = 1 ] && [ -s "$sysctl_file" ]; }
watched() { [ "$(systemctl show -p Result --value home-watch.service)" = success ] && [ -s /run/vaultassist/home-watch.json ]; }
kuma() { docker container inspect -f '{{.Id}} {{.State.StartedAt}}' uptime-kuma 2>/dev/null || true; }

preconditions() {
    local command address
    for command in docker curl ss ip python3 openssl; do result "$(yes_if command -v "$command")" "the command $command is here"; done
    result "$(yes_if has_docker)" "Docker is running, with Compose"
    result "$(yes_if enough_disk)" "at least 1 GB of disk is free"
    result "$(yes_if test -r "$source/gatus/compose.yaml" -a -r "$source/home-watch/home-watch.py")" "gatus/ and home-watch/ are beside setup/"
    if exists; then result "$(yes_if ours)" "the container called gatus is this repository's"; fi
    for address in "${addresses[@]}"; do
        result "$(yes_if has_address "$address")" "this machine has the address $address"
        result "$(yes_if free_or_ours "$address")" "port $port on $address is free, or held by our Gatus"
    done
}
works() {
    local address
    result "$(yes_if up_to_date)" "what is installed is what is in this folder"
    result "$(yes_if private "$secrets")" "the mail login and the tokens are there, for root only"
    result "$(yes_if private "$pi_token")" "and the token for home-watch"
    result "$(yes_if running)" "Gatus is running"
    for address in "${addresses[@]}"; do result "$(yes_if healthy "$address")" "and answers on http://$address:$port"; done
    result "$(yes_if kept_at_boot)" "it can start at boot before Tailscale has its address"
    result "$(yes_if systemctl is-active --quiet home-watch.timer)" "home-watch runs every 5 minutes"
    result "$(yes_if watched)" "and its last round went well"
    if grep -q cgroup_disable=memory /proc/cmdline; then
        echo "note:    this kernel starts without memory limits for containers. Gatus is held by its own limit instead"
    fi
}

[ "$(id -u)" -eq 0 ] || fail "this needs sudo, also for the check, because Docker does"

case $mode in
    check)
        preconditions
        if [ -e "$folder" ]; then works; else result no "Gatus is installed"; fi
        echo "Nothing was changed."
        [ "$problems" -eq 0 ] || exit 3
        exit 0
        ;;
    token)
        [ -s "$secrets" ] || fail "it isn't installed yet"
        { : >/dev/tty; } 2>/dev/null || fail "this needs a terminal. Log in to the Pi and run it there"
        { sed -n 's/^DELL_TOKEN=/The token for the reports:  /p' "$secrets"; echo "It can only report the health of vault, pve and pve2, and the backups."; } >/dev/tty
        exit 0
        ;;
    email)
        [ -s "$pi_token" ] || fail "it isn't installed yet"
        push() { # The token goes in on standard input, so it is not on a command line.
            sed 's/^/Authorization: Bearer /' "$pi_token" |
                curl -fsS --max-time 60 -X POST -H @- "http://127.0.0.1:$port/api/v1/endpoints/_test/external?success=$1"
        }
        since=$(date +%s)
        push false
        sleep 1
        push true
        if docker logs --since "$since" gatus 2>&1 | grep -F 'Failed to send an alert' | grep -F 'key=_test'; then
            fail "Gatus could not send it. See the line above"
        fi
        echo "Sent. An email called \"Test: Alert triggered\" should arrive. Look in spam too."
        # What the running Gatus uses. On the terminal only, so that the address doesn't land in logs.
        sent_to=$(docker container inspect -f '{{range .Config.Env}}{{println .}}{{end}}' gatus | sed -n 's/^ALERT_TO=//p')
        { echo "It went to: $sent_to" >/dev/tty; } 2>/dev/null || true
        exit 0
        ;;
esac

remove() {
    systemctl disable --now home-watch.timer 2>/dev/null || true
    systemctl stop home-watch.service 2>/dev/null || true
    if [ -e "$folder/compose.yaml" ] && [ -e "$secrets" ]; then compose down || true; elif ours; then docker rm -f gatus >/dev/null; fi
    rm -rf "$folder" "$secrets" "$pi_token" "$program" "$units/home-watch.service" "$units/home-watch.timer" /run/vaultassist
    systemctl daemon-reload
    if [ -e "$sysctl_file" ]; then
        rm -f "$sysctl_file"
        # Only if nothing else asks for it.
        if ! grep -rqsE '^[^#]*ip_nonlocal_bind *= *1' /etc/sysctl.conf /etc/sysctl.d /usr/lib/sysctl.d /run/sysctl.d; then
            sysctl -qw net.ipv4.ip_nonlocal_bind=0
        fi
    fi
    rmdir "$etc" 2>/dev/null || true
}
if [ "$mode" = undo ]; then
    remove
    echo "Removed. The image stays (sudo docker image prune -a removes unused ones), and so does the list of known devices."
    echo "To delete that too: sudo rm -r /var/lib/vaultassist"
    exit 0
fi

preconditions
[ "$problems" -eq 0 ] || fail "see MISSING above. Nothing was changed"
ask=$new_mail
[ -s "$secrets" ] || ask=yes
if [ "$ask" = yes ] && ! { : </dev/tty; } 2>/dev/null; then
    fail "the Gmail app password has to be typed. Log in to the Pi and run this there"
fi
kuma_before=$(kuma)
resolv_before=$(cat /etc/resolv.conf)
tailscale_before=$(systemctl is-active tailscaled || true)

# Downloaded first: if this fails, nothing has been changed. A running Gatus stays.
image=$(sed -n 's/^ *image: //p' "$source/gatus/compose.yaml")
docker image inspect "$image" >/dev/null 2>&1 || docker pull -q "$image" >/dev/null || fail "the image could not be downloaded. Nothing was changed"

first_time=yes
if [ -e "$folder" ]; then first_time=no; fi
done_well=no
finish() {
    { stty echo </dev/tty; } 2>/dev/null || true
    rm -f "$secrets.new"
    [ "$done_well" = no ] || return 0
    if [ "$first_time" = yes ]; then
        echo "It failed. Taking down what this run made." >&2
        remove >&2
    else
        echo "It was here before and is left as it is now. See: sudo docker logs gatus" >&2
    fi
}
trap finish EXIT
trap 'exit 1' INT TERM

install -d -m 755 "$etc"
if [ "$ask" = yes ]; then
    say() { printf '%s' "$*" >/dev/tty; }
    while true; do
        say "Gmail address that sends the alerts: "
        IFS= read -r mail </dev/tty
        # Off before a prompt is shown, so that nothing pasted straight after it can appear.
        stty -echo </dev/tty
        say "Its app password (16 letters, from Dashlane; it is not shown): "
        IFS= read -r password </dev/tty
        stty echo </dev/tty
        echo >/dev/tty
        password=${password// /}
        address='^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$'
        # Another address than the sender's is shown back, because a mistyped one sends the alerts to a stranger.
        while true; do
            say "Address that gets the alerts (Enter for the same one): "
            IFS= read -r to </dev/tty
            to=${to:-$mail}
            if [ "${to,,}" = "${mail,,}" ] || ! [[ $to =~ $address ]]; then break; fi
            say "The alerts will go to $to, not to the sender. Is that right? (y/N): "
            IFS= read -r sure </dev/tty
            case $sure in y | Y | yes) break ;; esac
        done
        if ! [[ $mail =~ $address && $to =~ $address ]]; then echo "That is not an email address." >/dev/tty; continue; fi
        if ! [[ $password =~ ^[a-z]{16}$ ]]; then echo "An app password is 16 small letters. This is not k's normal password." >/dev/tty; continue; fi
        # Signs in to Gmail and sends nothing.
        if printf '%s\n%s\n' "$mail" "$password" | python3 -I -c '
import smtplib, ssl, sys
mail, password = sys.stdin.read().split()
try:
    with smtplib.SMTP_SSL("smtp.gmail.com", 465, timeout=20, context=ssl.create_default_context()) as s:
        s.login(mail, password)
except smtplib.SMTPAuthenticationError:
    sys.exit("Gmail refused this address and app password.")
except OSError as e:
    sys.exit(f"Gmail could not be reached: {e}")' 2>/dev/tty; then break; fi
    done
    old_token() { sed -n "s/^$1=//p" "$secrets" 2>/dev/null || true; }
    dell=$(old_token DELL_TOKEN) pi=$(old_token PI_TOKEN)
    (
        umask 077
        printf '# Made by VaultAssist/setup/gatus.sh. Secret.\nGMAIL_ADDRESS=%s\nGMAIL_APP_PASSWORD=%s\nALERT_TO=%s\nDELL_TOKEN=%s\nPI_TOKEN=%s\n' \
            "$mail" "$password" "$to" "${dell:-$(openssl rand -hex 24)}" "${pi:-$(openssl rand -hex 24)}" >"$secrets.new"
    )
    mv "$secrets.new" "$secrets"
    unset mail password to sure dell pi
fi
chown root:root "$secrets"
chmod 600 "$secrets"
(umask 077; sed -n 's/^PI_TOKEN=//p' "$secrets" >"$pi_token")

recreate=$ask
if ! same "$source/gatus/config.yaml" "$folder/config.yaml"; then recreate=yes; fi
install -d -m 755 "$folder"
install -m 644 "$source/gatus/compose.yaml" "$source/gatus/config.yaml" "$folder/"
install -m 755 "$source/home-watch/home-watch.py" "$program"
install -m 644 "$source/home-watch/home-watch.service" "$source/home-watch/home-watch.timer" "$units/"
printf '# Written by VaultAssist/setup/gatus.sh, so that Gatus can start before Tailscale has its address.\nnet.ipv4.ip_nonlocal_bind = 1\n' >"$sysctl_file"
sysctl -qp "$sysctl_file"
systemctl daemon-reload

if [ "$recreate" = yes ]; then compose up -d --quiet-pull --force-recreate; else compose up -d --quiet-pull; fi
echo "Waiting for Gatus."
for _ in $(seq 60); do
    if healthy 127.0.0.1; then break; fi
    sleep 1
done
systemctl enable -q --now home-watch.timer
# home-watch asks Gatus about the internet, so wait for that check.
for _ in $(seq 30); do
    if curl -fs --max-time 5 -o /dev/null "http://127.0.0.1:$port/api/v1/endpoints/_modem/statuses"; then break; fi
    sleep 1
done
echo "Looking who is on the home network."
systemctl start home-watch.service || journalctl -u home-watch.service -n 5 --no-pager -o cat >&2

works
result "$(yes_if test "$(kuma)" = "$kuma_before")" "Uptime Kuma was not touched"
result "$(yes_if test "$(cat /etc/resolv.conf)" = "$resolv_before")" "the Pi's own DNS is unchanged"
result "$(yes_if test "$(systemctl is-active tailscaled || true)" = "$tailscale_before")" "Tailscale is as before"
[ "$problems" -eq 0 ] || fail "not everything is as it should be. Last lines of Gatus's log:
$(docker logs --tail 20 gatus 2>&1)"
done_well=yes
echo
echo "Done. Gatus: http://$PI_HOME_ADDRESS:$port at home, http://$PI_TAILSCALE_ADDRESS:$port over Tailscale."
echo "Now try the email, here on the Pi: sudo bash $0 --test-email"
