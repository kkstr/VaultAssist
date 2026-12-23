#!/bin/bash
# Turns on Debian's automatic security updates on the Pi, without automatic restarts. It is safe to run twice.
#
# Run these on the Pi, logged in to it:
#   sudo bash ~/VaultAssist/setup/auto-updates.sh            check only, changes nothing (the default)
#   sudo bash ~/VaultAssist/setup/auto-updates.sh --apply    turn them on
#   sudo bash ~/VaultAssist/setup/auto-updates.sh --undo     put it back as it was
#
# Only Debian's security updates come by themselves. Docker, Tailscale's package and Raspberry Pi's own packages, such as the
# kernel, don't: updating Docker restarts Uptime Kuma and Gatus, so k does that by hand with "sudo apt update && sudo apt
# full-upgrade". The Pi never restarts by itself. The check says when a restart is due.
# Exit status: 0 all is as it should be, 3 something is missing (check only), 1 refused or failed.
set -euo pipefail
export LC_ALL=C
export PATH="$PATH:/usr/local/sbin:/usr/sbin:/sbin"
export DEBIAN_FRONTEND=noninteractive
umask 022

config=/etc/apt/apt.conf.d/52vaultassist-updates
# The package's own switch, which its installer may write.
own_switch=/etc/apt/apt.conf.d/20auto-upgrades
installed_by_us="// The package unattended-upgrades was installed by this script."

fail() { echo "refused: $*" >&2; exit 1; }
case "$#:${1-}" in
    0:) mode=check ;;
    1:--apply) mode=apply ;;
    1:--undo) mode=undo ;;
    *) echo "usage, on the Pi: sudo bash ~/VaultAssist/setup/auto-updates.sh [--apply | --undo]" >&2; exit 2 ;;
esac

problems=0
result() { if [ "$1" = yes ]; then echo "ok:      $2"; else echo "MISSING: $2"; problems=$((problems + 1)); fi; }
yes_if() { if "$@" >/dev/null 2>&1; then echo yes; else echo no; fi; }
is_debian() { grep -qx 'ID=debian' /etc/os-release; }
has_package() { [ "$(dpkg-query -W -f '${Status}' unattended-upgrades 2>/dev/null)" = "install ok installed" ]; }
setting() { apt-config dump --format '%v%n' "$1"; } # What counts in the end, from all files together.
daily() { [ "$(setting APT::Periodic::Update-Package-Lists)" = 1 ] && [ "$(setting APT::Periodic::Unattended-Upgrade)" = 1 ]; }
only_security() {
    [ "$(apt-config dump --format '%v%n' Unattended-Upgrade::Origins-Pattern | sed '/^$/d')" = "$pattern" ] &&
        [ -z "$(apt-config dump --format '%v%n' Unattended-Upgrade::Allowed-Origins | sed '/^$/d')" ]
}
no_restart() { [ "$(setting Unattended-Upgrade::Automatic-Reboot)" = false ]; }
timers() { systemctl is-active --quiet apt-daily.timer && systemctl is-enabled --quiet apt-daily.timer && systemctl is-active --quiet apt-daily-upgrade.timer && systemctl is-enabled --quiet apt-daily-upgrade.timer; }
# shellcheck disable=SC2016 # unattended-upgrades fills in the code name itself.
pattern='origin=Debian,codename=${distro_codename}-security,label=Debian-Security'

works() {
    result "$(yes_if has_package)" "the package unattended-upgrades is installed"
    result "$(yes_if daily)" "it looks for updates and installs them every day"
    result "$(yes_if only_security)" "only Debian's security updates"
    result "$(yes_if no_restart)" "it never restarts the Pi by itself"
    result "$(yes_if timers)" "the two timers that start it are on"
    if [ -e /run/reboot-required ]; then echo "note:    a restart is due for an update to count: sudo reboot"; fi
}
[ "$(id -u)" -eq 0 ] || fail "this needs sudo"
result "$(yes_if is_debian)" "this is Debian"
[ "$problems" -eq 0 ] || fail "this is only for the Pi's Debian"

case $mode in
    check)
        works
        echo "Nothing was changed."
        [ "$problems" -eq 0 ] || exit 3
        ;;
    undo)
        if [ -e "$config" ]; then
            ours=$(yes_if grep -qxF "$installed_by_us" "$config")
            rm "$config"
            if [ "$ours" = yes ]; then
                apt-get purge -qy unattended-upgrades >/dev/null
                rm -f "$own_switch"
            fi
        fi
        echo "Automatic updates are as they were before this script."
        ;;
    apply)
        by=''
        if [ -e "$config" ] && grep -qxF "$installed_by_us" "$config"; then by=$installed_by_us; fi
        new=$(mktemp)
        first_time=yes
        if [ -e "$config" ]; then first_time=no; fi
        done_well=no
        finish() {
            rm -f "$new"
            if [ "$done_well" = no ] && [ "$first_time" = yes ]; then
                echo "It failed. Taking the setting away again." >&2
                rm -f "$config"
                if [ -n "$by" ]; then
                    apt-get purge -qy unattended-upgrades >/dev/null || true
                    rm -f "$own_switch"
                fi
            fi
        }
        trap finish EXIT
        write() {
            cat >"$new" <<CONFIG
// Written by VaultAssist/setup/auto-updates.sh.
$by
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
#clear Unattended-Upgrade::Origins-Pattern;
#clear Unattended-Upgrade::Allowed-Origins;
Unattended-Upgrade::Origins-Pattern { "$pattern"; };
Unattended-Upgrade::Automatic-Reboot "false";
CONFIG
            install -m 644 "$new" "$config"
        }
        # Written first, so that the package never runs with wider settings.
        if ! has_package; then by=$installed_by_us; fi
        write
        if ! has_package; then
            apt-get update -q >/dev/null || fail "the package lists could not be fetched"
            apt-get install -qy --no-install-recommends unattended-upgrades >/dev/null || fail "unattended-upgrades could not be installed"
        fi
        systemctl enable -q --now apt-daily.timer apt-daily-upgrade.timer
        works
        # A rehearsal: it works out what it would install, and installs nothing.
        result "$(yes_if unattended-upgrade --dry-run)" "a rehearsal goes well"
        [ "$problems" -eq 0 ] || exit 1
        done_well=yes
        echo "Done. What it did is in /var/log/unattended-upgrades."
        ;;
esac
