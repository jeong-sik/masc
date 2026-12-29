"""MASC Lane tools for a preconfigured, authenticated Linux compute worker."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import subprocess
import sys
from threading import Event, Thread
from urllib.parse import quote

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from protocol import INPUT_SCHEMA, OUTPUT_SCHEMA, InvalidInput, decode_json, serve_tools
from completion import routes_from, watch

VERSION = "0.3.3"
MAX_WIRE_BYTES = 4 * 1024 * 1024
MAX_FILE_BYTES = 2 * 1024 * 1024
MAX_FILES = 16
HOST = re.compile(r"[A-Za-z0-9][A-Za-z0-9.:-]{0,252}")
USERNAME = re.compile(r"[A-Za-z_][A-Za-z0-9_.-]{0,63}")
TEXT = {"type": "string", "minLength": 1}


def schema(properties: dict, required=()):
    return {"type": "object", "properties": properties, "required": list(required),
            "additionalProperties": False}


def tool(name, description, arguments, *, read_only=False):
    return {"name": name, "description": description, "inputSchema": arguments,
            "annotations": {"readOnlyHint": read_only}}


JOB_ID = {"job_id": TEXT}
GROUP_ID = {"group_id": TEXT}
JOB_FIELDS = {
    "profile": TEXT,
    "argv": {"type": "array", "minItems": 1, "items": {"type": "string"}},
    "inputs": {"type": "array", "maxItems": MAX_FILES, "items": schema({
        "path": TEXT,
        "artifact": {**TEXT, "x-io.github.jeong-sik/masc.stored-file": {"max_bytes": MAX_FILE_BYTES}},
    }, ("path", "artifact"))},
    "outputs": {"type": "array", "maxItems": MAX_FILES, "items": TEXT},
}
OPERATOR_OPERATIONS = frozenset({"jobs", "status", "file", "settings", "cancel", "save_settings"})
OPERATOR_TOOL = tool("lane_operator", "Manage the attached compute worker as an operator.",
                     schema({"tool": {"type": "string", "enum": sorted(OPERATOR_OPERATIONS)},
                             "arguments": {"type": "object", "properties": {}, "additionalProperties": True}},
                            ("tool", "arguments")))


class UncertainReply(InvalidInput):
    """The compute worker may have accepted a request without returning a receipt."""

    def __init__(self, message, *, ssh=None):
        super().__init__(message)
        self.ssh = ssh


TOOLS = [
    tool("compute_profiles", """Check this Keeper's access to Linux VMs, approved profiles and capacity.
If access is not_granted, do not submit or retry. No job was created. Continue without Compute.
Use compute_group_submit for independent jobs on several machines when access is granted.""",
         schema({}), read_only=True),
    tool("compute_submit", """Submit an isolated Linux job. Choose a profile from compute_profiles.
Supply a request_id unique to this Keeper and reuse that ID with identical inputs if delivery is uncertain.
Each input artifact is staged as a regular file at its relative guest path. The VM starts with a fresh
work directory. Pass argv and any expected output file paths relative to that directory.
The response gives a job_id immediately. Use compute_status for the result and compute_result_file
to bring retained files into your workspace. The worker releases the VM when the job settles.""",
         schema({"request_id": TEXT, **JOB_FIELDS}, ("request_id", "profile", "argv"))),
    tool("compute_group_submit", """Run independent jobs on separate, on-demand Linux VMs. Name each job.
Use compute_profiles to check queue slots and choose profiles. Submit one stable request_id for the group.
The worker queues all members together, runs as many as fit, and releases each VM on settlement.
Keep the group_id for compute_group_status. Reuse the identical request if the reply is lost.
When wake_on_finish is true, resume on compute_group_finished after all machines are released.""",
         schema({"request_id": TEXT, "jobs": {
             "type": "array", "minItems": 1,
             "items": schema({"name": TEXT, **JOB_FIELDS}, ("name", "profile", "argv")),
         }}, ("request_id", "jobs"))),
    tool("compute_group_status", """Check all jobs in your group, including VM release and individual outcomes.
Use each job_id with compute_status and compute_result_file to inspect results.""",
         schema(GROUP_ID, GROUP_ID), read_only=True),
    tool("compute_group_cancel", """Cancel all queued and running jobs in your group.
Check compute_group_status for confirmed VM release.""", schema(GROUP_ID, GROUP_ID)),
    tool("compute_status", "Read your job's state, execution receipt, and retained file names. Does not boot a VM.",
         schema(JOB_ID, JOB_ID), read_only=True),
    tool("compute_cancel", "Cancel your compute job and release its VM. Check compute_status for confirmed release.",
         schema(JOB_ID, JOB_ID)),
    tool("compute_result_file", """Bring one retained output into MASC's artifact store. Use stdout, stderr,
or an output path such as report.txt or files/report.txt. The VM can already be off.""",
         schema({**JOB_ID, "name": TEXT}, ("job_id", "name"))),
    tool("lane_call", "Invoke a compute tool with MASC's authenticated Keeper context.",
         schema({
             "tool": TEXT, "caller": {"type": "object"},
             "arguments": {"type": "object"}, "files": {"type": "object"},
         }, ("tool", "caller", "arguments"))),
    {**tool("lane_observe", "Report the installed compute tool surface.", INPUT_SCHEMA, read_only=True),
     "outputSchema": OUTPUT_SCHEMA},
]

OPERATIONS = {
    "compute_profiles": "profiles", "compute_submit": "submit", "compute_status": "status",
    "compute_cancel": "cancel", "compute_result_file": "file",
    "compute_group_submit": "group_submit", "compute_group_status": "group_status",
    "compute_group_cancel": "group_cancel",
}


def object_fields(value, required, optional=()):
    if not isinstance(value, dict) or not set(required) <= value.keys() <= set(required) | set(optional):
        raise InvalidInput("Invalid or unknown compute fields")
    return value


def summary(value: dict, resources=()):
    return {"isError": False, "structuredContent": value,
            "content": [{"type": "text", "text": json.dumps(value, ensure_ascii=False)}, *resources]}


class Forward:
    def __init__(self, *, host: str, user: str, port: int, identity: Path,
                 known_hosts: Path, worker_id: str, operator: bool = False):
        if not HOST.fullmatch(host) or not USERNAME.fullmatch(user) or not 0 < port < 65536:
            raise InvalidInput("Invalid compute SSH host, port, or user")
        for path in (identity, known_hosts):
            if not path.is_absolute() or not path.is_file() or any(char in str(path) for char in '\n\r"\\'):
                raise InvalidInput("SSH key and pinned known hosts must be absolute files")
        self.worker_id = worker_id
        self.operator = operator
        self.argv = [
            "/usr/bin/ssh", "-F", "/dev/null", "-T", "-l", user, "-p", str(port), "-i", str(identity),
            "-o", "BatchMode=yes", "-o", "IdentitiesOnly=yes", "-o", "IdentityAgent=none",
            "-o", "PreferredAuthentications=publickey", "-o", "ClearAllForwardings=yes",
            "-o", "StrictHostKeyChecking=yes", "-o", "GlobalKnownHostsFile=/dev/null",
            "-o", 'UserKnownHostsFile="' + str(known_hosts) + '"', "-o", "ConnectTimeout=5",
            "--", host, "masc-compute-operator-v2" if operator else "masc-compute-v2",
        ]

    def call(self, keeper: str, operation: str, arguments: dict) -> dict:
        wire = json.dumps({
            "worker": self.worker_id, "operation": operation, "arguments": arguments,
            **({} if self.operator else {"keeper": keeper}),
        }, ensure_ascii=True, allow_nan=False, separators=(",", ":")).encode() + b"\n"
        if len(wire) > MAX_WIRE_BYTES:
            raise InvalidInput("Compute request exceeds the file transfer limit")
        uncertain = ("Compute response unavailable. Refresh the operator panel before retrying." if self.operator
                     else "Compute response unavailable. Check the job or repeat the identical request ID.")
        try:
            completed = subprocess.run(self.argv, input=wire, capture_output=True, check=False, timeout=20)
        except (OSError, subprocess.TimeoutExpired) as error:
            raise UncertainReply(uncertain) from error
        if completed.returncode:
            # Report the fixed protocol marker. SSH diagnostics can contain host paths and user data.
            command = self.argv[-1]
            advice = ("Check the connection, SSH identity and pinned host key." if completed.returncode == 255
                      else "Check that the Compute service is running and accepts the forced command.")
            raise UncertainReply(
                f"Compute SSH for {command} exited with status {completed.returncode}. {advice} {uncertain}",
                ssh={"command": command, "exit_status": completed.returncode},
            )
        if len(completed.stdout) > MAX_WIRE_BYTES:
            raise UncertainReply(uncertain)
        try:
            reply = decode_json(completed.stdout.decode("utf-8"))
        except ValueError as error:
            raise UncertainReply(uncertain) from error
        if not isinstance(reply, dict):
            raise UncertainReply(uncertain)
        if reply.get("ok") is False:
            if reply.get("uncertain") is True:
                raise UncertainReply(reply.get("error", uncertain))
            raise InvalidInput(reply.get("error", uncertain))
        if reply.get("ok") is not True or not isinstance(reply.get("result"), dict):
            raise UncertainReply(uncertain)
        return reply["result"]


def operator_reply(forward: Forward | None, arguments):
    reads_only = True
    try:
        if forward is None:
            raise InvalidInput("Compute operator SSH key is not configured")
        call = object_fields(arguments, ("tool", "arguments"))
        operation = call["tool"]
        if not isinstance(operation, str) or operation not in OPERATOR_OPERATIONS:
            raise InvalidInput("Unknown compute operator operation")
        if not isinstance(call["arguments"], dict):
            raise InvalidInput("Invalid compute operator arguments")
        reads_only = operation not in {"cancel", "save_settings"}
        result = forward.call("", operation, call["arguments"])
        payload = {"status": "confirmed", "result": result}
    except UncertainReply as error:
        payload = {"status": "outcome_unknown", "result": {"message": str(error)}}
        if error.ssh is not None:
            payload["result"]["ssh"] = error.ssh
    except InvalidInput as error:
        payload = {"status": "failed_before_effect", "result": {"message": str(error)}}
    if reads_only:
        payload["io.github.jeong-sik/masc.observation-effect"] = "reads_only"
    return {"isError": False, "structuredContent": payload, "content": []}



def stage_job(value, files, identifier):
    job = object_fields(value, (identifier, "profile", "argv"), ("inputs", "outputs"))
    inputs = job.get("inputs", [])
    if not isinstance(inputs, list) or not isinstance(files, dict):
        raise InvalidInput("Invalid input files")
    transfer = []
    for item in inputs:
        entry = object_fields(item, ("path", "artifact"))
        reference = entry["artifact"]
        if not isinstance(reference, str) or reference not in files:
            raise InvalidInput("MASC did not grant access to an input artifact")
        file = object_fields(files[reference], ("mime_type", "data"))
        transfer.append({"path": entry["path"], "data": file["data"]})
    return {**job, "inputs": transfer}


def answer(forward, params, *, wake_keepers=frozenset()):
    if params.get("name") == "lane_observe":
        return summary({"rows": [], "coverage": []})
    if params.get("name") != "lane_call":
        raise InvalidInput("Compute tools require an authenticated MASC Lane call")
    call = object_fields(params.get("arguments"), ("tool", "caller", "arguments"), ("files",))
    caller = object_fields(call["caller"], ("kind", "name"))
    if caller["kind"] != "keeper" or not isinstance(caller["name"], str) or not caller["name"]:
        raise InvalidInput("A Keeper identity is required")
    operation = OPERATIONS.get(call["tool"]) if isinstance(call["tool"], str) else None
    if operation is None or not isinstance(call["arguments"], dict):
        raise InvalidInput("Unknown compute operation")
    args = dict(call["arguments"])
    files = call.get("files", {})
    if operation == "submit":
        args = stage_job(args, files, "request_id")
    elif operation == "group_submit":
        object_fields(args, ("request_id", "jobs"))
        if not isinstance(args["jobs"], list) or not args["jobs"]:
            raise InvalidInput("Provide independent compute jobs")
        args["jobs"] = [stage_job(item, files, "name") for item in args["jobs"]]
    result = forward.call(caller["name"], operation, args)
    if operation == "profiles" and result.get("access") == "not_granted":
        return summary({"access": "not_granted", "profiles": []})
    if operation in ("profiles", "group_submit", "submit"):
        result = {**result, "wake_on_finish": caller["name"] in wake_keepers}
    if operation == "file":
        resource = {
            "type": "resource",
            "resource": {
                "uri": "file:///compute/" + quote(args["job_id"], safe="") + "/" + quote(result["name"]),
                "mimeType": "application/octet-stream",
                "blob": result["data"],
            },
        }
        return summary({"job_id": args["job_id"], "name": result["name"]}, [resource])
    return summary(result)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True)
    parser.add_argument("--user", required=True)
    parser.add_argument("--port", type=int, default=22)
    parser.add_argument("--identity", required=True, type=Path)
    parser.add_argument("--operator-identity", type=Path)
    parser.add_argument("--known-hosts", required=True, type=Path)
    parser.add_argument("--worker-id", required=True)
    parser.add_argument("--completion-routes", type=Path)
    parser.add_argument("--max-reply-bytes", type=int, required=True)
    args = parser.parse_args()
    if args.completion_routes is not None and args.operator_identity is None:
        parser.error("--completion-routes requires --operator-identity for batch reads")
    forward = Forward(host=args.host, user=args.user, port=args.port, identity=args.identity,
                      known_hosts=args.known_hosts, worker_id=args.worker_id)
    operator = None
    if args.operator_identity is not None:
        if args.operator_identity.samefile(args.identity):
            parser.error("keeper and operator SSH keys must be separate")
        operator = Forward(host=args.host, user=args.user, port=args.port, identity=args.operator_identity,
                           known_hosts=args.known_hosts, worker_id=args.worker_id, operator=True)

    routes = routes_from(args.completion_routes) if args.completion_routes is not None else []
    wake_keepers = frozenset(route.keeper for route in routes)

    def dispatch(params, _frame):
        if params.get("name") == "lane_operator":
            return operator_reply(operator, params.get("arguments"))
        try:
            return answer(forward, params, wake_keepers=wake_keepers)
        except InvalidInput as error:
            return {"isError": True, "content": [{"type": "text", "text": str(error)}]}

    stopped = Event()
    if routes:
        Thread(target=watch, args=(forward, routes, stopped), kwargs={"operator": operator},
               daemon=True, name="compute-completion").start()
    try:
        tools = [*TOOLS, OPERATOR_TOOL] if operator is not None else TOOLS
        serve_tools("masc-compute", VERSION, tools, dispatch, max_reply_bytes=args.max_reply_bytes)
    finally:
        stopped.set()


if __name__ == "__main__":
    main()
