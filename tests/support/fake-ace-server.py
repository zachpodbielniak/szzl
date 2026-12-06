#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# fake-ace-server.py - a stand-in for acestep.cpp's ace-server, for
# tests/support/ai-test.sh. Standard library only.
#
# It speaks the part of the protocol szzl uses: POST /lm and POST /synth
# answer a job id at once, GET /job?id=N says "done", GET
# /job?id=N&result=1 gives an /lm job's plan (a JSON array) or a /synth
# job's audio (a multipart body holding a short silent MP3), POST
# /job?id=N&cancel=1 cancels, GET /props answers. The first /lm job asked
# for lyrics writes none, so the client's retry is exercised. While the
# file HOLD_FILE exists, every job not cancelled says "running", so a
# client can be caught with a job in flight; a cancelled job says
# "cancelled". Every request line and its Authorization header is
# appended to the log file.
#
# Usage: fake-ace-server.py PORT_FILE LOG_FILE HOLD_FILE
#   writes the port it listens on (127.0.0.1, chosen by the kernel) to
#   PORT_FILE and serves until killed.

import json
import os
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse


class FakeAce(object):
    def __init__(self, log_path: str, hold_path: str):
        self.log_path: str = log_path
        self.hold_path: str = hold_path
        self.cancelled: set[str] = set()
        self.jobs: dict[str, str] = {}
        self.worded: dict[str, bool] = {}
        self.next_id: int = 0
        self.shy: int = 1

    def note(self, line: str) -> None:
        with open(self.log_path, "a", encoding="utf-8") as log:
            log.write(line + "\n")

    def submit(self, kind: str, body: dict) -> str:
        self.next_id += 1
        job: str = str(self.next_id)
        self.jobs[job] = kind
        wants_words: bool = kind == "/lm" and body.get("lyrics", "") == ""
        if wants_words and self.shy > 0:
            self.shy -= 1
            wants_words = False
            self.worded[job] = False
        else:
            self.worded[job] = wants_words
        return job


def silent_mp3(frames: int) -> bytes:
    # MPEG-1 Layer III, 128 kbit/s, 44.1 kHz, no padding: 417 bytes a frame
    frame: bytes = bytes([0xFF, 0xFB, 0x90, 0x64]) + bytes(413)
    return frame * frames


STATE: FakeAce


class Handler(BaseHTTPRequestHandler):
    def log_message(self, format: str, *args: object) -> None:
        return

    def reply(self, status: int, body: bytes, kind: str) -> None:
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self) -> None:
        STATE.note("GET " + self.path + " auth=" + str(self.headers.get("Authorization")))
        url = urlparse(self.path)
        query: dict = parse_qs(url.query)
        if url.path == "/props":
            self.reply(200, b'{"models":["ace-step"]}', "application/json")
            return
        if url.path != "/job":
            self.reply(404, b"{}", "application/json")
            return
        job: str = query.get("id", [""])[0]
        if job not in STATE.jobs:
            self.reply(404, b'{"error":"no such job"}', "application/json")
            return
        if "result" not in query:
            if job in STATE.cancelled:
                self.reply(200, b'{"status":"cancelled"}', "application/json")
            elif os.path.exists(STATE.hold_path):
                self.reply(200, b'{"status":"running"}', "application/json")
            else:
                self.reply(200, b'{"status":"done"}', "application/json")
            return
        if STATE.jobs[job] == "/lm":
            lyrics: str = "[Instrumental]"
            if STATE.worded[job]:
                lyrics = "[Verse]\nWalking home\nHold on tonight\n[Chorus]\nHold on tonight\nHold on"
            plan: list = [{"caption": "written out", "lyrics": lyrics, "bpm": 88, "keyscale": "C minor",
                           "audio_codes": "1,2,3", "duration": 30}]
            self.reply(200, json.dumps(plan).encode("utf-8"), "application/json")
            return
        boundary: bytes = b"ace-batch-boundary"
        body: bytes = (b"--" + boundary + b"\r\nContent-Type: audio/mpeg\r\n\r\n" + silent_mp3(40)
                       + b"\r\n--" + boundary + b"--\r\n")
        self.reply(200, body, "multipart/mixed; boundary=ace-batch-boundary")

    def do_POST(self) -> None:
        length: int = int(self.headers.get("Content-Length", "0"))
        raw: bytes = self.rfile.read(length)
        STATE.note("POST " + self.path + " auth=" + str(self.headers.get("Authorization")) + " body="
                   + raw.decode("utf-8", "replace"))
        url = urlparse(self.path)
        if url.path == "/job":
            query: dict = parse_qs(url.query)
            if "cancel" in query:
                STATE.cancelled.add(query.get("id", [""])[0])
            self.reply(200, b"{}", "application/json")
            return
        if url.path not in ("/lm", "/synth"):
            self.reply(404, b"{}", "application/json")
            return
        try:
            body: dict = json.loads(raw.decode("utf-8") or "{}")
        except ValueError:
            self.reply(400, b'{"error":"bad json"}', "application/json")
            return
        job: str = STATE.submit(url.path, body)
        self.reply(200, json.dumps({"id": job}).encode("utf-8"), "application/json")


def main() -> int:
    global STATE
    if len(sys.argv) != 4:
        print("usage: fake-ace-server.py PORT_FILE LOG_FILE HOLD_FILE", file=sys.stderr)
        return 2
    STATE = FakeAce(sys.argv[2], sys.argv[3])
    server: ThreadingHTTPServer = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    with open(sys.argv[1], "w", encoding="utf-8") as port_file:
        port_file.write(str(server.server_address[1]))
    server.serve_forever()
    return 0


if __name__ == "__main__":
    sys.exit(main())
