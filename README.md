# VaultAssist

How k's Raspberry Pi, `raspi`, is set up. It watches k's other machines and sends an email when something stops. The plan,
and what k has decided, are in [CLAUDE.md](CLAUDE.md).

| | |
| --- | --- |
| [gatus/](gatus/README.md) | Gatus and home-watch: what is checked, the emails, new devices, and how to install them. On the Pi since 2026-12-24 |
| [dashboard/](dashboard/README.md) | One page over all monitoring, at `http://raspi`. On the Pi since 2026-12-24 |
| [qdevice/](qdevice/README.md) | The third vote for the Proxmox cluster. On the Pi since 2026-12-24 |
| [setup/](setup) | Scripts that k runs with `sudo`, logged in to the Pi (`ssh krist@raspi`): `sudo bash ~/VaultAssist/setup/NAME.sh`. Without `--apply` they only check |
| [RESTORE.md](RESTORE.md) | How to rebuild the Pi from a blank SD card. Never tried as a whole |
| [CHANGELOG.md](CHANGELOG.md) | What changed on the Pi |
| [.env.example](.env.example) | Names of the secrets |

## The Pi as last seen (2026-12-24)

Seen on the machine, read-only and without `sudo`, except where it says otherwise. VaultServer's `setup/record-machine.sh`
prints most of it again. Check it before relying on it.

To run that script, copy it in PowerShell on the main PC, from this folder, with VaultServer cloned beside it:

```powershell
scp ..\VaultServer\setup\record-machine.sh krist@raspi:
```

Then log in to the Pi (`ssh krist@raspi`) and run:

```bash
bash ~/record-machine.sh
```

| | |
| --- | --- |
| Hardware | Raspberry Pi 4 Model B Rev 1.4, 4 GB memory, 64 GB SD card with about 47 GB free |
| System | Debian 13 (trixie) with the Raspberry Pi kernel, host name `raspi`, user `krist` with `sudo`, Australia/Sydney |
| Users | Only `root` and `krist` have a login shell. There is no user `raspi` that can log in, and no `agent` |
| Addresses | By DHCP, reserved on the modem: `192.168.0.221` wired. Also `192.168.0.222` on Wi-Fi, both connected. `100.98.174.6` on Tailscale |
| Its own DNS | Quad9 on both connections, set by `setup/own-dns.sh`. Tailscale handles lookups and passes them on to the system's, because the Tailscale account has no DNS server set |
| SSH | Keys only, set in `/etc/ssh/sshd_config.d/00-keys-only.conf` |
| Tailscale | 1.106.6, updates itself, key expiry off. Tailscale SSH is on, so Tailscale logins don't use the SSH key |
| Updates | Automatic security updates are on, without automatic restart, set by `setup/auto-updates.sh` (2026-12-24). No automatic run has been seen yet |
| Gatus | v5.38.0 in Docker, port 3002, with home-watch every 5 minutes. A test email arrived |
| Dashboard | Port 80, with Pi-hole's numbers and Kuma's count |
| Claude Code | 2.1.357, installed for `krist` |
| Uptime Kuma | From k's messages: version 2 in Docker, at `http://raspi:3001`, with data in the Docker volume `uptime-kuma` |
| Alerts | From k's messages: email through Gmail with an app password. k's test email arrived |
| Containers | The kernel starts with `cgroup_disable=memory`, so memory limits for containers do nothing |
| Kuma's monitors | One, and it was fine on 2026-12-24. Suggested to k: the Dell, TCP port 22 on `100.109.203.88`. Not confirmed that it is this one |

`setup/own-dns.sh` was applied on 2026-12-23. After a restart, Gmail's mail server was reachable, and Uptime Kuma and
Tailscale came back. GitHub tests the script with the Pi's own network software.

Uptime Kuma was started with this command, so it isn't in a Compose file yet:

```bash
sudo docker run -d --restart=always -p 3001:3001 -v uptime-kuma:/app/data --name uptime-kuma louislam/uptime-kuma:2
```

**Not confirmed:** whether alerts apply to every monitor, and what the SSH settings in effect are (that needs `sudo`).
