#!/bin/bash
# Tests setup/auto-updates.sh inside a Debian 13 container with systemd: see Dockerfile here. Only for GitHub Actions.
set -Eeuo pipefail
trap 'echo "failed at line $LINENO: $BASH_COMMAND" >&2; cat /etc/apt/apt.conf.d/52vaultassist-updates; apt-config dump | grep -i unattended; tail -20 /var/log/unattended-upgrades/*.log' ERR
script=/setup/auto-updates.sh
step() { echo; echo "== $*"; }
fails() { if "$@"; then echo "should have failed: $*" >&2; return 1; fi; }
state() { find /etc/apt/apt.conf.d -type f -exec md5sum {} + | sort; dpkg-query -W -f '${Package} ${Status}\n' unattended-upgrades 2>/dev/null | grep ' installed' || true; }

# As on the Pi: Docker's own packages come from elsewhere, and so do Raspberry Pi's.
cat /etc/os-release | grep VERSION=
before=$(state)

step "Checking changes nothing"
code=0; bash "$script" || code=$?
[ "$code" = 3 ]
[ "$(state)" = "$before" ]

step "Without internet it fails and leaves nothing behind"
mv /etc/resolv.conf /tmp/resolv 2>/dev/null || cp /etc/resolv.conf /tmp/resolv
echo "nameserver 192.0.2.1" >/etc/resolv.conf
mv /etc/apt/apt.conf.d /tmp/kept; cp -r /tmp/kept /etc/apt/apt.conf.d
echo 'Acquire::Retries "0"; Acquire::http::Timeout "3"; APT::Update::Error-Mode "any";' >/etc/apt/apt.conf.d/00test
rm -rf /var/lib/apt/lists/*
fails bash "$script" --apply
rm /etc/apt/apt.conf.d/00test
cat /tmp/resolv >/etc/resolv.conf
[ "$(state)" = "$before" ]

step "Turn it on, twice"
bash "$script" --apply
after=$(state)
bash "$script" --apply
[ "$(state)" = "$after" ]
bash "$script"

step "It takes a security update, and nothing of Docker's, Raspberry Pi's or ordinary Debian"
unattended-upgrade --dry-run --debug 2>&1 | grep -i "allowed origins" | tee /tmp/origins
grep -q 'trixie-security' /tmp/origins
fails grep -qiE "Docker|Raspberry|Tailscale" /tmp/origins

step "Somebody's wider setting before ours doesn't count. One after ours is noticed"
echo 'Unattended-Upgrade::Origins-Pattern { "origin=Docker"; };' >/etc/apt/apt.conf.d/51other
bash "$script"
mv /etc/apt/apt.conf.d/51other /etc/apt/apt.conf.d/99other
code=0; bash "$script" || code=$?
[ "$code" = 3 ]
rm /etc/apt/apt.conf.d/99other

step "Undo, twice"
bash "$script" --undo
[ "$(state)" = "$before" ]
bash "$script" --undo

step "If the package was there already, it stays"
apt-get install -qy --no-install-recommends unattended-upgrades >/dev/null
before=$(state)
bash "$script" --apply
bash "$script" --undo
[ "$(state)" = "$before" ]

echo; echo "ALL PASSED"
