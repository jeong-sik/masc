"""One masc server on a throwaway workspace: start, sign in, ask, stop."""

from __future__ import annotations

import json
import socket
import subprocess
import time
import urllib.error
import urllib.request
from collections.abc import Iterator, Mapping
from dataclasses import dataclass, field
from http.client import HTTPResponse
from pathlib import Path

START_TIMEOUT_S = 120
STOP_TIMEOUT_S = 20
SESSION_COOKIE = "__Host-masc_session"


class Refused(RuntimeError):
    def __init__(self, status: int, body: str) -> None:
        super().__init__(f"HTTP {status}: {body[:600]}")
        self.status = status
        self.body = body


class NoRedirects(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req: urllib.request.Request, fp: object, code: int, msg: str,
                         headers: object, newurl: str) -> None:
        raise Refused(code, f"redirected to {newurl}")


OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirects())


def free_port() -> int:
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return int(probe.getsockname()[1])


@dataclass(slots=True)
class Server:
    binary: Path
    base: Path
    env: Mapping[str, str]
    log: Path
    port: int = 0
    process: subprocess.Popen[bytes] | None = None
    session: str = ""
    headers: dict[str, str] = field(default_factory=dict)

    @property
    def origin(self) -> str:
        return f"http://127.0.0.1:{self.port}"

    def start(self) -> float:
        self.port = free_port()
        began = time.monotonic()
        with self.log.open("ab") as out:
            self.process = subprocess.Popen(
                [str(self.binary), "start", "--base-path", str(self.base), "--host", "127.0.0.1",
                 "--port", str(self.port)],
                env=dict(self.env), cwd=self.base, stdout=out, stderr=out)
        while time.monotonic() - began < START_TIMEOUT_S:
            if self.process.poll() is not None:
                raise RuntimeError(f"the server ended with {self.process.returncode} while starting")
            try:
                if self.get("/health/ready"):
                    return time.monotonic() - began
            except (Refused, OSError):
                time.sleep(0.2)
        raise RuntimeError(f"the server was not ready within {START_TIMEOUT_S} s")

    def stop(self) -> int | None:
        if self.process is None:
            return None
        self.process.terminate()
        try:
            code = self.process.wait(timeout=STOP_TIMEOUT_S)
        except subprocess.TimeoutExpired:
            self.process.kill()
            code = self.process.wait()
        self.process = None
        return code

    def open(self, path: str, body: object | None = None, timeout: float = 60) -> HTTPResponse:
        data = None if body is None else json.dumps(body).encode()
        headers = {**self.headers, **({"Content-Type": "application/json"} if data else {})}
        request = urllib.request.Request(self.origin + path, data=data, headers=headers)
        try:
            return OPENER.open(request, timeout=timeout)
        except urllib.error.HTTPError as error:
            raise Refused(error.code, error.read().decode(errors="replace")) from error

    def get(self, path: str) -> bytes:
        with self.open(path) as answer:
            return answer.read()

    def post(self, path: str, body: object, timeout: float = 60) -> dict[str, object]:
        with self.open(path, body, timeout) as answer:
            return json.loads(answer.read())

    def events(self, path: str, body: object, timeout: float = 120) -> Iterator[tuple[str, object]]:
        """Every event of an answer that streams, as it comes.

        The server keeps a quiet stream alive with comments, and each of them starts the time limit of the socket
        again. So the whole answer has a limit too.
        """
        deadline = time.monotonic() + timeout
        name = "message"
        with self.open(path, body, timeout) as answer:
            for raw in answer:
                if time.monotonic() > deadline:
                    raise TimeoutError(f"{path} had not ended after {timeout:.0f} s")
                line = raw.decode(errors="replace").rstrip("\n").rstrip("\r")
                if line.startswith("event:"):
                    name = line[6:].strip()
                elif line.startswith("data:"):
                    value = line[5:].strip()
                    try:
                        found: object = json.loads(value)
                    except json.JSONDecodeError:
                        found = value
                    yield name, found
                elif not line:
                    name = "message"

    def sign_in(self) -> dict[str, object]:
        """The way a person signs in on the first run: the key file, once."""
        key = (self.base / ".masc/auth/local-operator.key").read_text().strip()
        self.headers = {"Origin": self.origin}
        with self.open("/api/v1/auth/local-login", {"key": key}) as answer:
            cookies = answer.headers.get_all("Set-Cookie") or []
            account = json.loads(answer.read())
        self.session = next(cookie.split(";")[0].split("=", 1)[1] for cookie in cookies
                            if cookie.startswith(f"{SESSION_COOKIE}="))
        self.headers = {"Origin": self.origin, "Cookie": f"{SESSION_COOKIE}={self.session}",
                        "x-masc-csrf-token": str(account["csrf_token"])}
        return account

    def graphql(self, query: str, variables: Mapping[str, object] | None = None) -> dict[str, object]:
        answer = self.post("/graphql", {"query": query, "variables": dict(variables or {})})
        if answer.get("errors"):
            raise RuntimeError(f"GraphQL: {json.dumps(answer['errors'])[:800]}")
        data = answer["data"]
        assert isinstance(data, dict)
        return data

    def log_lines(self) -> list[str]:
        return self.log.read_text(errors="replace").splitlines()
