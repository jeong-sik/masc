#!/usr/bin/env python3
"""The exec shim's notice archive holds what its shim links, and the release check refuses anything less."""
from __future__ import annotations

import hashlib
import http.client
import importlib.util
import io
import json
import sys
import tarfile
import tempfile
import threading
import unittest
import urllib.request
from collections.abc import Mapping, Sequence
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from types import ModuleType
from unittest import mock

SCRIPT = Path(__file__).resolve().parents[1] / "package-exec-shim-notices.py"


def load() -> ModuleType:
    spec = importlib.util.spec_from_file_location("package_exec_shim_notices", SCRIPT)
    if spec is None or spec.loader is None:
        raise ImportError(f"cannot load {SCRIPT}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


shim_notices = load()
stage_ocaml = shim_notices.runtime_stage_ocaml()

INSTALLED_MUSL = "musl-dev-1.2.5-r23\n"
MUSL_COPYRIGHT = b"musl as a whole is licensed under the following standard MIT license\n"
YOJSON_LICENSE = b"Copyright (c) 2010-2012 Martin Jambon\n"
SHIMS = {"amd64": b"\x7fELF amd64 shim\n", "arm64": b"\x7fELF arm64 shim\n"}


def musl_release(copyright_bytes: bytes = MUSL_COPYRIGHT) -> bytes:
    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode="w:gz") as tar:
        info = tarfile.TarInfo("musl-1.2.5/COPYRIGHT")
        info.size = len(copyright_bytes)
        tar.addfile(info, io.BytesIO(copyright_bytes))
    return buffer.getvalue()


MUSL_RELEASE = musl_release()
PINS = {"1.2.5": hashlib.sha512(MUSL_RELEASE).hexdigest()}


def installed(output: str):
    def run(argv: Sequence[str]) -> str:
        assert list(argv) == ["apk", "info", "--installed", "-v", "musl-dev"], argv
        return output
    return run


RELEASE_URL = "https://musl.libc.org/releases/musl-1.2.5.tar.gz"
DISTFILES_URL = "https://distfiles.alpinelinux.org/distfiles/v3.23/musl-1.2.5.tar.gz"
DEBIAN_URL = "https://deb.debian.org/debian/pool/main/m/musl/musl_1.2.5.orig.tar.gz"


def fetch_release(url: str) -> bytes:
    assert url == RELEASE_URL, url
    return MUSL_RELEASE


def fetch_any_source(url: str) -> bytes:
    assert url in (RELEASE_URL, DISTFILES_URL, DEBIAN_URL), url
    return MUSL_RELEASE


def unreachable(url: str) -> "bytes | shim_notices.Refused":
    return shim_notices.Refused((f"{url}: <urlopen error [Errno 101] Network unreachable>",))


def never_fetch(url: str) -> bytes:
    raise AssertionError(f"fetched {url}")


class Sources(BaseHTTPRequestHandler):
    """A local stand-in for the musl sources, on 127.0.0.1 only: /cut, /garbage
    and /negative-chunk answer the ways a broken link or a proxy does, /good
    serves the whole tarball."""

    def do_GET(self) -> None:  # noqa: N802 - the name http.server calls
        self.close_connection = True
        if self.path.startswith("/garbage/"):
            self.wfile.write(b"not http at all\r\n\r\n")
        elif self.path.startswith("/cut/"):
            # Content-Length promises far more than is written, then the connection closes.
            self.send_response(200)
            self.send_header("Content-Length", str(len(MUSL_RELEASE) * 10))
            self.end_headers()
            self.wfile.write(MUSL_RELEASE[:64])
        elif self.path.startswith("/negative-chunk/"):
            # A chunked reply whose first chunk size is a negative number.
            self.send_response(200)
            self.send_header("Transfer-Encoding", "chunked")
            self.end_headers()
            self.wfile.write(b"-5\r\nhello\r\n0\r\n\r\n")
        else:
            self.send_response(200)
            self.send_header("Content-Length", str(len(MUSL_RELEASE)))
            self.end_headers()
            self.wfile.write(MUSL_RELEASE)

    def log_message(self, format: str, *args: object) -> None:
        pass


def write_ocaml_notices(directory: Path, executables: Sequence[str] = ("bin/masc_exec_shim.exe",)) -> Path:
    (directory / "yojson").mkdir(parents=True)
    (directory / "yojson/LICENSE.md").write_bytes(YOJSON_LICENSE)
    manifest = {"schema": "masc.ocaml-notices.v1", "executables": list(executables), "packages": [
        {"name": "yojson", "version": "3.0.0", "source_hash": None, "excluded": [], "notices": [
            {"file": "yojson/LICENSE.md", "sha256": hashlib.sha256(YOJSON_LICENSE).hexdigest(),
             "found_in": ["source"]}]}]}
    (directory / "packages.json").write_text(json.dumps(manifest))
    return directory


def members_of(archive: Path) -> dict[str, bytes]:
    members = shim_notices.read_archive(archive)
    assert isinstance(members, dict), members
    return members


def rewrite(archive: Path, members: Mapping[str, bytes]) -> None:
    with tempfile.TemporaryDirectory() as scratch:
        for name, data in members.items():
            (Path(scratch) / name).parent.mkdir(parents=True, exist_ok=True)
            (Path(scratch) / name).write_bytes(data)
        archive.unlink()
        shim_notices.write_archive(Path(scratch), archive)


class ExecShimNotices(unittest.TestCase):
    def setUp(self) -> None:
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.dist = self.root / "dist"
        self.dist.mkdir()
        self.musl = shim_notices.musl_notice(installed(INSTALLED_MUSL), fetch_release, PINS)
        self.assertIsInstance(self.musl, shim_notices.MuslNotice)

    def package(self, arch: str, executables: Sequence[str] = ("bin/masc_exec_shim.exe",)):
        shim = self.dist / shim_notices.shim_asset(arch)
        shim.write_bytes(SHIMS[arch])
        ocaml = write_ocaml_notices(self.root / f"ocaml-{arch}", executables)
        return shim_notices.package(arch, shim, ocaml, self.dist / shim_notices.notices_asset(arch),
                                    self.musl, stage_ocaml)

    def package_both(self) -> None:
        for arch in shim_notices.ARCHES:
            self.assertEqual(1, self.package(arch))

    def assertRefused(self, result: object, *fragments: str) -> None:
        self.assertIsInstance(result, shim_notices.Refused)
        text = "\n".join(result.reasons)  # type: ignore[attr-defined]
        for fragment in fragments:
            self.assertIn(fragment, text)

    def local_sources(self) -> str:
        """Starts the local stand-in and stops it with the test; returns its URL root."""
        server = ThreadingHTTPServer(("127.0.0.1", 0), Sources)
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        return f"http://127.0.0.1:{server.server_address[1]}"

    def test_the_release_check_accepts_what_package_wrote(self) -> None:
        self.package_both()
        self.assertEqual({"amd64": 1, "arm64": 1}, shim_notices.verify(self.dist, stage_ocaml))
        members = members_of(self.dist / "masc-exec-shim-licenses-linux-arm64.tar.gz")
        self.assertEqual({"exec-shim-provenance.json", "licenses/musl/COPYRIGHT",
                          "licenses/ocaml/packages.json", "licenses/ocaml/yojson/LICENSE.md"}, set(members))
        self.assertEqual(MUSL_COPYRIGHT, members["licenses/musl/COPYRIGHT"])
        provenance = json.loads(members["exec-shim-provenance.json"])
        self.assertEqual({"asset": "masc-exec-shim-linux-arm64",
                          "sha256": hashlib.sha256(SHIMS["arm64"]).hexdigest()}, provenance["shim"])
        self.assertEqual("musl-dev-1.2.5-r23", provenance["musl"]["package"])

    def test_a_musl_version_without_a_pinned_source_stops_before_any_download(self) -> None:
        self.assertRefused(shim_notices.musl_notice(installed("musl-dev-1.2.6-r0\n"), never_fetch, PINS),
                           "musl-dev-1.2.6-r0", "MUSL_SOURCES pins no musl 1.2.6")

    def test_a_musl_source_that_differs_from_its_pin_is_refused(self) -> None:
        other = {"1.2.5": hashlib.sha512(b"another tarball").hexdigest()}
        self.assertRefused(shim_notices.musl_notice(installed(INSTALLED_MUSL), fetch_any_source, other),
                           "musl-1.2.5.tar.gz has sha512", RELEASE_URL, DISTFILES_URL, DEBIAN_URL)

    def test_an_unreachable_release_host_falls_back_to_a_mirror(self) -> None:
        def fetch(url: str) -> "bytes | shim_notices.Refused":
            return unreachable(url) if url == RELEASE_URL else fetch_any_source(url)

        self.musl = shim_notices.musl_notice(installed(INSTALLED_MUSL), fetch, PINS)
        self.assertIsInstance(self.musl, shim_notices.MuslNotice)
        self.assertEqual((DISTFILES_URL, MUSL_COPYRIGHT), (self.musl.source, self.musl.data))
        self.assertEqual(1, self.package("amd64"))
        archive = members_of(self.dist / shim_notices.notices_asset("amd64"))
        provenance = json.loads(archive[shim_notices.PROVENANCE])
        self.assertEqual({"package": "musl-dev-1.2.5-r23", "source": DISTFILES_URL,
                          "source_sha512": PINS["1.2.5"],
                          "sha256": hashlib.sha256(MUSL_COPYRIGHT).hexdigest()}, provenance["musl"])

    def test_a_mirror_whose_bytes_differ_from_the_pin_is_never_trusted(self) -> None:
        def fetch(url: str) -> "bytes | shim_notices.Refused":
            if url == DISTFILES_URL:
                return musl_release(b"someone else's notice\n")
            return unreachable(url)

        self.assertRefused(shim_notices.musl_notice(installed(INSTALLED_MUSL), fetch, PINS),
                           f"{DISTFILES_URL} has sha512", f"{RELEASE_URL}: <urlopen error",
                           f"{DEBIAN_URL}: <urlopen error")

    def test_a_mirror_after_a_mismatched_one_still_has_to_match_the_pin(self) -> None:
        def fetch(url: str) -> "bytes | shim_notices.Refused":
            if url == DISTFILES_URL:
                return musl_release(b"someone else's notice\n")
            return unreachable(url) if url == RELEASE_URL else fetch_any_source(url)

        self.musl = shim_notices.musl_notice(installed(INSTALLED_MUSL), fetch, PINS)
        self.assertIsInstance(self.musl, shim_notices.MuslNotice)
        self.assertEqual((DEBIAN_URL, MUSL_COPYRIGHT), (self.musl.source, self.musl.data))

    def test_every_unreachable_source_is_refused_naming_each(self) -> None:
        self.assertRefused(shim_notices.musl_notice(installed(INSTALLED_MUSL), unreachable, PINS),
                           RELEASE_URL, DISTFILES_URL, DEBIAN_URL)

    def test_the_local_stand_in_serves_the_whole_tarball(self) -> None:
        base = self.local_sources()
        self.assertEqual(MUSL_RELEASE, shim_notices.fetch_url(f"{base}/good/musl-1.2.5.tar.gz"))

    def test_a_reply_cut_off_mid_body_is_refused_naming_what_came_back(self) -> None:
        base = self.local_sources()
        url = f"{base}/cut/musl-1.2.5.tar.gz"
        self.assertRefused(shim_notices.fetch_url(url), f"{url}: IncompleteRead")

    def test_a_reply_that_is_not_http_is_refused_naming_what_came_back(self) -> None:
        # BadStatusLine's own text is the line it was given, not its name, so
        # only the class named in front tells this failure from another.
        base = self.local_sources()
        url = f"{base}/garbage/musl-1.2.5.tar.gz"
        self.assertRefused(shim_notices.fetch_url(url), f"{url}: BadStatusLine", "not http at all")

    def test_a_negative_chunk_size_is_refused_naming_what_came_back(self) -> None:
        # Which class carries a negative chunk size is http.client's call (a
        # ValueError on 3.12), so the name is read off what urlopen raises here.
        base = self.local_sources()
        url = f"{base}/negative-chunk/musl-1.2.5.tar.gz"
        with self.assertRaises(Exception) as raised:
            urllib.request.urlopen(url, timeout=5).read()
        self.assertIsInstance(raised.exception, (ValueError, http.client.HTTPException))
        self.assertRefused(shim_notices.fetch_url(url), f"{url}: {type(raised.exception).__name__}")

    def test_a_url_without_a_scheme_is_refused_naming_what_came_back(self) -> None:
        self.assertRefused(shim_notices.fetch_url("musl-1.2.5.tar.gz"), "musl-1.2.5.tar.gz: ValueError", "unknown url type")

    def test_a_refused_fetch_names_the_exception_class(self) -> None:
        # OSError, HTTPException and ValueError leave through one except clause.
        # The reason names the class in front of str(), which for URLError and
        # BadStatusLine is a received line and for a ValueError with no message
        # is nothing at all: without the name the three read the same.
        url = RELEASE_URL
        for raised, expected in (
            (OSError("no route to host"), f"{url}: OSError: no route to host"),
            (http.client.HTTPException("no status line"), f"{url}: HTTPException: no status line"),
            (ValueError(), f"{url}: ValueError"),
        ):
            with self.subTest(raised=type(raised).__name__):
                with mock.patch.object(urllib.request, "urlopen", side_effect=raised):
                    self.assertRefused(shim_notices.fetch_url(url), expected)

    def test_a_reply_cut_off_mid_body_moves_on_to_the_next_source(self) -> None:
        base = self.local_sources()
        good = f"{base}/good/musl-1.2.5.tar.gz"
        with mock.patch.object(shim_notices, "MUSL_SOURCE_URLS",
                               (f"{base}/cut/musl-{{version}}.tar.gz", f"{base}/good/musl-{{version}}.tar.gz")):
            self.musl = shim_notices.musl_notice(installed(INSTALLED_MUSL), shim_notices.fetch_url, PINS)
        self.assertIsInstance(self.musl, shim_notices.MuslNotice)
        self.assertEqual((good, MUSL_COPYRIGHT), (self.musl.source, self.musl.data))
        self.assertEqual(1, self.package("amd64"))
        provenance = json.loads(members_of(self.dist / shim_notices.notices_asset("amd64"))[shim_notices.PROVENANCE])
        self.assertEqual(good, provenance["musl"]["source"])

    def test_a_reply_that_is_not_http_moves_on_to_the_next_source(self) -> None:
        base = self.local_sources()
        good = f"{base}/good/musl-1.2.5.tar.gz"
        with mock.patch.object(shim_notices, "MUSL_SOURCE_URLS",
                               (f"{base}/garbage/musl-{{version}}.tar.gz", f"{base}/good/musl-{{version}}.tar.gz")):
            self.musl = shim_notices.musl_notice(installed(INSTALLED_MUSL), shim_notices.fetch_url, PINS)
        self.assertIsInstance(self.musl, shim_notices.MuslNotice)
        self.assertEqual((good, MUSL_COPYRIGHT), (self.musl.source, self.musl.data))
        self.assertEqual(1, self.package("amd64"))
        provenance = json.loads(members_of(self.dist / shim_notices.notices_asset("amd64"))[shim_notices.PROVENANCE])
        self.assertEqual(good, provenance["musl"]["source"])

    def test_a_negative_chunk_size_moves_on_to_the_next_source(self) -> None:
        base = self.local_sources()
        good = f"{base}/good/musl-1.2.5.tar.gz"
        with mock.patch.object(shim_notices, "MUSL_SOURCE_URLS",
                               (f"{base}/negative-chunk/musl-{{version}}.tar.gz", f"{base}/good/musl-{{version}}.tar.gz")):
            self.musl = shim_notices.musl_notice(installed(INSTALLED_MUSL), shim_notices.fetch_url, PINS)
        self.assertIsInstance(self.musl, shim_notices.MuslNotice)
        self.assertEqual((good, MUSL_COPYRIGHT), (self.musl.source, self.musl.data))
        self.assertEqual(1, self.package("amd64"))
        provenance = json.loads(members_of(self.dist / shim_notices.notices_asset("amd64"))[shim_notices.PROVENANCE])
        self.assertEqual(good, provenance["musl"]["source"])

    def test_notices_collected_for_another_executable_are_not_packaged(self) -> None:
        self.assertRefused(self.package("amd64", ("bin/main_eio.exe",)), "bin/masc_exec_shim.exe")
        self.assertFalse((self.dist / "masc-exec-shim-licenses-linux-amd64.tar.gz").exists())

    def test_a_missing_archive_stops_the_release(self) -> None:
        self.assertEqual(1, self.package("amd64"))
        (self.dist / "masc-exec-shim-linux-arm64").write_bytes(SHIMS["arm64"])
        self.assertRefused(shim_notices.verify(self.dist, stage_ocaml),
                           "masc-exec-shim-licenses-linux-arm64.tar.gz is missing")

    def test_a_listed_notice_missing_from_the_archive_stops_the_release(self) -> None:
        self.package_both()
        archive = self.dist / "masc-exec-shim-licenses-linux-amd64.tar.gz"
        members = members_of(archive)
        del members["licenses/ocaml/yojson/LICENSE.md"]
        rewrite(archive, members)
        self.assertRefused(shim_notices.verify(self.dist, stage_ocaml), "yojson/LICENSE.md")

    def test_a_missing_musl_notice_stops_the_release(self) -> None:
        self.package_both()
        archive = self.dist / "masc-exec-shim-licenses-linux-arm64.tar.gz"
        members = members_of(archive)
        del members["licenses/musl/COPYRIGHT"]
        rewrite(archive, members)
        self.assertRefused(shim_notices.verify(self.dist, stage_ocaml), "licenses/musl/COPYRIGHT is missing")

    def test_a_member_nothing_lists_stops_the_release(self) -> None:
        self.package_both()
        archive = self.dist / "masc-exec-shim-licenses-linux-arm64.tar.gz"
        members = members_of(archive)
        members["licenses/ocaml/uuidm/LICENSE.md"] = b"ISC\n"
        members["README"] = b"extra\n"
        rewrite(archive, members)
        self.assertRefused(shim_notices.verify(self.dist, stage_ocaml), "uuidm/LICENSE.md",
                           "README is neither a notice nor the provenance")

    def test_notices_of_another_shim_stop_the_release(self) -> None:
        self.package_both()
        (self.dist / "masc-exec-shim-linux-amd64").write_bytes(SHIMS["arm64"])
        self.assertRefused(shim_notices.verify(self.dist, stage_ocaml),
                           "the notices are for masc-exec-shim-linux-amd64 with sha256")


if __name__ == "__main__":
    unittest.main()
