#!/usr/bin/python3 -I
"""One page that says whether everything at home is all right. Runs on the Pi and only looks: see README.md in this folder.

It asks every source in the background and keeps the last answer in memory. The browser gets the page and /status.json,
made here from those answers. No address of a source, password or key is in either. It writes nothing to disk.
"""
import base64
import ipaddress
import json
import os
import re
import signal
import socket
import ssl
import sys
import threading
import time
import urllib.error
import urllib.request
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import yaml

GATUS = "http://127.0.0.1:3002"
KUMA = "http://127.0.0.1:3001"
PIHOLE = "https://192.168.0.13"  # Encrypted, because of the password. pihole.crt is how the dashboard knows it.
GATUS_CONFIG = "/etc/vaultassist/gatus/config.yaml"
HOME_WATCH = "/run/vaultassist/home-watch.json"
HEAT = "/sys/class/thermal/thermal_zone0/temp"
CLOCK_IS_SET = "/run/systemd/timesync/synchronized"
FILES = os.path.dirname(os.path.realpath(__file__))
TIMEOUT = 5
HOT, FULL, LOW_MEMORY = 80, 90, 10  # Degrees, and percent. A Pi 4 slows itself down from 80 degrees.

OK, UNSURE, PROBLEM, PLAIN = "ok", "unsure", "problem", "plain"


class Trouble(Exception):
    """Why a source gives nothing. The text goes on the page, so it is always one of ours."""


# Asking


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *_):
        return None


# Pi-hole is the only one asked with https, so its own certificate is the only one that is trusted.
encrypted = urllib.request.HTTPSHandler(context=ssl.create_default_context(cafile=os.path.join(FILES, "pihole.crt")))
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect, encrypted)


def ask(url, headers=None, body=None, method=None):
    request = urllib.request.Request(url, headers=headers or {}, data=body, method=method)
    with opener.open(request, timeout=TIMEOUT) as answer:
        text = answer.read(2_000_001)
    if len(text) > 2_000_000:
        raise ValueError("too long")
    return text


def number(value, low=0, high=10**12):
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not low <= value <= high:
        raise ValueError("not a number that makes sense")
    return value


def credential(name):
    """systemd hands these over in memory, to this service only. Empty means that k skipped it."""
    try:
        with open(os.path.join(os.environ.get("CREDENTIALS_DIRECTORY", "/nonexistent"), name)) as f:
            return f.read().strip()
    except OSError:
        return ""


class Source:
    """Asks one source again and again, and remembers the last good answer and since when it fails."""

    def __init__(self, name, every, fetch):
        self.name, self.every, self.fetch = name, every, fetch
        self.lock = threading.Lock()
        self.value, self.at = None, None
        self.trouble, self.since = None, None
        self.asked_since = time.monotonic()

    def round(self):
        try:
            value, trouble = self.fetch(), None
        except Trouble as e:
            trouble = str(e)
        except urllib.error.HTTPError as e:
            trouble = f"{self.name} answers with an error ({int(e.code)})"
        except OSError:
            trouble = f"{self.name} does not answer"
        except Exception:  # Whatever a source sends, the other sources and the page go on.
            trouble = f"{self.name} gives an answer that makes no sense"
        with self.lock:
            if trouble is None:
                self.value, self.at = value, time.monotonic()
                self.since = None
            elif self.trouble is None:
                self.since = time.time()
            changed = trouble != self.trouble
            self.trouble = trouble
        if changed:
            print(trouble or f"{self.name} answers again", flush=True)

    def forever(self):
        while True:
            self.round()
            time.sleep(self.every)

    def look(self):
        """(value, age, trouble, since). An answer that is too old is trouble too, for example when a source hangs."""
        with self.lock:
            now = time.monotonic()
            age = None if self.at is None else now - self.at
            trouble, since = self.trouble, self.since
            if trouble is None and (now - self.asked_since if age is None else age) > 3 * self.every + 2 * TIMEOUT:
                trouble = f"{self.name} takes too long to answer"
                since = time.time() - (age or 0)
            return self.value, age, trouble, since


# Gatus


def seconds(text):
    parts = re.findall(r"(\d+)(h|m|s)", str(text))
    return sum(int(n) * {"h": 3600, "m": 60, "s": 1}[unit] for n, unit in parts)


def moment(text):
    return datetime.fromisoformat(text).timestamp()


def fetch_gatus():
    """What Gatus watches comes from its own config file, so that it is written down in one place."""
    try:
        with open(GATUS_CONFIG) as f:
            config = yaml.safe_load(f)
    except OSError:
        raise Trouble("Gatus is not installed") from None
    checks = {}
    for pushed, entries in ((False, config["endpoints"]), (True, config["external-endpoints"])):
        for entry in entries:
            beat = entry.get("heartbeat", {}).get("interval") if pushed else entry["interval"]
            check = {"pushed": pushed, "every": seconds(beat or 0), "enabled": entry.get("enabled", True), "result": None}
            checks[entry["name"]] = check
            if not check["enabled"]:
                continue
            key = "_" + entry["name"].lower().replace(" ", "-")
            try:
                status = json.loads(ask(f"{GATUS}/api/v1/endpoints/{key}/statuses?page=1&pageSize=2"))
            except urllib.error.HTTPError as e:
                if e.code == 404:  # Nothing has come in since Gatus started.
                    continue
                raise
            results, events = status["results"], status["events"]
            last = results[-1]
            check["result"] = {
                "good": last["success"] is True,
                "at": moment(last["timestamp"]),
                "twice": len(results) > 1 and results[-2]["success"] is not True,
                "since": moment(events[-1]["timestamp"]),
                "at_least": len(events) == 1,
                "said": " ".join(str(e) for e in last.get("errors", []))[:120],
            }
    return checks


# Pi-hole


class PiHole:
    """Signs in with the app password, which can't change Pi-hole's settings, and only asks for two totals."""

    def __init__(self):
        self.session, self.wait_until = None, 0

    def sign_in(self):
        if time.monotonic() < self.wait_until:
            raise Trouble("Pi-hole refuses the dashboard's password")
        body = json.dumps({"password": credential("pihole-password")}).encode()
        try:
            answer = json.loads(ask(PIHOLE + "/api/auth", {"Content-Type": "application/json"}, body))
            self.session = answer["session"]["sid"]
            if not isinstance(self.session, str) or not re.fullmatch(r"[\w+/=-]{1,200}", self.session):
                self.session = None
                raise ValueError("no session")
        except urllib.error.HTTPError as e:
            if e.code in (400, 401, 403, 429):
                # Not again and again: Pi-hole would lock out k as well.
                self.wait_until = time.monotonic() + 900
                raise Trouble("Pi-hole refuses the dashboard's password") from None
            raise

    def get(self, path):
        if self.session is None:
            self.sign_in()
        try:
            return json.loads(ask(PIHOLE + path, {"X-FTL-SID": self.session}))
        except urllib.error.HTTPError as e:
            if e.code != 401:
                raise
        self.session = None  # It ran out, for example because Pi-hole restarted.
        self.sign_in()
        return json.loads(ask(PIHOLE + path, {"X-FTL-SID": self.session}))

    def fetch(self):
        if not credential("pihole-password"):
            return None
        queries = self.get("/api/stats/summary")["queries"]
        blocking = self.get("/api/dns/blocking")["blocking"]
        if blocking not in ("enabled", "disabled", "failure", "unknown"):
            raise ValueError("blocking")
        return {
            "total": int(number(queries["total"])),
            "share": float(number(queries["percent_blocked"], 0, 100)),
            "blocking": blocking,
        }

    def sign_out(self):
        if self.session:
            try:
                ask(PIHOLE + "/api/auth", {"X-FTL-SID": self.session}, method="DELETE")
            except (OSError, ValueError):
                pass


# Uptime Kuma


def fetch_kuma():
    key = credential("kuma-key")
    if not key:
        try:
            ask(KUMA + "/")
        except urllib.error.HTTPError as e:
            if e.code >= 400:
                raise
        return None
    login = base64.b64encode(b":" + key.encode()).decode()
    try:
        text = ask(KUMA + "/metrics", {"Authorization": "Basic " + login}).decode()
    except urllib.error.HTTPError as e:
        if e.code in (401, 403):
            raise Trouble("Uptime Kuma refuses the dashboard's key") from None
        raise
    if "# TYPE monitor_status " not in text:
        raise ValueError("not Kuma's numbers")
    # Only how many. The names and addresses in the labels go no further than this line.
    states = [int(float(line.rsplit(" ", 1)[1])) for line in text.splitlines() if line.startswith("monitor_status{")]
    return {"total": len(states), "down": states.count(0)}


# The Pi itself, and what home-watch noted


def fetch_pi():
    try:
        with open(HEAT) as f:
            heat = number(int(f.read()) / 1000, -40, 150)
    except (OSError, ValueError):
        heat = None
    disk = os.statvfs("/")
    with open("/proc/meminfo") as f:
        memory = {line.split(":")[0]: int(line.split()[1]) for line in f}
    with open("/proc/uptime") as f:
        uptime = float(f.read().split()[0])
    return {
        "heat": heat,
        "disk_used": 100 * (1 - disk.f_bavail / disk.f_blocks),
        "disk_free": disk.f_bavail * disk.f_frsize / 1e9,
        "memory_free": 100 * memory["MemAvailable"] / memory["MemTotal"],
        "uptime": uptime,
        "clock": os.path.exists(CLOCK_IS_SET),
    }


def fetch_home_watch():
    try:
        with open(HOME_WATCH) as f:
            found = json.load(f)
    except FileNotFoundError:
        raise Trouble("home-watch has not run yet") from None
    age = time.time() - number(found["at"])
    if age > 900 or age < -60:
        raise Trouble("home-watch has not run for a while")
    outages = [{"start": number(o["start"]), "end": number(o["end"]), "modem": o["modem"] is True} for o in found["outages"]]
    return {
        "at": found["at"],
        "new": int(number(found["new"])),
        "known": int(number(found["known"])),
        "learning": number(found["learning_until"]) > time.time(),
        "outages": outages,
    }


# The page's content


class Report:
    """Collects the cards and what is wrong. Ages are in seconds, and the browser counts on from there."""

    def __init__(self, first_seen):
        self.now = time.time()
        self.cards, self.wrong = [], []
        self.first_seen = first_seen  # Since when something is wrong, for what has no memory of its own.
        self.still_wrong = set()

    def card(self, title, link=None):
        self.cards.append({"title": title, "state": PLAIN, "lines": [], "link": link})

    def line(self, name, value, age=None, state=PLAIN, note=None):
        card = self.cards[-1]
        card["lines"].append({"name": name, "value": value, "age": None if age is None else max(0, round(age)), "state": state, "note": note})
        order = [PLAIN, OK, UNSURE, PROBLEM]
        card["state"] = max(card["state"], state, key=order.index)

    def tell(self, state, text, since=None, at_least=False):
        if since is None:
            self.still_wrong.add(text)
            since = self.first_seen.setdefault(text, self.now)
        self.wrong.append({"state": state, "text": text, "since": max(0, round(self.now - since)), "at_least": at_least})

    def finish(self):
        for text in list(self.first_seen):
            if text not in self.still_wrong:
                del self.first_seen[text]
        self.wrong.sort(key=lambda w: w["state"] != PROBLEM)
        problems = [w for w in self.wrong if w["state"] == PROBLEM]
        if problems:
            state, text = PROBLEM, "1 thing is wrong" if len(problems) == 1 else f"{len(problems)} things are wrong"
        elif self.wrong or any(c["state"] == UNSURE for c in self.cards):
            state, text = UNSURE, "Not everything can be checked right now"
        else:
            state, text = OK, "Everything is all right"
        return {"state": state, "text": text, "wrong": self.wrong, "cards": self.cards}


def build(sources, first_seen):
    r = Report(first_seen)
    gatus, _, gatus_trouble, gatus_since = sources["gatus"].look()
    shown = set()

    def check(name, label, good, bad, sentence):
        """One line from Gatus. `sentence` goes to the top of the page if it fails."""
        shown.add(name)
        if gatus_trouble or not gatus or name not in gatus:
            r.line(label, "Not known", state=UNSURE)
            return
        found, every, pushed = gatus[name]["result"], gatus[name]["every"], gatus[name]["pushed"]
        if found is None:
            r.line(label, "Nothing heard yet", state=UNSURE)
            r.tell(UNSURE, f"{name}: nothing heard yet since Gatus started")
            return
        age = r.now - found["at"]
        if age < -60:
            r.line(label, "Not known", state=UNSURE)
            r.tell(UNSURE, f"{name}: the last check is in the future, so the Pi's clock has changed")
        elif age > (2 if pushed else 3) * every + 60:
            r.line(label, "Old: " + (good if found["good"] else bad), age, UNSURE)
            r.tell(UNSURE, f"{name}: no recent check", found["at"])
        elif found["good"]:
            r.line(label, good, age, OK)
        elif pushed or found["twice"]:
            r.line(label, bad, age, PROBLEM, found["said"] if pushed else None)
            r.tell(PROBLEM, sentence, found["since"], found["at_least"])
        else:
            r.line(label, "Failed once, checking again", age, UNSURE)
            r.tell(UNSURE, f"{name}: failed once, checking again", found["since"])

    r.card("PDMLite", {"host": "vault", "port": 7300, "text": "Open the vault"})
    check("PDMLite", "Server", "Answers", "Does not answer", "PDMLite does not answer")
    check("PDMLite jobs", "Damage check and backups", "Well", "Problem", "The vault's damage check or a backup failed or is late")

    r.card("vault")
    check("vault", "On the home network", "Yes", "No", "vault does not answer")
    check("vault health", "Its own report", "Healthy", "Problem", "vault reports a problem, or stopped reporting")

    r.card("pve")
    check("pve", "On the home network", "Yes", "No", "pve does not answer")
    check("pve health", "Its own report", "Healthy", "Problem", "pve reports a problem, or stopped reporting")
    check("pve page", "Admin page", "Answers", "Does not answer", "pve's admin page does not answer")

    r.card("pve2")
    check("pve2", "On the home network", "Yes", "No", "pve2 does not answer")
    check("pve2 health", "Its own report", "Healthy", "Problem", "pve2 reports a problem, or stopped reporting")
    check("pve2 page", "Admin page", "Answers", "Does not answer", "pve2's admin page does not answer")

    r.card("nas")
    check("nas", "Photos and files", "Answers", "Does not answer", "The photos and files on nas do not answer")

    r.card("Pi-hole", {"host": "pihole", "port": 8080, "path": "/admin/", "text": "Open Pi-hole"})
    check("Pi-hole DNS", "Lookups", "Answered", "Not answered", "Pi-hole does not answer lookups, so the house has no names")
    check("Pi-hole blocking", "A known ad name", "Blocked", "Not blocked", "Pi-hole does not block ads")
    check("Pi-hole page", "Admin page", "Answers", "Does not answer", "Pi-hole's admin page does not answer")
    numbers, age, trouble, since = sources["pihole"].look()
    stale = UNSURE if trouble else PLAIN
    if trouble:
        r.tell(UNSURE, trouble, since)
    if numbers:
        blocking = {"enabled": "On", "disabled": "Off"}.get(numbers["blocking"], "Not known")
        if trouble or blocking == "Not known":
            r.line("Blocking", blocking, age, UNSURE)
        else:
            r.line("Blocking", blocking, age, OK if blocking == "On" else PROBLEM)
            if blocking == "Off":
                r.tell(PROBLEM, "Blocking is switched off in Pi-hole")
        r.line("Lookups, last 24 hours", f"{numbers['total']:,}", age, stale)
        r.line("Share blocked", f"{numbers['share']:.1f}%", age, stale)
    elif trouble:
        r.line("Blocking and numbers", "Not known", state=UNSURE)
    elif age is None:
        r.line("Blocking and numbers", "Not asked yet", state=UNSURE)
    else:
        r.line("Blocking and numbers", "Not set up")

    watch, _, watch_trouble, watch_since = sources["home-watch"].look()
    watch_age = r.now - watch["at"] if watch else None
    r.card("Internet")
    check("Internet", "Internet", "Connected", "Down", "The internet is down")
    check("Modem", "Modem", "Answers", "Does not answer", "The modem does not answer")
    if watch:
        stale = UNSURE if watch_trouble else PLAIN
        for outage in reversed(watch["outages"][-3:]):
            minutes = max(1, round((outage["end"] - outage["start"]) / 60))
            length = f"{minutes} min" if minutes < 120 else f"{minutes / 60:.0f} hours"
            r.line("Outage", length + (", modem too" if outage["modem"] else ""), r.now - outage["end"], stale)
        if not watch["outages"]:
            r.line("Outages", "None recorded", watch_age, stale)
    else:
        r.line("Outages", "Not known", state=UNSURE)

    r.card("Backups")
    if gatus and not gatus_trouble and gatus.get("vault backup", {}).get("enabled") is False:
        r.line("Nightly backup", "Not connected yet")
    else:
        check("vault backup", "Nightly backup", "Good", "Too old", "The vault's last good backup is too old")

    r.card("New devices")
    if watch:
        if watch_trouble:
            r.line("Not accepted yet", str(watch["new"]), watch_age, UNSURE)
        else:
            r.line("Not accepted yet", str(watch["new"]), watch_age, note="On the Pi: sudo home-watch" if watch["new"] else None)
        r.line("Known", str(watch["known"]) + (", still learning" if watch["learning"] else ""), watch_age, UNSURE if watch_trouble else PLAIN)
    else:
        r.line("Not accepted yet", "Not known", state=UNSURE)
    if watch_trouble:
        r.tell(UNSURE, watch_trouble, watch_since)

    # A card for a solar controller goes here, once there is one: a Source with its own fetch, then r.card and r.line.

    pi, age, trouble, since = sources["pi"].look()
    r.card("This Pi")
    if pi and not trouble:

        def limit(label, value, bad, sentence):
            r.line(label, value, age, PROBLEM if bad else OK)
            if bad:
                r.tell(PROBLEM, sentence)

        if pi["heat"] is None:
            r.line("Temperature", "Not known", age, UNSURE)
        else:
            limit("Temperature", f"{pi['heat']:.0f} °C", pi["heat"] >= HOT, "The Pi is too hot")
        limit("SD card", f"{pi['disk_used']:.0f}% full, {pi['disk_free']:.0f} GB free", pi["disk_used"] >= FULL, "The Pi's SD card is nearly full")
        limit("Memory", f"{pi['memory_free']:.0f}% free", pi["memory_free"] < LOW_MEMORY, "The Pi is short of memory")
        days, hours = divmod(int(pi["uptime"] // 3600), 24)
        r.line("Running for", f"{days} days {hours} h" if days else f"{hours} h {int(pi['uptime'] // 60) % 60} min", age)
        if not pi["clock"]:
            r.line("Clock", "Not set since the start", age, UNSURE)
            r.tell(UNSURE, "The Pi's clock is not set yet, so times may be wrong")
    else:
        r.line("Its own state", "Not known", state=UNSURE)
        r.tell(UNSURE, "The Pi's own state can't be read", since)

    _, age, _, _ = sources["gatus"].look()
    r.card("Gatus", {"host": "pi", "port": 3002, "text": "Open Gatus"})
    if gatus_trouble or gatus is None:
        r.line("Gatus", "Not answering" if gatus_trouble else "Not asked yet", age, PROBLEM if gatus_trouble else UNSURE)
        if gatus_trouble:
            r.tell(PROBLEM, gatus_trouble + ", so most checks are missing", gatus_since)
    else:
        r.line("Gatus", "Answers", age, OK)
    check("Home watch", "home-watch", "Runs", "Stopped", "home-watch on the Pi has stopped")

    # A check that was added to Gatus and forgotten here. Those without a rhythm are news, such as a new device, and stay out.
    if gatus and not gatus_trouble:
        others = [name for name, c in gatus.items() if name not in shown and c["enabled"] and c["every"]]
        if others:
            r.card("Other checks")
        for name in others:
            check(name, name, "Good", "Problem", f"Gatus reports a problem: {name}")

    kuma, age, trouble, since = sources["kuma"].look()
    r.card("Uptime Kuma", {"host": "pi", "port": 3001, "text": "Open Uptime Kuma"})
    if trouble:
        r.line("Uptime Kuma", "Not known", age, UNSURE)
        r.tell(UNSURE, trouble, since)
    elif age is None:
        r.line("Uptime Kuma", "Not asked yet", state=UNSURE)
    elif kuma is None:
        r.line("Uptime Kuma", "Answers", age, OK, "Without a key, its monitors are not shown")
    elif kuma["total"] == 0:
        r.line("Monitors", "None", age, UNSURE)
    else:
        r.line("Monitors", f"{kuma['total'] - kuma['down']} of {kuma['total']} fine", age, PROBLEM if kuma["down"] else OK)
        if kuma["down"]:
            r.tell(PROBLEM, "Uptime Kuma sees something down")
    return r.finish()


# Serving

PAGES = {
    "/": ("index.html", "text/html"),
    "/style.css": ("style.css", "text/css"),
    "/app.js": ("app.js", "text/javascript"),
}


def known_host(host):
    """Only the Pi's own names, so that a website elsewhere can't point its name here and read the page."""
    name = host.rsplit(":", 1)[0].lower() if not host.endswith("]") else host
    if name in ("raspi", "raspi.local", "raspi.lan", "raspi.home", "localhost"):
        return True
    if name.startswith("raspi.") and name.endswith(".ts.net"):
        return True
    try:
        ipaddress.ip_address(name)
        return True
    except ValueError:
        return False


class Handler(BaseHTTPRequestHandler):
    timeout = 10
    server_version, sys_version = "dashboard", ""
    sources, first_seen, lock, files = {}, {}, threading.Lock(), {}

    def do_GET(self):
        path = self.path.split("?")[0]
        if not known_host(self.headers.get("Host", "")):
            self.reply(403, "text/plain", b"This name is not known here. Use the Pi's address.\n")
        elif path == "/status.json":
            with self.lock:
                status = build(self.sources, self.first_seen)
            self.reply(200, "application/json", json.dumps(status).encode())
        elif path in self.files:
            self.reply(200, PAGES[path][1], self.files[path])
        else:
            self.reply(404, "text/plain", b"Not here.\n")

    do_HEAD = do_GET

    def reply(self, status, kind, body):
        self.send_response(status)
        self.send_header("Content-Type", kind + "; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header(
            "Content-Security-Policy",
            "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; img-src data:; "
            "form-action 'none'; base-uri 'none'; frame-ancestors 'none'",
        )
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def log_message(self, *_):
        pass


class Server(ThreadingHTTPServer):
    def handle_error(self, *_):
        pass  # A browser that went away.


def make_sources(pihole):
    return {
        "gatus": Source("Gatus", 20, fetch_gatus),
        "pihole": Source("Pi-hole", 60, pihole.fetch),
        "kuma": Source("Uptime Kuma", 60, fetch_kuma),
        "home-watch": Source("home-watch", 20, fetch_home_watch),
        "pi": Source("The Pi", 10, fetch_pi),
    }


def main():
    pihole = PiHole()
    Handler.sources = make_sources(pihole)
    if sys.argv[1:2] == ["--try"]:  # For setup/dashboard.sh: ask one source once, to see whether k's key works.
        source = Handler.sources[sys.argv[2]]
        source.round()
        pihole.sign_out()
        sys.exit(1 if source.trouble else 0)
    for path, (name, _) in PAGES.items():
        with open(os.path.join(FILES, name), "rb") as f:
            Handler.files[path] = f.read()
    # systemd opens the ports, so this needs no rights of its own, and a late Tailscale address does no harm.
    count = int(os.environ.get("LISTEN_FDS", "0"))
    if not count or os.environ.get("LISTEN_PID") != str(os.getpid()):
        sys.exit("start this with: systemctl start dashboard")
    for source in Handler.sources.values():
        threading.Thread(target=source.forever, daemon=True).start()
    for fd in range(3, 3 + count):
        server = Server(("", 0), Handler, bind_and_activate=False)
        server.socket.close()
        server.socket = socket.socket(fileno=fd)
        server.daemon_threads = True
        threading.Thread(target=server.serve_forever, daemon=True).start()
    signal.sigwait({signal.SIGTERM, signal.SIGINT})
    pihole.sign_out()


if __name__ == "__main__":
    signal.pthread_sigmask(signal.SIG_BLOCK, {signal.SIGTERM, signal.SIGINT})
    main()
