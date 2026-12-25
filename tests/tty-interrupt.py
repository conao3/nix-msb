"""Run a launcher on a pseudo-terminal and count the INT signals msb receives."""

import os
import pty
import signal
import sys
import time
from pathlib import Path

ready = Path("ready")
ints = Path("ints")


def wait_for(path):
    deadline = time.monotonic() + 30
    while not path.exists():
        if time.monotonic() > deadline:
            sys.exit(f"timed out waiting for {path}")
        time.sleep(0.02)


ints.unlink(missing_ok=True)
pid, terminal = pty.fork()
if pid == 0:
    os.execv(sys.argv[1], sys.argv[1:])

try:
    wait_for(ready)

    # INT sent to the launcher alone must not be forwarded.
    os.kill(pid, signal.SIGINT)
    time.sleep(1)
    if ints.exists():
        sys.exit("launcher forwarded INT while stdin is a terminal")

    # Ctrl-C reaches the whole foreground process group once.
    os.write(terminal, b"\x03")
    wait_for(ints)
    time.sleep(1)
    received = ints.read_text().splitlines()
    if received != ["INT"]:
        sys.exit(f"expected one INT, got {received}")

    os.kill(pid, signal.SIGTERM)
    status = os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1])
    if status != 25:
        sys.exit(f"expected exit status 25, got {status}")
finally:
    os.close(terminal)
