# VaultAssist

How k's Raspberry Pi, `raspi`, is set up. It watches k's other machines and sends an email when something stops. The plan,
and what k has decided, are in [CLAUDE.md](CLAUDE.md).

| | |
| --- | --- |
| [gatus/](gatus/README.md) | Gatus and home-watch: what is checked, the emails, new devices, and how to install them. On the Pi since 2026-12-24 |
| [dashboard/](dashboard/README.md) | One page over all monitoring, at `http://raspi`. On the Pi since 2026-12-24 |
| [setup/](setup) | Scripts that k runs with `sudo`. Without `--apply` they only check |
| [RESTORE.md](RESTORE.md) | How to rebuild the Pi from a blank SD card. Never tried as a whole |
| [CHANGELOG.md](CHANGELOG.md) | What changed on the Pi |
| [.env.example](.env.example) | Names of the secrets |

## The Pi as last seen (2026-12-24)

Seen on the machine, read-only and without `sudo`, except where it says otherwise. VaultServer's `setup/record-machine.sh`
prints most of it again. From this folder, with VaultServer cloned beside it, in Git Bash:
`ssh krist@raspi bash -s < ../VaultServer/setup/record-machine.sh`. Check it before relying on it.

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

## The backup way in

k wants the Pi to be a second way into the home network (2026-12-24). **How is Claude's proposal, and it is not installed.**
`setup/way-in.sh` makes the Pi a [Tailscale subnet router](https://tailscale.com/docs/features/subnet-routers): devices in k's
Tailscale network reach things at home through it, also when the Dell is off.

### Who can reach what, once it is on

- **Who:** every device signed in to k's Tailscale network that takes the route and that Tailscale's access rules allow. Tailscale's
  rules allow everything unless they were changed, and k's have not been looked at. People invited into the network would get it
  too. A machine that is only [shared](https://tailscale.com/docs/features/sharing) with someone doesn't pass it on to them.
- **What:** every device at home with a `192.168.0.x` address, on every port: the modem's page, the Dell, Pi-hole, printers, TVs.
- **So the Tailscale login guards the whole home network.** Keep two-step sign-in on for it, and remove lost devices in the admin page.
- Devices at home see the Pi's address, not the visitor's. Their logs can't say who it was.
- **The other direction, a little:** a device at home that someone sets up to send Tailscale addresses through the Pi can reach
  k's Tailscale devices. Nothing does that by itself. Tailscale can
  [block it](https://tailscale.com/kb/1570/docker-stateful-filtering), but that setting can also cut off containers, and Gatus is one that
  has to reach the vault. So the script leaves it alone.
- No port is opened on the router. SSH, the firewall rules and the Pi's DNS stay as they are.

### At home

Windows, Mac, iPhone and Android [take such a route by themselves](https://tailscale.com/kb/1080/cli). Linux only takes it after
`tailscale set --accept-routes`.

The script offers `192.168.0.0/23`, which is the home network and the unused `192.168.1.x` beside it. That is on purpose. A computer at
home has its own route to `192.168.0.x`, and the narrower route wins, so home traffic stays on its own cable. With a route of the same
width, Windows would compare priorities instead, and on the main PC Tailscale's is far ahead: everything at home, name lookups too,
would go through the Pi and stop with it. The wider route is
[Tailscale's own remedy](https://tailscale.com/docs/reference/troubleshooting/network-configuration/lan-traffic-overlapping-subnets)
for Windows and Mac.

| Device | At home | To do |
| --- | --- | --- |
| Main PC | Stays on its own cable, by the wider route. Not tried | It never leaves home, so it needs no route. In PowerShell on the main PC: `tailscale set --accept-routes=false` |
| Phone | **Not known.** It may send home traffic through the Pi | If home things stop answering while the Pi is off, turn Tailscale off on the phone |
| Dell | Takes no route unless told to | Don't give it `--accept-routes`. It would send its home traffic through the Pi, wider route or not |

Away from home, on a network that itself uses `192.168.0.x` or `192.168.1.x`, the home addresses can't be reached, because the
local ones win. Mobile data works then, and the Tailscale names `raspi` and `vault` work anywhere.

### Install, only when k has said yes

Copy the files, in PowerShell on the main PC:

```powershell
cd C:\Users\krist\Documents\VSC\VaultAssist
git pull
scp -r setup krist@raspi:VaultAssist/
```

Log in to the Pi (`ssh krist@raspi`). Check first, then apply:

```bash
sudo bash ~/VaultAssist/setup/way-in.sh
sudo bash ~/VaultAssist/setup/way-in.sh --apply
```

Then approve the route: in [Tailscale's admin page](https://login.tailscale.com/admin/machines), the menu beside `raspi`, **Edit route
settings**, tick `192.168.0.0/23`, save. Nothing gets through before that. Run the first command again: every line should say `ok`.

The script turns on IPv4 forwarding in `/etc/sysctl.d/60-way-in.conf`, and changes one Tailscale setting with
`tailscale set --advertise-routes`. Not `tailscale up`, which would put the settings it isn't given back to their defaults. Docker
drops what the Pi is asked to pass on, and Tailscale's own firewall rules let this through before Docker's get to it.

**Done when** the modem's page has opened from outside the home with the Dell off: phone on mobile data with Tailscale on, then
`http://192.168.0.1`. While the Dell is off the house has no name lookups, because Pi-hole is on it.

### Undo

Only to take it away again. On the Pi:

```bash
sudo bash ~/VaultAssist/setup/way-in.sh --undo
```

IPv4 forwarding stays on until the next restart, and after it too while Docker is there, which needs it.

### What has been tried

GitHub runs the script on a throwaway arm64 machine with the Pi's version of Tailscale, real Docker, and
[headscale](https://github.com/juanfont/headscale) in place of Tailscale's servers: nothing gets through before approval, a Linux
device gets through only with `--accept-routes`, it goes on by the second link when the first is down, and after restarts of Docker
and Tailscale, and `--undo` closes it again.

**Can't be tried there:** Tailscale's admin page and access rules, real Wi-Fi beside a real cable, the modem, a phone, a Mac, Windows,
a restart of the Pi, and whether the Pi's Tailscale uses the same kind of firewall rules (the script's check says).
