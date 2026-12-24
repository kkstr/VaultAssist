#!/usr/bin/python3 -I
"""Notices new devices on the home network, and reports internet outages after they end. Runs on the Pi.

  sudo home-watch                    what is new, and the recent internet outages
  sudo home-watch all                also the devices that are already accepted
  sudo home-watch accept             accept everything that is new
  sudo home-watch accept 2           accept number 2
  sudo home-watch name 2 "Printer"   give number 2 a name, which also accepts it
  home-watch run                     one round. The timer does this every 5 minutes

It asks the home network who is there (ARP, what every device does before it talks to another one). It scans no ports and
looks nowhere else. Emails go through Gatus. The list of devices stays in one file that only root can read.
"""
import fcntl
import ipaddress
import json
import os
import socket
import struct
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime

NETWORK = ipaddress.ip_network("192.168.0.0/24")
GATUS = "http://127.0.0.1:3002"
TOKEN = "/etc/vaultassist/pi-token"
STATE = "/var/lib/vaultassist/home-watch.json"
RUN = "/run/vaultassist"
SUMMARY = RUN + "/home-watch.json"  # Counts only, for the dashboard.
WAITING = RUN + "/seen-once.json"
LEARN = 24 * 3600  # Everything seen in the first day counts as known.
OUTAGE = 150  # Seconds. Three failed checks in a row.
DAY = 24 * 3600
# How often a report is repeated to Gatus, in case Gmail didn't take the first one. Gatus sends one email for all of them.
REPEATS = 3


def load(path, default):
    try:
        with open(path) as f:
            return json.load(f)
    except FileNotFoundError:
        return default


def save(path, value, mode):
    """Replaces the file in one step, so that a power cut leaves the old or the new one."""
    with open(os.open(path + ".new", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, mode), "w") as f:
        json.dump(value, f, indent=1)
        f.flush()
        os.fsync(f.fileno())
    os.chmod(path + ".new", mode)
    os.replace(path + ".new", path)


def randomised(mac):
    """Phones and laptops make up such an address for privacy. A fixed one comes from the factory."""
    return bool(int(mac[:2], 16) & 2)


# Who is there


def home_card():
    """The network card on the home network, and its address there. The cable comes before the Wi-Fi."""
    cards = json.loads(subprocess.run(["ip", "-j", "-4", "address", "show", "up"], check=True, capture_output=True).stdout)
    for card in sorted(cards, key=lambda c: c["ifname"]):
        for address in card["addr_info"]:
            if ipaddress.ip_address(address["local"]) in NETWORK:
                return card["ifname"], address["local"]
    raise SystemExit("this machine is not on the home network")


def own_macs():
    macs = set()
    for card in os.listdir("/sys/class/net"):
        try:
            with open(f"/sys/class/net/{card}/address") as f:
                macs.add(f.read().strip())
        except OSError:
            pass
    return macs


def scan():
    """{hardware address: home address} of everything that answers."""
    card, own = home_card()
    found = {}
    with socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.htons(0x0806)) as s:
        s.bind((card, 0x0806))
        mac = s.getsockname()[4]
        question = struct.pack("!6s6sHHHBBH6s4s6s", b"\xff" * 6, mac, 0x0806, 1, 0x0800, 6, 4, 1, mac, socket.inet_aton(own), b"\0" * 6)

        def listen(seconds):
            end = time.monotonic() + seconds
            while (left := end - time.monotonic()) > 0:
                s.settimeout(left)
                try:
                    packet = s.recv(128)
                except TimeoutError:
                    return
                if len(packet) >= 42 and packet[12:22] == b"\x08\x06\x00\x01\x08\x00\x06\x04\x00\x02":
                    address = ipaddress.ip_address(packet[28:32])
                    if address in NETWORK:
                        found[packet[22:28].hex(":")] = str(address)

        for _ in range(3):
            for host in NETWORK.hosts():
                if str(host) != own:
                    s.send(question + host.packed)
                    listen(0.004)
            listen(1)
    for mac in own_macs():
        found.pop(mac, None)
    if not found:
        raise SystemExit("nothing at all answers on the home network, not even the modem")
    return found


# Gatus


def push(name, success, error=""):
    with open(TOKEN) as f:
        token = f.read().strip()
    query = urllib.parse.urlencode({"success": "true" if success else "false", "error": error})
    request = urllib.request.Request(
        f"{GATUS}/api/v1/endpoints/_{name}/external?{query}", method="POST", headers={"Authorization": "Bearer " + token}
    )
    with urllib.request.urlopen(request, timeout=60):  # Gatus answers once the email is sent.
        pass


def moment(text):
    return datetime.fromisoformat(text).timestamp()


def check(name):
    """Whether a check of Gatus passes now, and the times it didn't, as [start, end]. The end is None while it lasts."""
    with urllib.request.urlopen(f"{GATUS}/api/v1/endpoints/_{name}/statuses?page=1&pageSize=1", timeout=10) as answer:
        status = json.load(answer)
    down, start = [], None
    for event in status.get("events", []):
        if event["type"] == "UNHEALTHY":
            start = moment(event["timestamp"])
        elif event["type"] == "HEALTHY" and start is not None:
            down.append([start, moment(event["timestamp"])])
            start = None
    if start is not None:
        down.append([start, None])
    return status["results"][-1]["success"], down


def new_outages(internet, modem, after):
    outages = []
    for start, end in internet:
        if end is None or end - start < OUTAGE or start <= after:
            continue
        with_modem = any(s < end and (e is None or e > start) for s, e in modem)
        outages.append({"start": int(start), "end": int(end), "modem": with_modem})
    return outages


# One round


def notice(state, seen, waiting, now):
    """Adds what is new to the state. Returns what was seen for the first time, for the next round."""
    devices = state["devices"]
    learning = now < state["learning_until"]
    once = []
    for mac, address in seen.items():
        if mac in devices:
            continue
        # Twice, so that something that only passes by isn't reported.
        if learning or mac in waiting:
            devices[mac] = {"address": address, "first": int(now), "name": "", "accepted": learning, "mailed": learning}
        else:
            once.append(mac)
    return once


def due(state, now):
    """Whether an email about new devices should start now. Made-up addresses cause at most one a day."""
    new = {m: d for m, d in state["devices"].items() if not d["accepted"] and not d["mailed"]}
    if not new:
        return False
    if all(randomised(m) for m in new) and abs(now - state["random_mail"]) < DAY:
        return False
    if any(randomised(m) for m in new):
        state["random_mail"] = int(now)
    for device in new.values():
        device["mailed"] = True
    return True


def report(state, name, text):
    """Repeats a failure to Gatus over a few rounds, then clears it, so that the next one sends an email again."""
    left = state["reports"].get(name, 0)
    if left == 0:
        return
    if left > 1:
        push(name, False, text)
    else:
        push(name, True)
    state["reports"][name] = left - 1


def clock(t):
    return datetime.fromtimestamp(t).strftime("%a %d %b %H:%M")


def describe(outage):
    minutes = max(1, round((outage["end"] - outage["start"]) / 60))
    modem = "the modem did not answer either" if outage["modem"] else "the modem answered"
    return f"{clock(outage['start'])} to {clock(outage['end'])}, {minutes} min, {modem}"


def one_round():
    now = time.time()
    state = load(STATE, None)
    if state is None:
        state = {"learning_until": int(now) + LEARN, "devices": {}, "random_mail": 0, "outages": [], "outages_until": 0, "reports": {}}
    before = json.dumps(state)
    waiting = load(WAITING, [])
    try:
        save(WAITING, notice(state, scan(), waiting, now), 0o600)
        summarise(state, now)  # Already here, so that the count is right even if Gatus is down.
        online, internet = check("internet")
        found = new_outages(internet, check("modem")[1], state["outages_until"])
        if found:
            state["outages"] = (state["outages"] + found)[-20:]
            state["outages_until"] = found[-1]["end"]
            state["reports"]["internet-outage"] = REPEATS + 1
        # Without internet no email can leave, so everything waits.
        if online:
            if state["reports"].get("new-devices", 0) == 0 and due(state, now):
                state["reports"]["new-devices"] = REPEATS + 1
            count = sum(not d["accepted"] for d in state["devices"].values())
            report(state, "new-devices", f"{count} not accepted yet")
            if state["outages"]:
                report(state, "internet-outage", describe(state["outages"][-1]))
    finally:
        # Written only when something changed, to spare the SD card.
        if json.dumps(state) != before:
            save(STATE, state, 0o600)
    # Only once it is written down: on a failing SD card the next round would know nothing of this one.
    push("home-watch", True)
    summarise(state, now)


def summarise(state, now):
    accepted = sum(d["accepted"] for d in state["devices"].values())
    summary = {
        "at": now,
        "new": len(state["devices"]) - accepted,
        "known": accepted,
        "learning_until": state["learning_until"],
        "outages": state["outages"][-5:],
    }
    save(SUMMARY, summary, 0o644)


# For k


def show(state, everything):
    now = time.time()
    if now < state["learning_until"]:
        print(f"Still learning what belongs here, until {clock(state['learning_until'])}. Until then nothing counts as new.")
    listed = numbered(state)
    new = [(n, m, d) for n, m, d in listed if not d["accepted"]]
    print(f"{len(new)} new, {len(listed) - len(new)} known.")
    for number, mac, device in listed if everything else new:
        kind = "made-up address, as phones use" if randomised(mac) else "fixed address"
        name = device["name"] or ("known" if device["accepted"] else "NEW")
        print(f"{number:4}  {name:20}  {device['address']:15}  {mac}  since {clock(device['first'])}  {kind}")
    if new:
        print('Accept all: sudo home-watch accept     Name one: sudo home-watch name NUMBER "NAME"')
    print("\nInternet outages:" if state["outages"] else "\nNo internet outages recorded.")
    for outage in state["outages"][-10:]:
        print("  " + describe(outage))


def numbered(state):
    """Numbers follow the order in which devices were found, so they stay the same."""
    return [(n, mac, device) for n, (mac, device) in enumerate(state["devices"].items(), 1)]


def pick(state, text):
    for number, _, device in numbered(state):
        if str(number) == text:
            return device
    raise SystemExit(f"there is no number {text}")


def main(arguments):
    known = arguments in ([], ["all"], ["run"], ["accept"]) or (
        (len(arguments) == 2 and arguments[0] == "accept") or (len(arguments) == 3 and arguments[0] == "name")
    )
    if not known:
        print(__doc__, file=sys.stderr)
        raise SystemExit(2)
    if os.geteuid() != 0:
        raise SystemExit("this needs sudo")
    os.makedirs(RUN, exist_ok=True)
    with open(RUN + "/home-watch.lock", "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if arguments == ["run"]:
            one_round()
            return
        state = load(STATE, None)
        if state is None:
            raise SystemExit("nothing has been seen yet. The first round runs within 5 minutes")
        if arguments in ([], ["all"]):
            show(state, bool(arguments))
            return
        if arguments == ["accept"]:
            chosen = list(state["devices"].values())
        else:
            chosen = [pick(state, arguments[1])]
        for device in chosen:
            device["accepted"] = True
        if arguments[0] == "name":
            chosen[0]["name"] = "".join(c for c in arguments[2] if c.isprintable())[:40]
        save(STATE, state, 0o600)
        # Keep the age of what the last round saw.
        at = load(SUMMARY, {"at": 0})["at"]
        summarise(state, at)
        show(state, False)


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except urllib.error.HTTPError as error:
        raise SystemExit(f"Gatus answered {error.code} to {error.url.split('?')[0]}") from None
    except OSError as error:
        raise SystemExit(f"it stopped: {error}") from None
