# What changed on the Pi

Newest first. Add an entry in the same sitting as the change.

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
