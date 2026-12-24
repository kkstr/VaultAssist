# Rebuild the Pi

From a blank SD card to a Pi that watches the house again. Needed: this repository, Dashlane, and about an hour.

**This guide has never been followed from start to end.** The Pi was set up by hand before anything was written down, and these steps
were worked out afterwards from the machine and k's messages. The last table says what has been tried. Correct the guide when
you use it.

While the Pi is away nothing else stops. Only the alerts and the backup way in are gone.

| Lost with the SD card | How bad |
| --- | --- |
| Uptime Kuma's monitors, login and history | Made again by hand in step 5. There is no copy of its volume yet |
| home-watch's names for devices | It learns again for 24 hours. Past outages are gone |
| Gatus's history | Gone, as at every restart |
| Keys and tokens | Made again below |

## 1. The system

1. On the main PC, use Raspberry Pi Imager: Raspberry Pi 4, **Raspberry Pi OS Lite (64-bit)**, which is the Debian 13 kind.
2. In its settings: host name `raspi`, user `krist` with a password from Dashlane, time zone Australia/Sydney, the home Wi-Fi, and SSH
   **with public key only**, using the main PC's public key.
3. Start the Pi with the network cable in. The modem has a reserved address for it, `192.168.0.221`, tied to its
   hardware, so the same Pi gets it again. A different Pi needs new reservations at `http://192.168.0.1`.
4. The Pi has a new host key: on the main PC, `ssh-keygen -R raspi` and `ssh-keygen -R 192.168.0.221`. Then
   `ssh krist@192.168.0.221`.

Check that passwords are off: `sudo sshd -T | grep -i passwordauthentication` must say `no`. If not:

```bash
echo 'PasswordAuthentication no' | sudo tee /etc/ssh/sshd_config.d/00-keys-only.conf
sudo sshd -t && sudo systemctl reload ssh
```

Keep that session open until a second one works.

## 2. Tailscale

First delete the old `raspi` in [Tailscale's admin page](https://login.tailscale.com/admin/machines), or the new one becomes `raspi-1`.
Install it as [Tailscale describes for Debian](https://tailscale.com/download/linux), then:

```bash
sudo tailscale up --ssh
sudo tailscale set --auto-update
```

In the admin page, switch key expiry off for it, and change its IPv4 address to `100.98.174.6` in the menu beside its name. If that isn't possible, put the
new address in `gatus/compose.yaml`, `setup/gatus.sh`, `dashboard/dashboard.socket` and the Dell's setting for its pushes.

## 3. Its own DNS, and updates

Do this before relying on alerts: the modem hands out Pi-hole, and the Pi must not depend on it. On the Pi:

```bash
mkdir -p ~/VaultAssist
```

Copy the files, in PowerShell on the main PC:

```powershell
cd C:\Users\krist\Documents\VSC\VaultAssist
git pull
scp -r setup gatus home-watch dashboard krist@raspi:VaultAssist/
```

On the Pi:

```bash
sudo bash ~/VaultAssist/setup/own-dns.sh --apply && sudo reboot
```

Wait a minute, log in to the Pi again, and run:

```bash
bash ~/VaultAssist/setup/own-dns.sh
sudo bash ~/VaultAssist/setup/auto-updates.sh --apply
```

## 4. Docker

Install Docker Engine with Compose from Docker's own packages, as [Docker describes for Debian](https://docs.docker.com/engine/install/debian/).
VaultServer's `setup/docker.sh` is for the Dell's Ubuntu. Don't put anyone in the `docker` group, because that equals root.

## 5. Uptime Kuma

Only while k still uses it:

```bash
sudo docker run -d --restart=always -p 3001:3001 -v uptime-kuma:/app/data --name uptime-kuma louislam/uptime-kuma:2
```

Open `http://raspi:3001`, make the login, add email through Gmail with an app password, and add the Dell: TCP port, `100.109.203.88`,
port 22. Send a test email.

## 6. Gatus, home-watch and the dashboard

Log in to the Pi (`ssh krist@raspi`) and run:

```bash
sudo bash ~/VaultAssist/setup/gatus.sh --apply
sudo bash ~/VaultAssist/setup/gatus.sh --test-email
sudo bash ~/VaultAssist/setup/dashboard.sh --apply
sudo bash ~/VaultAssist/setup/gatus.sh --show-report-token
```

Give `vault`, `pve` and `pve2` the new token, as VaultServer describes. The dashboard asks for two keys: see [dashboard/README.md](dashboard/README.md).
If Pi-hole's container was built again too, put its new certificate in `dashboard/pihole.crt` first.

Only if the Pi gave the third vote for the Proxmox cluster before: its certificates are gone, so it is set up afresh, as
[qdevice/README.md](qdevice/README.md) says under "Taking it back". The cluster works without it meanwhile, as long as both nodes are on.

## 7. Check

On the Pi:

```bash
sudo bash ~/VaultAssist/setup/gatus.sh
sudo bash ~/VaultAssist/setup/dashboard.sh
sudo bash ~/VaultAssist/setup/auto-updates.sh
```

Restart the Pi once and run it again. Then stop the vault for five minutes on purpose and see that the email comes.
Record the date in [CHANGELOG.md](CHANGELOG.md).

## Undo

Not part of a rebuild. Each script takes back what it did. On the Pi, only the line that is wanted:

```bash
sudo bash ~/VaultAssist/setup/dashboard.sh --undo
sudo bash ~/VaultAssist/setup/gatus.sh --undo
sudo bash ~/VaultAssist/setup/auto-updates.sh --undo
sudo bash ~/VaultAssist/setup/own-dns.sh --undo
```

## What has been tried

| Step | Tried |
| --- | --- |
| 1. The system | Done once by hand by k, not from this text |
| 2. Tailscale | Done once by hand by k. Giving it its old address again has not been tried |
| 3. `own-dns.sh` | On the Pi, with a restart, and on GitHub |
| 3. `auto-updates.sh` | Only on GitHub |
| 4. Docker | Done once by hand by k, not from this text |
| 5. Uptime Kuma | That command was used on the Pi. A restore of its volume has never been tried |
| 6. Gatus and the dashboard | Only on GitHub, with stand-ins |
| 7. Check | Not yet |
