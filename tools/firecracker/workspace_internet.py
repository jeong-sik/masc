"""The managed pool's way out: one CONNECT proxy that the operator's switch opens and closes.

Every pool guest boots without a network card and with a route to this proxy
over vsock, so the switch needs no new boot. It is closed until the operator
opens it, and closing it ends the tunnels that are open. The guest never learns an address: the worker
resolves the name and connects to that address only if it is a public one.
"""

from base64 import b64encode
from ipaddress import IPv4Address
import logging
from pathlib import Path
import re
import resource
import secrets
import socket
import socketserver
from threading import BoundedSemaphore, Lock, Thread
from typing import cast

from fc_policy import PORT, proxy_environment
from fc_store import private

HEAD_BYTES = 8192
HEAD_SECONDS = 10
CONNECT_SECONDS = 15
_REQUEST = re.compile(rb"CONNECT ([A-Za-z0-9.-]{1,253}):([0-9]{1,5}) HTTP/1\.[01]")


def connection_limit() -> int:
    """One process serves every guest, and a guest runs code nobody has read. Its connections may take
    half of the files that process may open, two for each connection. The other half runs the pool."""
    files, _ = resource.getrlimit(resource.RLIMIT_NOFILE)
    return files // 2 // 2


class Refused(Exception):
    def __init__(self, status: str, detail: str):
        super().__init__(detail)
        self.status = status


def public_addresses(host: str, port: int) -> list[str]:
    try:
        found = socket.getaddrinfo(host, port, socket.AF_INET, socket.SOCK_STREAM)
    except (OSError, UnicodeError) as error:
        raise Refused("502 Bad Gateway", "the name does not resolve") from error
    addresses = list(dict.fromkeys(str(address[0]) for *_, address in found))
    # A name with one private address is refused whole, as the MASC server's own proxy does.
    if not all(IPv4Address(ip).is_global and not IPv4Address(ip).is_multicast for ip in addresses):
        raise Refused("403 Forbidden", "not a public internet address")
    return addresses


def connect(addresses: list[str], port: int) -> socket.socket:
    for address in addresses:
        try:
            return socket.create_connection((address, port), timeout=CONNECT_SECONDS)
        except OSError:
            continue
    raise Refused("502 Bad Gateway", "the destination did not answer")


def copy(source: socket.socket, target: socket.socket):
    try:
        while data := source.recv(65536):
            target.sendall(data)
        target.shutdown(socket.SHUT_WR)
    except OSError:
        # The other direction would wait for bytes that no longer come.
        for end in (source, target):
            try:
                end.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass


class Request(socketserver.BaseRequestHandler):
    request: socket.socket

    def head(self) -> bytes:
        self.request.settimeout(HEAD_SECONDS)
        data = b""
        while b"\r\n\r\n" not in data:
            part = self.request.recv(HEAD_BYTES - len(data))
            if not part:
                raise Refused("400 Bad Request", "incomplete request")
            data += part
        return data

    def destination(self, head: bytes) -> tuple[str, str, int]:
        line, *headers = head.partition(b"\r\n\r\n")[0].split(b"\r\n")
        fields = [(name.strip().lower(), value.strip())
                  for name, _, value in (header.partition(b":") for header in headers)]
        given = [value for name, value in fields if name == b"proxy-authorization"]
        owner = cast(Internet, self.server).owner(given[0]) if len(given) == 1 else None
        if owner is None:
            raise Refused("407 Proxy Authentication Required", "unknown guest")
        match = _REQUEST.fullmatch(line)
        if match is None or not 0 < int(match[2]) < 65536:
            raise Refused("405 Method Not Allowed", "only CONNECT to a host name and port, as https does")
        return owner, match[1].decode("ascii"), int(match[2])

    def handle(self):
        internet = cast(Internet, self.server)
        place = "an unread request"
        try:
            head = self.head()
            owner, host, port = self.destination(head)
            place = f"{owner} to {host}:{port}"
            with internet.tunnel(self.request) as opened:
                with connect(public_addresses(host, port), port) as remote:
                    opened(remote)
                    self.request.settimeout(None)
                    remote.settimeout(None)
                    self.request.sendall(b"HTTP/1.1 200 Connection Established\r\n\r\n")
                    remote.sendall(head.partition(b"\r\n\r\n")[2])
                    logging.info("Workspace internet %s", place)
                    back = Thread(target=copy, args=(remote, self.request), daemon=True)
                    back.start()
                    copy(self.request, remote)
                    back.join()
        except Refused as error:
            logging.info("Workspace internet refused %s: %s", place, error)
            body = f"MASC workspace: {error}\n".encode()
            # git asks once without credentials and answers only the scheme it is offered.
            reply = (f"HTTP/1.1 {error.status}\r\nProxy-Authenticate: Basic realm=\"masc\"\r\n"
                     f"Content-Length: {len(body)}\r\nConnection: close\r\n\r\n")
            try:
                self.request.sendall(reply.encode("ascii") + body)
            except OSError:
                pass  # The guest left before its answer.
        except OSError as error:
            logging.info("Workspace internet ended %s: %s", place, type(error).__name__)


class Tunnel:
    """Holds a place among the tunnels and lets the switch end this one."""

    def __init__(self, internet: "Internet", guest: socket.socket):
        self.internet = internet
        self.ends = [guest]

    def __enter__(self):
        with self.internet.lock:
            if not self.internet.online:
                raise Refused("403 Forbidden", "the operator has turned internet access off for this VM")
            self.internet.tunnels.add(self)
        return self.opened

    def opened(self, remote: socket.socket):
        with self.internet.lock:
            self.ends.append(remote)
            # The switch closed while the destination was being reached.
            if self not in self.internet.tunnels:
                raise Refused("403 Forbidden", "the operator has turned internet access off for this VM")

    def __exit__(self, *_):
        with self.internet.lock:
            self.internet.tunnels.discard(self)

    def cut(self):
        for end in self.ends:
            try:
                end.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass


class Internet(socketserver.ThreadingMixIn, socketserver.UnixStreamServer):
    daemon_threads = True
    block_on_close = False
    request_queue_size = 64

    def __init__(self, state: Path):
        folder = private(state)
        for stale in folder.glob("eg-*"):
            stale.unlink()
        self.path = folder / f"eg-{secrets.token_hex(8)}"
        self.lock = Lock()
        # The operator's switch outlives this process and every guest.
        self.setting = folder / "online"
        self.online = self.setting.exists()
        self.tunnels: set[Tunnel] = set()
        self.owners: dict[bytes, str] = {}
        self.limit = connection_limit()
        self.slots = BoundedSemaphore(self.limit)
        super().__init__(str(self.path), Request)

    def process_request(self, request, client_address):
        if not self.slots.acquire(blocking=False):
            logging.warning("Workspace internet has %d connections open, closing a new one", self.limit)
            self.shutdown_request(request)
            return
        try:
            super().process_request(request, client_address)
        except BaseException:
            self.slots.release()
            raise

    def process_request_thread(self, request, client_address):
        try:
            super().process_request_thread(request, client_address)
        finally:
            self.slots.release()

    def server_close(self):
        super().server_close()
        self.cut()
        self.path.unlink(missing_ok=True)

    def route(self, owner: str) -> dict:
        """The boot request's private route for one guest. A new boot retires the last one's secret."""
        token = secrets.token_hex(24)
        credential = b"Basic " + b64encode(f"masc:{token}".encode())
        with self.lock:
            self.owners = {key: name for key, name in self.owners.items() if name != owner}
            self.owners[credential] = owner
        return {"socket": str(self.path), "port": PORT,
                "env": proxy_environment(f"http://masc:{token}@127.0.0.1:{PORT}")}

    def owner(self, credential: bytes) -> str | None:
        with self.lock:
            return self.owners.get(credential)

    def tunnel(self, guest: socket.socket) -> Tunnel:
        return Tunnel(self, guest)

    def switch(self, online: bool):
        with self.lock:
            if online:
                self.setting.touch(mode=0o600)
            else:
                self.setting.unlink(missing_ok=True)
            self.online = online
        logging.info("Workspace internet is %s", "on" if online else "off")
        if not online:
            self.cut()

    def cut(self):
        with self.lock:
            ended, self.tunnels = self.tunnels, set()
        for tunnel in ended:
            tunnel.cut()
