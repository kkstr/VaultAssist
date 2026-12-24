# What changed on the Pi

Newest first. Add an entry in the same sitting as the change.

## Prepared, not on the Pi yet

For the day that Pi-hole moves to its own container, which takes over `192.168.0.110`, and the Dell gets `192.168.0.12`:

- Gatus looks for the Dell at `192.168.0.12`, and for Pi-hole's page at its home address.
- The dashboard asks Pi-hole over `https` at `192.168.0.110`, and trusts only the certificate in `dashboard/pihole.crt`. Until now it
  asked over Tailscale.

k installs both right after [the switch](https://github.com/kkstr/VaultServer/blob/main/services/pihole/README.md#the-switch), not before it: `sudo bash ~/VaultAssist/setup/gatus.sh --apply && sudo bash ~/VaultAssist/setup/dashboard.sh --apply`.

## 2026-12-24

k ran these, from commit `63324b9`:

- Gatus and home-watch, with `setup/gatus.sh`. The first test email went to a mistyped address, so k entered the mail settings
  again with `--new-mail`. The second one arrived.
- The dashboard, with `setup/dashboard.sh`, with keys for Pi-hole and Uptime Kuma.
- Automatic security updates, with `setup/auto-updates.sh`.

Checked afterwards from the main PC: every check in Gatus was good, the Dell reported its health, the dashboard answered at home
and over Tailscale, and Uptime Kuma still ran. The Pi has not been restarted since.

## 2026-12-23

- k gave the Pi its own DNS, Quad9, with `setup/own-dns.sh`, and restarted it.

Before that, k set up the Pi by hand. [README.md](README.md) records what was found.
