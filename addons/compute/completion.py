"""Deliver settled compute jobs through MASC's signed local Patchbay input."""

from dataclasses import dataclass
import hmac
import http.client
import json
import logging
import os
from pathlib import Path
import re
import stat
from threading import Event
import tomllib

from protocol import InvalidInput, webhook_event_id


@dataclass(frozen=True)
class Route:
    keeper: str
    port: int
    installation: str
    binding: str
    key_file: Path


def routes_from(path: Path) -> list[Route]:
    config = tomllib.loads(path.read_text())
    if set(config) != {"route"} or not isinstance(config["route"], list) or not config["route"]:
        raise InvalidInput("Compute completion needs at least one route")
    routes = []
    used = set()
    for values in config["route"]:
        if not isinstance(values, dict) or set(values) != {
            "keeper", "port", "installation", "binding", "key_file",
        }:
            raise InvalidInput("Invalid compute completion route")
        ident = (values["port"], values["installation"], values["binding"])
        if (type(values["port"]) is not int or not 1 <= values["port"] <= 65535
                or any(not isinstance(values[field], str)
                       or not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", values[field])
                       for field in ("keeper", "installation", "binding"))
                or not isinstance(values["key_file"], str) or not Path(values["key_file"]).is_absolute()
                or ident in used or any(route.keeper == values["keeper"] for route in routes)):
            raise InvalidInput("Completion routes must use private, distinct Keeper bindings")
        used.add(ident)
        routes.append(Route(**{**values, "key_file": Path(values["key_file"])}))
    return routes


def secret(path: Path) -> bytes:
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as source:
        info = os.fstat(source.fileno())
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid()
                or info.st_nlink != 1 or info.st_mode & 0o077 or not 0 < info.st_size <= 4096):
            raise InvalidInput("Use an owner-only MASC webhook signing file")
        return source.read(4096)


def deliver(route: Route, completion: dict):
    job = completion["job_id"]
    if not isinstance(job, str) or not re.fullmatch("[0-9a-f]{32}", job):
        raise InvalidInput("Invalid compute completion job ID")
    delivery = "compute-" + job
    body = json.dumps({
        "delivery_id": delivery, "payload": {
            "kind": "compute_finished", "job_id": job, "request_id": completion["request_id"],
            "outcome": completion["outcome"],
        },
    }, separators=(",", ":"), ensure_ascii=True).encode()
    signature = hmac.digest(secret(route.key_file), body, "sha256").hex()
    conn = http.client.HTTPConnection("127.0.0.1", route.port, timeout=5)
    try:
        conn.request("POST", f"/api/v1/lane-webhooks/{route.installation}/{route.binding}", body=body,
                     headers={"Content-Type": "application/json", "X-MASC-Signature": "sha256=" + signature})
        response = conn.getresponse()
        receipt = json.loads(response.read(4096))
        if (response.status != 202 or not isinstance(receipt, dict)
                or receipt.get("event_id") != webhook_event_id(route.installation, route.binding, delivery)
                or receipt.get("state") not in ("retained", "already_retained")):
            raise InvalidInput("Patchbay did not confirm retention of the compute event")
    finally:
        conn.close()


def deliver_pending(forward, route: Route, completion: dict | None) -> bool:
    if completion is None:
        return False
    deliver(route, completion)
    forward.call(route.keeper, "acknowledge", {"job_id": completion["job_id"]})
    return True


def deliver_one(forward, route: Route) -> bool:
    completion = forward.call(route.keeper, "completion", {})["completion"]
    return deliver_pending(forward, route, completion)


def watch(forward, routes: list[Route], stopped: Event, *, operator=None):
    keepers = [route.keeper for route in routes]
    while not stopped.is_set():
        pending = None
        if operator is not None and len(routes) > 1:
            try:
                reply = operator.call("", "completions", {"keepers": keepers})["completions"]
                if not isinstance(reply, dict):
                    raise InvalidInput("Invalid compute completion batch")
                pending = reply
            except (InvalidInput, KeyError) as error:
                if str(error) == "unknown compute operator operation":
                    # Older Linux workers support only the per-Keeper read.
                    operator = None
                else:
                    logging.warning("Compute batch completion read failed; using Keeper requests")
        delivered = False
        for route in routes:
            if stopped.is_set():
                return
            try:
                if pending is None:
                    sent = deliver_one(forward, route)
                else:
                    sent = deliver_pending(forward, route, pending.get(route.keeper))
                delivered = sent or delivered
            except (InvalidInput, OSError, http.client.HTTPException, ValueError, KeyError, TypeError):
                logging.warning("Compute completion remains pending for the configured route")
        if not delivered:
            stopped.wait(5)
