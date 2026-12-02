#!/usr/bin/env python3
"""ollama1-termlogin (6b694): login in a terminal of its own for the web terminal. The EIO it rides out comes from
login's vhangup(), which only root can do, so it was checked on the server with a real login (20 of 20 prompts,
against 7 of 20 straight under ttyd); here: bytes, the exit code, a hangup passed on, and the unit using it."""
import os
import pty
import select
import signal
import sys
import time
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import o1test_util as U  # noqa: E402

TOOL = os.path.join(U.BIN, "ollama1-termlogin")


def run(cmd, send=b"", wait_for=None, t=5):
    """The tool under a terminal, as ttyd runs it: (output, pid, master fd)."""
    pid, fd = pty.fork()
    if pid == 0:
        os.execv(sys.executable, [sys.executable, TOOL] + cmd)
    out, end = b"", time.time() + t
    if send:
        time.sleep(0.3)
        os.write(fd, send)
    while time.time() < end and (wait_for is None or wait_for not in out):
        r, _, _ = select.select([fd], [], [], 0.1)
        if r:
            try:
                d = os.read(fd, 4096)
            except OSError:
                break
            if not d:
                break
            out += d
    return out, pid, fd


def exit_code(pid, t=5):
    end = time.time() + t
    while time.time() < end:
        p, st = os.waitpid(pid, os.WNOHANG)
        if p == pid:
            return os.waitstatus_to_exitcode(st)
        time.sleep(0.05)
    os.kill(pid, signal.SIGKILL)
    os.waitpid(pid, 0)
    return None


class TestTermLogin(unittest.TestCase):
    def test_output_reaches_the_outer_terminal_and_the_exit_code_comes_back(self):
        out, pid, fd = run(["/bin/sh", "-c", "printf 'host login: '; exit 3"], wait_for=b"login: ")
        self.assertIn(b"host login: ", out)
        self.assertEqual(exit_code(pid), 3)
        os.close(fd)

    def test_typing_goes_in_and_is_echoed_once(self):
        out, pid, fd = run(["/bin/sh", "-c", "read name; echo \"got [$name]\""], send=b"alice\r", wait_for=b"got [")
        self.assertIn(b"got [alice]", out)
        self.assertEqual(out.count(b"alice"), 2)            # the inner terminal's echo, then the reply: no double echo
        self.assertEqual(exit_code(pid), 0)
        os.close(fd)

    def test_a_hangup_from_ttyd_ends_the_login_too(self):
        out, pid, fd = run(["/bin/sh", "-c", "echo ready; sleep 30"], wait_for=b"ready")
        os.kill(pid, signal.SIGHUP)
        code = exit_code(pid, 5)
        self.assertIsNotNone(code, "still running 5 s after SIGHUP")
        os.close(fd)

    def test_the_unit_runs_login_through_it(self):
        unit = open(os.path.join(U.KIT, "systemd", "ollama1-ttyd.service")).read()
        start = [l for l in unit.splitlines() if l.startswith("ExecStart=")][0]
        self.assertTrue(start.endswith(" /usr/local/lib/ollama1/bin/ollama1-termlogin"), start)
        self.assertIn('"/bin/login", "-p"', open(TOOL).read())
        self.assertIn("TMOUT=3600", open(TOOL).read())


if __name__ == "__main__":
    unittest.main()
