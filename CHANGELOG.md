# What changed on the Pi

Newest first. Add an entry in the same sitting as the change.

## 2026-12-25, 22:30

**k updated the dashboard** with `dashboard.sh --apply`, to the version with the fixes from the code review. The page answered afterwards.

## 2026-12-25, about 14:20

**The Pi went off together with `pve`,** which k had off for maintenance from about 12:33 to 14:20. It is plugged into the T630, and k will move
it to a socket of its own later. Until then nothing watches while `pve` is off. The only email was the first one, that the vault was down.

Afterwards everything was OK by itself. `pve case` had its first real opening: the email came at 14:24, and it ended by itself at 14:34.

## 2026-12-25, about 12:05

k ran `setup/gatus.sh --apply` again. It added the check `nas`, and the alarm `pve case` now ends by itself and sends an email when it does.
All checks were OK afterwards. Neither a stopped `nas` nor another opening of the case has been tried yet.

## 2026-12-25, about 09:05

k ran `setup/gatus.sh --apply`, which added the check `pve case`. It accepted its first report at 09:07, and all other checks were OK
afterwards. No real opening of the case has been tried yet.

## 2026-12-24, at about 23:00

`corosync-qnetd` gives the third vote for the Proxmox cluster, on port 5403 of the home address, for the two nodes only. k ran the Pi's part. See
[qdevice/README.md](qdevice/README.md).

## 2026-12-24, night

Installed by k at about 22:24, with the reports from `vault`, `pve` and `pve2` switched right after.

The checks are called after the machine or program they watch (k): PDMLite (was Vault), vault (was Dell), pve and pve2 (were Proxmox and
Proxmox 2), and vault backup (was Nightly backup). `--show-dell-token` is `--show-report-token`. The token stays.

From the review of 2026-12-24: a fault in vault, pve, pve2 or the backup that lasts is emailed again every day, because it hides a second
one. PDMLite's damage check and backups are watched through `/health/jobs`. home-watch only says that it is well once its findings are saved.

## 2026-12-24, evening

k ran these. Pi-hole has a container of its own at `192.168.0.13`, and the one on the Dell was removed:

- Gatus asks that container for lookups, blocking and its page.
- The dashboard asks it for its numbers over `https`, and trusts only the certificate in `dashboard/pihole.crt`. Until now it asked the
  Dell over Tailscale.

The Proxmox servers `pve` and `pve2` are watched: port 22, the admin page, and a report of their own.

It is meant to be installed **before** [the removal](https://github.com/kkstr/ServerDocumentation/blob/main/guests/pihole/README.md#removing-the-old-one), so that no false alarms are sent. This time it came after, and one was.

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
