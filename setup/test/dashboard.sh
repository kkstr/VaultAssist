#!/bin/bash
# Tests setup/dashboard.sh and dashboard/ by running them, with the real Gatus, Uptime Kuma and Pi-hole and with stand-ins
# that misbehave, and looks at the page in a real browser. Only for GitHub Actions. Screenshots go to the folder SHOTS.
# dashboard.sh sources | keys: two halves, so that they can run side by side.
# shellcheck disable=SC2024 # The output files are meant to belong to the user who runs the test.
set -Eeuo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=setup/test/world.sh
. "$here/world.sh"
trap 'echo "failed at line $LINENO: $BASH_COMMAND" >&2; curl -s "http://$home/status.json" | jq . | head -150; sudo journalctl -u dashboard --no-pager -o cat | tail -30; sudo docker logs --tail 10 gatus' ERR
SHOTS=${SHOTS:-$(mktemp -d)}
part=$1 # "sources": everything that can go wrong with them. "keys": other keys, a real Pi-hole, and removing it.
echo 'max-time = 15' >~/.curlrc
work=$(mktemp -d)
page=http://$home

status() { curl -fs --max-time 5 "$page/status.json"; }
is() { status | jq -e "$1" >/dev/null; } # JQ-EXPRESSION
verdict() { is ".state == \"$1\""; }
wrong() { is ".wrong[] | select(.text | test(\"$1\")) | .state == \"$2\""; } # TEXT STATE
line() { is "[.cards[] | select(.title == \"$1\") | .lines[] | select(.name == \"$2\")][0] | $3"; } # CARD NAME EXPRESSION
within() { until_true "$@"; }
fine_again() { within 60 verdict ok; }
case_of() { # NAME TEXT STATE
    within 60 wrong "$2" "$3"
    fails verdict ok
    [ "$(curl -s -o /dev/null -w '%{time_total}' "$page/status.json" | cut -d. -f1)" = 0 ]
    line "This Pi" Temperature '.state != "unsure"'
    echo "  $1: $(status | jq -c '[.text, (.wrong[] | .text + " (" + .state + ")")]')"
}
# The browser, at phone and desktop width, light and dark. It fails on any error or request elsewhere.
look() { node "$here/dashboard-look.mjs" "$page" "$SHOTS" "$@"; }
install_dashboard() { # OUTPUT-FILE SCRIPT ARGUMENTS
    PIHOLE=$pihole_password KUMA=$kuma_key expect "$here/dashboard.exp" "${@:2}" >"$1" 2>&1 || { cat "$1"; return 1; }
}
new_kuma() { # up|down: a fresh one, so that its monitors are known
    sudo docker rm -fv uptime-kuma >/dev/null 2>&1 || true
    sudo docker volume rm uptime-kuma >/dev/null 2>&1 || true
    sudo docker run -d --restart=always -p 3001:3001 -v uptime-kuma:/app/data -e UPTIME_KUMA_DB_TYPE=sqlite --name uptime-kuma louislam/uptime-kuma:2 >/dev/null
    within 90 curl -fs -o /dev/null http://127.0.0.1:3001/
    kuma_key=$(sudo docker exec -i -w /app uptime-kuma node - "$(openssl rand -hex 6)" "Aa1-$(openssl rand -hex 12)" "$1" <"$here/kuma-setup.js" | tail -1)
    [ -n "$kuma_key" ]
}

step "The made-up home, Gatus as on the Pi, a real Uptime Kuma"
make_world
new_kuma up
sudo mkdir -p /run/systemd/timesync
sudo touch /run/systemd/timesync/synchronized
copy_for_test "$work/copy"
# Checks every 3 seconds, so that this doesn't take hours. The limits stay.
sed -i 's/interval: 60s/interval: 3s/; s/interval: 5m/interval: 3s/' "$work/copy/gatus/config.yaml"
sed -i -E 's/^(        "[a-z-]+": Source\("[^"]+"), [0-9]+,/\1, 2,/' "$work/copy/dashboard/dashboard.py"
[ "$(grep -c ', 2, ' "$work/copy/dashboard/dashboard.py")" = 5 ]
# This machine has no thermometer.
sed -i 's|^HEAT = .*|HEAT = "/run/heat"|' "$work/copy/dashboard/dashboard.py"
echo 48200 | sudo tee /run/heat >/dev/null
script=$work/copy/setup/dashboard.sh
pihole_password=$(openssl rand -base64 32)
echo "$pihole_password" >"$control/pihole-password"

step "Checking changes nothing, and it wants Gatus first"
code=0; sudo bash "$script" || code=$?
[ "$code" = 3 ]
fails install_dashboard "$work/out" "$script" --apply
fails test -e /usr/local/lib/vaultassist-dashboard
MAIL_USER=$mail_user MAIL_PASSWORD=$mail_password expect "$here/gatus.exp" "$work/copy/setup/gatus.sh" --apply >"$work/gatus" || { cat "$work/gatus"; false; }
fails sudo setsid bash "$script" --apply </dev/null
fails sudo test -e /etc/vaultassist/dashboard

step "Install, with a wrong password first"
WRONG=wrong install_dashboard "$work/installed" "$script" --apply
grep "Pi-hole refuses the dashboard's password" "$work/installed"
sudo bash "$script"
[ "$(sudo ss -Hltn 'sport = :80' | awk '{print $4}' | sort | paste -sd' ')" = "$tail:80 $home:80" ]
dell_token=$(sudo sed -n 's/^DELL_TOKEN=//p' /etc/vaultassist/gatus.env)
says() {
    printf 'Authorization: Bearer %s\n' "$dell_token" |
        world curl -fsS --max-time 20 -X POST -H @- "http://$tail:3002/api/v1/endpoints/$1/external?$2"
}
dell_says() { says _dell-health "$1"; says _proxmox-health "success=true"; says _proxmox-2-health "success=true"; }

step "The Dell has said nothing yet: that is not healthy"
within 20 wrong "Dell health: nothing heard yet" unsure
verdict unsure
dell_says "success=true"

step "All good"
fine_again
status | jq .
line "Uptime Kuma" Monitors '.value == "1 of 1 fine"'
line Pi-hole "Lookups, last 24 hours" '.value == "4,321"'
line Pi-hole Blocking '.value == "On" and .age != null'
line Backups "Nightly backup" '.value == "Not connected yet" and .state == "plain"'
is '[.cards[].lines[] | select(.age == null)] | length == 1' # Every value has its age, except "Not connected yet".
look all-good

if [ "$part" = sources ]; then
step "Each source down, slow or talking nonsense. The page stays quick and the others stay"
down 100.109.203.88 tcp 7300; case_of "vault down" "The vault does not answer" problem; look vault-down
sleep 10; wrong "The vault does not answer" problem; is '.wrong[0].since >= 10'
up 100.109.203.88 tcp 7300; fine_again
for how in slow nonsense error; do behave vault $how; case_of "vault $how" "The vault does not answer" problem; behave vault ok; fine_again; done
down 192.168.0.110 tcp 22; case_of "Dell down" "The vault's machine does not answer" problem; up 192.168.0.110 tcp 22; fine_again
down 192.168.0.13 udp 53; case_of "lookups down" "does not answer lookups" problem; up 192.168.0.13 udp 53; fine_again
behave blocking off; case_of "ads not blocked" "does not block ads" problem; behave blocking ok; fine_again
down 192.168.0.1 tcp 80; case_of "modem down" "The modem does not answer" problem; up 192.168.0.1 tcp 80; fine_again
dell_says "success=false&error=%3Cb%3Edisk%20almost%20full%3C%2Fb%3E"
case_of "Dell reports" "The vault's machine reports a problem" problem
line "Vault's machine" "Its own report" '.note == "<b>disk almost full</b>"'
look dell-problem
dell_says "success=true"; fine_again

down 192.168.0.10 tcp 22; case_of "Proxmox down" "The Proxmox server does not answer" problem; up 192.168.0.10 tcp 22; fine_again
says _proxmox-health "success=false&error=8%20of%209%20drives%20left"
case_of "Proxmox reports" "The Proxmox server reports a problem" problem
line "Proxmox server" "Its own report" '.note == "8 of 9 drives left"'
dell_says "success=true"; fine_again
down 192.168.0.11 tcp 22; case_of "Proxmox 2 down" "The second Proxmox server does not answer" problem; up 192.168.0.11 tcp 22; fine_again
says _proxmox-2-health "success=false&error=not%20running%3A%20110"
case_of "Proxmox 2 reports" "The second Proxmox server reports a problem" problem
dell_says "success=true"; fine_again

echo "Pi-hole's numbers"
down 192.168.0.13 tcp 443; case_of "Pi-hole page down" "Pi-hole does not answer" unsure
line Pi-hole Blocking '.state == "unsure"'
up 192.168.0.13 tcp 443; fine_again
echo "Another machine in Pi-hole's place, with a certificate of its own, never gets the password"
sudo rm -f "$control/pihole-tries"
sudo cp "$control/mail.crt" /usr/local/lib/vaultassist-dashboard/pihole.crt
sudo systemctl restart dashboard; case_of "unknown certificate" "Pi-hole does not answer" unsure
fails test -e "$control/pihole-tries"
sudo cp "$control/pihole.crt" /usr/local/lib/vaultassist-dashboard/pihole.crt
sudo systemctl restart dashboard; fine_again
for how in slow nonsense; do
    behave pihole-api $how
    case_of "Pi-hole $how" "Pi-hole (does not answer|gives an answer that makes no sense)" unsure
    line Pi-hole "Lookups, last 24 hours" '.state == "unsure"'
    behave pihole-api ok; fine_again
done
fails is '[.. | strings | select(test("many"))] | length > 0'
behave pihole-api off; case_of "blocking switched off" "Blocking is switched off" problem; behave pihole-api ok; fine_again
sudo rm -f "$control/pihole-tries"
behave pihole-api refuse; case_of "password no longer right" "refuses the dashboard's password" unsure
sleep 15
[ "$(wc -c <"$control/pihole-tries")" = 1 ] # It doesn't keep trying, which would lock out k.
behave pihole-api ok; sudo systemctl restart dashboard; fine_again

echo "Uptime Kuma"
sudo docker stop -t 1 uptime-kuma >/dev/null; case_of "Kuma down" "Uptime Kuma does not answer" unsure; sudo docker start uptime-kuma >/dev/null; fine_again
sudo docker pause uptime-kuma >/dev/null; case_of "Kuma hangs" "Uptime Kuma (does not answer|takes too long)" unsure; sudo docker unpause uptime-kuma >/dev/null; fine_again

echo "The Pi itself"
echo 82000 | sudo tee /run/heat >/dev/null; within 20 wrong "The Pi is too hot" problem
sudo rm /run/heat; within 20 line "This Pi" Temperature '.value == "Not known"'; fails verdict ok
echo 48200 | sudo tee /run/heat >/dev/null; fine_again

echo "home-watch"
sudo cp -p /run/vaultassist/home-watch.json "$work/home-watch.json"
change() { sudo python3 -c '
import json, sys
path = "/run/vaultassist/home-watch.json"
found = json.load(open(path)); exec(sys.argv[1]); json.dump(found, open(path, "w"))' "$1"; }
sudo systemctl stop home-watch.timer
change 'found["at"] -= 4000'; case_of "home-watch old" "home-watch has not run for a while" unsure
line "New devices" "Not accepted yet" '.state == "unsure" and .age != null'
echo '{"at": "now"' | sudo tee /run/vaultassist/home-watch.json >/dev/null; case_of "home-watch nonsense" "home-watch gives an answer that makes no sense" unsure
sudo cp -p "$work/home-watch.json" /run/vaultassist/home-watch.json
change 'import time; t = int(time.time()); found.update(at=t, new=2, outages=[{"start": t - 9000, "end": t - 8400, "modem": False}, {"start": t - 5000, "end": t - 1400, "modem": True}])'
fine_again # New devices and past outages are news, not a problem.
within 10 line "New devices" "Not accepted yet" '.value == "2"'
line Internet Outage '.value == "60 min, modem too"'
look new-devices-and-outages

step "The internet is down: the page works, and says so"
down 1.1.1.1 tcp 443; case_of "internet down" "The internet is down" problem; line Internet Modem '.value == "Answers"'; look internet-down; up 1.1.1.1 tcp 443; fine_again

step "Gatus down, hanging, and starting afresh"
sudo docker stop -t 1 gatus >/dev/null; case_of "Gatus down" "Gatus does not answer" problem
line Vault Server '.value == "Not known" and .state == "unsure"'
line Backups "Nightly backup" '.state == "unsure"'
look gatus-down
sudo docker start gatus >/dev/null
within 30 wrong "Dell health: nothing heard yet" unsure
dell_says "success=true"; sudo systemctl start home-watch
fine_again
sudo docker pause gatus >/dev/null; case_of "Gatus hangs" "Gatus (does not answer|takes too long)" problem; sudo docker unpause gatus >/dev/null; fine_again

step "The backups become connected, and nothing has come in yet"
sudo sed -i 's/enabled: false/enabled: true/' /etc/vaultassist/gatus/config.yaml
case_of "backup silent" "Nightly backup: nothing heard yet" unsure
sudo sed -i 's/enabled: true/enabled: false/' /etc/vaultassist/gatus/config.yaml
fine_again

step "The clock: not set, two hours ahead, two hours back"
sudo rm /run/systemd/timesync/synchronized; case_of "clock not set" "clock is not set yet" unsure; sudo touch /run/systemd/timesync/synchronized; fine_again
# Only for the dashboard's code, with real answers from the sources: GitHub's machine can't stand a wrong clock.
sudo python3 -B - /usr/local/lib/vaultassist-dashboard <<'PY'
import sys, time
sys.path.insert(0, sys.argv[1])
import dashboard
sources = dashboard.make_sources(dashboard.PiHole())
for source in sources.values():
    source.round()
real = time.time
for shift, state, text in ((0, "ok", ""), (7200, "unsure", "no recent check"), (-7200, "unsure", "in the future")):
    time.time = lambda: real() + shift
    status = dashboard.build(sources, {})
    print(shift, status["state"], [w["text"] for w in status["wrong"]])
    assert status["state"] == state and all(text in w["text"] for w in status["wrong"]) and (not text or len(status["wrong"]) >= 9)
PY

step "Restarts: a crash, no Tailscale address, and both at once as at boot"
sudo systemctl kill -s KILL dashboard; within 20 curl -fs -o /dev/null "$page/status.json"; fine_again
sudo systemctl stop dashboard.service dashboard.socket
tailscale_down
sudo systemctl start dashboard.socket dashboard.service
within 20 curl -fs -o /dev/null "$page/status.json"
fails world curl -fs --max-time 3 -o /dev/null "http://$tail/status.json"
tailscale_up
within 20 world curl -fs --max-time 3 -o /dev/null "http://$tail/status.json"
fine_again

step "It only shows: no changes, no other names, no secrets, nothing private"
for method in POST PUT DELETE; do [ "$(curl -s -o /dev/null -w '%{http_code}' -X $method "$page/status.json")" = 501 ]; done
[ "$(curl -s -o /dev/null -w '%{http_code}' -H 'Host: raspi.example.com' "$page/status.json")" = 403 ]
[ "$(curl -s -o /dev/null -w '%{http_code}' -H 'Host: raspi' "$page/status.json")" = 200 ]
[ "$(curl -s -o /dev/null -w '%{http_code}' --path-as-is "$page/../dashboard.py")" = 404 ]
printf '%s\n' "$pihole_password" "$kuma_key" "$dell_token" "$(sudo cat /etc/vaultassist/pi-token)" "$mail_password" "$mail_user" made-up-session >"$work/secrets"
for file in "" status.json app.js style.css; do curl -fs "$page/$file"; done >"$work/seen"
sudo journalctl --no-pager -u dashboard >"$work/journal"
ps -eo args >"$work/ps"
fails grep -Ff "$work/secrets" "$work/seen" "$work/journal" "$work/ps" "$work/installed"
status >"$work/status"
fails grep -E '([0-9a-f]{2}:){5}|192\.168|example\.com|doubleclick' "$work/status"
fails sudo -u nobody cat /etc/vaultassist/dashboard/kuma-key
systemd-analyze security --no-pager dashboard.service | tail -1
systemctl show -p MemoryCurrent -p TasksCurrent dashboard.service; ps -o rss,vsz,user,args -C python3 | grep dashboard.py
writes=$(sudo cat "/proc/$(systemctl show -p MainPID --value dashboard)/io" | sed -n 's/^write_bytes: //p')
[ "$writes" = 0 ]

step "The page when the Pi goes away under it"
node "$here/dashboard-look.mjs" "$page" "$SHOTS" pi-gone --lose "sudo systemctl stop dashboard.service dashboard.socket"
sudo systemctl start dashboard.socket dashboard.service

else
step "Again: nothing is asked. New keys: Kuma with something down"
sudo setsid bash "$script" --apply </dev/null
fine_again
new_kuma down
case_of "Kuma's key no longer right" "Uptime Kuma refuses the dashboard's key" unsure
install_dashboard "$work/again" "$script" --apply --new-keys
within 60 wrong "Uptime Kuma sees something down" problem
line "Uptime Kuma" Monitors '.value == "1 of 2 fine"'
status >"$work/status"
fails grep "Private name" "$work/status"

step "A real Pi-hole, the version on the Dell, with a real app password"
admin=$(openssl rand -hex 12)
sudo docker run -d --name pihole -p "$home:18080:80" -e "FTLCONF_webserver_api_password=$admin" pihole/pihole:2026.12.0 >/dev/null
real=http://$home:18080/api
within 120 curl -fs -o /dev/null "$real/info/login"
sid=$(curl -fs "$real/auth" -d "{\"password\":\"$admin\"}" | jq -r .session.sid)
made=$(curl -fs -H "X-FTL-SID: $sid" "$real/auth/app")
curl -fs -H "X-FTL-SID: $sid" -X PATCH "$real/config" -d "$(jq '{config: {webserver: {api: {app_pwhash: .app.hash}}}}' <<<"$made")" >/dev/null
pihole_password=$(jq -r .app.password <<<"$made")
behave pihole-api real
new_kuma up
install_dashboard "$work/real" "$script" --apply --new-keys
within 60 line Pi-hole Blocking '.value == "On" and .state == "ok"'
line Pi-hole "Lookups, last 24 hours" '.value | test("^[0-9,]+$")'
fine_again
sid=$(curl -fs "$real/auth" -d "$(jq '{password: .app.password}' <<<"$made")" | jq -r .session.sid)
echo "With the app password, changing a setting answers: $(curl -s -o /dev/null -w '%{http_code}' -H "X-FTL-SID: $sid" -X PATCH "$real/config" -d '{"config":{"dns":{"queryLogging":false}}}')"
echo "and switching blocking off answers: $(curl -s -o /dev/null -w '%{http_code}' -H "X-FTL-SID: $sid" "$real/dns/blocking" -d '{"blocking":false}')"
echo "The dashboard's answer to that:"
within 60 wrong "Blocking is switched off" problem
sudo docker restart pihole >/dev/null
within 90 line Pi-hole Blocking '.state != "unsure"'
sudo docker rm -fv pihole >/dev/null

step "Without any key"
sudo bash "$script" --undo
pihole_password='' kuma_key='' install_dashboard "$work/without" "$script" --apply
behave pihole-api ok
fine_again
line Pi-hole "Blocking and numbers" '.value == "Not set up"'
line "Uptime Kuma" "Uptime Kuma" '.value == "Answers"'

step "Remove it: Gatus and Kuma stay"
sudo bash "$script" --undo
fails curl -s --max-time 3 -o /dev/null "$page"
fails sudo test -e /etc/vaultassist/dashboard
fails test -e /usr/local/lib/vaultassist-dashboard
curl -fs -o /dev/null http://127.0.0.1:3002/health
curl -fs -o /dev/null http://127.0.0.1:3001/
sudo bash "$script" --undo
sudo systemctl start home-watch.timer
sudo bash "$work/copy/setup/gatus.sh"
fi

echo; echo "ALL PASSED"
