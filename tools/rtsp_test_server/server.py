#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""
Tiny RTSP server for testing NotifyMotion's RTSPSource on localhost (Python stdlib only).

Serves Annex-B clips (made by make_stream.swift) in a loop on SecuritySpy-style re-stream paths
(what the app connects to; other query parameters ignored, any other path or camera is 404):
  rtsp://127.0.0.1:8554/stream?cameraNum=0&auth=KEY   the main clip (--main)
  rtsp://127.0.0.1:8554/stream?cameraNum=1&auth=KEY   the sub clip (--sub; omit to test "no detect stream")

Like SecuritySpy's API key, `auth=KEY` must be in the URL (--url-key, default the TEST key
TESTKEY123 — never a real key); anything else gets 401. RTP over the RTSP TCP connection only (UDP is refused, like the app). H.264 (RFC 6184) and H.265 (RFC 7798).

Control port (plain TCP, default 8555), one command per connection:
  echo "stall 8" | nc 127.0.0.1 8555   # keep sockets open but send nothing for 8 s (cable pulled)
  echo "down 6"  | nc 127.0.0.1 8555   # drop every session and refuse new ones for 6 s (camera off)
  echo "drop"    | nc 127.0.0.1 8555   # drop every session (camera reboot)
"""
import argparse
import base64
import os
import random
import re
import socket
import struct
import sys
import threading
import time

RTP_PAYLOAD_TYPE = 96
MAX_PAYLOAD = 1400


def log(*a):
    print(time.strftime("%H:%M:%S"), *a, flush=True)


# ---------------------------------------------------------------- Annex-B clip
class Clip:
    def __init__(self, path, codec, fps):
        self.codec, self.fps = codec, fps
        data = open(path, "rb").read()
        nals = [n for n in split_nals(data) if n]
        self.aus, au = [], []
        for nal in nals:
            if self.is_aud(nal):
                if au:
                    self.aus.append(au)
                au = []
            else:
                au.append(nal)
        if au:
            self.aus.append(au)
        self.params = {}
        for au in self.aus:
            for nal in au:
                t = self.nal_type(nal)
                if self.is_param(t):
                    self.params.setdefault(t, nal)

    def nal_type(self, nal):
        return (nal[0] >> 1) & 0x3F if self.codec == "hevc" else nal[0] & 0x1F

    def is_aud(self, nal):
        return self.nal_type(nal) == (35 if self.codec == "hevc" else 9)

    def is_param(self, t):
        return t in ((32, 33, 34) if self.codec == "hevc" else (7, 8))

    def fmtp(self, with_sprop):
        b64 = lambda n: base64.b64encode(n).decode()
        if self.codec == "hevc":
            sprop = ";".join(f"sprop-{k}={b64(self.params[t])}" for k, t in (("vps", 32), ("sps", 33), ("pps", 34)) if t in self.params)
            return f"a=rtpmap:{RTP_PAYLOAD_TYPE} H265/90000\r\na=fmtp:{RTP_PAYLOAD_TYPE} " + (sprop if with_sprop else "") + "\r\n"
        sps = self.params.get(7, b"\x67\x42\x00\x1f")
        plid = sps[1:4].hex()
        sprop = f";sprop-parameter-sets={b64(self.params[7])},{b64(self.params[8])}" if with_sprop and 7 in self.params else ""
        return f"a=rtpmap:{RTP_PAYLOAD_TYPE} H264/90000\r\na=fmtp:{RTP_PAYLOAD_TYPE} packetization-mode=1;profile-level-id={plid}{sprop}\r\n"


def split_nals(data):
    out, i, start, n = [], 0, None, len(data)
    while i + 2 < n:
        if data[i] == 0 and data[i + 1] == 0 and data[i + 2] == 1:
            if start is not None:
                out.append(data[start:i].rstrip(b"\x00"))
            i += 3
            start = i
        else:
            i += 1
    if start is not None:
        out.append(data[start:])
    return out


def packetize(nal, codec):
    """Yields RTP payloads for one NAL (single NAL unit or FU fragments)."""
    if len(nal) <= MAX_PAYLOAD:
        yield nal
        return
    if codec == "hevc":
        t = (nal[0] >> 1) & 0x3F
        hdr = bytes([(nal[0] & 0x81) | (49 << 1), nal[1]])
        body, first = nal[2:], True
        while body:
            chunk, body = body[:MAX_PAYLOAD], body[MAX_PAYLOAD:]
            fu = (0x80 if first else 0) | (0x40 if not body else 0) | t
            yield hdr + bytes([fu]) + chunk
            first = False
    else:
        ind = (nal[0] & 0xE0) | 28
        t = nal[0] & 0x1F
        body, first = nal[1:], True
        while body:
            chunk, body = body[:MAX_PAYLOAD], body[MAX_PAYLOAD:]
            fu = (0x80 if first else 0) | (0x40 if not body else 0) | t
            yield bytes([ind, fu]) + chunk
            first = False


# ---------------------------------------------------------------- server state
class Control:
    def __init__(self):
        self.stall_until = 0.0
        self.down_until = 0.0
        self.generation = 0  # bump = drop every session

    def stalled(self):
        return time.time() < self.stall_until

    def down(self):
        return time.time() < self.down_until


class Session:
    def __init__(self, conn, addr, clip, args, control):
        self.conn, self.addr = conn, addr
        self.clip, self.args, self.control = clip, args, control
        self.id = "%08X" % random.getrandbits(32)
        self.ssrc = random.getrandbits(32)
        self.seq = random.getrandbits(16)
        self.playing = False
        self.alive = True
        self.send_lock = threading.Lock()
        self.generation = control.generation

    def send_rtp(self, payload, ts, marker):
        hdr = struct.pack("!BBHII", 0x80, (0x80 if marker else 0) | RTP_PAYLOAD_TYPE, self.seq & 0xFFFF, ts & 0xFFFFFFFF, self.ssrc)
        self.seq += 1
        pkt = hdr + payload
        with self.send_lock:
            self.conn.sendall(b"$" + bytes([0]) + struct.pack("!H", len(pkt)) + pkt)

    def stream(self):
        frame_dur = 1.0 / self.clip.fps
        ts_step = 90000 // self.clip.fps
        ts = random.getrandbits(32)
        i = 0
        next_t = time.time()
        while self.alive and self.playing:
            if self.control.generation != self.generation:
                log(f"[{self.id}] dropped by control")
                self.close()
                return
            if self.control.stalled():
                time.sleep(0.05)
                next_t = time.time()
                continue
            au = self.clip.aus[i % len(self.clip.aus)]
            if not self.args.inband_params and not self.args.no_sprop:
                au = [n for n in au if not self.clip.is_param(self.clip.nal_type(n))]
            try:
                for k, nal in enumerate(au):
                    pieces = list(packetize(nal, self.clip.codec))
                    for j, p in enumerate(pieces):
                        self.send_rtp(p, ts, k == len(au) - 1 and j == len(pieces) - 1)
            except OSError as e:
                log(f"[{self.id}] send failed: {e}")
                self.close()
                return
            i += 1
            ts += ts_step
            next_t += frame_dur
            time.sleep(max(0, next_t - time.time()))

    def close(self):
        self.alive = False
        self.playing = False
        try:
            self.conn.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass
        self.conn.close()


# ---------------------------------------------------------------- RTSP handling
def handle_client(conn, addr, clips, args, control):
    session = None
    buf = b""
    conn.settimeout(None)
    log(f"client {addr[0]}:{addr[1]} connected")

    def reply(cseq, code, reason, headers=(), body=b""):
        lines = [f"RTSP/1.0 {code} {reason}", f"CSeq: {cseq}", "Server: NotifyMotion-test"]
        lines += list(headers)
        if body:
            lines.append(f"Content-Length: {len(body)}")
        msg = ("\r\n".join(lines) + "\r\n\r\n").encode() + body
        if session:
            with session.send_lock:
                conn.sendall(msg)
        else:
            conn.sendall(msg)

    try:
        while True:
            # Interleaved data from the client (RTCP receiver reports): skip.
            while buf[:1] == b"$":
                if len(buf) < 4:
                    break
                n = struct.unpack("!H", buf[2:4])[0]
                if len(buf) < 4 + n:
                    break
                buf = buf[4 + n:]
            if b"\r\n\r\n" not in buf:
                chunk = conn.recv(65536)
                if not chunk:
                    break
                buf += chunk
                continue
            head, buf = buf.split(b"\r\n\r\n", 1)
            lines = head.decode(errors="replace").split("\r\n")
            method, url, _ = lines[0].split(" ", 2)
            hdrs = {}
            for l in lines[1:]:
                if ":" in l:
                    k, v = l.split(":", 1)
                    hdrs[k.strip().lower()] = v.strip()
            clen = int(hdrs.get("content-length", "0"))
            while len(buf) < clen:
                buf += conn.recv(65536)
            buf = buf[clen:]
            cseq = hdrs.get("cseq", "0")
            log(f"{addr[1]} {method} {url}")

            if control.down():
                conn.close()
                return
            if method == "OPTIONS":
                reply(cseq, 200, "OK", ["Public: OPTIONS, DESCRIBE, SETUP, PLAY, TEARDOWN, GET_PARAMETER"])
                continue

            # SecuritySpy API key in the URL; FFmpeg appends /trackID=1 after the query on SETUP
            if not re.search(r"[?&]auth=" + re.escape(args.url_key) + r"(?:[&/]|$)", url):
                log(f"{addr[1]} auth FAILED (no or wrong auth= key)")
                reply(cseq, 401, "Unauthorized")
                continue

            path = "/" + url.split("://", 1)[-1].split("/", 1)[-1]
            camera = None
            if path.split("?")[0].rstrip("/").split("/trackID")[0].lower() in ("/stream", "/++stream"):
                num = re.search(r"[?&]cameraNum=(\d+)", path, re.IGNORECASE)
                camera = num.group(1) if num else None
            channel = f"cameraNum={camera}"
            clip = clips.get(camera)

            if method == "DESCRIBE":
                if not clip:
                    reply(cseq, 404, "Not Found")
                    continue
                sdp = ("v=0\r\no=- 0 0 IN IP4 127.0.0.1\r\ns=NotifyMotion test\r\nc=IN IP4 0.0.0.0\r\nt=0 0\r\n"
                       "a=control:*\r\nm=video 0 RTP/AVP 96\r\n" + clip.fmtp(not args.no_sprop) + "a=control:trackID=1\r\n"
                       "m=audio 0 RTP/AVP 0\r\na=rtpmap:0 PCMU/8000\r\na=control:trackID=2\r\n")
                base = url if url.endswith("/") else url + "/"
                reply(cseq, 200, "OK", ["Content-Type: application/sdp", f"Content-Base: {base}"], sdp.encode())
            elif method == "SETUP":
                if "trackID=2" in url:
                    reply(cseq, 404, "Not Found")  # we expect the client to skip audio
                    log(f"{addr[1]} WARNING client set up the audio track")
                    continue
                if not clip:
                    reply(cseq, 404, "Not Found")
                    continue
                tr = hdrs.get("transport", "")
                if "TCP" not in tr.upper():
                    reply(cseq, 461, "Unsupported Transport")  # the app only uses RTP over the RTSP TCP connection
                    continue
                session = Session(conn, addr, clip, args, control)
                reply(cseq, 200, "OK", ["Transport: RTP/AVP/TCP;unicast;interleaved=0-1", f"Session: {session.id};timeout=60"])
            elif method == "PLAY":
                if not session:
                    reply(cseq, 455, "Method Not Valid In This State")
                    continue
                reply(cseq, 200, "OK", [f"Session: {session.id}", "Range: npt=0.000-"])
                session.playing = True
                threading.Thread(target=session.stream, daemon=True).start()
                log(f"{addr[1]} PLAY {channel} ({clip.codec}, tcp)")
            elif method == "GET_PARAMETER":
                reply(cseq, 200, "OK", [f"Session: {session.id}" if session else "X: y"])
            elif method == "TEARDOWN":
                reply(cseq, 200, "OK")
                break
            else:
                reply(cseq, 501, "Not Implemented")
    except (OSError, ValueError) as e:
        log(f"client {addr[1]} error: {e}")
    finally:
        if session:
            session.close()
        else:
            conn.close()
        log(f"client {addr[1]} closed")


def control_loop(port, control):
    s = socket.socket()
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("127.0.0.1", port))
    s.listen()
    while True:
        c, _ = s.accept()
        cmd = c.recv(100).decode().split()
        c.close()
        if not cmd:
            continue
        secs = float(cmd[1]) if len(cmd) > 1 else 0
        if cmd[0] == "stall":
            control.stall_until = time.time() + secs
        elif cmd[0] == "down":
            control.down_until = time.time() + secs
            control.generation += 1
        elif cmd[0] == "drop":
            control.generation += 1
        log(f"control: {' '.join(cmd)}")


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    p = argparse.ArgumentParser()
    p.add_argument("--port", type=int, default=8554)
    p.add_argument("--control-port", type=int, default=8555)
    p.add_argument("--url-key", default="TESTKEY123", help="the auth=<key> the URL must carry, like SecuritySpy's API key (TEST key only)")
    p.add_argument("--main", default=os.path.join(here, "work/main.264"))
    p.add_argument("--sub", default=None, help="clip for cameraNum=1, the detect stream (omit = none)")
    p.add_argument("--fps", type=int, default=25)
    p.add_argument("--no-sprop", action="store_true", help="no parameter sets in SDP (in-band only)")
    p.add_argument("--inband-params", action="store_true", help="also send SPS/PPS before keyframes")
    args = p.parse_args()

    codec_of = lambda path: "hevc" if path.endswith((".265", ".hevc")) else "h264"
    clips = {"0": Clip(args.main, codec_of(args.main), args.fps)}
    if args.sub:
        clips["1"] = Clip(args.sub, codec_of(args.sub), args.fps)
    control = Control()
    threading.Thread(target=control_loop, args=(args.control_port, control), daemon=True).start()

    s = socket.socket()
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("127.0.0.1", args.port))
    s.listen()
    log(f"serving {', '.join(f'cameraNum={k} ({c.codec}, {len(c.aus)} AUs)' for k, c in clips.items())} on rtsp://127.0.0.1:{args.port}")
    while True:
        conn, addr = s.accept()
        if control.down():
            conn.close()
            continue
        threading.Thread(target=handle_client, args=(conn, addr, clips, args, control), daemon=True).start()


if __name__ == "__main__":
    sys.exit(main())
