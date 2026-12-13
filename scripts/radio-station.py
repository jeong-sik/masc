#!/usr/bin/env python3
"""Read a station through the private operator port of the selected local MASC server."""

import argparse
from contextlib import ExitStack, closing
import hashlib
from http.client import HTTPConnection, HTTPException
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys


INSTALLATION = "radio-station"
OPERATOR_TIMEOUT = 10


class StationUnavailable(ValueError):
    """Operator-facing messages that contain no raw HTTP exceptions or credentials."""


def session_cookie(base):
    # authz_local_operator.ml allows .masc to point to a storage volume. Open
    # everything below that physical root without following further symlinks.
    with ExitStack() as resources:
        directory = None
        for path in ((base / ".masc").resolve(strict=True), "auth"):
            directory = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=directory)
            resources.callback(os.close, directory)
            info = os.fstat(directory)
            if info.st_uid != os.geteuid() or info.st_mode & 0o022:
                raise StationUnavailable("The workspace auth directory must be owner-controlled")
        fd = os.open("local-operator.session", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=directory)
        with os.fdopen(fd, "rb") as session:
            info = os.fstat(fd)
            if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid()
                    or info.st_nlink != 1 or info.st_mode & 0o077):
                raise StationUnavailable("Use a private local operator session file")
            cookie = session.read().strip(b" \t\n\r\f")
    # Authz_id.Make and Authz_browser_session.Cookie.of_value. Dots can occur in the ID.
    identity, _, secret = cookie.rpartition(b".")
    if (not re.fullmatch(rb"[a-zA-Z0-9._:-]{1,255}", identity) or identity in (b".", b"..")
            or not re.fullmatch(rb"[0-9a-f]{64}", secret)):
        raise StationUnavailable("Use masc login to refresh the local operator session")
    return cookie.decode("ascii")


def applied_instance(snapshot, installation=INSTALLATION):
    """Manual attachments can have the same package and run as the declared station."""
    config = snapshot.get("configuration")
    if not isinstance(config, dict) or config.get("complete") is not True:
        raise StationUnavailable("MASC has no complete Lane Add-on declaration inventory")
    declarations = [d for d in config["declarations"] if d.get("id") == installation]
    if len(declarations) != 1:
        raise StationUnavailable(f"Expected one {installation} declaration")
    declaration, = declarations
    application = declaration.get("application") or {}
    package = declaration.get("package") or {}
    revision = declaration.get("desired_revision")
    instance_id = declaration.get("instance_id")
    source = declaration.get("source_path")
    if (declaration.get("enabled") is not True or declaration.get("run_id") != installation
            or application.get("kind") != "applied" or package.get("id") != installation
            or not all(isinstance(v, str) and v.strip() for v in (revision, instance_id, source, package.get("revision")))
            or declaration.get("applied_revision") != revision or application.get("instance_id") != instance_id):
        raise StationUnavailable(f"Enable {installation} and wait for its desired revision to be applied")

    live = [item for item in snapshot["instances"] if item.get("runtime_presence") == "live"
            and (item.get("configuration") or {}).get("id") == installation]
    if len(live) != 1:
        raise StationUnavailable(f"Expected one live worker owned by the {installation} declaration")
    instance, = live
    owner = instance["configuration"]
    installed = instance.get("package") or {}
    # The declaration revision includes bindings. The package revision identifies the worker code.
    if (instance.get("instance_id") != instance_id or instance.get("incarnation") != instance_id
            or instance.get("addon_id") != installation or instance.get("run_id") != installation
            or owner.get("revision") != revision or owner.get("source_path") != source
            or installed.get("id") != package["id"] or installed.get("revision") != package["revision"]
            or instance.get("revision") != package["revision"]
            or (instance.get("phase") or {}).get("kind") not in ("attached", "observing")):
        raise StationUnavailable("The live station does not match the applied declaration")
    return instance


def routes(outputs, cables):
    """Compare the applied patch with the installed, named station outputs."""
    expected = {key: key.removeprefix("page-") for key in outputs if key != "air"}
    problems = []
    if "air" not in outputs or not expected:
        problems.append("Station has no published schedule or crew")
    for key, keeper in expected.items():
        source = f"addon:{INSTALLATION}/{INSTALLATION}.out.{key}"
        receiver = f"keeper:{keeper}.in.inbox"
        matches = [c for c in cables if c["fromJack"] == source]
        if (len(matches) != 1 or matches[0]["toJack"] != receiver or not key.startswith("page-")
                or not matches[0]["fromJackProduced"] or matches[0]["wake"] != "NOW"
                or matches[0]["whenFilter"] != "any" or matches[0]["gate"] is not None):
            problems.append(f"Check the wake route {source} to {receiver}")
    if len(cables) != len(expected):
        problems.append("The patch and crew have different sizes")
    return problems


def skill_reference(catalog):
    # Match the declared installation, excluding homonymous workspace Skills.
    source = "lane-" + hashlib.sha256(b"declaration\0radio-station").hexdigest()
    for surface in catalog.get("surfaces", ()):
        reference = surface.get("reference")
        if reference and reference["identity"] == {"sourceId": source, "packageId": INSTALLATION,
                                                   "name": INSTALLATION}:
            return reference
    return None


class Operator:
    def __init__(self, base, port, *, installation=INSTALLATION):
        args = ["masc", "setup-server", "--base-path", str(base), "--port", str(port)]
        try:
            owner = json.loads(subprocess.check_output(args, stderr=subprocess.DEVNULL, timeout=OPERATOR_TIMEOUT))
        except FileNotFoundError:
            raise StationUnavailable("Install masc or add it to PATH to reconnect") from None
        except PermissionError:
            raise StationUnavailable("Check permission to run masc") from None
        except subprocess.TimeoutExpired:
            raise StationUnavailable("Workspace check timed out. Check the MASC server and port") from None
        if owner.get("server_answers") is not True:
            raise StationUnavailable("Waiting for MASC. If this continues, check the server and port")
        if owner.get("status") != "same_workspace":
            raise StationUnavailable("Select the port of the running workspace")
        self.port = port
        try:
            self.headers = {"Cookie": "__Host-masc_session=" + session_cookie(base)}
        except FileNotFoundError:
            raise StationUnavailable("Use masc login to refresh the local operator session") from None
        except PermissionError:
            raise StationUnavailable("Check permission to read the local operator session") from None
        if self.http("/health?full=1")["paths"]["effective_base_path"] != str(base):
            raise StationUnavailable("Server workspace changed")
        csrf = self.http("/auth/session")["csrf_token"]
        if not isinstance(csrf, str) or not re.fullmatch(r"[0-9a-f]{64}", csrf):
            raise StationUnavailable("Use masc login to refresh the local operator session")
        self.headers.update({"Origin": f"http://127.0.0.1:{port}", "Content-Type": "application/json",
                             "x-masc-csrf-token": csrf})
        self.instance = applied_instance(self.http("/api/v1/lane-addons"), installation)

    def http(self, path, data=None):
        with closing(HTTPConnection("127.0.0.1", self.port, timeout=OPERATOR_TIMEOUT)) as conn:
            conn.request("GET" if data is None else "POST", path, headers=self.headers,
                         body=None if data is None else json.dumps(data))
            with conn.getresponse() as response:
                if response.status != 200:
                    raise StationUnavailable(f"{path} returned HTTP {response.status}. Check masc login and installation state")
                return json.load(response)

    def call(self, tool, **arguments):
        response = self.http("/api/v1/lane-addons/operator", {
            "instance_id": self.instance["instance_id"], "expected_incarnation": self.instance["incarnation"],
            "mode": "invoke", "arguments": {"tool": tool, "arguments": arguments},
        })
        if response["status"] != "confirmed":
            raise StationUnavailable("The station worker refused the requested operation")
        return response["result"]

    def log(self, start):
        result = self.call("station_log", start=start)
        paged = "next_cursor" in result
        while "next_cursor" in result:
            cursor = result.pop("next_cursor")
            page = self.call("station_log", start=start, cursor=cursor)
            if page.get("next_cursor") == cursor:
                raise StationUnavailable("Station log cursor did not advance")
            for key in ("history", "pages"):
                result[key].extend(page.pop(key))
            if "draft" in page:
                result["draft"] = page["draft"]
            if "next_cursor" in page:
                result["next_cursor"] = page["next_cursor"]
        if paged:
            current = self.call("station_log", start=start)
            if (current["edition"] != result["edition"] or current.get("return_note") != result.get("return_note")
                    or ("draft" in current and current["draft"] != result.get("draft"))):
                raise StationUnavailable("The edition changed while reading the log. Run log again")
            # Coverage advances independently while this very programme is on air.
            if "coverage" in current:
                result["coverage"] = current["coverage"]
        return result

    def graphql(self, query):
        response = self.http("/graphql", {"query": query})
        if response.get("errors"):
            raise StationUnavailable("Cannot read the Patchbay rack or Skill catalog")
        return response["data"]

    def latest_wakes(self, cables):
        if not cables:
            return {}
        fields = []
        for i, cable in enumerate(cables):
            key = json.dumps(cable["id"])
            fields.append(f"""
              c{i}: patchbayCableWakes(patchId:"radio-station", cableId:{key}, limit:1) {{
                __typename
                ... on PatchbayCableWakes {{total newest {{scheduleId keeperName requestedAt dueAt status}}}}
                ... on PatchbayCableWakesUnreadable {{detail}}
              }}""")
        data = self.graphql("query RadioWakes {" + "".join(fields) + "}")
        return {cable["id"]: data[f"c{i}"] for i, cable in enumerate(cables)}

    def check(self):
        data = self.graphql("""
          query RadioPatch {
            patchbay {
              configuredKeeperNames
              availableAddons { enabled installationId runId outputs }
              patches { id enabled cables { id fromJack toJack fromJackProduced wake whenFilter gate lastFiredAt } }
              state { __typename }
            }
            skills {
              ... on SkillCatalogReady {
                surfaces {
                  ... on SkillInstructionSurface {reference {identity {sourceId packageId name} contentRevision}}
                }
              }
            }
          }""")
        rack = data["patchbay"]
        patches = [p for p in rack["patches"] if p["id"] == INSTALLATION and p["enabled"]]
        sources = [a for a in rack["availableAddons"] if a["enabled"]
                   and a["installationId"] == a["runId"] == INSTALLATION]
        if (len(patches) != 1 or len(sources) != 1
                or rack["state"]["__typename"] != "PatchbayStateLoaded"):
            raise StationUnavailable("Load and enable the radio-station installation and patch in Patchbay")
        cables = patches[0]["cables"]
        problems = routes(sources[0]["outputs"], cables)
        crew = {key.removeprefix("page-") for key in sources[0]["outputs"] if key.startswith("page-")}
        for missing in sorted(crew - set(rack["configuredKeeperNames"])):
            problems.append(f"Keeper {missing} is missing from the Patchbay roster")
        skill = skill_reference(data["skills"])
        if not skill:
            problems.append("Station Skill missing. Check the runtime Skill catalog and source order")
        wakes = self.latest_wakes(cables)
        for key, result in wakes.items():
            if result["__typename"] != "PatchbayCableWakes":
                problems.append(f"Cannot read wake history for {key}")
                continue
            for wake in result["newest"]:
                if wake["status"] in ("FAILED", "EXPIRED", "CANCELLED"):
                    problems.append(f'Latest recorded wake for {key} ended as {wake["status"]}')
        # Patch and Skill reads are separate requests. Reject a replacement
        # during these reads before invoking the previously selected worker.
        current = applied_instance(self.http("/api/v1/lane-addons"))
        if (current["instance_id"] != self.instance["instance_id"]
                or current["configuration"] != self.instance["configuration"]
                or current["revision"] != self.instance["revision"]):
            raise StationUnavailable("The station changed during this check. Run check again")
        if set(sources[0]["outputs"]) != set(current["package"]["outputs"]):
            problems.append("Patchbay outputs differ from the applied station package")
        station = self.call("station_status")
        if station["fault"]:
            problems.append(station["fault"])
        return {"instance_id": self.instance["instance_id"], "revision": self.instance["revision"],
                "configuration_revision": self.instance["configuration"]["revision"],
                "signals_awaiting_receipt": station["outstanding_signals"],
                "cables": cables, "recent_wakes": wakes, "skill": skill, "problems": problems,
                "station": station}


def play(operator, base, port, *, print_url):
    """Keep audio available in the foreground while the MASC host restarts."""
    addons = Path(__file__).resolve().parents[1] / "addons"
    sys.path[:0] = [str(addons / "radio-station"), str(addons / "radio-dj"), str(addons)]
    from receiver import Endpoint, ListenerNotice, Receiver

    def source(current):
        url = current.call("station_listen")["listener_url"]
        directory = Path(current.instance["package"]["directory"]).resolve(strict=True)
        if not directory.is_relative_to((base / ".masc" / "packages" / INSTALLATION).resolve(strict=True)):
            raise StationUnavailable("Use the installed local station package for buffered listening")
        return Endpoint.local(url), directory

    def reconnect():
        try:
            return source(Operator(base, port))
        except StationUnavailable as error:
            raise ListenerNotice(str(error)) from None
        except subprocess.CalledProcessError:
            raise ListenerNotice("Check that MASC is running on the selected port") from None

    def launch(url):
        if print_url:
            print(url, flush=True)
        else:
            import webbrowser
            if not webbrowser.open(url):
                raise StationUnavailable("Cannot open the browser. Use play --print-url")
        print("Receiver running. Press Ctrl+C to close the local player.", file=sys.stderr, flush=True)

    endpoint, directory = source(operator)
    try:
        Receiver(reconnect, directory).play(endpoint, launch)
    except ListenerNotice as error:
        raise StationUnavailable(str(error)) from None


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--base-path", type=Path, required=True)
    p.add_argument("--port", type=int, required=True, help="Local MASC HTTP port")
    commands = p.add_subparsers(dest="operation", required=True)
    commands.add_parser("status", help="Current cue and coverage in seconds")
    commands.add_parser("check", help="Inspect applied revision, enabled patch, cables and output")
    commands.add_parser("grid", help="The next 24 hours starting at this show").add_argument(
        "--at", type=int, help="Unix timestamp inside the first show")
    commands.add_parser("log", help="Private script, provenance, decisions and playout").add_argument(
        "start", type=int, help="Exact start from grid")
    commands.add_parser("listen", help="Print a private URL for this computer. Do not share it")
    commands.add_parser("play", help="Open a foreground player with local backup during MASC restarts").add_argument(
        "--print-url", action="store_true", help="Print the private link instead of opening the browser")
    args = p.parse_args()
    try:
        base = args.base_path.expanduser().resolve(strict=True)
        operator = Operator(base, args.port)
        match args.operation:
            case "check":
                result = operator.check()
            case "grid":
                result = operator.call("station_grid", **({} if args.at is None else {"at": args.at}))
            case "log":
                result = operator.log(args.start)
            case "status":
                result = operator.call("station_status")
            case "play":
                play(operator, base, args.port, print_url=args.print_url)
                return
            case "listen":
                print(operator.call("station_listen")["listener_url"])
                return
        print(json.dumps(result, ensure_ascii=False, indent=2))
        if args.operation == "check" and result["problems"]:
            return 1
    except KeyboardInterrupt:
        return 130
    except StationUnavailable as error:
        print(f"Station unavailable ({error})", file=sys.stderr)
        return 1
    except (OSError, ValueError, HTTPException, KeyError, TypeError, AttributeError, subprocess.CalledProcessError):
        # HTTP exceptions can echo the complete Cookie or CSRF header.
        print("Station unavailable. Check the workspace, masc login and server response", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
