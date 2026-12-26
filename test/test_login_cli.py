#!/usr/bin/env python3
"""`masc login`, `masc mcp-config`, `masc auth pat` and `masc auth
rotate-local-key`, run as a person runs them: the real executable, a scratch
workspace and a scratch HOME.

While a server holds the workspace these commands ask it. A helper holds the
lease and announces a port, so the kernel names it as that server, and a
stand-in answers on the port as the auth routes do. What those routes decide is
in test_server_login_http. With no server the commands work on the real files.
"""
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile
import threading
import time
import unittest

MASC = Path(sys.argv.pop(1)).resolve()
ANNOUNCER = Path(sys.argv.pop(1)).resolve()

WHOAMI = "/api/v1/auth/whoami"
LOCAL_LOGIN = "/api/v1/auth/local-login"
END_OTHERS = "/api/v1/auth/sessions/end-others"
PATS = "/api/v1/auth/pats"

KEY = "f" * 64
STORED = "sess-stored." + "a" * 64
FRESH = "sess-fresh." + "b" * 64
NEW_PAT = "mpat_pat-new." + "c" * 64

# Times of the PATs the stand-in lists, in milliseconds.
RECORDED_SINCE = 1_790_000_000_000
ISSUED = 1_791_000_000_000
USED = 1_792_000_000_000
EXPIRES = 1_793_000_000_000
DAY = 24 * 60 * 60


def instant(at_ms):
    return datetime.fromtimestamp(at_ms / 1000, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def pat(pat_id, name, status="open", last_used_at_ms=None, client=None, expires_at_ms=None):
    return {"pat_id": pat_id, "name": name, "scope": {}, "issued_at_ms": ISSUED,
            "expires_at_ms": expires_at_ms, "status": status,
            "last_used_at_ms": last_used_at_ms, "client": client}


class Server:
    """Answers one operator as the auth routes do, and keeps what it was sent."""

    def __init__(self, key_file, pat_file):
        # The session it accepts. A trade of the key makes FRESH the one.
        self.session = STORED
        # The status of whoami when the server says nothing about the session.
        self.whoami = None
        self.end_others_status = 200
        self.pats, self.list_status, self.delete_status = [], 200, 204
        self.sent, self.issued = [], []
        # Each PAT it was told to end, and the PAT that was saved by then.
        self.ended = []
        server = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def answer(self, status, body=None, cookie=None):
                data = b"" if body is None else json.dumps(body).encode()
                self.send_response(status)
                if cookie is not None:
                    self.send_header("set-cookie", f"__Host-masc_session={cookie}; Path=/; "
                                                   "Secure; HttpOnly; SameSite=Strict")
                self.send_header("content-type", "application/json")
                self.send_header("content-length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            def signed_in(self):
                return self.headers.get("cookie") == "__Host-masc_session=" + server.session

            # A request that changes something shows where it comes from.
            def may_change(self):
                return (self.signed_in() and bool(self.headers.get("x-masc-csrf-token"))
                        and self.headers.get("origin") == f"http://127.0.0.1:{server.port}")

            def do_GET(self):
                server.sent.append(("GET", self.path))
                if self.path == "/health/ready":
                    self.answer(200, {"ready": True})
                elif self.path == WHOAMI and server.whoami is not None:
                    self.answer(server.whoami, {"error": "not ready"})
                elif not self.signed_in():
                    self.answer(401, {"error": "sign in required"})
                elif self.path == WHOAMI:
                    self.answer(200, {"role": "admin"})
                elif self.path == PATS:
                    self.answer(server.list_status,
                                {"recorded_since_ms": RECORDED_SINCE, "pats": server.pats})
                else:
                    self.answer(404, {"error": "not here"})

            def do_POST(self):
                server.sent.append(("POST", self.path))
                body = json.loads(self.rfile.read(int(self.headers["content-length"])))
                # The route reads the key file at each sign-in.
                if self.path == LOCAL_LOGIN and body == {"key": key_file.read_text().strip()}:
                    server.session = FRESH
                    self.answer(200, {}, cookie=FRESH)
                elif self.path == END_OTHERS and self.may_change():
                    self.answer(server.end_others_status, {"ended": 2})
                elif self.path == PATS and self.may_change():
                    server.issued.append(body)
                    # The list holds it from now on, and one that another
                    # terminal was issued under the same name meanwhile.
                    server.pats += [pat("pat-new", body["name"]),
                                    pat("pat-elsewhere", body["name"])]
                    self.answer(200, {"pat_id": "pat-new", "token": NEW_PAT})
                else:
                    self.answer(403, {"error": "refused"})

            def do_DELETE(self):
                server.sent.append(("DELETE", self.path))
                if not self.may_change():
                    self.answer(403, {"error": "refused"})
                    return
                saved = pat_file.read_text().strip() if pat_file.exists() else None
                server.ended.append((self.path.removeprefix(PATS + "/"), saved))
                self.answer(server.delete_status,
                            None if server.delete_status == 204 else {"error": "not ended"})

        self.http = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.port = self.http.server_address[1]
        threading.Thread(target=self.http.serve_forever, daemon=True).start()

    def sign_ins(self):
        return self.sent.count(("POST", LOCAL_LOGIN))

    def close(self):
        self.http.shutdown()
        self.http.server_close()


class Commands(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="masc-login-cli-")
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name).resolve()
        self.base = root / "workspace"
        self.base.mkdir()
        (root / "home").mkdir()
        self.environment = {"HOME": str(root / "home"), "PATH": "/usr/bin:/bin"}
        auth = self.base / ".masc/auth"
        self.key, self.session, self.pat, self.log = (
            auth / name for name in ("local-operator.key", "local-operator.session",
                                     "local-operator.pat", "authz.jsonl"))

    def masc(self, *arguments, port=1, status=0):
        result = subprocess.run(
            [str(MASC), *arguments, "--base-path", str(self.base), "--port", str(port)],
            env=self.environment, stdin=subprocess.DEVNULL, capture_output=True, text=True,
            timeout=120)
        self.assertEqual(result.returncode, status, result.stderr)
        return result

    def mcp_config(self, *flags, port=1, status=0):
        return self.masc("mcp-config", "--client", "env", "--host", "127.0.0.1", *flags,
                         port=port, status=status)

    def store_the_sign_in(self):
        # The commands read no key or session from a directory others can write.
        self.key.parent.mkdir(mode=0o700, parents=True)
        for path, text in ((self.key, KEY), (self.session, STORED)):
            path.write_text(text + "\n")
            path.chmod(0o600)

    def server(self):
        """A server that runs the workspace and accepts the session stored there."""
        self.store_the_sign_in()
        server = Server(self.key, self.pat)
        self.addCleanup(server.close)
        holder = subprocess.Popen(
            [str(ANNOUNCER), "--base-path", str(self.base), "--port", str(server.port),
             "--kind", "account"],
            env=self.environment, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.addCleanup(holder.wait, 30)
        self.addCleanup(holder.stdin.close)
        self.addCleanup(holder.stdout.close)
        self.assertTrue(holder.stdout.readline().startswith("ready "))
        return server

    def stored(self):
        return self.session.read_text().strip()

    def test_login_keeps_a_session_that_works(self):
        server = self.server()
        before = self.session.stat()
        self.masc("login", port=server.port)
        self.assertIn(("GET", WHOAMI), server.sent)
        self.assertEqual(server.sign_ins(), 0)
        after = self.session.stat()
        self.assertEqual((after.st_ino, after.st_mtime_ns), (before.st_ino, before.st_mtime_ns))

    def test_login_makes_no_session_when_the_server_does_not_say(self):
        server = self.server()
        server.whoami = 503
        self.masc("login", port=server.port, status=1)
        self.assertEqual(server.sign_ins(), 0)
        self.assertEqual(self.stored(), STORED)

    def test_login_trades_the_key_once_for_a_session_that_ended(self):
        server = self.server()
        server.session = "another"
        self.masc("login", port=server.port)
        self.assertEqual(server.sign_ins(), 1)
        self.assertEqual(self.stored(), FRESH)

    def test_login_without_a_key_names_the_ways_in(self):
        server = self.server()
        server.session = "another"
        self.key.unlink()
        refused = self.masc("login", port=server.port, status=1)
        self.assertEqual(server.sign_ins(), 0)
        self.assertIn(f"http://127.0.0.1:{server.port}/", refused.stderr)
        self.assertIn("rotate-local-key", refused.stderr)

    def test_a_new_key_ends_the_sign_ins_of_the_old_one(self):
        server = self.server()
        self.masc("auth", "rotate-local-key", port=server.port)
        self.assertRegex(self.key.read_text().strip(), r"\A[0-9a-f]{64}\Z")
        self.assertNotEqual(self.key.read_text().strip(), KEY)
        self.assertEqual(self.key.stat().st_mode & 0o777, 0o600)
        self.assertEqual(self.stored(), FRESH)
        # The new session asks for it, so it is the one that stays.
        self.assertEqual([sent for sent in server.sent if sent[0] == "POST"],
                         [("POST", LOCAL_LOGIN), ("POST", END_OTHERS)])

    def test_a_key_whose_file_is_gone_is_written_again(self):
        server = self.server()
        server.session = "another"
        self.key.unlink()
        self.masc("auth", "rotate-local-key", port=server.port)
        self.assertEqual(self.stored(), FRESH)

    def test_a_new_key_that_left_sign_ins_open_fails(self):
        server = self.server()
        server.end_others_status = 503
        self.masc("auth", "rotate-local-key", port=server.port, status=1)
        self.assertNotEqual(self.key.read_text().strip(), KEY)

    def test_a_key_stays_when_no_server_can_end_its_sign_ins(self):
        self.store_the_sign_in()
        self.masc("auth", "rotate-local-key", status=1)
        self.assertEqual(self.key.read_text().strip(), KEY)

    def test_a_pat_has_a_name_and_an_end(self):
        server = self.server()
        now = time.time()
        printed = self.mcp_config(port=server.port)
        self.mcp_config("--no-expiry", "--name", "my laptop", port=server.port)
        usual, forever = server.issued
        # The route reads these members in this order only.
        self.assertEqual(list(usual), ["name", "scope", "expires_at_ms"])
        self.assertEqual(usual["name"], "mcp-config env")
        self.assertAlmostEqual((usual["expires_at_ms"] / 1000 - now) / DAY, 90, delta=0.1)
        self.assertEqual((forever["name"], forever["expires_at_ms"]), ("my laptop", None))
        self.assertIn(NEW_PAT, printed.stdout)
        self.assertEqual(self.pat.read_text().strip(), NEW_PAT)
        self.assertEqual(server.sign_ins(), 0)

    def test_a_wrong_name_or_two_lifetimes_send_nothing(self):
        server = self.server()
        for flags in (("--expiring", "--no-expiry"), ("--expiring", "--expiry-hours=2"),
                      ("--expiry-hours=2", "--no-expiry"), ("--name= spaced",)):
            with self.subTest(flags=flags):
                refused = self.mcp_config(*flags, port=server.port, status=1)
                for flag in flags:
                    self.assertIn(flag.partition("=")[0], refused.stderr)
        self.assertEqual(server.sent, [])

    def pats_of_before(self):
        return [pat("pat-old", "mcp-config env", last_used_at_ms=USED),
                pat("pat-ended", "mcp-config env", status="revoked"),
                pat("pat-other", "my laptop"),
                pat("pat-nameless", None)]

    def test_an_earlier_pat_of_the_name_is_told(self):
        server = self.server()
        server.pats = self.pats_of_before()
        told = self.mcp_config(port=server.port).stderr
        self.assertIn("pat-old", told)
        self.assertIn(instant(USED), told)
        for quiet in ("pat-ended", "pat-other", "pat-nameless", "pat-new", "pat-elsewhere"):
            self.assertNotIn(quiet, told)
        self.assertEqual(server.ended, [])

    def test_replace_ends_the_earlier_pat_after_the_new_one_is_saved(self):
        server = self.server()
        server.pats = self.pats_of_before()
        printed = self.mcp_config("--replace", port=server.port)
        self.assertEqual(server.ended, [("pat-old", NEW_PAT)])
        self.assertIn(NEW_PAT, printed.stdout)

    def test_replace_passes_over_a_pat_that_another_run_ended(self):
        server = self.server()
        server.pats, server.delete_status = self.pats_of_before(), 409
        self.assertIn(NEW_PAT, self.mcp_config("--replace", port=server.port).stdout)
        # Asked for by its id, it is told that there was nothing to end.
        self.masc("auth", "pat", "revoke", "pat-old", port=server.port, status=1)

    def test_a_pat_that_is_not_ended_fails_and_keeps_the_config(self):
        server = self.server()
        server.pats, server.delete_status = self.pats_of_before(), 503
        printed = self.mcp_config("--replace", port=server.port, status=1)
        self.assertIn(NEW_PAT, printed.stdout)
        self.assertIn("pat-old", printed.stderr)

    def test_a_list_that_is_not_read_keeps_the_config(self):
        server = self.server()
        server.list_status = 503
        self.assertIn(NEW_PAT, self.mcp_config(port=server.port).stdout)
        self.assertIn(NEW_PAT, self.mcp_config("--replace", port=server.port, status=1).stdout)

    def test_the_server_lists_and_ends_pats(self):
        server = self.server()
        server.pats = [
            pat("pat-1", "my laptop", last_used_at_ms=USED, expires_at_ms=EXPIRES,
                client="agent\x1b[2J\tof another"),
            pat("pat-2", None, status="expired")]
        listed = self.masc("auth", "pat", "list", port=server.port).stdout
        used, unused = (line.split("\t") for line in listed.splitlines())
        self.assertEqual(used[:-1], ["pat-1", "my laptop", "open", instant(ISSUED),
                                     instant(EXPIRES), instant(USED)])
        self.assertEqual(unused, ["pat-2", "-", "expired", instant(ISSUED), "never", "-", "-"])
        # The client is what a caller said of itself. It must not draw on the
        # terminal of the operator or add a column.
        self.assertEqual(len(used), len(unused))
        self.assertNotIn("\x1b", listed)

        self.masc("auth", "pat", "revoke", "pat-1", port=server.port)
        self.assertEqual([pat_id for pat_id, _ in server.ended], ["pat-1"])
        server.delete_status = 404
        self.masc("auth", "pat", "revoke", "pat-1", port=server.port, status=1)
        self.assertEqual(server.sign_ins(), 0)

    def listed(self):
        """What `masc auth pat list` says of each PAT, by its id."""
        rows = self.masc("auth", "pat", "list").stdout.splitlines()
        return {pat_id: said for pat_id, *said in (row.split("\t") for row in rows)}

    def issue(self, *flags):
        """The id of a new PAT, its secret, and what was said on standard error."""
        result = self.mcp_config(*flags)
        pat_id, secret = re.search(r"'mpat_([^.']+)\.([0-9a-f]{64})'", result.stdout).groups()
        return pat_id, secret, result.stderr

    def test_without_a_server_the_files_answer(self):
        # The list activates nothing.
        self.masc("auth", "pat", "list", status=1)
        self.assertFalse(self.log.exists())

        now = time.time()
        first, secret, _ = self.issue()
        second, _, told = self.issue("--no-expiry")
        self.assertIn(first, told)
        rows = self.listed()
        self.assertEqual({pat_id: row[:2] for pat_id, row in rows.items()},
                         {first: ["mcp-config env", "open"], second: ["mcp-config env", "open"]})
        ends = datetime.strptime(rows[first][3], "%Y-%m-%dT%H:%M:%SZ")
        self.assertAlmostEqual((ends.replace(tzinfo=timezone.utc).timestamp() - now) / DAY, 90,
                               delta=0.1)
        self.assertEqual(rows[second][3:], ["never", "-", "-"])
        self.assertNotIn(secret, str(rows))

        self.masc("auth", "pat", "revoke", first)
        third, _, _ = self.issue("--replace")
        self.assertEqual({pat_id: row[1] for pat_id, row in self.listed().items()},
                         {first: "revoked", second: "revoked", third: "open"})

    def run_line(self, line, status=0):
        """Runs `masc ...` as a shell reads it, and returns what it printed."""
        _, *words = shlex.split(line)
        result = subprocess.run(
            [str(MASC), *words], env=self.environment, stdin=subprocess.DEVNULL,
            capture_output=True, text=True, timeout=120)
        self.assertEqual(result.returncode, status, result.stdout + result.stderr)
        return result.stdout

    def follow_status(self, base):
        """Runs what `masc auth status` prints last, the next command."""
        ask = "masc auth status --base-path " + shlex.quote(str(base))
        told = self.run_line(ask, status=1)
        self.run_line(told.splitlines()[-1])
        self.run_line(ask)

    def test_status_prints_the_command_that_starts_a_moved_workspace(self):
        first, _, _ = self.issue()
        self.base = self.base.rename(self.base.with_name("it's moved"))
        self.follow_status(self.base)
        self.assertIn(first, self.listed())

    def test_a_token_ended_after_a_backup_does_not_work_once_it_is_back(self):
        ended, _, _ = self.issue()
        backup = self.log.read_bytes()
        self.masc("auth", "pat", "revoke", ended)
        self.log.write_bytes(backup)
        self.follow_status(self.base)
        self.assertEqual(self.listed()[ended][1], "revocation_pending")
        # The same revocation closes the block.
        self.masc("auth", "pat", "revoke", ended)
        self.assertEqual(self.listed()[ended][1], "revoked")

    def test_status_prints_the_command_that_forgets_a_deleted_workspace(self):
        first, _, _ = self.issue()
        self.log.parent.parent.rename(self.base / "away")
        self.follow_status(self.base)
        second, _, _ = self.issue()
        self.assertEqual(list(self.listed()), [second])
        self.assertNotEqual(first, second)


if __name__ == "__main__":
    unittest.main()
