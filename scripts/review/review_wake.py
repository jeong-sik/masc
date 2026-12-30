#!/usr/bin/env python3
"""Send GitHub review wakes. The read-only trace uses the same TOML and run identity."""
from __future__ import annotations

import argparse
from dataclasses import dataclass
import hashlib
import hmac
import http.client
import json
import os
from pathlib import Path
from string import Formatter
import sys
import time
import tomllib
import urllib.error
import urllib.request


DEFAULT_CONFIG = Path(__file__).resolve().with_suffix(".toml")


class WakeError(ValueError):
    """A diagnostic without configuration, payload or secret values."""


def positive_id(value):
    if type(value) is not int or value < 1:
        raise WakeError("invalid GitHub identifier")
    return value


@dataclass(frozen=True)
class Request:
    run_id: int
    repository_id: int
    numbers: tuple[int, ...]
    template: str

    def delivery_id(self, number):
        return self.template.format(repository_id=self.repository_id,
                                    run_id=self.run_id, pr_number=positive_id(number))


@dataclass(frozen=True)
class Settings:
    request_workflow: str
    delivery_id: str
    timeout_seconds: int
    retry_delays_seconds: tuple[int, ...]

    @classmethod
    def read(cls, path):
        try:
            with path.open("rb") as source:
                document = tomllib.load(source)
        except (OSError, ValueError) as exc:
            raise WakeError("cannot read review wake TOML") from exc
        github = document.get("github")
        if (set(document) != {"github", "http"} or not isinstance(github, dict)
                or set(github) != {"request_workflow", "delivery_id"}):
            raise WakeError("expected [github] with request_workflow and delivery_id, and [http]")
        http = document["http"]
        if not isinstance(http, dict) or set(http) != {"timeout_seconds", "retry_delays_seconds"}:
            raise WakeError("expected timeout_seconds and retry_delays_seconds in [http]")
        timeout, delays = http["timeout_seconds"], http["retry_delays_seconds"]
        if (type(timeout) is not int or timeout <= 0 or not isinstance(delays, list)
                or any(type(delay) is not int or delay < 0 for delay in delays)):
            raise WakeError("invalid HTTP timeout or retry schedule")
        workflow, template = github["request_workflow"], github["delivery_id"]
        if not isinstance(workflow, str) or not workflow or workflow.strip() != workflow:
            raise WakeError("invalid request_workflow")
        # Lane_webhook_wire.valid_id permits printable, non-space ASCII.
        if not isinstance(template, str) or not all("!" <= c <= "~" for c in template):
            raise WakeError("invalid delivery_id characters")
        try:
            fields = list(Formatter().parse(template))
        except ValueError as exc:
            raise WakeError("malformed delivery_id") from exc
        seen = set()
        for literal, field, spec, conversion in fields:
            if field is None:
                continue
            if (field not in {"repository_id", "run_id", "pr_number"} or field in seen
                    or spec or conversion is not None):
                raise WakeError("invalid delivery_id field")
            # Decimal fields must remain distinct, e.g. (1, 23) vs (12, 3).
            if seen and not any(not c.isdigit() for c in literal):
                raise WakeError("separate delivery_id fields with a non-digit")
            seen.add(field)
        if not {"run_id", "pr_number"} <= seen:
            raise WakeError("delivery_id needs run_id and pr_number")
        return cls(workflow, template, timeout, tuple(delays))

    def request(self, repo, run):
        if (run["path"] != self.request_workflow or run["event"] != "pull_request"
                or run["repository"]["full_name"] != repo
                or run["head_repository"]["full_name"] != repo):
            raise WakeError("wrong request workflow or repository")
        if not isinstance(run["pull_requests"], list):
            raise WakeError("invalid pull request list")
        numbers = {positive_id(pr["number"]) for pr in run["pull_requests"]}
        return Request(positive_id(run["id"]), positive_id(run["repository"]["id"]),
                       tuple(sorted(numbers)), self.delivery_id)


def send(settings, url, key, number, body):
    signature = "sha256=" + hmac.new(key.encode(), body, hashlib.sha256).hexdigest()
    try:
        # A proxy in front of MASC can refuse urllib's default
        # Python-urllib agent before the request reaches MASC
        # (Cloudflare answers 403, error code 1010).
        request = urllib.request.Request(url, data=body, method="POST", headers={
            "Content-Type": "application/json", "X-MASC-Signature": signature,
            "User-Agent": "masc-keeper-review-wake",
        })
    except ValueError:
        return "the receiver address secret is not a URL"
    for delay in (0, *settings.retry_delays_seconds):
        if delay:
            time.sleep(delay)
        try:
            with urllib.request.urlopen(request, timeout=settings.timeout_seconds) as response:
                print(f"#{number}: MASC answered", response.status,
                      response.read(200).decode(errors="replace"))
                return None
        except urllib.error.HTTPError as error:
            if error.code != 429 and error.code < 500:
                return f"MASC refused it with HTTP {error.code}"
            detail = f"HTTP {error.code}"
        except (OSError, http.client.HTTPException) as error:
            # A restart of MASC or its tunnel can drop the connection
            # while the answer is read, outside urllib's URLError.
            detail = type(error).__name__
    return f"it was not delivered ({detail})"


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--config", type=Path, default=DEFAULT_CONFIG)
    args = parser.parse_args(argv)
    url, key = os.environ["WAKE_URL"], os.environ["WAKE_KEY"]
    if not url or not key:
        print("No review wake is configured for this repository.")
        return 0
    try:
        settings = Settings.read(args.config)
        with open(os.environ["GITHUB_EVENT_PATH"], encoding="utf-8") as source:
            run = json.load(source)["workflow_run"]
        repo = os.environ["GITHUB_REPOSITORY"]
        request = settings.request(repo, run)
        server = os.environ["GITHUB_SERVER_URL"]
        head = run["head_sha"]
        actor = (run.get("actor") or {}).get("login")
    except WakeError as exc:
        print(f"::error::{exc}", file=sys.stderr)
        return 1
    except (OSError, KeyError, TypeError, ValueError, AttributeError):
        print("::error::Cannot read the GitHub request run.", file=sys.stderr)
        return 1
    if not request.numbers:
        print("::notice::The settled run lists no pull request of this repository.")
        return 0
    # Several PRs can share a branch. The run title belongs to only one.
    title = run.get("display_title") if len(request.numbers) == 1 else None
    for number in request.numbers:
        pull_request = {"number": number, "url": f"{server}/{repo}/pull/{number}",
                        "head_sha": head}
        if isinstance(title, str) and title.strip():
            pull_request["title"] = title
        payload = {"repository": repo, "pull_request": pull_request}
        if isinstance(actor, str) and actor:
            payload["sender"] = actor
        # Retries use the original request, never the sender or attempt ID.
        body = json.dumps(
            {"delivery_id": request.delivery_id(number), "payload": payload},
            sort_keys=True, separators=(",", ":"),
        ).encode()
        problem = send(settings, url, key, number, body)
        if problem:
            print(f"::warning::The review wake for #{number} failed: {problem}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
