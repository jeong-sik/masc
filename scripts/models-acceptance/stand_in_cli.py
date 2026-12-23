#!/usr/bin/env python3
"""A stand-in for the `claude` and `codex` programs.

`run.py` installs one copy under each name and replaces STATE_DIR. What a copy
answers depends on the account folder it is started for: `stand-in.json` there
says whose login it is and whether the account answers, rests or is signed
out. Every start leaves one line in `cli.jsonl`, so a task can be judged by
the calls that really went out.
"""

import base64
import json
import os
import sys
import time
from pathlib import Path

STATE_DIR = Path("@STATE_DIR@")
CHALLENGE_TOOL = "runtime_readiness_challenge"
# The last one is new: the service has it before masc has heard of it.
CODEX_MODELS = ("gpt-6.2-sol", "gpt-6.2-luna", "gpt-6.3-astra", "gpt-6.1-sol", "gpt-nova-7")
EFFORTS = ("low", "medium", "high", "xhigh", "max", "ultra")
SIGN_IN_SECONDS = 1.5
FIVE_HOURS_MINUTES = 300
SEVEN_DAYS_MINUTES = 10080


def note(**line):
    line["at"] = time.time()
    record = json.dumps(line, ensure_ascii=False) + "\n"
    descriptor = os.open(STATE_DIR / "cli.jsonl", os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o600)
    try:
        os.write(descriptor, record.encode())
    finally:
        os.close(descriptor)


def kind_of(checking, shape):
    """A job wants its answer in a shape; the turn of a Keeper does not."""
    return "check" if checking else "job" if shape else "turn"


def emit(frame):
    sys.stdout.write(json.dumps(frame, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def read_identity(home):
    try:
        return json.loads((home / "stand-in.json").read_text())
    except FileNotFoundError:
        return {"says": "signed_out"}


def after(args, name):
    return args[args.index(name) + 1] if name in args else None


def write_private(path, text):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    path.write_text(text)
    path.chmod(0o600)


# --- Claude Code ------------------------------------------------------------


def claude_home():
    declared = os.environ.get("CLAUDE_CONFIG_DIR")
    return Path(declared) if declared else Path(os.environ["HOME"]) / ".claude"


def write_claude_login(home, identity):
    account = {"oauthAccount": {
        "emailAddress": identity["email"], "organizationUuid": identity["organization"],
        "accountUuid": identity["person"], "organizationType": "claude_max"}}
    declared = bool(os.environ.get("CLAUDE_CONFIG_DIR"))
    account_file = home / ".claude.json" if declared else home.parent / ".claude.json"
    write_private(account_file, json.dumps(account))
    write_private(home / ".credentials.json", json.dumps({"claudeAiOauth": {
        "accessToken": "stand-in", "refreshToken": "stand-in", "expiresAt": 4102444800000,
        "scopes": ["user:inference", "user:profile"], "subscriptionType": "max"}}))
    write_private(home / "stand-in.json", json.dumps(identity))


def claude(args):
    home = claude_home()
    identity = read_identity(home)
    if "--version" in args:
        print("2.1.360 (Claude Code)")
        return 0
    if "auth" in args and "status" in args:
        signed_in = identity["says"] != "signed_out"
        print(json.dumps({"loggedIn": True, "authMethod": "claude.ai", "apiProvider": "firstParty",
                          "email": identity["email"], "subscriptionType": "max"}
                         if signed_in else {"loggedIn": False, "authMethod": "none",
                                            "apiProvider": "firstParty"}))
        return 0 if signed_in else 1
    if "auth" in args and "login" in args:
        new = json.loads((STATE_DIR / "next-claude-login.json").read_text())
        code = new.pop("code")
        note(program="claude", asked="sign-in", home=str(home))
        print("Opening browser to sign in…")
        print("If the browser didn't open, visit: https://claude.ai/oauth/authorize?code=true"
              "&client_id=stand-in&response_type=code&state=stand-in", flush=True)
        # A browser on another computer cannot answer this one, so it shows a code to type here.
        print("Paste code here if prompted > ", end="", flush=True)
        if code is None:
            time.sleep(SIGN_IN_SECONDS)
        elif sys.stdin.readline().strip() != code:
            print("Login failed: this is not the code.", file=sys.stderr, flush=True)
            return 1
        write_claude_login(home, new)
        print("Login successful.", flush=True)
        return 0
    return claude_turns(args, home, identity)


def claude_turns(args, home, identity):
    session = next((arg.split("=", 1)[1] for arg in args
                    if arg.startswith(("--session-id=", "--resume="))), None)
    if session is None:
        note(program="claude", asked="unknown", home=str(home), args=args)
        return 2
    model = after(args, "--model")
    configured = json.loads(after(args, "--mcp-config") or "{}").get("mcpServers", {})
    waiting = []

    def next_message():
        if waiting:
            return waiting.pop(0)
        line = sys.stdin.readline()
        return json.loads(line) if line else None

    def mcp(method, params, rpc_id):
        message = {"jsonrpc": "2.0", "method": method, "params": params}
        if rpc_id is not None:
            message["id"] = rpc_id
        request_id = f"stand-in-{method}-{time.monotonic_ns()}"
        emit({"type": "control_request", "request_id": request_id, "request": {
            "subtype": "mcp_message", "server_name": "masc", "message": message}})
        kept = []
        while True:
            line = sys.stdin.readline()
            if not line:
                raise EOFError(method)
            answer = json.loads(line)
            if answer.get("type") == "control_response" \
                    and answer["response"].get("request_id") == request_id:
                waiting.extend(kept)
                return answer["response"].get("response", {}).get("mcp_response")
            kept.append(answer)

    while (message := next_message()) is not None:
        if message.get("type") == "control_request":
            emit({"type": "control_response", "response": {
                "subtype": "success", "request_id": message["request_id"], "response": {}}})
            continue
        if message.get("type") != "user":
            continue
        emit({"type": "system", "subtype": "init", "session_id": session})
        tools = []
        if "masc" in configured:
            mcp("initialize", {"protocolVersion": "2025-11-25", "capabilities": {},
                               "clientInfo": {"name": "stand-in", "version": "1"}}, 1)
            mcp("notifications/initialized", {}, None)
            tools = [tool["name"] for tool in mcp("tools/list", {}, 2)["result"]["tools"]]
        checking = next((name for name in tools if name.endswith(CHALLENGE_TOOL)), None)
        note(program="claude", asked=kind_of(checking, after(args, "--json-schema")), home=str(home),
             email=identity.get("email"), says=identity["says"], model=model,
             effort=after(args, "--effort"), thinking=after(args, "--thinking"),
             window=after(args, "--autocompact"))
        if identity["says"] == "rests":
            emit({"type": "rate_limit_event", "session_id": session, "uuid": "stand-in-limit",
                  "rate_limit_info": {
                      "status": "rejected", "rateLimitType": "five_hour",
                      "resetsAt": identity["resets_at"],
                      "unifiedWindows": {
                          "five_hour": {"utilization": 1.0, "resetsAt": identity["resets_at"]},
                          "seven_day": {"utilization": 0.41,
                                        "resetsAt": identity["resets_at"] + 3 * 86400}}}})
            emit({"type": "result", "subtype": "success", "is_error": True, "session_id": session,
                  "uuid": "stand-in-result", "result": "You've hit your 5-hour limit",
                  "api_error_status": 429, "terminal_reason": "api_error"})
            continue
        text = f"stand-in answer from {identity.get('email')}"
        if checking:
            text = mcp("tools/call", {"name": checking, "arguments": {}}, 3)["result"]["content"][0]["text"]
        emit({"type": "assistant", "parent_tool_use_id": None, "session_id": session,
              "uuid": f"stand-in-assistant-{time.monotonic_ns()}",
              "message": {"role": "assistant", "model": model,
                          "content": [{"type": "text", "text": text}]}})
        emit({"type": "result", "subtype": "success", "is_error": False, "session_id": session,
              "uuid": f"stand-in-result-{time.monotonic_ns()}", "result": text,
              "api_error_status": None, "usage": {
                  "input_tokens": 12, "output_tokens": 3, "cache_creation_input_tokens": 0,
                  "cache_read_input_tokens": 0}})
    return 0


# --- Codex ------------------------------------------------------------------


def codex_home():
    """The home of the account. A question on the side gets a home of its own, whose login file is a link to the account's."""
    declared = os.environ.get("CODEX_HOME")
    home = Path(declared) if declared else Path(os.environ["HOME"]) / ".codex"
    login = home / "auth.json"
    return login.resolve().parent if login.is_symlink() else home


def write_codex_login(home, identity):
    def part(value):
        return base64.urlsafe_b64encode(json.dumps(value).encode()).decode().rstrip("=")

    claims = {"email": identity["email"], "https://api.openai.com/auth": {
        "chatgpt_plan_type": "pro", "chatgpt_account_id": identity["organization"],
        "chatgpt_user_id": identity["person"]}}
    token = ".".join((part({"alg": "none"}), part(claims), "stand-in"))
    write_private(home / "auth.json", json.dumps({"tokens": {
        "id_token": token, "access_token": "stand-in", "refresh_token": "stand-in",
        "account_id": identity["organization"]}, "last_refresh": "2026-12-22T00:00:00Z"}))
    write_private(home / "stand-in.json", json.dumps(identity))


def codex(args):
    home = codex_home()
    identity = read_identity(home)
    if "--version" in args:
        print("codex-cli 0.179.0")
        return 0
    if "login" in args:
        note(program="codex", asked="sign-in", home=str(home))
        print("Follow these steps to sign in with ChatGPT using device code authorization:")
        print("1. Open this link in your browser and sign in to your account")
        print("   https://auth.openai.com/codex/device")
        print("2. Enter this one-time code (expires in 15 minutes)")
        print("   STND-INCOD", flush=True)
        time.sleep(SIGN_IN_SECONDS)
        # Whoever was signed in to this folder signs in again. A new folder gets the next one.
        write_codex_login(home, {**identity, "says": "answers"} if "email" in identity
                          else json.loads((STATE_DIR / "next-codex-login.json").read_text()))
        print("Successfully logged in", flush=True)
        return 0
    if "app-server" not in args:
        note(program="codex", asked="unknown", home=str(home), args=args)
        return 2
    return codex_server(args, home, identity)


def codex_window(args):
    prefix = "model_context_window="
    return next((arg.removeprefix(prefix) for arg in args if arg.startswith(prefix)), None)


def codex_rate_limits(identity):
    now = int(time.time())
    rests = identity["says"] == "rests"
    return {"limitId": "codex", "primary": {
        "usedPercent": 100 if rests else 22, "windowDurationMins": FIVE_HOURS_MINUTES,
        "resetsAt": identity["resets_at"] if rests else now + 3 * 3600},
        "secondary": {"usedPercent": 35, "windowDurationMins": SEVEN_DAYS_MINUTES,
                      "resetsAt": now + 4 * 86400}}


def is_message(item):
    """One line of a conversation, in the shape Codex keeps it in: what the model said is output, the rest is input."""
    kind = {"user": "input_text", "developer": "input_text", "assistant": "output_text"}.get(item.get("role"))
    return item.get("type") == "message" and bool(item.get("content")) and all(
        part.get("type") == kind and isinstance(part.get("text"), str) for part in item["content"])


def codex_server(args, home, identity):
    signed_in = identity["says"] != "signed_out"
    thread = {"id": f"stand-in-thread-{os.getpid()}", "model": None, "tools": []}
    waiting = []

    def next_message():
        if waiting:
            return waiting.pop(0)
        line = sys.stdin.readline()
        return json.loads(line) if line else None

    def turn(request):
        params = request["params"]
        turn_id = f"stand-in-turn-{time.monotonic_ns()}"
        emit({"id": request["id"], "result": {"turn": {"id": turn_id}}})
        where = {"threadId": thread["id"], "turnId": turn_id}
        checking = next((name for name in thread["tools"] if name.endswith(CHALLENGE_TOOL)), None)
        note(program="codex", asked=kind_of(checking, params.get("outputSchema")), home=str(home),
             email=identity.get("email"), says=identity["says"],
             model=params.get("model") or thread["model"], effort=params.get("effort"),
             window=codex_window(args))
        if identity["says"] == "rests":
            at = time.strftime("%b %d, %Y %I:%M %p", time.localtime(identity["resets_at"]))
            emit({"method": "account/rateLimits/updated",
                  "params": {"rateLimits": codex_rate_limits(identity)}})
            emit({"method": "error", "params": {**where, "willRetry": False, "error": {
                "message": f"You've hit your usage limit. Try again at {at}.",
                "codexErrorInfo": "usageLimitExceeded", "additionalDetails": None}}})
            return
        text = f"stand-in answer from {identity.get('email')}"
        if checking:
            call_id = f"stand-in-tool-{time.monotonic_ns()}"
            emit({"id": call_id, "method": "item/tool/call", "params": {
                **where, "callId": call_id, "tool": checking, "arguments": {}}})
            kept = []
            while True:
                line = sys.stdin.readline()
                if not line:
                    return
                answer = json.loads(line)
                if answer.get("id") == call_id:
                    text = answer["result"]["contentItems"][0]["text"]
                    break
                kept.append(answer)
            waiting.extend(kept)
        item = {"type": "agentMessage", "id": f"stand-in-message-{time.monotonic_ns()}",
                "text": text, "phase": "final_answer"}
        emit({"method": "item/completed", "params": {
            **where, "completedAtMs": int(time.time() * 1000), "item": item}})
        emit({"method": "turn/completed", "params": {"threadId": thread["id"], "turn": {
            "id": turn_id, "items": [item], "status": "completed"}}})

    def answer(method, params):
        if method == "initialize":
            return {"userAgent": "stand-in/0.179.0", "codexHome": str(home),
                    "platformFamily": "unix", "platformOs": "linux"}
        if method == "account/read":
            account = {"type": "chatgpt", "email": identity["email"], "planType": "pro"} \
                if signed_in else None
            return {"account": account, "requiresOpenaiAuth": True}
        if method == "account/rateLimits/read":
            return {"rateLimits": codex_rate_limits(identity)}
        if method == "model/list":
            return {"data": [{"id": name, "model": name, "displayName": name,
                              "isDefault": name == CODEX_MODELS[0],
                              "defaultReasoningEffort": "medium",
                              "supportedReasoningEfforts": [
                                  {"reasoningEffort": effort, "description": effort}
                                  for effort in EFFORTS]} for name in CODEX_MODELS],
                    "nextCursor": None}
        if method in ("thread/start", "thread/resume"):
            thread["id"] = params.get("threadId") or thread["id"]
            thread["model"] = params.get("model") or thread["model"] or CODEX_MODELS[0]
            thread["tools"] = [tool["name"] for tool in params.get("dynamicTools") or []]
            # A check and a job ask for a thread without the tools of Codex itself, and send nothing until this says it is one.
            isolated = {"isolatedDynamicTools": True} if params.get("isolatedDynamicTools") else {}
            return {"thread": {"id": thread["id"]}, "model": thread["model"], **isolated}
        # What was said before goes into a new thread ahead of its first turn. The answer says nothing of it.
        if method == "thread/inject_items" and params.get("threadId") == thread["id"] \
                and all(map(is_message, params["items"])):
            return {}
        if method in ("thread/delete", "thread/unsubscribe", "turn/interrupt"):
            return {}
        return None

    while (request := next_message()) is not None:
        method = request.get("method")
        if method is None or "id" not in request:
            continue
        if method == "turn/start":
            turn(request)
            continue
        result = answer(method, request.get("params") or {})
        if result is None:
            note(program="codex", asked="unknown", home=str(home), method=method)
            emit({"id": request["id"], "error": {"code": -32601, "message": f"the stand-in does not take this {method}"}})
        else:
            emit({"id": request["id"], "result": result})
    return 0


PROGRAMS = {"claude": claude, "codex": codex}

if __name__ == "__main__":
    sys.exit(PROGRAMS[Path(sys.argv[0]).name](sys.argv[1:]))
