#!/usr/bin/python3
"""Stand-ins for the Dell, Pi-hole, the modem, the internet and Gmail. Only for GitHub Actions: see gatus.sh here.

Each one looks at its file in CONTROL for how to behave now: ok (or no file), slow, nonsense, or a word of its own.
Being down is done with the firewall, by the test itself. The login of the made-up mail server is made by the test.
"""
import base64
import json
import os
import socket
import socketserver
import ssl
import struct
import sys
import threading
import time
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

CONTROL = sys.argv[1]


def mode(name):
    try:
        with open(f"{CONTROL}/{name}") as f:
            return f.read().strip()
    except FileNotFoundError:
        return "ok"


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True
    request_queue_size = 100


class Tcp(socketserver.BaseRequestHandler):
    def handle(self):
        self.request.settimeout(5)
        try:
            self.request.recv(100)
        except OSError:
            pass


class Dns(socketserver.BaseRequestHandler):
    def handle(self):
        packet, sock = self.request
        end = packet.index(b"\0", 12) + 5
        blocked = b"doubleclick" in packet and mode("blocking") == "ok"
        behaviour = mode("dns")
        if behaviour == "slow":
            time.sleep(8)
        if behaviour == "nonsense":
            sock.sendto(b"nonsense", self.client_address)
            return
        answer = socket.inet_aton("0.0.0.0" if blocked else "192.0.2.80")
        reply = packet[:2] + b"\x81\x80\0\1\0\1\0\0\0\0" + packet[12:end] + b"\xc0\x0c\0\1\0\1" + struct.pack("!IH", 2, 4) + answer
        sock.sendto(reply, self.client_address)


class Udp(socketserver.ThreadingUDPServer):
    daemon_threads = True


class Http(BaseHTTPRequestHandler):
    name = "modem"

    def log_message(self, *_):
        pass

    def send(self, text, status=200, kind="text/plain"):
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(text)))
        self.end_headers()
        self.wfile.write(text.encode())

    def do_GET(self):
        behaviour = mode(self.name)
        if behaviour == "slow":
            time.sleep(20)
        if behaviour == "nonsense":
            self.send("<<nonsense>>")
        elif behaviour == "error":
            self.send('{"error": "the vault could not be opened"}', 500)
        else:
            self.answer()

    def answer(self):
        self.send("the modem's page")


class Vault(Http):
    name = "vault"

    def answer(self):
        known = self.path in ("/health", "/health/jobs")
        self.send("ok" if known else "no", 200 if known else 404)


class Proxmox(Http):
    name = "pve-page"


class Proxmox2(Http):
    name = "pve2-page"


class PiHole(Http):
    """The admin page and the few API answers that the dashboard asks for, in the shape of Pi-hole v6."""

    name = "pihole-page"

    def answer(self):
        if mode("pihole-api") == "real":
            self.pass_on()
        elif self.path.startswith("/api/"):
            self.api()
        else:
            self.send("the admin page")

    def pass_on(self):
        """To a real Pi-hole in Docker."""
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0)) or None
        headers = {k: v for k, v in self.headers.items() if k.lower() in ("x-ftl-sid", "content-type")}
        request = urllib.request.Request("http://192.168.0.221:18080" + self.path, body, headers, method=self.command)
        try:
            with urllib.request.urlopen(request, timeout=10) as answer:
                self.send(answer.read().decode(), answer.status)
        except urllib.error.HTTPError as e:
            self.send(e.read().decode(), e.code)

    def do_POST(self):
        if mode("pihole-api") == "real":
            self.pass_on()
            return
        with open(f"{CONTROL}/pihole-tries", "a") as f:
            f.write("x")
        given = json.loads(self.rfile.read(int(self.headers["Content-Length"])))["password"]
        good = given == mode("pihole-password") and mode("pihole-api") != "refuse"
        session = {"valid": good, "sid": "made-up-session" if good else None}
        self.send(json.dumps({"session": session}), 200 if good else 401)

    def do_DELETE(self):
        self.pass_on() if mode("pihole-api") == "real" else self.send("", 204)

    def api(self):
        behaviour = mode("pihole-api")
        if behaviour == "slow":
            time.sleep(20)
        if behaviour == "nonsense":
            self.send('{"queries": {"total": "<b>many</b>", "percent_blocked": -5}}')
        elif behaviour == "refuse" or self.headers.get("X-FTL-SID") != "made-up-session":
            self.send("{}", 401)
        elif self.path == "/api/stats/summary":
            self.send('{"queries": {"total": 4321, "percent_blocked": 12.5}}')
        else:
            self.send('{"blocking": "%s", "timer": null}' % ("disabled" if behaviour == "off" else "enabled"))


class Mail(socketserver.StreamRequestHandler):
    """Just enough of a mail server, over TLS. It wants the login that the test made up."""

    timeout = 30

    def say(self, text):
        self.wfile.write(text.encode() + b"\r\n")

    def handle(self):
        with open(f"{CONTROL}/login") as f:
            user, password = f.read().split()
        good = base64.b64encode(f"\0{user}\0{password}".encode()).decode()
        signed_in = False
        self.say("220 stand-in")
        while line := self.rfile.readline().decode(errors="replace").strip():
            word = line.split()[0].upper()
            if word == "EHLO":
                self.say("250-stand-in\r\n250 AUTH PLAIN")
            elif word == "AUTH":
                signed_in = line.split()[-1] == good and mode("mail") != "refuse"
                self.say("235 welcome" if signed_in else "535 wrong login")
            elif word == "DATA" and signed_in:
                self.say("354 go on")
                text = b""
                while not text.endswith(b"\r\n.\r\n"):
                    text += self.rfile.readline()
                with open(f"{CONTROL}/mail-{time.time_ns()}", "wb") as f:
                    f.write(text)
                self.say("250 taken")
            elif word == "QUIT":
                self.say("221 bye")
                return
            else:
                self.say("250 fine" if signed_in or word in ("NOOP", "RSET", "HELO") else "530 sign in first")


class MailServer(Server):
    def get_request(self):
        connection, address = super().get_request()
        connection.settimeout(10)
        return self.tls.wrap_socket(connection, server_side=True), address

    def handle_error(self, *_):
        pass


def start(server):
    threading.Thread(target=server.serve_forever, daemon=True).start()


start(Server(("192.168.0.110", 22), Tcp))
start(Server(("1.1.1.1", 443), Tcp))
start(Udp(("192.168.0.13", 53), Dns))
start(ThreadingHTTPServer(("192.168.0.1", 80), Http))
start(ThreadingHTTPServer(("100.109.203.88", 7300), Vault))
start(ThreadingHTTPServer(("192.168.0.13", 8080), PiHole))
encrypted = ThreadingHTTPServer(("192.168.0.13", 443), PiHole)
tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
tls.load_cert_chain(f"{CONTROL}/pihole.crt", f"{CONTROL}/pihole.key")
# The greeting is left to each connection's own thread, so that a lost one doesn't hold up the others.
encrypted.socket = tls.wrap_socket(encrypted.socket, server_side=True, do_handshake_on_connect=False)
start(encrypted)
mail = MailServer(("203.0.113.25", 465), Mail)
mail.tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
mail.tls.load_cert_chain(f"{CONTROL}/mail.crt", f"{CONTROL}/mail.key")
start(mail)
start(Server(("192.168.0.10", 22), Tcp))
start(Server(("192.168.0.11", 22), Tcp))
start(Server(("192.168.0.15", 445), Tcp))
for address, node in (("192.168.0.10", Proxmox), ("192.168.0.11", Proxmox2)):
    page = ThreadingHTTPServer((address, 8006), node)
    # A certificate for another name, as good as self-made. Each connection's own thread does the greeting.
    page.socket = mail.tls.wrap_socket(page.socket, server_side=True, do_handshake_on_connect=False)
    start(page)
print("ready", flush=True)
threading.Event().wait()
