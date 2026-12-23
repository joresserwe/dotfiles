import os
from pathlib import Path
import plistlib
import socket
import socketserver
import subprocess
import sys
import tempfile
import threading
import time
import tomllib
import unittest


ROOT = Path(__file__).resolve().parents[1]
KINDS = ("socksfirewallproxy", "webproxy", "securewebproxy")
PROXIES = {
    name: "socks5h://172.20.10.1:9876" if "all" in name.lower() else "http://172.20.10.1:9877"
    for name in ("HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "http_proxy", "https_proxy", "all_proxy")
}

# networksetup applies changes to the user's live Wi-Fi service even during tests.
NETWORKSETUP = r"""#!/bin/sh
set -eu
cd "$HOME"
echo "$*" >> calls
case "$1" in
  -getinfo) printf 'DHCP Configuration\nRouter: %s\nIPv6 Router: none\n' "$(cat router)"; exit ;;
  -listallhardwareports) printf 'Hardware Port: Wi-Fi\nDevice: en0\n'; exit ;;
esac
key=${1#-???}
file=${key%state}
read -r enabled server port auth < "$file"
case "$1" in
  -get*) printf 'Enabled: %s\nServer: %s\nPort: %s\nAuthenticated Proxy Enabled: %s\n' \
    "$enabled" "${server#-}" "$port" "$auth"; exit ;;
  -set*state) if [ "$3" = on ]; then enabled=Yes; else enabled=No; fi ;;
  -set*) [ "$file" != "${FAIL_SET:-}" ] || exit 1
    enabled=Yes server=$3 port=$4 auth=0 ;;
  *) exit 2 ;;
esac
echo "$enabled $server $port $auth" > "$file"
"""


@unittest.skipUnless(sys.platform == "darwin", "macOS networksetup and nc")
class TetherProxyTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        self.bin = self.home / ".local/bin"
        self.bin.mkdir(parents=True)
        self.state = self.home / ".local/state/dotfiles/tether-proxy"
        self.state.parent.mkdir(parents=True)
        self.rd_socket = self.home / "rd.sock"
        self.rd_state = self.home / "rd.state"
        self.env = dict(
            HOME=str(self.home), PATH=f"{self.bin}:{os.environ['PATH']}",
            DOTFILES_PATH=str(ROOT), ZDOTDIR=str(ROOT / "zsh"), TETHER_PROXY_HOST="127.0.0.1",
            TETHER_PROXY_RUSTDESK_SOCKET=str(self.rd_socket),
            TETHER_PROXY_RUSTDESK_STATE=str(self.rd_state),
            TETHER_PROXY_SESSION_BIN=str(self.bin / "rustdesk-session"),
        )
        self.install("networksetup", NETWORKSETUP)
        self.install("ipconfig", '#!/bin/sh\ncat "$HOME/router"\n')
        self.install("nc", """#!/bin/sh
echo "nc $5" >> "$HOME/calls"
case "$4:$5" in 127.0.0.1:987[67]|127.0.0.1:${TETHER_PROXY_BRIDGE_PORT:-10818}) exec /usr/bin/nc "$@" ;; *) exit 1 ;; esac
""")
        (self.bin / "tether-proxy").symlink_to(ROOT / "bin/tether-proxy")
        self.router = self.home / "router"
        self.router.write_text("192.168.0.1\n")
        self.calls = self.home / "calls"
        for kind in KINDS:
            (self.home / kind).write_text("No - 0 0\n")

    def install(self, name, script):
        path = self.bin / name
        path.write_text(script)
        path.chmod(0o755)

    def run_command(self, *args, success=True, **env):
        result = subprocess.run(args, env=self.env | env, text=True, capture_output=True, timeout=15)
        self.assertEqual(result.returncode == 0, success, result.stdout + result.stderr)
        return result.stdout

    def tp(self, *args, **kwargs):
        return self.run_command(self.bin / "tether-proxy", *args, **kwargs)

    def listen(self, port):
        server = socket.socket()
        self.addCleanup(server.close)
        server.bind(("127.0.0.1", port))
        server.listen()
        return server

    def hotspot(self):
        self.router.write_text("127.0.0.1\n")
        self.listen(9876)
        self.listen(9877)

    def rustdesk_listener(self):
        requests = []
        state = self.rd_state

        class Handler(socketserver.StreamRequestHandler):
            def handle(self):
                command = self.rfile.readline().decode().strip()
                requests.append(command)
                if command == "off":
                    state.unlink(missing_ok=True)
                elif command != "status":
                    state.write_text(command + "\n")
                value = f"ON ({state.read_text().strip()})" if state.exists() else "OFF"
                self.wfile.write((value + "\n").encode())

        server = socketserver.UnixStreamServer(str(self.rd_socket), Handler)
        thread = threading.Thread(target=server.serve_forever, args=(0.02,), daemon=True)
        thread.start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        return requests

    def test_off_survives_launch_agent_and_reboots_until_resumed(self):
        agent = plistlib.loads((ROOT / "tether-proxy/com.dotfiles.tether-proxy.plist").read_bytes())
        self.hotspot()
        self.tp("on")
        self.tp("off")
        self.calls.write_text("")
        for _ in range(2):
            self.run_command(*agent["ProgramArguments"])
        self.assertFalse(self.state.exists())
        self.assertEqual(self.calls.read_text(), "")
        self.assertIn("PAUSED", self.tp("status"))
        self.tp("auto")
        self.assertTrue(self.state.exists())
        self.tp()
        self.run_command(*agent["ProgramArguments"])
        self.assertFalse(self.state.exists())
        self.tp("on")
        self.run_command(*agent["ProgramArguments"])
        self.assertTrue(self.state.exists())

    def test_default_on_and_toggle_do_not_redirect_normal_wifi_or_closed_proxy(self):
        requests = self.rustdesk_listener()
        for router in ["192.168.0.1", "127.0.0.1"]:
            self.router.write_text(router + "\n")
            for args in [("on",), ()]:
                self.tp(*args)
                self.assertFalse(self.state.exists())
                self.assertNotIn("-set", self.calls.read_text())
        self.assertEqual(requests, [])

    def test_status_distinguishes_missing_hotspot_from_phone_proxy_outage(self):
        self.assertIn("Tether: NOT DETECTED", self.tp("status"))
        self.assertNotIn("nc ", self.calls.read_text())
        self.router.write_text("127.0.0.1\n")
        down = self.tp("status")
        self.assertIn("Tether: CONNECTED", down)
        self.assertIn("Phone SOCKS: UNREACHABLE (127.0.0.1:9876)", down)
        self.assertIn("Check the phone's proxy", down)
        socks = self.listen(9876)
        partial = self.tp("status")
        self.assertIn("Phone HTTP: UNREACHABLE (127.0.0.1:9877)", partial)
        self.listen(9877)
        self.assertIn("Phone proxy ports: REACHABLE", self.tp("status"))
        self.assertNotIn("-set", self.calls.read_text())
        self.assertFalse(self.state.exists())
        self.tp("auto")
        original = self.state.read_bytes()
        socks.close()
        self.calls.write_text("")
        lost = self.tp("status")
        self.assertIn("Wi-Fi SOCKS: ON", lost)
        self.assertIn("Phone SOCKS: UNREACHABLE", lost)
        self.assertEqual(self.state.read_bytes(), original)
        self.assertNotIn("-set", self.calls.read_text())
        self.tp("off")
        self.calls.write_text("")
        self.assertNotIn("Phone ", self.tp("status"))
        self.assertNotIn("nc ", self.calls.read_text())

    def test_status_checks_the_selected_port_instead_of_the_default(self):
        self.router.write_text("127.0.0.1\n")
        self.tp("on", "127.0.0.1", "4067")
        self.calls.write_text("")
        self.assertIn("Phone SOCKS: UNREACHABLE (127.0.0.1:4067)", self.tp("status"))
        self.assertEqual([line for line in self.calls.read_text().splitlines() if line.startswith("nc ")],
                         ["nc 4067"])

    def test_rustdesk_follows_existing_auto_state_and_leaves_wifi_alone(self):
        self.hotspot()
        self.tp("auto")
        calls = self.rustdesk_listener()
        self.tp("auto")
        target = "socks5://127.0.0.1:9876"
        self.assertEqual(calls, [target])
        self.tp("watch")
        self.assertIn(f"RustDesk: ON ({target})", self.tp("status"))
        self.router.write_text("192.168.0.1\n")
        self.tp("watch")
        self.tp("watch")
        self.assertEqual(calls, [target, "status", "off"])
        self.assertIn("RustDesk: OFF", self.tp("status"))

    def test_rustdesk_switch_rollback_and_pending_cleanup(self):
        self.hotspot()
        calls = self.rustdesk_listener()
        self.tp("on")
        self.tp("on", "127.0.0.1", "4067")
        self.tp("on", FAIL_SET="webproxy", success=False)
        self.assertEqual(calls, ["socks5://127.0.0.1:9876", "socks5://127.0.0.1:4067", "off"])
        self.assertFalse(self.state.exists())
        self.assertTrue(self.state.with_suffix(".system").exists())
        self.rd_state.write_text("socks5://127.0.0.1:9876\n")
        self.router.write_text("192.168.0.1\n")
        self.tp("watch")
        self.assertEqual(calls[-2:], ["off", "off"])
        self.assertFalse(self.rd_state.exists())
        self.assertFalse(self.state.with_suffix(".system").exists())

    def test_skipped_rustdesk_proxy_is_not_reapplied_on_every_tick(self):
        self.hotspot()
        calls = self.rustdesk_listener()
        self.rd_state.write_text("manual\n")
        self.tp("on")
        self.assertEqual(calls, [])
        self.tp("off")
        self.assertEqual(calls, ["off"])

    def test_rustdesk_uses_cli_bridge_and_bridge_does_not_hold_switch_lock(self):
        calls = self.rustdesk_listener()
        (self.bin / "tether-proxy-bridge").symlink_to(ROOT / "bin/tether-proxy-bridge")
        with socket.socket() as reservation:
            reservation.bind(("127.0.0.1", 0))
            port = str(reservation.getsockname()[1])
        self.env["TETHER_PROXY_BRIDGE_PORT"] = port
        try:
            self.tp("on", "127.0.0.1", "10808")
            self.assertEqual(self.state.read_text(), f"127.0.0.1 {port} {port}\n")
            self.assertEqual((self.home / "socksfirewallproxy").read_text(), "Yes 127.0.0.1 10808 0\n")
            self.assertEqual(calls, [f"socks5://127.0.0.1:{port}"])
        finally:
            self.tp("off")
        self.assertFalse(self.state.with_name("tether-proxy-bridge.pid").exists())
        self.assertEqual(calls[-1], "off")

    def test_client_reopen_waits_for_idle_and_cancels_reversed_switch(self):
        self.hotspot()
        self.rustdesk_listener()
        pending = self.state.with_suffix(".rustdesk-client")
        attempts = self.home / "attempts"
        self.install("rustdesk-session", '#!/bin/sh\ncat "$HOME/session"\n')
        self.install("tether-proxy-rustdesk-client", """#!/bin/sh
cat "$1" >> "$HOME/attempts"
test -e "$HOME/idle"
""")
        (self.home / "session").write_text("connected\n")
        self.tp("on")
        self.assertTrue(pending.is_file())
        self.assertEqual(pending.read_text(), "OFF\n")
        self.assertFalse(attempts.exists())
        self.assertIn("waiting until idle", self.tp("status"))
        self.tp("off")
        self.assertFalse(pending.exists())
        self.assertFalse(attempts.exists())
        (self.home / "session").write_text("disconnected\n")
        self.tp("auto")
        self.assertTrue(pending.exists())
        self.assertEqual(attempts.read_text(), "OFF\n")
        (self.home / "idle").touch()
        self.tp("watch")
        self.assertFalse(pending.exists())
        self.tp("watch")
        self.assertEqual(attempts.read_text(), "OFF\nOFF\n")
        (self.home / "idle").unlink()
        self.tp("off")
        self.assertTrue(pending.exists())
        (self.home / "idle").touch()
        self.tp("watch")
        self.assertFalse(pending.exists())
        self.assertFalse(self.state.exists())
        self.assertIn("PAUSED", self.tp("status"))

    def test_auto_ish_and_wifi(self):
        self.tp("auto")
        self.assertEqual(self.calls.read_text().splitlines(), ["-getinfo Wi-Fi"])
        self.router.write_text("127.0.0.1\n")
        self.listen(9876)
        self.listen(9877)
        self.tp("auto")
        self.assertEqual(self.state.read_text(), "127.0.0.1 9876 9877\n")
        self.assertFalse(self.state.with_name("tether-proxy-bridge.pid").exists())
        for kind, port in zip(KINDS, (9876, 9877, 9877)):
            self.assertEqual((self.home / kind).read_text(), f"Yes 127.0.0.1 {port} 0\n")
        self.calls.write_text("")
        self.tp("auto")
        self.assertEqual(self.calls.read_text().splitlines(), ["-getinfo Wi-Fi", "nc 9876", "nc 9877"])
        self.router.write_text("192.168.0.1\n")
        self.tp("auto")
        self.assertFalse(self.state.exists())
        for kind in KINDS:
            self.assertTrue((self.home / kind).read_text().startswith("No "))

    def test_missing_http_port(self):
        self.router.write_text("127.0.0.1\n")
        self.listen(9876)
        http = self.listen(9877)
        self.tp("auto")
        self.assertTrue(self.state.exists())
        http.close()
        self.tp("auto")
        self.assertFalse(self.state.exists())
        self.assertNotIn("-setwebproxy Wi-Fi 127.0.0.1 9876", self.calls.read_text())

    def test_preserve_settings_and_manual_edits(self):
        self.hotspot()
        (self.home / "webproxy").write_text("No saved.example 8000 0\n")
        self.tp("on")
        self.assertEqual((self.home / "webproxy").read_text(), "Yes 127.0.0.1 9877 0\n")
        (self.home / "securewebproxy").write_text("Yes user.example 8123 0\n")
        self.tp("off")
        self.assertEqual((self.home / "webproxy").read_text(), "No saved.example 8000 0\n")
        self.assertEqual((self.home / "securewebproxy").read_text(), "Yes user.example 8123 0\n")
        for current in ("Yes user.example 8123 0\n", "No user.example 8123 1\n"):
            (self.home / "securewebproxy").write_text(current)
            self.calls.write_text("")
            self.tp("on", success=False)
            self.assertNotIn("-set", self.calls.read_text())
            self.assertFalse(self.state.exists())

    def test_failed_switch_rolls_back(self):
        self.hotspot()
        self.tp("on", FAIL_SET="securewebproxy", success=False)
        self.assertFalse(self.state.exists())
        self.assertIn("-setsecurewebproxy Wi-Fi 127.0.0.1 9877", self.calls.read_text())
        for kind in KINDS:
            self.assertTrue((self.home / kind).read_text().startswith("No "))

    def test_codex_snapshot_and_noninteractive_zsh(self):
        def exported(**env):
            output = self.run_command("/bin/zsh", "-c", "/usr/bin/env", CODEX_THREAD_ID="test", **env)
            return {k: v for line in output.splitlines() for k, _, v in [line.partition("=")] if k in PROXIES}

        self.assertEqual(exported(**PROXIES), {})
        self.state.write_text("172.20.10.1 9876 9877\n")
        self.assertEqual(exported(), PROXIES)
        self.state.unlink()
        self.assertEqual(exported(HTTPS_PROXY="http://custom"), {"HTTPS_PROXY": "http://custom"})

    def test_shell_switch_before_command_and_restore(self):
        self.run_command("/bin/zsh", "-c", r"""
source "$DOTFILES_PATH/zsh/.aliases"
[[ " ${preexec_functions[*]} " == *' _tether_proxy_sync '* ]] || exit 1
echo '172.20.10.1 9876 9877' > "$XDG_STATE_HOME/dotfiles/tether-proxy"
_tether_proxy_sync
[[ $HTTPS_PROXY == http://172.20.10.1:9877 && $all_proxy == socks5h://172.20.10.1:9876 ]] || exit 2
export HTTP_PROXY=http://override
/bin/rm "$XDG_STATE_HOME/dotfiles/tether-proxy"
_tether_proxy_sync
[[ $HTTPS_PROXY == http://original && $HTTP_PROXY == http://override && -z $all_proxy ]] || exit 3
""", HTTPS_PROXY="http://original")

    def free_port(self):
        with socket.socket() as reservation:
            reservation.bind(("127.0.0.1", 0))
            return reservation.getsockname()[1]

    def start_router(self):
        port = self.free_port()
        router = subprocess.Popen(
            ["/usr/bin/python3", ROOT / "bin/tether-proxy-bridge", "--follow", str(port)], env=self.env)
        self.addCleanup(router.wait)
        self.addCleanup(router.terminate)
        for _ in range(100):
            try:
                socket.create_connection(("127.0.0.1", port), 1).close()
                return port
            except OSError:
                time.sleep(0.05)
        self.fail("router did not start")

    def connect_through(self, port, target):
        client = socket.create_connection(("127.0.0.1", port), 5)
        self.addCleanup(client.close)
        client.sendall(f"CONNECT {target} HTTP/1.1\r\nHost: {target}\r\n\r\n".encode())
        reply = b""
        while not reply.endswith(b"\r\n\r\n"):
            chunk = client.recv(1)
            if not chunk:
                break
            reply += chunk
        return client, reply.split(b"\r\n")[0]

    def phone(self):
        targets = []

        class Handler(socketserver.StreamRequestHandler):
            def handle(self):
                if self.rfile.read(3) != b"\x05\x01\x00":
                    return
                self.wfile.write(b"\x05\x00")
                self.rfile.read(4)
                targets.append(self.rfile.read(self.rfile.read(1)[0]).decode())
                self.rfile.read(2)
                self.wfile.write(b"\x05\x00\x00\x01" + bytes(6))
                while data := self.connection.recv(1024):
                    self.wfile.write(b"phone:" + data)

        class Server(socketserver.ThreadingTCPServer):
            daemon_threads = True

        server = Server(("127.0.0.1", 0), Handler)
        threading.Thread(target=server.serve_forever, args=(0.02,), daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        return server.server_address[1], targets

    def test_router_follows_switches_without_restarting_the_client(self):
        phone, targets = self.phone()
        router = self.start_router()
        for _ in range(2):
            self.state.write_text(f"127.0.0.1 {phone} {phone}\n")
            client, status = self.connect_through(router, "example.invalid:443")
            self.assertIn(b"200", status)
            client.sendall(b"hi")
            self.assertEqual(client.recv(100), b"phone:hi")
            time.sleep(1.5)
            self.state.unlink()
            client.settimeout(5)
            try:
                self.assertEqual(client.recv(100), b"")
            except ConnectionResetError:
                pass
            self.assertIn(b"502", self.connect_through(router, "example.invalid:443")[1])
            time.sleep(1.5)
        self.assertEqual(targets, ["example.invalid"] * 2)

    def test_router_recovers_when_the_phone_disappears_before_the_state_updates(self):
        router = self.start_router()
        closed = self.free_port()
        local = self.listen(0).getsockname()[1]
        self.state.write_text(f"127.0.0.1 {closed} {closed}\n")
        self.assertIn(b"200", self.connect_through(router, f"127.0.0.1:{local}")[1])
        phone, targets = self.phone()
        timer = threading.Timer(0.5, self.state.write_text, [f"127.0.0.1 {phone} {phone}\n"])
        timer.start()
        self.addCleanup(timer.join)
        self.assertIn(b"200", self.connect_through(router, "example.invalid:443")[1])
        self.assertEqual(targets, ["example.invalid"])

    def test_claude_uses_the_router_and_leaves_the_shell_environment_alone(self):
        self.install("claude", "#!/bin/sh\n/usr/bin/env | /usr/bin/grep -i proxy= | LC_ALL=C /usr/bin/sort\n")
        port = str(self.listen(0).getsockname()[1])
        script = r"""
source "$DOTFILES_PATH/zsh/.aliases"
before="$(/usr/bin/env | /usr/bin/grep -i proxy | /usr/bin/sort)"
claude -p
[[ "$(/usr/bin/env | /usr/bin/grep -i proxy | /usr/bin/sort)" == "$before" ]] || exit 1
"""
        expected = f"HTTPS_PROXY=http://127.0.0.1:{port}\nhttps_proxy=http://127.0.0.1:{port}\n"

        def claude(**env):
            return self.run_command("/bin/zsh", "-c", script, **env)

        self.assertEqual(claude(TETHER_PROXY_ROUTER_PORT=port), expected)
        self.assertEqual(claude(TETHER_PROXY_ROUTER_PORT=port, HTTPS_PROXY="http://custom"),
                         "HTTPS_PROXY=http://custom\n")
        self.state.write_text("172.20.10.1 9876 9877\n")
        self.assertEqual(claude(TETHER_PROXY_ROUTER_PORT=port), expected)
        fallback = claude(TETHER_PROXY_ROUTER_PORT=str(self.free_port()))
        self.assertIn("HTTPS_PROXY=http://172.20.10.1:9877", fallback)

    def test_macos_codex_install(self):
        config = self.home / ".local/share/codex/config.toml"
        config.parent.mkdir(parents=True)
        config.write_text('[features]\nother = true\n')
        for _ in range(2):
            self.run_command("/bin/bash", ROOT / "codex/install.sh")
            features = tomllib.loads(config.read_text())["features"]
            self.assertTrue(features.get("respect_system_proxy"))
            self.assertTrue(features["other"])


if __name__ == "__main__":
    unittest.main()
