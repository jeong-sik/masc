"""Serve only the local controls. Camera data never has a route to the worker."""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import threading

from preview import Conflict, Preview

SITE = Path(__file__).resolve().parent
PAGES = {"/": ("index.html", "text/html"), "/camera.css": ("camera.css", "text/css"),
         "/camera.js": ("camera.js", "text/javascript")}
POLICY = ("default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; img-src data:; "
          "media-src 'self' blob:; base-uri 'none'; frame-ancestors 'none'; form-action 'none'")


class Controls(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def send(self, status, value, mime="application/json"):
        data = value if isinstance(value, bytes) else json.dumps(value).encode()
        self.send_response(status)
        self.send_header("Content-Type", mime + "; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Content-Security-Policy", POLICY)
        self.send_header("Permissions-Policy", "camera=(self), microphone=(), geolocation=()")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Cross-Origin-Resource-Policy", "same-origin")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data)

    def allowed(self, *, write=False):
        host = f"127.0.0.1:{self.server.server_port}"
        origins = self.headers.get_all("Origin", [])
        # A clicked link can open the controls, never perform an action.
        if (not write and self.path == "/" and self.headers.get("Sec-Fetch-Mode") == "navigate"
                and self.headers.get("Sec-Fetch-Dest") == "document"
                and self.headers.get("Sec-Fetch-User") == "?1"):
            return self.headers.get_all("Host") == [host]
        return (self.headers.get_all("Host") == [host]
                and ((not origins and not write) or origins == [f"http://{host}"])
                and self.headers.get("Sec-Fetch-Site", "none") in ("none", "same-origin"))

    def do_GET(self):
        if not self.allowed():
            return self.send(403, {})
        if self.path == "/state":
            return self.send(200, self.server.preview.snapshot())
        if self.path not in PAGES:
            return self.send(404, {})
        file, mime = PAGES[self.path]
        self.send(200, (SITE / file).read_bytes(), mime)

    def do_POST(self):
        if not self.allowed(write=True):
            return self.send(403, {})
        if self.path != "/event":
            return self.send(404, {})
        if (self.headers.get_content_type() != "application/json" or "Transfer-Encoding" in self.headers
                or len(self.headers.get_all("Content-Length", [])) != 1):
            return self.send(400, {})
        try:
            n = int(self.headers["Content-Length"])
            if n < 1 or n > 256:
                return self.send(413, {})
            body = json.loads(self.rfile.read(n).decode("utf-8"))
            if not isinstance(body, dict):
                raise ValueError()
            response = self.server.preview.event(body)
        except ValueError:
            return self.send(400, {})
        except Conflict:
            return self.send(409, self.server.preview.snapshot())
        return self.send(200, response)


def listen(port):
    http = ThreadingHTTPServer(("127.0.0.1", port), Controls)
    http.preview = Preview(http.server_port)
    threading.Thread(target=http.serve_forever, daemon=True).start()
    return http
