"""Open one published page in headless Chromium, with nothing else to reach.

The browser is driven over its debugging pipe. Every request the page makes is
answered here: the page itself, the pictures that came with it, or a failure.
Scripts of the page never run.
"""

import base64
import fcntl
import json
import os
import select
import signal
import subprocess
import time
from collections.abc import Iterator
from contextlib import contextmanager
from dataclasses import dataclass
from types import TracebackType

BROWSER = "chromium-headless-shell"
# A name that never resolves (RFC 6761), so a missed interception cannot leave.
ORIGIN = "http://page.invalid"
PAGE_URL = ORIGIN + "/"
PICTURE_TYPES = {
    ".png": "image/png",
    ".jpg": "image/jpeg",
    ".gif": "image/gif",
    ".webp": "image/webp",
}
# The addresses under which a page names a stored picture by its digest.
PICTURE_PATHS = ("/api/v1/attachments/att_", "/api/v1/media/att_", "/api/v1/media/")
# A4 in inches, which is what Page.printToPDF takes. A page's own @page wins.
PAPER_WIDTH_IN = 210 / 25.4
PAPER_HEIGHT_IN = 297 / 25.4
MARGIN_IN = 12 / 25.4
DRAWING_SCALE = 2
# Chromium reads commands on descriptor 3 and answers on 4.
BROWSER_READS = 3
BROWSER_WRITES = 4
FIRST_FREE_DESCRIPTOR = 10
READ_BYTES = 1 << 16

# An entrance is over when the reader looks. One that repeats has no end.
END_ENTRANCES = """(() => {
  for (const change of document.getAnimations()) {
    if (!(change.timeline instanceof DocumentTimeline)) continue
    if (change.effect.getComputedTiming().endTime !== Infinity) change.finish()
  }
})()"""


class PageError(Exception):
    """The browser could not do what the export needs."""


@dataclass(frozen=True, slots=True)
class Screen:
    """What the page is opened on."""

    width: int
    height: int
    # Device pixels for one CSS pixel.
    scale: int
    # Whether the page's own viewport tag decides its width, as on a phone.
    mobile: bool
    # Whether the page may move.
    motion: bool


PAPER = Screen(width=960, height=1280, scale=1, mobile=False, motion=False)


def picture_name(url: str) -> str | None:
    """The stored picture a page address names, without its extension."""
    path = url.removeprefix(ORIGIN).split("?", 1)[0].split("#", 1)[0]
    for prefix in PICTURE_PATHS:
        if path.startswith(prefix):
            return path.removeprefix(prefix)
    return None


class PageBrowser:
    def __init__(
        self, page: bytes, pictures: dict[str, str], profile: str, screen: Screen = PAPER
    ) -> None:
        """[pictures] maps the digest in an address to a file with its extension."""
        self.page = page
        self.pictures = pictures
        self.profile = profile
        self.screen = screen
        self.next_id = 0
        self.session: str | None = None
        self.buffer = bytearray()
        self.loaded = False
        # When to stop waiting for the browser, and why.
        self.until: tuple[float, str] | None = None

    def __enter__(self) -> "PageBrowser":
        browser_in, self.commands = os.pipe()
        self.answers, browser_out = os.pipe()
        # A browser that reads nothing must not hold up what has a limit.
        os.set_blocking(self.commands, False)
        # Above every descriptor the browser expects, so that neither dup2
        # below can overwrite the other's source.
        ends = [fcntl.fcntl(fd, fcntl.F_DUPFD_CLOEXEC, FIRST_FREE_DESCRIPTOR)
                for fd in (browser_in, browser_out)]
        os.close(browser_in)
        os.close(browser_out)

        def connect() -> None:
            os.dup2(ends[0], BROWSER_READS)
            os.dup2(ends[1], BROWSER_WRITES)

        self.process = subprocess.Popen(
            [
                BROWSER,
                # The container has no capability to make a namespace; it is
                # itself the sandbox, without network or a writable root.
                "--no-sandbox",
                "--disable-gpu",
                "--disable-dev-shm-usage",
                "--hide-scrollbars",
                # The compositor animates on its own thread, so a picture could still
                # show an entrance that the page had already ended.
                "--disable-threaded-animation",
                "--no-first-run",
                "--remote-debugging-pipe",
                "--user-data-dir=" + self.profile,
                "about:blank",
            ],
            env={**os.environ, "HOME": self.profile},
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            preexec_fn=connect,
            pass_fds=(BROWSER_READS, BROWSER_WRITES),
            start_new_session=True,
        )
        for fd in ends:
            os.close(fd)
        try:
            self.open()
        except BaseException:
            self.close()
            raise
        return self

    def __exit__(self, kind: type[BaseException] | None, error: BaseException | None,
                 trace: TracebackType | None) -> None:
        self.close()

    def close(self) -> None:
        os.close(self.commands)
        os.close(self.answers)
        # The renderer processes are in the browser's own process group.
        try:
            os.killpg(self.process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        self.process.wait()

    def send(self, method: str, params: dict[str, object]) -> int:
        self.next_id += 1
        message: dict[str, object] = {"id": self.next_id, "method": method, "params": params}
        if self.session is not None:
            message["sessionId"] = self.session
        data = memoryview(json.dumps(message).encode("utf-8") + b"\0")
        try:
            while data:
                self.wait_for([], [self.commands])
                try:
                    data = data[os.write(self.commands, data):]
                except BlockingIOError:
                    # macOS calls a pipe ready that takes nothing more.
                    continue
        except BrokenPipeError as exc:
            raise PageError("the browser ended before it answered") from exc
        return self.next_id

    def receive(self) -> dict[str, object]:
        while (end := self.buffer.find(b"\0")) < 0:
            self.wait_for([self.answers], [])
            chunk = os.read(self.answers, READ_BYTES)
            if not chunk:
                raise PageError("the browser ended before it answered")
            self.buffer += chunk
        message = json.loads(bytes(self.buffer[:end]))
        del self.buffer[:end + 1]
        return message

    @contextmanager
    def within(self, seconds: float) -> Iterator[None]:
        """Nothing is sent to the browser or read from it after that time."""
        self.until = (time.monotonic() + seconds, f"it took longer than {seconds:g} seconds")
        try:
            yield
        finally:
            self.until = None

    def wait_for(self, reads: list[int], writes: list[int]) -> None:
        if self.until is None:
            select.select(reads, writes, [])
            return
        moment, reason = self.until
        left = moment - time.monotonic()
        if left <= 0 or not any(select.select(reads, writes, [], left)):
            raise PageError(reason)

    def step(self) -> dict[str, object]:
        """One message from the browser, after answering what the page asked for."""
        message = self.receive()
        match message:
            case {"method": "Fetch.requestPaused",
                  "params": {"requestId": str(request), "request": {"url": str(url)}}}:
                self.answer(request, url)
            case {"method": "Page.loadEventFired"}:
                self.loaded = True
            case {"method": "Inspector.targetCrashed"}:
                raise PageError("the browser could not draw this page")
        return message

    def call(self, method: str, params: dict[str, object] | None = None) -> dict[str, object]:
        wanted = self.send(method, params or {})
        while True:
            match self.step():
                case {"id": int(got), "error": {"message": str(reason)}} if got == wanted:
                    raise PageError(f"{method}: {reason}")
                case {"id": int(got), "result": dict(result)} if got == wanted:
                    return result

    def answer(self, request: str, url: str) -> None:
        if url == PAGE_URL:
            body, kind = self.page, "text/html; charset=utf-8"
        else:
            name = picture_name(url) if url.startswith(ORIGIN + "/") else None
            path = self.pictures.get(name) if name is not None else None
            if path is None:
                self.send("Fetch.failRequest", {"requestId": request, "errorReason": "BlockedByClient"})
                return
            with open(path, "rb") as picture:
                body = picture.read()
            kind = PICTURE_TYPES[os.path.splitext(path)[1]]
        self.send("Fetch.fulfillRequest", {
            "requestId": request,
            "responseCode": 200,
            "responseHeaders": [{"name": "content-type", "value": kind}],
            "body": base64.b64encode(body).decode("ascii"),
        })

    def open(self) -> None:
        match self.call("Target.createTarget", {"url": "about:blank"}):
            case {"targetId": str(target)}:
                pass
            case _:
                raise PageError("the browser opened no page")
        match self.call("Target.attachToTarget", {"targetId": target, "flatten": True}):
            case {"sessionId": str(session)}:
                self.session = session
            case _:
                raise PageError("the browser opened no page")
        self.call("Fetch.enable", {"patterns": [{"urlPattern": "*"}]})
        self.call("Emulation.setScriptExecutionDisabled", {"value": True})
        self.draw_with(self.screen.scale)
        # Paper is white, whatever the reader's screen prefers.
        self.prefer("light")
        self.call("Page.enable")
        # about:blank may have fired its own load event while it was set up.
        self.loaded = False
        match self.call("Page.navigate", {"url": PAGE_URL}):
            case {"errorText": str(reason)} if reason:
                raise PageError(f"the page did not open: {reason}")
        while not self.loaded:
            self.step()

    def draw_with(self, scale: int) -> None:
        """That many device pixels for one CSS pixel. The page keeps its layout."""
        self.call("Emulation.setDeviceMetricsOverride", {
            "width": self.screen.width, "height": self.screen.height,
            "deviceScaleFactor": scale, "mobile": self.screen.mobile,
        })

    def prefer(self, colors: str) -> None:
        """The colors that the reader's device asks for: light or dark."""
        self.call("Emulation.setEmulatedMedia", {
            "features": [
                {"name": "prefers-color-scheme", "value": colors},
                {"name": "prefers-reduced-motion",
                 "value": "no-preference" if self.screen.motion else "reduce"},
            ],
        })

    def end_entrances(self) -> None:
        self.run(END_ENTRANCES)

    def run(self, program: str) -> object:
        """Evaluate our own program in the page and return its JSON value."""
        match self.call("Runtime.evaluate", {
            "expression": program, "returnByValue": True, "awaitPromise": True,
        }):
            case {"exceptionDetails": {"text": str(reason)}}:
                raise PageError(f"the page could not be prepared: {reason}")
            case {"result": {"value": value}}:
                return value
        return None

    def picture_of(self, x: float, y: float, width: float, height: float, shrunk: float) -> bytes:
        """That part of the page, as sharp as if it had not been shrunk."""
        match self.call("Page.captureScreenshot", {
            "format": "png",
            "captureBeyondViewport": True,
            "clip": {"x": x, "y": y, "width": width, "height": height, "scale": DRAWING_SCALE / shrunk},
        }):
            case {"data": str(data)}:
                return base64.b64decode(data)
        raise PageError("the browser drew no picture")

    def screen_picture(self) -> bytes:
        """What the screen shows where the page is scrolled to now."""
        match self.call("Page.captureScreenshot", {"format": "png"}):
            case {"data": str(data)}:
                return base64.b64decode(data)
        raise PageError("the browser drew no picture")

    def pdf(self) -> bytes:
        match self.call("Page.printToPDF", {
            "printBackground": True,
            "preferCSSPageSize": True,
            "paperWidth": PAPER_WIDTH_IN,
            "paperHeight": PAPER_HEIGHT_IN,
            "marginTop": MARGIN_IN,
            "marginBottom": MARGIN_IN,
            "marginLeft": MARGIN_IN,
            "marginRight": MARGIN_IN,
            "generateDocumentOutline": True,
            "generateTaggedPDF": True,
        }):
            case {"data": str(data)}:
                return base64.b64decode(data)
        raise PageError("the browser printed no document")
