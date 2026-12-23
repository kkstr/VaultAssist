# VaultAssist

How k's Raspberry Pi, `raspi`, is set up, and everything needed to rebuild it from a blank SD card. The Pi watches the other
machines and sends an alert when something stops. It is also a second way into the home network.

Read [the ecosystem file](https://github.com/kkstr/VaultServer/blob/main/docs/ecosystem.md) first, unless the same text is already
loaded from the folder above. It has the rules for every machine, and how the Pi, the Dell and the main PC work together.

**Nothing may depend on the Pi.** If it dies, the vault must keep working. SD cards wear out, so no vault files and no only copy of
a backup go on it.

**Current stage (2026-12-24):** k set up the Pi by hand, and its monitoring works. The one script from here that has been run
on it is `setup/own-dns.sh`. [README.md](README.md) records the machine. There is no rebuild guide yet.

## What k has decided

- The Pi has its own repository, for restoring and documentation.
- Alerts go by email. SSH passwords are off.
- **The Pi monitors, and is the backup way into the home network** (2026-12-24). No Pi-hole, agents or tests run on it (2026-12-23). This replaces k's leave, earlier the same day,
  to run and test code on it. GitHub tests the scripts, in `.github/workflows/setup.yml`.
- Pi-hole runs on the Dell, and the Pi only watches it (2026-12-23).

Everything else below is Claude's proposal.

## Working here

- Look before changing, and show k each change to the machine before it is made.
- Anything that needs `sudo` goes in a script here for k to read and run. That includes Docker, because Docker access amounts to
  full control of the machine.
- Never change SSH and Tailscale in one go. Keep a second session open.
- **The Pi must not use Pi-hole for its own lookups.** If the Dell died, the Pi couldn't look up the mail server to say so.
  The modem already hands out Pi-hole, so after a rebuild run `sudo bash own-dns.sh --apply` (`setup/own-dns.sh`) and
  restart. Before Tailscale hands out Pi-hole, follow
  [the steps in VaultServer](https://github.com/kkstr/VaultServer/blob/main/services/pihole/README.md).
- Keep it light. New services belong on the Dell unless they have to work while the Dell is down.
- If the change isn't in this repository, it isn't finished.

## What to build, in order

The layout is `setup/` for scripts, `uptime-kuma/` for the Compose file and a list of monitors and alerts, and `README.md`,
`RESTORE.md`, `CHANGELOG.md` and `.env.example` (names of secrets, no values) beside this file.

### 1. Make it rebuildable

- Turn on automatic security updates, as on the Dell. k runs it, because it needs `sudo`.
- Write `setup/` scripts that are safe to run twice, and `RESTORE.md`. Say in `RESTORE.md` which steps have been tried.
- **Done when** someone could rebuild the Pi from this repository and Dashlane alone.

### 2. Put Uptime Kuma in a Compose file

- Reuse the existing `uptime-kuma` volume by marking it `external`. Otherwise Compose makes a new, empty one, and the login, monitors
  and alerts seem to be gone.
- Copy the volume before the change, with the container stopped.
- **Done when** the same monitors and alerts are there after the switch and after a restart.

### 3. Watch the vault and Pi-hole

| Monitor | Type | Settings | Tells you |
| --- | --- | --- | --- |
| Dell | TCP port | `100.109.203.88`, port 22 | The Dell is off or unreachable |
| Vault | HTTP | `http://100.109.203.88:7300/health` | PDMLite stopped although the Dell is up |
| Pi-hole DNS | DNS | Host `example.com`, record A, resolver `192.168.0.110`, port 53 | Lookups through Pi-hole fail |
| Pi-hole page | HTTP | `http://100.109.203.88:8080/admin/` | Pi-hole or Tailscale on the Dell is down |
| Internet | Ping | A public address | The home connection was down. The email comes late |
| Nightly backup | Push | Kuma makes the address | No backup finished |

The two Pi-hole monitors have not been tried.

- Add **Vault** once PDMLite is on the Dell. `/health` needs no key, so the Pi never needs one.
- Add **Nightly backup** once backups are connected. The Dell calls the push address after a good backup, and Kuma alerts when the
  call doesn't come. Treat that address as a secret, and set it up in VaultServer.
- PDMLite also shows backup and damage warnings on its web page. The Pi doesn't see those.
- **Done when** stopping the vault on purpose sends a "down" email, and starting it sends an "up" one.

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
- **Tie-breaker vote** for Proxmox, only if k ever runs two Proxmox machines.
- **Outside check:** something not at home that notices when the whole house is offline, because the Pi can't report that itself.
