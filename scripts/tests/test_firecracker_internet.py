"""The pool's internet switch, from the guest's side of the proxy and from the worker's request channel."""

from base64 import b64encode
from pathlib import Path
import socket
import sys
from tempfile import TemporaryDirectory
import threading
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools" / "firecracker"))

from boot_plan import Refusal
import workspace_internet
from workspace_internet import Internet
from workspace_ssh import Channel, Command, Terminal, channel_fields


def credential(route):
    return route["env"]["http_proxy"].removeprefix("http://").partition("@")[0]


class InternetTest(unittest.TestCase):
    def setUp(self):
        # Short enough for a Unix socket name on a Mac.
        self.state = Path(self.enterContext(TemporaryDirectory(dir="/tmp")))
        self.internet = self.enterContext(Internet(self.state / "internet"))
        threading.Thread(target=self.internet.serve_forever, daemon=True).start()
        self.addCleanup(self.internet.shutdown)
        self.user = credential(self.internet.route("alpha"))

    def ask(self, target, *, user=None, method="CONNECT"):
        guest = self.enterContext(socket.socket(socket.AF_UNIX, socket.SOCK_STREAM))
        guest.settimeout(10)
        guest.connect(str(self.internet.path))
        secret = b64encode((user or self.user).encode()).decode()
        guest.sendall(f"{method} {target} HTTP/1.1\r\nHost: {target}\r\n"
                      f"Proxy-Authorization: Basic {secret}\r\n\r\n".encode())
        return guest, int(guest.recv(4096).split(b" ")[1])

    def destination(self):
        """An echo server that stands for the public internet."""
        listener = self.enterContext(socket.create_server(("127.0.0.1", 0)))
        accepted = []

        def serve():
            try:
                conn, _ = listener.accept()
            except OSError:
                return
            accepted.append(conn)
            with conn:
                while data := conn.recv(4096):
                    conn.sendall(data)

        threading.Thread(target=serve, daemon=True).start()
        self.enterContext(mock.patch.object(workspace_internet, "public_addresses", return_value=["127.0.0.1"]))
        return f"example.com:{listener.getsockname()[1]}", accepted

    def test_the_switch_opens_new_connections_and_ends_open_ones(self):
        target, accepted = self.destination()
        self.assertEqual(self.ask(target)[1], 403)
        self.assertEqual(accepted, [])

        self.internet.switch(True)
        guest, status = self.ask(target)
        self.assertEqual(status, 200)
        guest.sendall(b"hello")
        self.assertEqual(guest.recv(16), b"hello")

        self.internet.switch(False)
        self.assertEqual(guest.recv(16), b"")
        self.assertEqual(self.ask(target)[1], 403)

    def test_an_open_switch_reaches_no_address_of_the_host_or_its_network(self):
        self.internet.switch(True)
        for host in ("127.0.0.1", "127.1", "localhost", "0.0.0.0", "192.168.5.2", "10.0.0.1", "172.16.0.1",
                     "100.64.0.1", "169.254.169.254", "224.0.0.1"):
            with self.subTest(host), mock.patch.object(workspace_internet, "connect") as connect:
                self.assertEqual(self.ask(host + ":443")[1], 403)
                connect.assert_not_called()

    def test_a_name_with_one_private_address_is_refused_whole(self):
        self.internet.switch(True)
        found = [(socket.AF_INET, socket.SOCK_STREAM, 6, "", (ip, 443)) for ip in ("1.1.1.1", "192.168.0.1")]
        with (mock.patch.object(workspace_internet.socket, "getaddrinfo", return_value=found),
              mock.patch.object(workspace_internet, "connect") as connect):
            self.assertEqual(self.ask("mixed.example:443")[1], 403)
            connect.assert_not_called()

    def test_only_a_guest_of_this_boot_is_served(self):
        target, accepted = self.destination()
        self.internet.switch(True)
        self.assertEqual(self.ask(target, user="masc:" + "0" * 48)[1], 407)
        old = self.user
        self.user = credential(self.internet.route("alpha"))
        self.assertEqual(self.ask(target, user=old)[1], 407)
        self.assertEqual(self.ask("http://example.com/", method="GET")[1], 405)
        self.assertEqual(accepted, [])
        self.assertEqual(self.ask(target)[1], 200)


class ChannelTest(unittest.TestCase):
    def test_a_request_keeps_its_switch_from_the_key_to_the_supervisor(self):
        ticket, generation = "a" * 32, "b" * 32
        for channel in (
            Channel("alpha", Command.RUN), Channel("alpha", Command.RUN, ticket),
            Channel("alpha", Command.RUN, online=True), Channel("alpha", Command.RUN, ticket, online=True),
            Channel("alpha", Terminal("alpha", generation), online=True),
            Channel("alpha", Command.OPEN), Channel("alpha", Command.PROBE), Channel("online", Command.RUN),
        ):
            with self.subTest(channel):
                self.assertEqual(channel_fields(channel.words()), channel)

    def test_a_check_of_the_worker_cannot_turn_the_switch(self):
        for words in (["alpha", "open", "online"], ["alpha", "probe", "online"],
                      ["alpha", "run", "online", "online"], ["online"]):
            with self.subTest(words), self.assertRaises(Refusal):
                channel_fields(words)


if __name__ == "__main__":
    unittest.main()
