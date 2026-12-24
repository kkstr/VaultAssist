#!/bin/bash
# Tests setup/gatus.sh, gatus/ and home-watch/ by running them against stand-ins. Only for GitHub Actions.
# shellcheck disable=SC2024 # The output files are meant to belong to the user who runs the test.
set -Eeuo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=setup/test/world.sh
. "$here/world.sh"
trap 'echo "failed at line $LINENO: $BASH_COMMAND" >&2; sudo docker logs --tail 40 gatus; sudo journalctl -u home-watch --no-pager -o cat | tail -20; grep -h ^Subject "$control"/mail-[0-9]*; tail -5 "$control/stand-ins.log"' ERR
gatus=http://127.0.0.1:3002
work=$(mktemp -d)

in_terminal() { # OUTPUT-FILE SCRIPT ARGUMENTS
    MAIL_USER=$mail_user MAIL_PASSWORD=$mail_password expect "$here/gatus.exp" "${@:2}" >"$1" 2>&1 || { cat "$1"; return 1; }
}
status() { curl -fs "$gatus/api/v1/endpoints/_$1/statuses" | python3 -c 'import json, sys; print(json.load(sys.stdin)["results"][-1]["success"])'; }
is() { [ "$(status "$1")" = "$2" ]; }
nothing_made() {
    fails sudo test -e /etc/vaultassist
    fails test -e /usr/local/bin/home-watch
    fails sudo docker container inspect gatus
    [ "$(cat /proc/sys/net/ipv4/ip_nonlocal_bind)" = 0 ]
}
kuma_state() { sudo docker container inspect -f '{{.Id}} {{.State.StartedAt}}' uptime-kuma; }
look() { sudo systemctl start home-watch; }
count_new() { python3 -c 'import json; print(json.load(open("/run/vaultassist/home-watch.json"))["new"])'; }

step "The made-up home, with Uptime Kuma as on the Pi"
make_world
sudo docker run -d --restart=always -p 3001:3001 -v uptime-kuma:/app/data --name uptime-kuma louislam/uptime-kuma:2 >/dev/null
kuma=$(kuma_state)
copy_for_test "$work/real"
script=$work/real/setup/gatus.sh

step "Checking changes nothing. It refuses a taken port, a missing address, and to run without a terminal"
status=0; sudo bash "$script" || status=$?
[ "$status" = 3 ]
nothing_made
python3 -m http.server 3002 --bind "$home" >/dev/null 2>&1 & taken=$!
until_true 5 curl -fs -o /dev/null "http://$home:3002"
fails in_terminal "$work/out" "$script" --apply
nothing_made
kill $taken
tailscale_down
fails in_terminal "$work/out" "$script" --apply
nothing_made
tailscale_up
fails sudo setsid bash "$script" --apply </dev/null
nothing_made

step "Install, with a wrong password first, and a mistyped receiver that is refused when it is shown back"
export WRONG=wrongwrongwrongw TO=stranger@example.net SURE=n
in_terminal "$work/installed" "$script" --apply
grep "Gmail refused" "$work/installed"
grep -F "The alerts will go to stranger@example.net" "$work/installed"
sudo grep -qxF "ALERT_TO=$mail_user" /etc/vaultassist/gatus.env
unset WRONG TO SURE
sudo bash "$script"
[ "$(kuma_state)" = "$kuma" ]

step "The config file as it is in the repository: every check passes"
for name in vault pdmlite pdmlite-jobs pi-hole-dns pi-hole-blocking pi-hole-page internet modem pve pve-page pve2 pve2-page nas home-watch; do until_true 30 is $name True; done
[ "$(sudo docker image inspect -f '{{.Architecture}}' "$(sudo docker inspect -f '{{.Image}}' gatus)")" = arm64 ]
sudo ss -Hltnp 'sport = :3002' | awk '{print $4}' | sort | paste -sd' ' | tee "$work/ports"
[ "$(cat "$work/ports")" = "$(printf '%s\n' "$tail:3002" 127.0.0.1:3002 "$home:3002" | sort | paste -sd' ')" ]
sudo docker top gatus -o pid,uid,rss,args

step "Nothing secret is in the output, the process list or Gatus's log"
sudo cat /etc/vaultassist/pi-token >"$work/token"
dell_token=$(sudo sed -n 's/^DELL_TOKEN=//p' /etc/vaultassist/gatus.env)
printf '%s\n' "$mail_password" "$dell_token" "$(cat "$work/token")" >"$work/secrets"
sudo docker logs gatus >"$work/log" 2>&1
ps -eo args >"$work/ps"
fails grep -qFf "$work/secrets" "$work/installed" "$work/log" "$work/ps"
[ "$(sudo stat -c %a /etc/vaultassist/gatus.env)" = 600 ]
fails sudo -u nobody cat /etc/vaultassist/pi-token

step "Again: nothing is asked and nothing restarts"
before=$(sudo docker inspect -f '{{.State.StartedAt}}' gatus)
sudo setsid bash "$script" --apply </dev/null
[ "$(sudo docker inspect -f '{{.State.StartedAt}}' gatus)" = "$before" ]

step "The test email"
sudo bash "$script" --test-email
until_true 5 mailed "Test: Alert triggered" 1
grep -h "only a test" "$control"/mail-[0-9]*
behave mail refuse
fails sudo bash "$script" --test-email
behave mail ok

step "Another receiver, confirmed. The test email names it on the terminal, and nowhere else"
export TO=someone@example.net SURE=y
in_terminal "$work/changed" "$script" --apply --new-mail
unset TO SURE
grep -F "The alerts will go to someone@example.net" "$work/changed"
sudo grep -qxF "ALERT_TO=someone@example.net" /etc/vaultassist/gatus.env
rm -f "$control"/mail-[0-9]*
in_terminal "$work/tested" "$script" --test-email
grep -F "It went to: someone@example.net" "$work/tested"
until_true 5 mailed "Test: Alert triggered" 1
grep -h '^To: ' "$control"/mail-[0-9]* | grep -F someone@example.net
sudo setsid bash "$script" --test-email </dev/null >"$work/silent" 2>&1
grep -q "^Sent" "$work/silent"
fails grep -F -e someone@example.net -e "It went to" "$work/silent"

step "An update: a copy that checks every 3 seconds, so that this test doesn't take hours. The limits stay"
copy_for_test "$work/fast"
sed -i 's/interval: 60s/interval: 3s/; s/interval: 5m/interval: 3s/; s/interval: 20m/interval: 20s/' "$work/fast/gatus/config.yaml"
sed -i 's/^OUTAGE = 150/OUTAGE = 5/' "$work/fast/home-watch/home-watch.py"
script=$work/fast/setup/gatus.sh
sudo setsid bash "$script" --apply </dev/null
sudo systemctl stop home-watch.timer # From here on, each round is started by hand.
for name in vault pdmlite pdmlite-jobs pi-hole-dns pi-hole-blocking pi-hole-page internet modem; do until_true 20 is $name True; done

step "The Dell's pushes. Its token opens nothing else"
push() { # KEY QUERY, the way the Dell does it
    printf 'Authorization: Bearer %s\n' "$dell_token" |
        world curl -fsS --max-time 20 -X POST -H @- "http://$tail:3002/api/v1/endpoints/$1/external?$2"
}
push _vault-health "success=true"
is vault-health True
fails push _new-devices "success=false"
fails push _home-watch "success=true"
dell_token=wrong fails push _vault-health "success=true"
push _vault-health "success=false&error=disk%20almost%20full"
until_true 5 mailed "vault health: Alert triggered" 1
push _vault-health "success=true"
until_true 5 mailed "vault health: Alert resolved" 1
push _pve-health "success=false&error=8%20of%209%20drives%20left"
until_true 5 mailed "pve health: Alert triggered" 1
push _pve-health "success=true"
until_true 5 mailed "pve health: Alert resolved" 1
push _pve-case "success=false&error=case%20opened%201%20time(s)"
until_true 5 mailed "pve case: Alert triggered" 1
echo "opened again while that alarm is on: it ends and starts at once, and sends an email again"
push _pve-case "success=false&error=case%20opened%202%20time(s)"
mailed "pve case: Alert triggered" 1
push _pve-case "success=true"
push _pve-case "success=false&error=case%20opened%202%20time(s)"
until_true 5 mailed "pve case: Alert triggered" 2
push _pve-case "success=true"
until_true 5 mailed "pve case: Alert resolved" 2
push _pve2-health "success=false&error=not%20running%3A%20110"
until_true 5 mailed "pve2 health: Alert triggered" 1
mailed "pve health: Alert triggered" 1
push _pve2-health "success=true"
until_true 5 mailed "pve2 health: Alert resolved" 1
echo "and silence is noticed"
until_true 50 mailed "vault health: Alert triggered" 2
curl -fs "$gatus/api/v1/endpoints/_vault-health/statuses" | grep -o 'no update received[^"]*' | tail -1
push _vault-health "success=true"
fails curl -fs "$gatus/api/v1/endpoints/_vault-backup/statuses"
echo "what pve reads before it ends the alarm about its case: the last 8 results of the internet check"
eight() {
    world curl -fsS "http://$tail:3002/api/v1/endpoints/_internet/statuses?page=1&pageSize=8" | sed 's/"events".*//' >"$work/internet"
    [ "$(grep -o '"duration"' "$work/internet" | wc -l)" = 8 ]
}
until_true 40 eight
grep -q '"success":true' "$work/internet"

step "Each thing down, wrong or slow sends one email, and one when it is back"
one_email() { # EMAIL-NAME
    until_true 60 mailed "$1: Alert triggered" 1
    sleep 8
    mailed "$1: Alert triggered" 1
}
back() { until_true 30 mailed "$1: Alert resolved" 1; }
down 192.168.0.110 tcp 22; one_email vault; up 192.168.0.110 tcp 22; back vault
down 192.168.0.10 tcp 22; one_email pve; mailed "vault: Alert triggered" 1; up 192.168.0.10 tcp 22; back pve
down 192.168.0.11 tcp 22; one_email "pve2"; mailed "pve: Alert triggered" 1; up 192.168.0.11 tcp 22; back "pve2"
down 192.168.0.15 tcp 445; one_email nas; up 192.168.0.15 tcp 445; back nas
down 192.168.0.13 udp 53; one_email "Pi-hole DNS"; up 192.168.0.13 udp 53; back "Pi-hole DNS"
until_true 60 is pi-hole-blocking True
# That was long enough for the blocking check too, at this speed.
rm -f "$control"/mail-[0-9]*
for wrong in nonsense error slow; do
    behave vault $wrong; one_email PDMLite; behave vault ok; back PDMLite
    rm -f "$control"/mail-[0-9]*
done
behave dns nonsense; one_email "Pi-hole DNS"; behave dns ok; back "Pi-hole DNS"
until_true 60 is pi-hole-blocking True; sleep 5
rm -f "$control"/mail-[0-9]*
behave blocking off; one_email "Pi-hole blocking"; mailed "Pi-hole DNS: Alert triggered" 0; behave blocking ok; back "Pi-hole blocking"
behave pihole-page nonsense
behave modem slow
sleep 3
behave pihole-page ok
behave modem ok
sleep 5
rm -f "$control"/mail-[0-9]*

step "The internet goes away, and the Dell with it. The modem still answers. Nothing can be sent"
look
down 1.1.1.1 tcp 443; down 203.0.113.25 tcp 465; down 192.168.0.110 tcp 22
until_true 60 is internet False
until_true 60 is vault False
sleep 45
[ -z "$(find "$control" -name 'mail-[0-9]*')" ]
look
echo "Back. The Dell's email comes by itself, because the Dell is still down"
up 203.0.113.25 tcp 465; up 1.1.1.1 tcp 443
until_true 60 is internet True
until_true 90 mailed "vault: Alert triggered" 1
mailed "Internet outage: Alert triggered" 0
echo "and home-watch reports the outage, once"
look
until_true 5 mailed "Internet outage: Alert triggered" 1
for _ in 1 2 3 4; do look; done
mailed "Internet outage: Alert triggered" 1
sudo home-watch | tee "$work/shown"
grep -q "min, the modem answered$" "$work/shown"
up 192.168.0.110 tcp 22
back vault

step "A second outage, with the modem: a second email"
down 1.1.1.1 tcp 443; down 192.168.0.1 tcp 80
until_true 60 is internet False; until_true 60 is modem False
sleep 25
up 1.1.1.1 tcp 443; up 192.168.0.1 tcp 80
until_true 60 is internet True
look
until_true 5 mailed "Internet outage: Alert triggered" 2
for _ in 1 2 3; do look; done
mailed "Internet outage: Alert triggered" 2
sudo home-watch | grep "the modem did not answer either"

step "New devices. In the first day everything is learnt"
[ "$(count_new)" = 0 ]
join tv 192.168.0.30 00:00:5e:00:53:30
until_true 10 ping -c1 -W1 192.168.0.30
look
[ "$(count_new)" = 0 ]
sudo sed -i 's/"learning_until": [0-9]*/"learning_until": 1/' /var/lib/vaultassist/home-watch.json
look; look
[ "$(count_new)" = 0 ]
echo "One with a fixed address: seen twice, then one email"
join printer 192.168.0.31 00:00:5e:00:53:31
until_true 10 ping -c1 -W1 192.168.0.31
look
[ "$(count_new)" = 0 ]
look
[ "$(count_new)" = 1 ]
until_true 5 mailed "New devices: Alert triggered" 1
for _ in 1 2 3 4 5; do look; done
mailed "New devices: Alert triggered" 1
echo "A phone with a made-up address: one email. A second one the same day: only counted"
join phone 192.168.0.32 02:00:5e:00:53:32
until_true 10 ping -c1 -W1 192.168.0.32
for _ in 1 2 3 4 5 6; do look; done
mailed "New devices: Alert triggered" 2
join phone2 192.168.0.33 02:00:5e:00:53:33
until_true 10 ping -c1 -W1 192.168.0.33
for _ in 1 2 3 4 5 6; do look; done
mailed "New devices: Alert triggered" 2
[ "$(count_new)" = 3 ]
sudo home-watch
number=$(sudo home-watch | awk '/00:00:5e:00:53:31/ { print $1 }')
sudo home-watch name "$number" "Printer"
[ "$(count_new)" = 2 ]
sudo home-watch all | grep Printer
sudo home-watch accept
[ "$(count_new)" = 0 ]
fails sudo home-watch accept 99
fails sudo home-watch nonsense
echo "Nothing about a device is where others can read it"
fails grep -qi '00:00:5e' /run/vaultassist/home-watch.json
fails cat /var/lib/vaultassist/home-watch.json
fails sudo -u nobody home-watch
curl -fs "$gatus/api/v1/endpoints/_new-devices/statuses" >"$work/page"
fails grep -qE '5e:00|192\.168' "$work/page"

step "A new device while the internet is down waits for it"
down 1.1.1.1 tcp 443; down 203.0.113.25 tcp 465
until_true 60 is internet False
join speaker 192.168.0.34 00:00:5e:00:53:34
until_true 10 ping -c1 -W1 192.168.0.34
look; look; look
mailed "New devices: Alert triggered" 2
up 1.1.1.1 tcp 443; up 203.0.113.25 tcp 465
until_true 60 is internet True
look
until_true 5 mailed "New devices: Alert triggered" 3

step "Gatus stopped, and the home network gone: home-watch says so, and the count stays right"
sudo docker stop gatus >/dev/null
fails look
sudo journalctl -u home-watch -n 3 --no-pager -o cat
[ "$(count_new)" = 1 ]
status=0; sudo bash "$script" || status=$?
[ "$status" = 3 ]
sudo docker start gatus >/dev/null
sudo ip link set home0 down
fails look
sudo ip link set home0 up
sudo ip address replace "$home/24" dev home0
for address in 100.109.203.88 1.1.1.1 203.0.113.25; do sudo ip route replace "$address/32" via 192.168.0.1 dev home0; done

step "Docker starts before Tailscale has its address, as at boot"
tailscale_down
sudo systemctl restart docker
until_true 60 curl -fs -o /dev/null "$gatus/health"
fails curl -fs --max-time 3 -o /dev/null "http://$tail:3002/health"
tailscale_up
until_true 20 world curl -fs --max-time 3 -o /dev/null "http://$tail:3002/health"
until_true 60 curl -fs -o /dev/null http://127.0.0.1:3001
kuma=$(kuma_state)

step "Remove it: the known devices stay, and so does Kuma"
sudo bash "$script" --undo
nothing_made
sudo test -s /var/lib/vaultassist/home-watch.json
[ "$(kuma_state)" = "$kuma" ]
[ -z "$(sudo ss -Hltn 'sport = :3002')" ]
sudo bash "$script" --undo
nothing_made

step "Install once more: the devices are still known"
in_terminal "$work/again" "$work/real/setup/gatus.sh" --apply
sudo home-watch all | grep Printer

echo; echo "ALL PASSED"
