# VaultAssist

How k's Raspberry Pi, `raspi`, is set up, and everything needed to rebuild it from a blank SD card. The Pi watches the other
machines and sends an alert when something stops. It is also a second way into the home network.

Read [the ecosystem file](https://github.com/kkstr/VaultServer/blob/main/docs/ecosystem.md) first, unless the same text is already
loaded from the folder above. It has the rules for every machine, and how the Pi, the Dell and the main PC work together.

**Nothing may depend on the Pi.** If it dies, the vault must keep working. SD cards wear out, so no vault files and no only copy of
a backup go on it.

**Current stage (2026-12-24):** k set up the Pi by hand, and its monitoring works. k has run
`own-dns.sh`, `gatus.sh`, `dashboard.sh` and `auto-updates.sh` from `setup/` on it. [README.md](README.md) records the machine. [RESTORE.md](RESTORE.md) is the rebuild guide, not tried yet.

## What k has decided

- The Pi has its own repository, for restoring and documentation.
- Alerts go by email. SSH passwords are off.
- **The Pi monitors, and is the backup way into the home network** (2026-12-24). No Pi-hole, agents or tests run on it (2026-12-23). This replaces k's leave, earlier the same day,
  to run and test code on it. GitHub tests the scripts, in `.github/workflows/setup.yml`.
- The Pi only watches Pi-hole (2026-12-23). It moves from the Dell to a container of its own on Proxmox, at `192.168.0.13` (2026-12-24).
- The one exception to "the Pi monitors": it gives the third vote for the Proxmox cluster (2026-12-24). Installed that night:
  [qdevice/README.md](qdevice/README.md).

Everything else below is Claude's proposal.

## Working here

- Look before changing, and show k each change to the machine before it is made.
- Anything that needs `sudo` goes in a script here for k to read and run. That includes Docker, because Docker access amounts to
  full control of the machine.
- Never change SSH and Tailscale in one go. Keep a second session open.
- **The Pi must not use Pi-hole for its own lookups.** If Pi-hole died, the Pi couldn't look up the mail server to say so.
  The modem already hands out Pi-hole, so after a rebuild run `sudo bash own-dns.sh --apply` (`setup/own-dns.sh`) and
  restart. Before Tailscale hands out Pi-hole, follow
  [its notes](https://github.com/kkstr/ServerDocumentation/blob/main/guests/pihole/README.md).
- Keep it light. New services belong on the Dell unless they have to work while the Dell is down. Monitoring is that case, so
  Gatus, home-watch and the dashboard run here. k asked for the dashboard on the Pi (2026-12-24).
- If the change isn't in this repository, it isn't finished.

## The dashboard

k asked for one page on the Pi over all the monitoring: Kuma, Gatus, Pi-hole and the rest (2026-12-24). It is in
[dashboard/](dashboard/README.md), and `setup/dashboard.sh` installs it after Gatus. It has been on the Pi since 2026-12-24. How it is built is
Claude's proposal. Keep to this when changing it:

- It only looks: no buttons, no emails, nothing passed on. Nothing private on it: no looked-up names, devices or file names.
- Every value shows its age, and missing or old data never looks healthy.
- No secret reaches the browser, the logs or Git.

## What to build, in order

The layout is `setup/` for scripts, `gatus/` and `home-watch/` for the checks, `qdevice/` for the notes on the third vote, `dashboard/`, `uptime-kuma/` for the Compose file and a list of monitors and alerts, and `README.md`,
`RESTORE.md`, `CHANGELOG.md` and `.env.example` (names of secrets, no values) beside this file.

### 1. Make it rebuildable

- `setup/auto-updates.sh` turns on Debian's security updates (proposed). k ran it on 2026-12-24. It never restarts
  the Pi, and it leaves Docker, Tailscale and Raspberry Pi's own packages alone, because updating Docker restarts the monitoring. Those come
  with `sudo apt update && sudo apt full-upgrade`, which k runs now and then, followed by a restart.
- [RESTORE.md](RESTORE.md) is the rebuild guide. It has never been followed. It says which steps have been tried.
- **Done when** someone could rebuild the Pi from this repository and Dashlane alone.

### 2. Put Uptime Kuma in a Compose file

- Reuse the existing `uptime-kuma` volume by marking it `external`. Otherwise Compose makes a new, empty one, and the login, monitors
  and alerts seem to be gone.
- Copy the volume before the change, with the container stopped.
- **Done when** the same monitors and alerts are there after the switch and after a restart.

### 3. Watch the vault, Pi-hole and the internet

k asked for Gatus, for the new-device check and for one page over all monitoring (2026-12-24). What is checked, how often and
when it sends an email is Claude's proposal. It is all in [gatus/config.yaml](gatus/config.yaml), and
[gatus/README.md](gatus/README.md) explains it. `setup/gatus.sh` installed it on 2026-12-24.

| Monitor | Where | Email |
| --- | --- | --- |
| vault | TCP `192.168.0.110:22` | Yes |
| PDMLite | `http://100.109.203.88:7300/health` | Yes |
| Pi-hole DNS | `example.com` through `192.168.0.13` | Yes |
| Pi-hole blocking | `ad.doubleclick.net` must answer `0.0.0.0` | Yes, after about 30 minutes |
| Pi-hole page | `http://192.168.0.13:8080/admin/` | No |
| Internet | TCP `1.1.1.1:443` | After the outage, through home-watch |
| Modem | TCP `192.168.0.1:80` | No. It tells a modem outage from a provider's |
| vault, pve and pve2 health | Pushed by each of them | Yes |
| pve, pve2 | TCP `192.168.0.10:22` and `192.168.0.11:22` | Yes |
| pve page, pve2 page | Port 8006 on each | No |
| vault backup | Pushed by `vault`. Off until backups are connected | Yes |
| New devices, Home watch | Pushed by home-watch on the Pi | Yes |

- PDMLite runs on the Dell, and `/health` answered when asked from the Pi (2026-12-24). It needs no key. If something ever needs more
  than that, k makes a read-only key on the Dell: `sudo pdmlite key-add NAME --read-only`.
- **Gatus is meant to send all the emails in the end.** Until k turns Kuma off, both report a dead Dell.
- **Uptime Kuma stays as it is** beside Gatus, with its own monitors. It is only turned off when k says so.
- The sending side of the health and backup reports belongs in VaultServer.
- PDMLite also shows backup and damage warnings on its web page. The Pi doesn't see those.
- **Done when** stopping the vault on purpose sends a "triggered" email, and starting it sends a "resolved" one.

### 4. Keep a copy of Kuma's settings

- The volume holds the monitors, the login and the Gmail app password. Treat a copy as a secret: never commit it.
- Store it encrypted, and not only on the Pi. Once the Dell has backups, it can go there.
- **Done when** Kuma has been restored from that copy once.

### 5. Backup way in

k wants this (2026-12-24). How is Claude's proposal, and it is not set up yet. Today only the Pi itself can be reached, with
`ssh krist@raspi`.

- Let the Pi pass Tailscale traffic to the home network, so that other devices are reachable when the Dell is off.
- It needs a script that k runs with `sudo`, and k's approval of the route in Tailscale's admin page.
- **Done when** k has opened the modem's page through the Pi from outside the home, with the Dell off.

### 6. Optional, only if k asks

- **Waking machines:** send Wake-on-LAN to the main PC, or to the Dell if it is turned on there.
- **UPS watcher:** if k buys a rack UPS, tell the Dell to shut down safely in a long power cut.
- **Outside check:** something not at home that notices when the whole house is offline, because the Pi can't report that itself.
