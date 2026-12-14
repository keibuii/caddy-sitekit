#!/usr/bin/env python3
"""Drive an interactive command through a pseudo-terminal (tests for the csk menu).

Usage: tools/menu-test.py <keys-file> -- <command> [args...]

Each line of <keys-file> is one key, sent once the command's output has been quiet
for 0.3 s: UP DOWN ENTER ESC CTRL_U CTRL_C, or literal text (e.g. "y", "menu").
Join keys with + to send them in one write, like a fast typist: "y+ENTER".
A line "@text" sends nothing: it waits until the output since the last key contains text
(e.g. "@go back" before the Enter that leaves a result screen, so a slow command can't take it).
Blank lines and lines starting with # are ignored. The transcript (with terminal escapes)
goes to stdout; the exit status is the command's (124 on timeout). The pty is 24x80
(rows: MENU_TEST_ROWS).
"""
import fcntl, os, pty, select, struct, sys, termios, time

KEYS = {"UP": b"\x1b[A", "DOWN": b"\x1b[B", "ENTER": b"\r", "ESC": b"\x1b",
        "CTRL_U": b"\x15", "CTRL_C": b"\x03"}
QUIET, TIMEOUT = 0.3, 60


def main():
    if len(sys.argv) < 4 or sys.argv[2] != "--":
        sys.exit(__doc__)
    with open(sys.argv[1]) as f:
        keys = [l.rstrip("\n") for l in f if l.strip() and not l.startswith("#")]
    pid, fd = pty.fork()
    if pid == 0:
        os.execvp(sys.argv[3], sys.argv[3:])
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", int(os.environ.get("MENU_TEST_ROWS", 24)), 80, 0, 0))
    out, start, last, mark = bytearray(), time.time(), time.time(), 0
    while True:
        if time.time() - start > TIMEOUT:
            os.kill(pid, 9)
            sys.stdout.buffer.write(bytes(out) + b"\n[menu-test: timeout]\n")
            sys.exit(124)
        r, _, _ = select.select([fd], [], [], 0.05)
        if r:
            try:
                data = os.read(fd, 4096)
            except OSError:
                data = b""
            if not data:
                break
            out += data
            last = time.time()
        elif keys and keys[0].startswith("@"):
            if keys[0][1:].encode() in out[mark:]:
                keys.pop(0)
                last = time.time()
        elif keys and time.time() - last > QUIET:
            k = keys.pop(0)
            mark = len(out)
            os.write(fd, b"".join(KEYS.get(p, p.encode()) for p in k.split("+")))
            last = time.time()
    _, status = os.waitpid(pid, 0)
    sys.stdout.buffer.write(bytes(out))
    sys.exit(os.waitstatus_to_exitcode(status))


if __name__ == "__main__":
    main()
