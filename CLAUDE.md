# VaultAssist

How k's Raspberry Pi, `raspi`, is set up, and everything needed to rebuild it from a blank SD card. The Pi watches the vault and
sends an alert when something stops. It is also a second way into the home network.

Read [the ecosystem file](https://github.com/kkstr/VaultServer/blob/main/docs/ecosystem.md) first, unless the same text is already
loaded from the folder above. It has the rules for every machine, and how the Pi, the Dell and the main PC work together.

**Nothing may depend on the Pi.** If it dies, the vault must keep working. SD cards wear out, so no vault files and no only copy of
a backup go on it.

**Current stage: the machine is recorded, and nothing is built yet.** This file is the plan. k has set up the Pi by hand, and its monitoring works.

## The Pi as last seen (2026-12-23)

Seen on the machine, read-only and without `sudo`, except where it says otherwise. VaultServer's `setup/record-machine.sh` prints
most of it again: `ssh krist@raspi bash -s < ../VaultServer/setup/record-machine.sh`. Check it before relying on it.

| | |
| --- | --- |
| Hardware | Raspberry Pi 4 Model B Rev 1.4, 4 GB memory, 64 GB SD card with 47 GB free |
| System | Debian 13 (trixie) with the Raspberry Pi kernel, host name `raspi`, user `krist` with `sudo`, Australia/Sydney |
| Users | Only `root` and `krist` have a login shell. There is no user `raspi` that can log in |
| Addresses | By DHCP at home: `192.168.0.221` wired and `192.168.0.222` on Wi-Fi, both connected. `100.98.174.6` on Tailscale |
| SSH | Keys only, set in `/etc/ssh/sshd_config.d/00-keys-only.conf` |
| Tailscale | 1.106.6, updates itself, key expiry off. Tailscale SSH is on, so Tailscale logins don't use the SSH key |
| Updates | Automatic security updates are **off**. None waiting on 2026-12-23 |
| Claude Code | 2.1.357, installed for `krist` |
| Uptime Kuma | From k's messages: version 2 in Docker, at `http://raspi:3001`, with data in the Docker volume `uptime-kuma` |
| Alerts | From k's messages: email through Gmail with an app password. k's test email arrived |
| Monitor | The Dell, TCP port 22 on `100.109.203.88`, as suggested to k. Not confirmed |

It was started with this command, so it isn't in a Compose file yet:

```bash
sudo docker run -d --restart=always -p 3001:3001 -v uptime-kuma:/app/data --name uptime-kuma louislam/uptime-kuma:2
```

**Not confirmed:** whether alerts apply to every monitor, whether the router reserves the home addresses, and what the SSH settings
in effect are (that needs `sudo`).

## What k has decided

- The Pi has its own repository, for restoring and documentation.
- Alerts go by email. SSH passwords are off.
- Code may be run and tested on the Pi. Tests stay in their own folder, without `sudo`, and leave Uptime Kuma alone (proposed).

Its role as watchdog was Claude's suggestion, and k set it up that way. Everything below is Claude's proposal.

## Planned layout

```text
VaultAssist/
├─ CLAUDE.md         this file
├─ README.md         what the Pi does, its addresses and ports
├─ RESTORE.md        rebuild from a blank SD card
├─ CHANGELOG.md      what changed on the machine, when and why
├─ setup/            scripts for the user, SSH, Tailscale, Docker and updates
├─ uptime-kuma/      Compose file, and a list of the monitors and alerts
└─ .env.example      names of the secrets needed, with no values
```

## What to build, in order

### 1. Record the machine

- Turn on automatic security updates, as on the Dell (proposed). k runs it, because it needs `sudo`.
- Write `setup/` scripts that are safe to run twice, and `RESTORE.md`. Say in `RESTORE.md` which steps have been tried.
- **Done when** someone could rebuild the Pi from this repository and Dashlane alone.

### 2. Put Uptime Kuma in a Compose file

- Reuse the existing `uptime-kuma` volume by marking it `external`. Otherwise Compose makes a new, empty one, and the login, monitors
  and alerts seem to be gone.
- Copy the volume before the change, with the container stopped.
- **Done when** the same monitors and alerts are there after the switch and after a restart.

### 3. Watch the vault itself

| Monitor | Type | Address | Tells you |
| --- | --- | --- | --- |
| Dell | TCP port | `100.109.203.88`, port 22 | The Dell is off or unreachable |
| Vault | HTTP | `http://100.109.203.88:7300/health` | PDMLite stopped although the Dell is up |
| Internet | Ping | A public address | The home connection was down. The email comes late |
| Nightly backup | Push | Kuma makes the address | No backup finished |

k decided that Pi-hole runs on the Dell, and the Pi only monitors it (2026-12-23). It is set up in VaultServer, and was
installed the same day. Add these too (proposed, not tried):

| Monitor | Type | Settings | Tells you |
| --- | --- | --- | --- |
| Pi-hole DNS | DNS | Host `example.com`, record A, resolver `192.168.0.110`, port 53 | Lookups through Pi-hole fail |
| Pi-hole page | HTTP | `http://100.109.203.88:8080/admin/` | Pi-hole or Tailscale on the Dell is down |

**The Pi must not use Pi-hole for its own lookups.** If the Dell died, the Pi couldn't look up the mail server to say so. Before
the router hands out Pi-hole, k runs `sudo bash own-dns.sh --apply` (`setup/own-dns.sh`) on the Pi and restarts it. GitHub
tests it with the Pi's own network software. **Done on 2026-12-23:** after
a restart, both connections use only Quad9, Gmail's mail server is reachable, and Uptime Kuma and Tailscale came back. For the rest, and before Tailscale hands out Pi-hole, follow
[the steps in VaultServer](https://github.com/kkstr/VaultServer/blob/main/services/pihole/README.md).

- Add **Vault** once PDMLite is on the Dell. `/health` needs no key, so the Pi never needs one.
- Add **Nightly backup** once backups are connected. The Dell calls the push address after a good backup, and Kuma alerts when the
  call doesn't come. Treat that address as a secret, and set it up in VaultServer.
- PDMLite also shows backup and damage warnings on its web page. The Pi doesn't see those.
- **Done when** stopping the vault on purpose sends a "down" email, and starting it sends an "up" one.

### 4. Keep a copy of Kuma's settings

- The volume holds the monitors, the login and the Gmail app password. Treat a copy as a secret: never commit it.
- Store it encrypted, and not only on the Pi. Once the Dell has backups, it can go there.
- **Done when** Kuma has been restored from that copy once.

### 5. Optional, only if k asks

- **Backup way in:** let the Pi pass Tailscale traffic to the home network, so that other devices are reachable when the Dell is off.
- **Waking machines:** send Wake-on-LAN to the main PC, or to the Dell if it is turned on there.
- **UPS watcher:** if k buys a rack UPS, tell the Dell to shut down safely in a long power cut.
- **Tie-breaker vote** for Proxmox, only if k ever runs two Proxmox machines.
- **Outside check:** something not at home that notices when the whole house is offline, because the Pi can't report that itself.

## Working here

- Look before changing, and show k each change to the machine before it is made.
- Anything that needs `sudo` goes in a script here for k to read and run. That includes Docker, because Docker access amounts to
  full control of the machine.
- Never change SSH and Tailscale in one go. Keep a second session open.
- Keep it light. New services belong on the Dell unless they have to work while the Dell is down.
- If the change isn't in this repository, it isn't finished.
