"""Control the existing iSH tether guard from the local Shortcuts app."""

from contextlib import closing, suppress
import hmac
from http.client import HTTPConnection, HTTPException
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import socket
import subprocess
import sys
import time


def proxy_ready():
    # One local HTTP tunnel checks both protocols without using cellular data.
    try:
        with closing(HTTPConnection("127.0.0.1", 9877, timeout=1)) as tunnel:
            tunnel.set_tunnel("127.0.0.1", 9876)
            tunnel.connect()
            tunnel.sock.sendall(b"\x05\x01\x00")
            with tunnel.sock.makefile("rb") as reply:
                return reply.read(2) == b"\x05\x00"
    except (OSError, HTTPException):
        return False


class Button(BaseHTTPRequestHandler):
    timeout = 5

    def log_message(self, *args):
        # The request path contains the shortcut key.
        pass

    def do_POST(self):
        if not hmac.compare_digest(self.path.encode(), self.server.path):
            return self.send_error(403)
        message = self.server.toggle().encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", str(len(message)))
        self.end_headers()
        self.wfile.write(message)


class ButtonServer(HTTPServer):
    def __init__(self, home, port=19876):
        key = (home / ".tp-key").read_bytes().strip()
        if not key:
            raise ValueError("Empty shortcut key")
        self.path = b"/" + key
        self.guard = home / "tether-guard.py"
        self.proc = None
        super().__init__(("127.0.0.1", port), Button)

    def stop_guard(self):
        if self.proc and self.proc.poll() is None:
            self.proc.terminate()
            self.proc.wait(timeout=6)
        self.proc = None

    def toggle(self):
        recovering = self.proc is not None and self.proc.poll() is None
        try:
            if recovering:
                healthy = proxy_ready() or proxy_ready()
                self.stop_guard()
                if healthy:
                    return "프록시 꺼짐"
            if proxy_ready():
                return "다른 프록시가 이미 실행 중"
            self.proc = subprocess.Popen([sys.executable, self.guard, "--renew-location"])
            deadline = time.monotonic() + 8
            while self.proc.poll() is None and time.monotonic() < deadline:
                if proxy_ready():
                    return "프록시 복구됨" if recovering else "프록시 켜짐"
                time.sleep(0.25)
            self.stop_guard()
        except subprocess.TimeoutExpired:
            return "종료 실패"
        except OSError as error:
            print(error, file=sys.stderr)
        return "시작 실패"

    def server_activate(self):
        super().server_activate()
        self.socket.settimeout(1)
        self.last_poll = time.time()

    def reopen(self, reason):
        print(time.strftime("%H:%M:%S"), "Reopening shortcut listener:", reason, flush=True)
        while True:
            with suppress(OSError):
                self.server_close()
            try:
                self.socket = socket.socket()
                self.server_bind()
                self.server_activate()
                return
            except OSError:
                time.sleep(1)

    def step(self):
        # socketserver normally swallows accept() errors, including EBADF after suspension.
        try:
            request, client = self.get_request()
        except socket.timeout:
            elapsed = time.time() - self.last_poll
            if elapsed > 4:
                self.reopen(f"{elapsed:.0f}s idle gap")
        except OSError as error:
            self.reopen(error)
        else:
            with suppress(OSError), request:
                self.finish_request(request, client)
        self.last_poll = time.time()


if __name__ == "__main__":
    with ButtonServer(Path.home()) as server:
        try:
            while True:
                server.step()
        finally:
            server.stop_guard()
