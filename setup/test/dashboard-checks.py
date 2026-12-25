"""Tests that no check of Gatus can fail without the dashboard saying so. Without Gatus or a network: python3 dashboard-checks.py"""

import os
import sys
import time

import yaml

root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
sys.dont_write_bytecode = True
sys.path.insert(0, os.path.join(root, "dashboard"))
import dashboard  # noqa: E402

with open(os.path.join(root, "gatus", "config.yaml"), encoding="utf-8") as f:
    config = yaml.safe_load(f)


class Fake:
    def __init__(self, value):
        self.value = value

    def look(self):
        return self.value, 1, None, None


def page(bad=None, silent=(), extra=()):
    """The page with every check fine but one. `extra` are checks that dashboard.py has never heard of."""
    checks = {}
    for pushed, entries in ((False, config["endpoints"]), (True, config["external-endpoints"] + list(extra))):
        for entry in entries:
            beat = entry.get("heartbeat", {}).get("interval") if pushed else entry["interval"]
            good = entry["name"] != bad
            result = {"good": good, "at": time.time() - 5, "twice": not good, "since": time.time() - 90, "at_least": False, "said": ""}
            if entry["name"] in silent or not entry.get("enabled", True):
                result = None
            checks[entry["name"]] = {"pushed": pushed, "every": dashboard.seconds(beat or 0), "enabled": entry.get("enabled", True), "result": result}
    now = time.time()
    sources = {
        "gatus": Fake(checks),
        "pihole": Fake({"blocking": "enabled", "total": 1, "share": 1.0}),
        "kuma": Fake({"total": 1, "down": 0}),
        "pi": Fake({"heat": 40, "disk_used": 10, "disk_free": 50, "memory_free": 60, "uptime": 9000, "clock": True}),
        "home-watch": Fake({"at": now, "new": 0, "known": 9, "learning": False, "outages": []}),
    }
    return dashboard.build(sources, {})


# News, not a state: nothing is expected to come in, and silence means nothing.
news = [e["name"] for e in config["external-endpoints"] if "heartbeat" not in e]
assert sorted(news) == ["Internet outage", "New devices", "Test", "pve case"], news

assert page(silent=news)["state"] == "ok", page(silent=news)["wrong"]
names = [e["name"] for e in config["endpoints"] + config["external-endpoints"] if e.get("enabled", True) and e["name"] not in news]
missed = [name for name in names if page(bad=name, silent=news)["state"] != "problem"]
assert not missed, f"the page says that all is right while these fail: {missed}"

new = [{"name": "new thing", "heartbeat": {"interval": "20m"}}]
assert page(silent=news, extra=new)["state"] == "ok"
failing = page(bad="new thing", silent=news, extra=new)
assert failing["state"] == "problem" and "new thing" in failing["wrong"][0]["text"], failing["wrong"]
assert page(silent=[*news, "new thing"], extra=new)["state"] == "unsure"
assert page(silent=news, extra=[{**new[0], "enabled": False}])["state"] == "ok"
print(f"{len(names)} checks, each of them noticed")
