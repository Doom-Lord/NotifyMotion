#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""A fake Tapo hub (H200) for testing NotifyMotion's hub siren without the hardware.

Speaks the same HTTPS + AES "securePassthrough" protocol as the real hub (as python-kasa implements it):
handshake 1 (nonce + device_confirm), handshake 2 (digest_passwd -> stok + start_seq), then encrypted
multipleRequest calls with a checked Tapo_tag header and sequence number. It keeps a siren state
(on/off, sound, volume, duration) and prints every siren command.

Python standard library only; AES-128-CBC through the `openssl` command (LibreSSL on macOS).
A throwaway self-signed certificate is made in work/ on first start.

    python3 server.py                       # https://127.0.0.1:8443, TEST login: admin / testpass
    python3 server.py --md5                 # hub that hashes the password with MD5 (older firmware)
    python3 server.py --accept-email a@b.c  # also accept this username (else only "admin")

These are TEST credentials for this fake hub only; never use a real Tapo password with it.
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import http.server
import json
import os
import secrets
import ssl
import subprocess
import sys
import threading
from pathlib import Path

HERE = Path(__file__).resolve().parent
WORK = HERE / "work"

SIREN_TYPES = ["Doorbell Ring 1", "Doorbell Ring 2", "Alarm 1", "Alarm 2", "Siren"]


def sha256_hex(s: str) -> str:
    return hashlib.sha256(s.encode()).hexdigest().upper()


def md5_hex(s: str) -> str:
    return hashlib.md5(s.encode()).hexdigest().upper()


def token(kind: str, local: str, server: str, pwd_hash: str) -> bytes:
    hashed_key = sha256_hex(local + pwd_hash + server)
    return hashlib.sha256((kind + local + server + hashed_key).encode()).digest()[:16]


def aes(op: str, key: bytes, iv: bytes, data: bytes) -> bytes:
    args = ["openssl", "enc", "-aes-128-cbc", "-K", key.hex(), "-iv", iv.hex()]
    if op == "d":
        args.append("-d")
    return subprocess.run(args, input=data, capture_output=True, check=True).stdout


class Hub:
    def __init__(self, password: str, md5: bool, usernames: set[str]):
        self.pwd_hash = md5_hex(password) if md5 else sha256_hex(password)
        self.usernames = usernames
        self.lock = threading.Lock()
        self.pending: dict[str, str] = {}  # local nonce -> server nonce
        self.session: dict | None = None
        self.siren = {"status": "off", "siren_type": "Alarm 1", "volume": "5", "duration": 30}
        self.off_timer: threading.Timer | None = None
        self.log: list[str] = []

    # ---- login ----

    def login(self, params: dict) -> dict:
        user = params.get("username", "")
        local = params.get("cnonce", "")
        if user not in self.usernames:
            return {"error_code": -40401, "result": {"data": {"code": -40411, "encrypt_type": ["3"]}}}
        if "digest_passwd" not in params:
            server = secrets.token_hex(8).upper()
            self.pending[local] = server
            confirm = sha256_hex(local + self.pwd_hash + server) + server + local
            return {"error_code": -40413, "result": {"data": {"code": -40413, "encrypt_type": ["3"], "key": "", "nonce": server,
                                                            "device_confirm": confirm}}}
        server = self.pending.pop(local, None)
        expected = sha256_hex(self.pwd_hash + local + (server or "")) + local + (server or "")
        if server is None or params["digest_passwd"] != expected:
            return {"error_code": -40413, "result": {"data": {"code": -40413}}}
        stok = secrets.token_hex(16)
        seq = 1000 + secrets.randbelow(1000)
        self.session = {"stok": stok, "seq": seq, "local": local,
                        "key": token("lsk", local, server, self.pwd_hash), "iv": token("ivb", local, server, self.pwd_hash)}
        print(f"login ok as {user!r}, stok …{stok[-4:]}, start_seq {seq}", flush=True)
        return {"error_code": 0, "result": {"stok": stok, "start_seq": seq, "user_group": "root"}}

    # ---- commands ----

    def call(self, method: str, params: dict) -> dict:
        if method == "getDeviceInfo":
            return {"device_info": {"basic_info": {"device_model": "H200", "device_alias": "Test Hub",
                                                   "device_type": "SMART.TAPOHUB"}}}
        if method == "getSirenTypeList":
            return {"siren_type_list": SIREN_TYPES}
        if method == "getSirenConfig":
            return {k: self.siren[k] for k in ("siren_type", "volume", "duration")}
        if method == "getSirenStatus":
            return {"status": self.siren["status"]}
        if method == "setSirenConfig":
            cfg = params.get("siren", {})
            if "siren_type" in cfg and cfg["siren_type"] not in SIREN_TYPES:
                raise ValueError("bad siren type")
            self.siren.update(cfg)
            self.note(f"setSirenConfig {json.dumps(cfg, sort_keys=True)}")
            return {}
        if method == "setSirenStatus":
            status = params.get("siren", {}).get("status")
            self.siren["status"] = status
            if self.off_timer:
                self.off_timer.cancel()
            if status == "on":
                self.off_timer = threading.Timer(float(self.siren["duration"]), self.auto_off)
                self.off_timer.daemon = True
                self.off_timer.start()
            self.note(f"siren {status} ({self.siren['siren_type']}, volume {self.siren['volume']}, {self.siren['duration']} s)")
            return {}
        raise KeyError(method)

    def auto_off(self):
        with self.lock:
            self.siren["status"] = "off"
            self.note("siren off (duration over)")

    def note(self, s: str):
        self.log.append(s)
        print(s, flush=True)


def make_handler(hub: Hub):
    class Handler(http.server.BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *_):
            pass

        def reply(self, status: int, obj: dict):
            body = json.dumps(obj).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_POST(self):
            raw = self.rfile.read(int(self.headers.get("Content-Length", "0")))
            try:
                req = json.loads(raw)
            except ValueError:
                return self.reply(200, {"error_code": -1003})
            with hub.lock:
                if self.path == "/":
                    if req.get("method") != "login":
                        return self.reply(200, {"error_code": -40401})
                    return self.reply(200, hub.login(req.get("params", {})))
                s = hub.session
                if not s or self.path != f"/stok={s['stok']}/ds":
                    return self.reply(401, {"error_code": -40401})
                seq = int(self.headers.get("Seq", "-1"))
                pwd_nonce = sha256_hex(hub.pwd_hash + s["local"])
                tag = sha256_hex(pwd_nonce + raw.decode() + str(seq))
                if seq != s["seq"] or self.headers.get("Tapo_tag") != tag:
                    print(f"bad seq/tag (got seq {seq}, want {s['seq']})", flush=True)
                    return self.reply(200, {"error_code": -40401})
                s["seq"] += 1
                inner = json.loads(aes("d", s["key"], s["iv"], base64.b64decode(req["params"]["request"])))
                responses = []
                for r in inner.get("params", {}).get("requests", []):
                    try:
                        responses.append({"method": r["method"], "result": hub.call(r["method"], r.get("params", {})),
                                          "error_code": 0})
                    except KeyError:
                        responses.append({"method": r["method"], "result": {}, "error_code": -40106})
                    except ValueError:
                        responses.append({"method": r["method"], "result": {}, "error_code": -40209})
                answer = json.dumps({"result": {"responses": responses}, "error_code": 0}).encode()
                enc = base64.b64encode(aes("e", s["key"], s["iv"], answer)).decode()
                return self.reply(200, {"error_code": 0, "result": {"response": enc}})

    return Handler


def ensure_cert() -> tuple[Path, Path]:
    WORK.mkdir(exist_ok=True)
    cert, key = WORK / "hub-cert.pem", WORK / "hub-key.pem"
    if not cert.exists():
        subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "3650", "-subj", "/CN=tapo-test-hub",
                        "-keyout", str(key), "-out", str(cert)], check=True, capture_output=True)
    return cert, key


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=8443)
    ap.add_argument("--password", default="testpass", help="TEST password of this fake hub")
    ap.add_argument("--md5", action="store_true", help="hash the password with MD5 like older firmware")
    ap.add_argument("--accept-email", default="", help="also accept this username (the real hub may only take 'admin')")
    a = ap.parse_args()
    cert, key = ensure_cert()
    hub = Hub(a.password, a.md5, {"admin"} | ({a.accept_email} if a.accept_email else set()))
    srv = http.server.ThreadingHTTPServer((a.host, a.port), make_handler(hub))
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(cert, key)
    srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
    print(f"fake Tapo hub on https://{a.host}:{a.port} (password hash {'MD5' if a.md5 else 'SHA-256'}), pid {os.getpid()}", flush=True)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
