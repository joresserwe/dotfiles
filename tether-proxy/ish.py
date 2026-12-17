"""Run the existing iSH tether script and recover lost asyncio listeners."""

import argparse
import os
from pathlib import Path
import signal
import subprocess
import sys
import threading
import time


LOCATION_SETUP = b"""cat /dev/location >/dev/null &
loc=$!
trap 'kill "$loc" 2>/dev/null || :' EXIT
"""


def keep_location_active(path):
    try:
        with open(path, "rb", buffering=0) as device:
            if device.read(128):
                print("iSH location active. Ctrl+C stops the proxy and location.", flush=True)
                while device.read(128):
                    pass
    except OSError as error:
        print(error, file=sys.stderr)
    print("Location unavailable. Keep iSH in the foreground.", file=sys.stderr)


def renew_location(path, stop, interval=600):
    # iSH shares one location manager until the last reader closes. A read can block indefinitely.
    while not stop.is_set():
        with subprocess.Popen(["cat", path], stdout=subprocess.DEVNULL) as reader:
            stopping = stop.wait(interval)
            if reader.poll() is not None:
                return
            reader.kill()
        if not stopping:
            print(time.strftime("%H:%M:%S"), "Renewing iSH location reader.", flush=True)


def signal_proxy(proxy, sig):
    if proxy.poll() is None:
        try:
            os.killpg(proxy.pid, sig)
        except (ProcessLookupError, PermissionError):
            # macOS can return EPERM for an exiting group before waitpid reports the exit.
            proxy.send_signal(sig)


def start_proxy(script, location):
    options = dict(stderr=subprocess.PIPE, start_new_session=True)
    if location:
        with script.open("rb", buffering=0) as source:
            data = source.read()
            if data.startswith(LOCATION_SETUP) and b"/dev/location" not in data[len(LOCATION_SETUP):]:
                # Hand sh the original proxy command without restarting the location reader.
                source.seek(len(LOCATION_SETUP))
                return subprocess.Popen(["sh", "-s"], stdin=source, **options)
            if b"/dev/location" in data:
                sys.exit("Custom /dev/location setup. Run without --location.")
    return subprocess.Popen(["sh", script], **options)


def run(script, location):
    # asyncio logs a failed accept() and keeps the process alive with unusable listeners.
    with start_proxy(script, location) as proxy:
        accepting = False
        try:
            for line in proxy.stderr:
                sys.stderr.buffer.write(line)
                sys.stderr.buffer.flush()
                if line.startswith(b"Exception in callback "):
                    accepting = b"._accept_connection(" in line
                elif accepting and line.startswith(b"OSError: [Errno 9] Bad file descriptor"):
                    return None
                elif line[:1] not in (b" ", b"\t") and not line.startswith((b"handle:", b"Traceback ")):
                    accepting = False
            return proxy.wait()
        finally:
            signal_proxy(proxy, signal.SIGTERM)
            try:
                proxy.wait(timeout=3)
            except subprocess.TimeoutExpired:
                signal_proxy(proxy, signal.SIGKILL)


def supervise(script, location):
    retries = 0
    while True:
        started = time.monotonic()
        status = run(script, location)
        if status is not None:
            return status
        if time.monotonic() - started > 30:
            retries = 0
        if retries >= 3:
            sys.exit("Repeated listener failures. Reopen iSH and check the hotspot.")
        print("Lost proxy listener. Restarting tether.sh.", file=sys.stderr)
        time.sleep(2 ** retries)
        retries += 1


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--location", action="store_true", help="read and discard iSH location updates")
    group.add_argument("--renew-location", action="store_true", help="renew the iSH reader every 10 minutes")
    options = parser.parse_args()
    script = Path.home() / "tether.sh"
    if not script.is_file():
        parser.error(f"Missing {script}")
    if options.renew_location:
        stop = threading.Event()
        worker = threading.Thread(target=renew_location, args=("/dev/location", stop))
        worker.start()
        try:
            return supervise(script, True)
        finally:
            stop.set()
            worker.join()
    if options.location:
        print("Allow location in iSH and wait for 'iSH location active' before switching apps.", flush=True)
        threading.Thread(target=keep_location_active, args=("/dev/location",), daemon=True).start()
    return supervise(script, options.location)


if __name__ == "__main__":
    for sig in (signal.SIGINT, signal.SIGHUP, signal.SIGTERM):
        signal.signal(sig, signal.default_int_handler)
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        sys.exit(130)
