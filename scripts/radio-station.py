#!/usr/bin/env python3
"""Read a station through the private operator port of the selected local MASC server."""

import argparse
from contextlib import closing
import hashlib
from http.client import HTTPConnection, HTTPException
import json
from pathlib import Path
import subprocess
import sys


INSTALLATION = "radio-station"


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
    def __init__(self, base, port):
        args = ["masc", "setup-server", "--base-path", str(base), "--port", str(port)]
        owner = json.loads(subprocess.check_output(args, stderr=subprocess.DEVNULL))
        if owner.get("status") != "same_workspace":
            raise ValueError("This is not the port of the running workspace")
        self.port = port
        session = base / ".masc" / "auth" / "local-operator.session"
        if not session.is_file():
            raise ValueError("Use masc login on this workspace first")
        self.headers = {"Cookie": "__Host-masc_session=" + session.read_text().strip()}
        if self.http("/health?full=1")["paths"]["effective_base_path"] != str(base):
            raise ValueError("Server workspace changed")
        self.headers.update({"Origin": f"http://127.0.0.1:{port}", "Content-Type": "application/json",
                             "x-masc-csrf-token": self.http("/auth/session")["csrf_token"]})
        candidates = [item for item in self.http("/api/v1/lane-addons")["instances"]
                      if item["addon_id"] == "radio-station" and item["run_id"] == "radio-station"
                      and item["phase"]["kind"] == "attached"]
        if len(candidates) != 1:
            raise ValueError("Expected one attached radio-station installation")
        self.instance = candidates[0]

    def http(self, path, data=None):
        with closing(HTTPConnection("127.0.0.1", self.port, timeout=10)) as conn:
            conn.request("GET" if data is None else "POST", path, headers=self.headers,
                         body=None if data is None else json.dumps(data))
            with conn.getresponse() as response:
                if response.status != 200:
                    raise ValueError(f"{path} returned HTTP {response.status}. Check masc login and installation state")
                return json.load(response)

    def call(self, tool, **arguments):
        response = self.http("/api/v1/lane-addons/operator", {
            "instance_id": self.instance["instance_id"], "expected_incarnation": self.instance["incarnation"],
            "mode": "invoke", "arguments": {"tool": tool, "arguments": arguments},
        })
        if response["status"] != "confirmed":
            raise ValueError(f'{tool} refused ({response["result"]["code"]})')
        return response["result"]

    def log(self, start):
        result = self.call("station_log", start=start)
        while "next_cursor" in result:
            cursor = result.pop("next_cursor")
            page = self.call("station_log", start=start, cursor=cursor)
            if page.get("next_cursor") == cursor:
                raise ValueError("Station log cursor did not advance")
            for key in ("history", "pages"):
                result[key].extend(page.pop(key))
            result.update(page)
        return result

    def graphql(self, query):
        response = self.http("/graphql", {"query": query})
        if response.get("errors"):
            raise ValueError("Cannot read the Patchbay rack or Skill catalog")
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
              }}""")
        data = self.graphql("query RadioWakes {" + "".join(fields) + "}")
        return {cable["id"]: data[f"c{i}"] for i, cable in enumerate(cables)}

    def check(self):
        data = self.graphql("""
          query RadioPatch {
            patchbay {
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
            raise ValueError("Load and enable the radio-station installation and patch in Patchbay")
        cables = patches[0]["cables"]
        problems = routes(sources[0]["outputs"], cables)
        skill = skill_reference(data["skills"])
        if not skill:
            problems.append("Station Skill missing. Check the runtime Skill catalog and source order")
        wakes = self.latest_wakes(cables)
        for key, result in wakes.items():
            if result["__typename"] != "PatchbayCableWakes":
                problems.append(f"Cannot read wake history for {key}")
        station = self.call("station_status")
        if station["fault"]:
            problems.append(station["fault"])
        return {"instance_id": self.instance["instance_id"], "revision": self.instance["revision"],
                "cables": cables, "recent_wakes": wakes, "skill": skill, "problems": problems,
                "station": station}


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
    args = p.parse_args()
    try:
        operator = Operator(args.base_path.expanduser().resolve(strict=True), args.port)
        match args.operation:
            case "check":
                result = operator.check()
            case "grid":
                result = operator.call("station_grid", **({} if args.at is None else {"at": args.at}))
            case "log":
                result = operator.log(args.start)
            case "status":
                result = operator.call("station_status")
            case "listen":
                print(operator.call("station_listen")["listener_url"])
                return
        print(json.dumps(result, ensure_ascii=False, indent=2))
        if args.operation == "check" and result["problems"]:
            return 1
    except (OSError, ValueError, HTTPException, KeyError, TypeError, subprocess.CalledProcessError) as error:
        print(f"Station unavailable ({error})", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
