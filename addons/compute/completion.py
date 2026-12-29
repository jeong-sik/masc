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


def deliver(forward, route: Route, completion: dict):
    if not isinstance(completion, dict):
        raise InvalidInput("Invalid compute completion")
    if set(completion) == {"group_id", "request_id", "outcome"}:
        field, kind, operation = "group_id", "compute_group_finished", "group_acknowledge"
    elif set(completion) == {"job_id", "request_id", "outcome"}:
        field, kind, operation = "job_id", "compute_finished", "acknowledge"
    else:
        raise InvalidInput("Invalid compute completion fields")
    identifier = completion[field]
    if (not isinstance(identifier, str) or not re.fullmatch("[0-9a-f]{32}", identifier)
            or not isinstance(completion["request_id"], str)
            or completion["outcome"] not in ("succeeded", "cancelled", "failed", "outcome_unknown")):
        raise InvalidInput("Invalid compute completion receipt")
    delivery = "compute-" + identifier
    body = json.dumps({
        "delivery_id": delivery, "payload": {
            "kind": kind, field: identifier, "request_id": completion["request_id"],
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
    receipt = forward.call(route.keeper, operation, {field: identifier})
    if receipt.get("retained") is not True:
        raise InvalidInput("Compute worker did not confirm the acknowledgement")


def watch(forward, routes: list[Route], stopped: Event, *, operator):
    keepers = [route.keeper for route in routes]
    batch_unavailable = False
    while not stopped.is_set():
        try:
            pending = operator.call("", "completions", {"keepers": keepers}).get("completions")
            if not isinstance(pending, dict):
                raise InvalidInput("Invalid compute completion batch")
        except InvalidInput as error:
            if not batch_unavailable:
                logging.warning("Compute batch read failed. %s", error)
            batch_unavailable = True
            stopped.wait(5)
            continue
        batch_unavailable = False
        delivered = False
        for route in routes:
            if stopped.is_set():
                return
            if route.keeper not in pending:
                continue
            try:
                deliver(forward, route, pending[route.keeper])
                delivered = True
            except (InvalidInput, OSError, http.client.HTTPException, ValueError, KeyError, TypeError):
                logging.warning("Compute completion remains pending for the configured route")
        if not delivered:
            stopped.wait(5)
