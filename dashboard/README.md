# The dashboard on the Pi

One page that says whether everything at home is all right, and if not, what is wrong and since when. k asked for it, on the
Pi (2026-12-24). How it is built and what it shows is Claude's proposal. On the Pi since 2026-12-24.

At home: `http://192.168.0.221`. With Tailscale on, also away from home: `http://raspi` or `http://100.98.174.6`.

It only looks. It has nothing to press, sends no email (Gatus does that), and passes on no other page.

## Install

Gatus has to be there first: [gatus/README.md](../gatus/README.md). Then make two keys. Both can be skipped with Enter, and
then the page shows less:

- **Pi-hole's app password**, for the numbers: in Pi-hole's admin page, **Settings > Web interface / API**, switch **Basic** to
  **Expert**, then **Configure app password**. It replaces an older app password, if there is one. Save it in Dashlane.
- **Uptime Kuma's key**, for the count of its monitors: in Uptime Kuma, **Settings > API Keys > Add API Key**.

Copy the files, in PowerShell on the main PC:

```powershell
cd C:\Users\krist\Documents\VSC\VaultAssist
git pull
scp -r setup dashboard krist@raspi:VaultAssist/
```

Then log in to the Pi (`ssh krist@raspi`) and run:

```bash
sudo bash ~/VaultAssist/setup/dashboard.sh --apply
```

It tries each key before keeping it. Without `--apply` it only checks. The same commands update it and ask nothing. For new
keys, on the Pi:

```bash
sudo bash ~/VaultAssist/setup/dashboard.sh --apply --new-keys
```

### Undo

Only to take it away again, on the Pi:

```bash
sudo bash ~/VaultAssist/setup/dashboard.sh --undo
```

## Where the page gets things

| On the page | From | With what access |
| --- | --- | --- |
| PDMLite, `vault`, `pve`, `pve2`, `nas`, lookups, ad blocking, internet, modem, backups | Gatus on the Pi itself | None needed |
| Blocking on or off, lookups in 24 hours, share blocked | Pi-hole's API, encrypted, at its home address | App password |
| How many of Kuma's monitors are fine | Uptime Kuma's `/metrics`, on the Pi itself | API key, which can only read that |
| New devices, as a count, and past outages | A small file from home-watch, with counts only | None needed |
| Temperature, SD card, memory, running time | The Pi | None needed |

- **The vault needs no key,** because `/health` says enough.
- **The app password is the weakest access that Pi-hole has, and it is not weak.** It can't change settings, but it can read who looked
  up what and switch blocking off. That is why it is only on the Pi, only root can read the file, and the page asks for
  nothing but the totals. Leaving it out costs three lines on the page: Gatus still tests the blocking for real.
- **Pi-hole's container isn't on Tailscale**, so the password goes to `https://192.168.0.13`. `pihole.crt` is the public half of
  that page's certificate and no secret. The dashboard trusts nothing else, so it can't be tricked into sending the password to
  another machine. After Pi-hole's container is built again, it needs the new one:
  [the steps](https://github.com/kkstr/ServerDocumentation/blob/main/guests/pihole/README.md#build-it-again).
- "Open Pi-hole" only works at home. Away from home, see
  [its notes](https://github.com/kkstr/ServerDocumentation/blob/main/guests/pihole/README.md).
- Neither key reaches the browser, the logs or a command line. Looked-up names, device lists and file names aren't in the page.

## How to read it

- **Green tick:** checked recently, and fine. **Red `!`:** wrong. **Yellow `?`:** can't be told, because an answer is missing or too
  old. Old values stay visible with their age, but never green. **Grey dash:** for information.
- A check that failed once is yellow. It becomes red at the second failure, a little before Gatus sends its email.
- The Pi's own limits: 80 °C, SD card 90% full, less than 10% of memory free.
- New devices and past outages don't turn the page red.
- "For at least": Gatus restarted in the meantime, so it may have started earlier.
- If the page can't reach the Pi for 45 seconds, it says so and fades.

## How it is made

One Python file and three small files for the page, run by systemd, with only what Debian already has (`python3`, `python3-yaml`).
That leaves no image or packages to download or update separately, it writes nothing to the SD card, and a rebuild is one script.

**Why not a ready-made one?** Homepage and Homarr have tiles for Kuma, Gatus and Pi-hole, but as far as their documentation goes they show
neither how old a value is nor one answer for everything with a "since when", and each is another container to keep up to date.

- It runs as a user of its own that systemd makes up, without any rights. It can reach the home network, Tailscale and the Pi
  itself, and nothing on the internet.
- systemd holds the two addresses, so a Tailscale address that comes late is no problem. No router port is needed or opened.
- **No login (proposed):** only the home network and Tailscale reach it, it shows nothing private and changes nothing. A login
  would be one more password for a page that is meant to be glanced at. Guests on the Wi-Fi can see it.
- What Gatus checks and how often is read from Gatus's own settings, so it is written down once.
- **A solar controller** gets its own card: the comment "A card for a solar controller goes here" in `dashboard.py` marks the place.
- **A check that is new in Gatus** shows up by itself under "Other checks", until it gets a line of its own in `dashboard.py`. Checks without a rhythm stay
  out, because their silence means nothing: `pve case`, new devices, past outages and the test. Gatus sends the emails about those.
- **When k turns Uptime Kuma off,** take its source and card out of `dashboard.py`, or the page will stay yellow.

## What has been tried

GitHub installs it on a throwaway arm64 machine beside the real Gatus, Uptime Kuma and Pi-hole. Each source is made to be down, slow,
wrong or silent, with a wrong password, a wrong clock, restarts and a late Tailscale address. A real browser looks at the page at
phone and desktop width, light and dark. On the Pi it answers at home and over Tailscale
(2026-12-24). **Not tried:** a restart of the Pi, and a real phone.
