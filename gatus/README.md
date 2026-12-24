# Gatus and home-watch on the Pi

Gatus checks the Dell, the vault, Pi-hole, the internet and the modem, and sends an email when something stays wrong.
home-watch is a small script beside it that notices new devices and reports internet outages once they are over. On the
Pi since 2026-12-24. k asked for this (2026-12-24). The limits, names and texts are Claude's proposal.

| | |
| --- | --- |
| Settings | All in [config.yaml](config.yaml) |
| Page | `http://192.168.0.221:3002` at home, `http://100.98.174.6:3002` over Tailscale. No login, because it shows nothing private and changes nothing |
| Image | `ghcr.io/twin/gatus:v5.38.0`, pinned by digest, which covers arm64 |
| On the Pi | `/etc/vaultassist`, `/usr/local/bin/home-watch`, `home-watch.timer`, and the device list in `/var/lib/vaultassist` |
| Secrets | `/etc/vaultassist/gatus.env`, root only: Gmail address and app password, and two tokens made by the script |
| SD card | Gatus keeps its history in memory. home-watch writes only when something changed |

## Who sends what

| | Sends an email about |
| --- | --- |
| Gatus | Everything in the table below. It is meant to be the only one in the end |
| Uptime Kuma | What k set up in it by hand: the Dell, as far as is known. It is untouched until k turns it off |
| home-watch, the Dell, the dashboard | Nothing themselves. The first two report to Gatus |

**Until Kuma is off, a dead Dell sends an email from both.** That is on purpose while Gatus is new, because a missed alarm is worse
than two. Once a real Gatus email about the Dell has arrived, pause Kuma's monitor to end the doubling.

## Install

First make a new app password for Gatus in the Google account and save it in Dashlane.

Copy the files, in PowerShell on the main PC. The first time only, the folder has to be there: log in to the Pi and run
`mkdir -p ~/VaultAssist`.

```powershell
cd C:\Users\krist\Documents\VSC\VaultAssist
git pull
scp -r setup gatus home-watch krist@raspi:VaultAssist/
```

Then log in to the Pi (`ssh krist@raspi`) and run:

```bash
sudo bash ~/VaultAssist/setup/gatus.sh --apply
sudo bash ~/VaultAssist/setup/gatus.sh --test-email
```

It asks for the `sudo` password, the Gmail address, the app password (not shown) and where the emails go. An address that
differs from the sender's is shown back and has to be confirmed. It signs in to Gmail once to check the login. The test email
also says on the terminal which address it went to. Without `--apply` it only checks. The same commands update it later and
ask nothing.

### Undo

Only to take it away again. On the Pi, this removes everything except the list of known devices:

```bash
sudo bash ~/VaultAssist/setup/gatus.sh --undo
```

It also sets `net.ipv4.ip_nonlocal_bind=1`, as on the Dell. Without it, Gatus would stay down if Docker starts before Tailscale
has its address. The setting lets any program on the Pi open a port on an address that isn't there yet.

## What sends an email, and when

Each check is called after the machine or program that it watches (k, 2026-12-24). `vault` is the virtual machine, called the Dell in
older notes, and PDMLite the program on it.

| Check | How often | Email after | Tells you |
| --- | --- | --- | --- |
| vault: port 22 on `192.168.0.110` | 1 min | 3 failures, 2 to 3 min | `vault` is off or off the network |
| PDMLite: `/health` over Tailscale says `ok` | 1 min | 3 failures | PDMLite or Tailscale stopped |
| Pi-hole DNS: `example.com` through `192.168.0.13` | 1 min | 3 failures | The house has no names |
| Pi-hole blocking: `ad.doubleclick.net` must be `0.0.0.0` | 5 min | 6 failures, about 30 min | Ads get through. Switching blocking off for a moment sends nothing |
| vault health, pushed by `vault` | 5 min | 1 bad report, or 20 to 40 min of silence | It says what is wrong. The page shows it |
| pve: port 22 on `192.168.0.10` | 1 min | 3 failures | The server under `vault` is off or off the network |
| pve health, pushed by that server | 5 min | 1 bad report, or 20 to 40 min of silence | A drive, its storage, its hardware, or a machine on it that isn't running |
| pve case, pushed by that server | 5 min | 1 report, then every day while it stays open | The side panel of `pve` was opened, also if only for a moment. It ends by itself, mostly about 10 minutes after the first report if the case is closed, with an email. Each later opening sends its own |
| pve2: port 22 on `192.168.0.11` | 1 min | 3 failures | The server under Pi-hole is off or off the network |
| nas: port 445 on `192.168.0.15` | 1 min | 3 failures | The shared photos and files don't answer |
| pve2 health, pushed by that server | 5 min | the same as pve health | The same, for `pve2` |
| vault backup, pushed by `vault`. **Off until backups are connected** | 1 hour | 1 bad report, or 3 to 6 hours of silence | The last good backup is too old |
| Home watch | 5 min | 30 to 60 min of silence | home-watch itself stopped |
| New devices | 5 min | Seen twice, so 5 to 10 min | Something new joined |
| Internet outage | 1 min | After it is over, within about 5 min, if it lasted 3 min or more | The internet was down |

Pi-hole's page, the internet (`1.1.1.1`) and the modem (`192.168.0.1`) are checked without an email. "It works again" is
also an email, after two good checks. A restart of `vault` takes about a minute and should send nothing.

If `vault` dies, expect two emails (vault, PDMLite), and one more after about half an hour (vault health). Pi-hole is on another
machine, `pve2`, and sends its own: lookups after a few minutes, blocking after about half an hour.
Gatus can't make one check wait for another.

If `pve` dies, `vault` dies with it: one more email at once, and one more after about half an hour. **Emails about
vault without one about pve** mean that only the virtual machine is down.

If `pve2` dies, Pi-hole dies with it, and the house has no names.

The pages of both (port 8006) are checked without an email.

The checks of `pve` and `pve2` are on the Pi since 2026-12-24. Their reports are set up with VaultServer's `monitor/README.md`. Install
here first, and there within 20 minutes, or an email comes about each missing report.

## After an internet outage

While the internet is down, nothing can be sent. This is how Gatus v5.38.0 behaves, read from its source and tried in the tests:

- **Something is still down when the internet returns:** its email then arrives. Gatus tries again at each failed check.
- **Something broke and recovered during the outage:** no email, ever. That includes the internet check itself.
- **"It works again"** is tried once. If that one fails, it doesn't come.

So home-watch looks at Gatus's list of internet failures every 5 minutes. When an outage of 3 minutes or more has ended, it
causes one email. `sudo home-watch` on the Pi shows when and how long it was, and whether the modem was down too: then the modem
or the Pi's own connection is to blame, otherwise the provider or the line. The email itself can't say this, because Gatus
doesn't put such texts in its emails. A power cut that also stops the Pi is not recorded.

## New devices

Every 5 minutes home-watch asks each address in `192.168.0.0/24` who is there (ARP, which every device does itself all the time). It
scans no ports. Everything seen in the **first 24 hours** counts as known, so look through that list once.

```bash
sudo home-watch                     # what is new, and recent outages
sudo home-watch all                 # everything it knows
sudo home-watch accept              # all of it is mine
sudo home-watch name 7 "Printer"    # number 7 gets a name, and is accepted
```

- One email per device, and none again for the same one, also after a restart. Several at once share one email.
- **Phones and laptops can make up their address.** One that changes it looks like a new device. Those cause at most one
  email a day, and the rest are only counted. Best is to switch it off for the home Wi-Fi: on an iPhone set
  **Private Wi-Fi Address** to **Fixed**, on Android choose **Use device MAC**. A stranger's phone also has a made-up address,
  so the second one on the same day is only in the count.
- A device that is asleep during every round isn't seen. A device that copies a known address isn't noticed. This is a
  helpful hint, not protection.
- The list stays on the Pi, for root only. Emails and pages only have a count.

## What the machines send

`vault` and `pve` send over Tailscale, to the address `100.98.174.6`, so that the token is encrypted on its way. `pve2` isn't on Tailscale and sends to
`192.168.0.221`. Names and tokens:

| What | Address ends in | How often | `success=false` when |
| --- | --- | --- | --- |
| vault, pve and pve2 health | `_vault-health`, `_pve-health`, `_pve2-health` | Every 5 min | Something has been wrong for a while. The machine decides, because one bad report sends an email |
| pve case | `_pve-case` | Every 5 min | The case is open, or was opened a moment ago. `pve` ends it once it is closed and the email has surely gone, for which it reads the results of the check Internet. So keep that name, and its interval of 1 minute. Silence means nothing here. It isn't on the dashboard |
| vault backup | `_vault-backup` | Every hour | The last good backup is more than 26 hours old |

```text
POST http://100.98.174.6:3002/api/v1/endpoints/_vault-health/external?success=true
POST http://100.98.174.6:3002/api/v1/endpoints/_vault-health/external?success=false&error=disk%2091%25%20full
Authorization: Bearer <token>
```

It answers 200, or 401 for a wrong token. `error` is URL-encoded, at most 100 characters, and shows on the pages, so it must hold no
file names or anything private. All use the same token, which can do nothing else. To see it, for pasting on those machines, log in to the Pi and run:

```bash
sudo bash ~/VaultAssist/setup/gatus.sh --show-report-token
```

Until they push, expect one email about each one's health 20 minutes after installing. To switch the backup check on, change
`enabled: false` to `true` in `config.yaml` and install again.

**If the test email doesn't arrive,** check the address that `--test-email` says it went to, or look in Gmail's Sent folder. The
script checks the sender's address and password, but not that the receiver exists. To enter them again, on the Pi:

```bash
sudo bash ~/VaultAssist/setup/gatus.sh --apply --new-mail
```

## Updating Gatus

1. Read the [release notes](https://github.com/TwiN/gatus/releases). Check again what it does with an email that fails.
2. Change the version and the digest in `compose.yaml`. `docker buildx imagetools inspect ghcr.io/twin/gatus:VERSION` shows the
   digest, and must list `linux/arm64`.
3. Merge when GitHub's tests pass, then run the commands under Install.

## What has been tried

GitHub runs the script on a throwaway arm64 machine with the real Gatus image and stand-ins for the Dell, Pi-hole, the modem, the
internet and Gmail: a wrong password, each thing down, slow or answering nonsense, outages, new devices, a late Tailscale address, a
restart of Docker, and removing it. On the Pi, every check was good and a test
email arrived through Gmail (2026-12-24). **Not tried there:** a real fault, a restart of the Pi, and a new device.

The Pi's kernel starts with memory limits for containers switched off, so Docker ignores `mem_limit` there. Gatus is held
by a limit on its own process instead.
