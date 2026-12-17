import json
from pathlib import Path
import plistlib
import socket
import subprocess
import sys
import tempfile
import unittest


HERE = Path(__file__).resolve().parent
TARGET = "socks5://172.20.10.1:9876"
OTHER = "socks5://127.0.0.1:10818"
DRIVER = r"""
#define main launchDaemonMain
#import "rustdesk.m"
#undef main
int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *request = @(argv[1]);
        if (argc == 4) {
            NSDictionary *proxies = [NSJSONSerialization JSONObjectWithData:[@(argv[3])
                dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL];
            NSString *url = proxyTarget(@{@"Router": @(argv[2])}, proxies);
            puts((url ?: @"").UTF8String);
        } else {
            puts(reconcile(STDIN_FILENO, request, @(argv[2])).UTF8String);
        }
    }
}
"""


def socks(target):
    return {"proxy": target, "username": "", "password": ""}


def frame(value):
    payload = json.dumps({"t": "Socks", "c": value}, separators=(",", ":")).encode()
    width = 1 if len(payload) < 64 else 2
    return ((len(payload) << 2) | (width - 1)).to_bytes(width, "little") + payload


def read_message(stream):
    first = stream.read(1)
    if not first:
        return None
    header = first + stream.read(first[0] & 3)
    length = int.from_bytes(header, "little") >> 2
    return json.loads(stream.read(length))


@unittest.skipUnless(sys.platform == "darwin", "RustDesk on macOS")
class RustDeskProxyTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        cls.driver = Path(tmp.name) / "driver"
        subprocess.run([
            "/usr/bin/clang", "-Wall", "-Wextra", "-Werror", "-fobjc-arc", "-framework",
            "Foundation", "-framework", "SystemConfiguration", "-I", HERE,
            "-x", "objective-c", "-", "-o", cls.driver,
        ], input=DRIVER, text=True, check=True)

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.state = Path(tmp.name) / "owner"
        self.current = None
        self.writes = []

    def run_request(self, request, *, lose_reply=False):
        writes_before = len(self.writes)
        app, helper = socket.socketpair()
        app.settimeout(3)
        with app, helper, subprocess.Popen([self.driver, request, self.state], stdin=helper,
                                          stdout=subprocess.PIPE, text=True) as process:
            helper.close()
            with app.makefile("rb") as stream:
                while (message := read_message(stream)) is not None:
                    self.assertEqual(message["t"], "Socks")
                    value = message["c"]
                    if value is None:
                        if lose_reply and len(self.writes) > writes_before:
                            app.shutdown(socket.SHUT_WR)
                            break
                        app.sendall(frame(self.current))
                    else:
                        self.assertEqual(value, socks(value["proxy"]))
                        self.writes.append(value["proxy"])
                        self.current = value if value["proxy"] else None
            result, _ = process.communicate(timeout=3)
            self.assertEqual(process.returncode, 0)
            return result.strip()

    def test_change_and_restore_verified_on_same_connection(self):
        self.assertEqual(self.run_request("status"), "OFF")
        self.assertEqual(self.run_request(TARGET), f"ON ({TARGET})")
        self.assertEqual(self.state.read_text(), TARGET + "\n")
        self.assertEqual(self.run_request("status"), f"ON ({TARGET})")
        self.run_request(TARGET)
        self.run_request(OTHER)
        self.assertEqual(self.current, socks(OTHER))
        self.assertEqual(self.run_request("off"), "OFF")
        self.assertEqual(self.writes, [TARGET, OTHER, ""])
        self.assertIsNone(self.current)
        self.assertFalse(self.state.exists())

    def test_preexisting_proxy_including_same_address_is_unowned(self):
        for proxy in [socks(TARGET), {**socks(OTHER), "username": "user", "password": "private"}]:
            self.current = proxy
            self.assertEqual(self.run_request(TARGET), "MANUAL (preserved)")
            self.assertEqual(self.state.read_text(), "manual\n")
            self.assertEqual(self.run_request("status"), "MANUAL (preserved)")
            self.run_request("off")
            self.assertEqual(self.current, proxy)
            self.assertFalse(self.state.exists())
        self.assertEqual(self.writes, [])

    def test_manual_change_or_clear_survives_switch_and_off(self):
        for override in [None, socks(OTHER), {**socks(TARGET), "password": "new"}]:
            self.current = None
            self.run_request(TARGET)
            self.current = override
            self.assertEqual(self.run_request(OTHER), "MANUAL (preserved)")
            self.run_request("off")
            self.assertEqual(self.current, override)
        self.assertEqual(self.writes, [TARGET] * 3)

    def test_manual_edit_just_before_disconnect(self):
        self.run_request(TARGET)
        self.current = socks(OTHER)
        self.run_request("off")
        self.assertEqual(self.current, socks(OTHER))
        self.assertFalse(self.state.exists())

    def test_lost_readback_retries_without_overwriting_or_losing_ownership(self):
        self.assertEqual(self.run_request(TARGET, lose_reply=True), "UNCONFIRMED")
        self.assertTrue(self.state.read_text().startswith("pending\n"))
        self.assertEqual(self.run_request(TARGET), f"ON ({TARGET})")
        self.assertEqual(self.run_request("off", lose_reply=True), "UNCONFIRMED")
        self.assertEqual(self.run_request("off"), "OFF")
        self.assertEqual(self.writes, [TARGET, ""])
        self.assertFalse(self.state.exists())

    def test_only_system_socks_at_router_or_local_bridge_is_allowed(self):
        def allowed(**overrides):
            proxies = {"SOCKSEnable": 1, "SOCKSProxy": "172.20.10.1", "SOCKSPort": 9876}
            return subprocess.check_output([self.driver, "target", "172.20.10.1",
                                            json.dumps(proxies | overrides)], text=True).strip()

        self.assertEqual(allowed(), TARGET)
        self.assertEqual(allowed(SOCKSEnable=0), "")
        self.assertEqual(allowed(SOCKSProxy="example.com"), "")
        self.assertEqual(allowed(SOCKSPort=65536), "")
        self.assertEqual(allowed(SOCKSPort=10808, HTTPEnable=1, HTTPProxy="127.0.0.1",
                                 HTTPPort=10818), OTHER)

    def test_on_demand_socket_has_no_network_listener_or_periodic_job(self):
        plist = plistlib.loads((HERE / "com.dotfiles.tether-proxy-rustdesk.plist").read_bytes())
        self.assertEqual(plist["Sockets"], {"Control": {
            "SockPathName": "/var/run/com.dotfiles.tether-proxy-rustdesk.sock",
            "SockPathMode": 0o600, "SockPathOwner": 0,
        }})
        for key in ("RunAtLoad", "KeepAlive", "StartInterval", "WatchPaths"):
            self.assertNotIn(key, plist)

    def test_client_checks_visible_windows_and_open_tcp_and_udp_sockets(self):
        driver = self.state.parent / "check-client"
        source = r"""
#define main clientMain
#import "rustdesk-client.m"
#undef main
int main(void) {
    @autoreleasepool {
        NSDictionary *shown = @{(id)kCGWindowOwnerPID:@123, (id)kCGWindowLayer:@0,
                                (id)kCGWindowIsOnscreen:@YES};
        NSDictionary *hidden = @{(id)kCGWindowOwnerPID:@123, (id)kCGWindowLayer:@0};
        BOOL visible = NO;
        if (!windowIdle(@[hidden, hidden, hidden, shown, hidden, hidden], 123, &visible) || !visible) return 5;
        if (windowIdle(@[shown, shown], 123, &visible)) return 6;
        if (!windowIdle(@[hidden], 123, &visible) || visible) return 7;
        if (windowIdle(nil, 123, &visible)) return 8;
        if (networkIdle(-1) || !networkIdle(getpid())) return 1;
        int tcp = socket(AF_INET, SOCK_STREAM, 0);
        if (tcp < 0 || networkIdle(getpid())) return 2;
        close(tcp);
        int udp = socket(AF_INET6, SOCK_DGRAM, 0);
        if (udp < 0 || networkIdle(getpid())) return 3;
        close(udp);
        return networkIdle(getpid()) ? 0 : 4;
    }
}
"""
        subprocess.run([
            "/usr/bin/clang", "-Wall", "-Wextra", "-Werror", "-fobjc-arc", "-framework",
            "AppKit", "-framework", "CoreGraphics", "-I", HERE, "-x", "objective-c",
            "-", "-o", driver,
        ], input=source, text=True, check=True)
        subprocess.run([driver], check=True)


if __name__ == "__main__":
    unittest.main()
