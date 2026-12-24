# shellcheck shell=bash
# A made-up home for the tests: the Pi's own addresses on this machine, and everything else in the namespace "world".
# Read in by the other tests here. Only for GitHub Actions, on a machine that is thrown away afterwards.
[ "${GITHUB_ACTIONS-}" = true ] || { echo "this changes the machine; it is only for GitHub Actions" >&2; exit 1; }
home=192.168.0.221
tail=100.98.174.6
control=$(mktemp -d)
test_folder=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

step() { echo; echo "== $*"; }
fails() { if "$@"; then echo "should have failed: $*" >&2; return 1; fi; }
until_true() { # SECONDS COMMAND...
    local end=$((SECONDS + $1))
    until "${@:2}" >/dev/null 2>&1; do
        [ $SECONDS -lt $end ] || { echo "waited $1 s in vain for: ${*:2}" >&2; return 1; }
        sleep 0.5
    done
}
world() { sudo ip netns exec world "$@"; }
behave() { echo "$2" >"$control/$1"; } # STAND-IN MODE
# Down as a dead machine is: no answer at all.
down() { world iptables -I INPUT -d "$1" -p "$2" --dport "$3" -j DROP; }
up() { world iptables -D INPUT -d "$1" -p "$2" --dport "$3" -j DROP; }
mails() { { grep -lE "^Subject: $1\s*$" "$control"/mail-[0-9]* 2>/dev/null || true; } | wc -l; } # SUBJECT
mailed() { [ "$(mails "$1")" = "$2" ]; }                                             # SUBJECT COUNT
join() { # NAME ADDRESS MAC: another device comes home
    sudo ip netns add "$1"
    sudo ip link add "to-$1" netns world type veth peer name eth0 netns "$1" address "$3"
    world ip link set "to-$1" master lan up
    sudo ip netns exec "$1" ip address add "$2/24" dev eth0
    sudo ip netns exec "$1" ip link set eth0 up
}
tailscale_up() { sudo ip address replace "$tail/32" dev tailscale0; }
tailscale_down() { sudo ip address del "$tail/32" dev tailscale0; }

make_world() {
    sudo ip netns add world
    world ip link add lan type bridge forward_delay 0
    sudo ip link add home0 type veth peer name to-pi netns world
    world ip link set to-pi master lan up
    world ip link set lo up
    world ip link set lan address 00:00:5e:00:53:01 up
    for address in 192.168.0.1/24 192.168.0.10/24 192.168.0.11/24 192.168.0.13/24 192.168.0.15/24 192.168.0.110/24 100.109.203.88/32 1.1.1.1/32 203.0.113.25/32; do
        world ip address add "$address" dev lan
    done
    sudo ip link set home0 up
    sudo ip address add "$home/24" dev home0
    sudo ip link add tailscale0 type dummy
    sudo ip link set tailscale0 up
    tailscale_up
    for address in 100.109.203.88 1.1.1.1 203.0.113.25; do sudo ip route add "$address/32" via 192.168.0.1 dev home0; done
    world ip route add "$tail/32" via "$home"

    # Made now, for this run only.
    mail_user=$(openssl rand -hex 6)@example.com
    mail_password=$(head -c 2000 /dev/urandom | tr -dc a-z | cut -c 1-16)
    echo "$mail_user $mail_password" >"$control/login"
    openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=smtp.gmail.com -addext subjectAltName=DNS:smtp.gmail.com \
        -keyout "$control/mail.key" -out "$control/mail.crt" 2>/dev/null
    sudo cp "$control/mail.crt" /usr/local/share/ca-certificates/stand-in.crt
    sudo update-ca-certificates >/dev/null 2>&1
    echo "203.0.113.25 smtp.gmail.com" | sudo tee -a /etc/hosts >/dev/null
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 2 -subj /CN=pi.hole \
        -addext subjectAltName=DNS:pi.hole,IP:192.168.0.13 -keyout "$control/pihole.key" -out "$control/pihole.crt" 2>/dev/null
    chmod 755 "$control"
    world python3 "$test_folder/stand-ins.py" "$control" >"$control/stand-ins.log" 2>&1 &
    until_true 10 grep -q ready "$control/stand-ins.log"
}
# The only things changed in the copy: Gatus finds the made-up mail server and trusts it, and the dashboard the made-up Pi-hole.
copy_for_test() { # FOLDER
    cp -r "$test_folder/../.." "$1"
    cp "$control/pihole.crt" "$1/dashboard/pihole.crt"
    python3 - "$1/gatus/compose.yaml" "$control/mail.crt" <<'PY'
import sys
path, certificate = sys.argv[1:]
text = open(path).read()
text = text.replace("    volumes:\n", f"    extra_hosts:\n      - smtp.gmail.com:203.0.113.25\n    volumes:\n      - {certificate}:/etc/ssl/certs/ca-certificates.crt:ro\n", 1)
open(path, "w").write(text)
PY
}
