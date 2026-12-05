"""Exercise macOS power notifications without changing the Mac's sleep setting."""

from contextlib import ExitStack
from pathlib import Path
from select import select
import subprocess
import tempfile


HOST = """
#include <IOKit/pwr_mgt/IOPMLib.h>
#include <stdio.h>
#include <unistd.h>
int main(int argc, char **argv) {
    IOPMAssertionID assertion;
    CFStringRef type = argc > 2 ? kIOPMAssertPreventUserIdleSystemSleep : kIOPMAssertPreventUserIdleDisplaySleep;
    if (IOPMAssertionCreateWithName(type, kIOPMAssertionLevelOn, CFSTR("User requested"), &assertion)) return 1;
    puts("ready");
    fflush(stdout);
    pause();
}
"""


def expect(process, line, timeout=4):
    readable, _, _ = select([process.stdout], [], [], timeout)
    actual = process.stdout.readline().strip() if readable else None
    assert actual == line, (line, actual)


def stop(process):
    if process.poll() is None:
        process.terminate()
    process.wait(timeout=3)


def run():
    with tempfile.TemporaryDirectory() as tmp, ExitStack() as children:
        folder = Path(tmp).resolve()
        host = folder / "RustDesk"
        observer = folder / "session"
        source = Path(__file__).with_name("session.m")
        clang = ["/usr/bin/clang", "-O2", "-framework", "IOKit", "-framework", "Foundation"]
        subprocess.run([*clang, "-x", "c", "-", "-o", host], input=HOST, text=True, check=True)
        subprocess.run([*clang, "-fobjc-arc", f'-DRUSTDESK_EXECUTABLE="{host}"',
                        source, "-o", observer], check=True)

        def start(*args):
            child = subprocess.Popen(args, stdout=subprocess.PIPE, text=True)
            children.callback(stop, child)
            return child

        def connect(*args):
            child = start(host, *args)
            expect(child, "ready")
            return child

        watch = start(observer, "observe")
        expect(watch, "disconnected")
        connect("--connect")
        connect("--server", "file-transfer")
        expect(watch, None, 0.6)
        first = connect("--server")
        expect(watch, "connected")
        second = connect("--server")
        stop(first)
        expect(watch, None, 0.6)
        stop(second)
        expect(watch, "disconnected")
        reconnected = connect("--server")
        expect(watch, "connected")
        stop(reconnected)
        expect(watch, "disconnected")
        print("Passed incoming desktop, outgoing, file transfer, overlapping hosts, exit and reconnect.")


if __name__ == "__main__":
    run()
