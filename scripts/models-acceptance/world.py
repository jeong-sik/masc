"""The made-up workspace every task starts from.

One Claude Code subscription that is resting, one Codex subscription that
answers and one that is signed out, a GLM key that asks to come back later, an
OpenRouter key that is refused, and a server of our own. Eight Keepers on
three orders. Nothing here is anybody's: names, mails and keys are invented.
"""

from __future__ import annotations

import base64
import json
import os
import re
import shutil
import time
import tomllib
from collections.abc import Callable, Mapping
from dataclasses import dataclass, field
from datetime import datetime
from pathlib import Path
from typing import Any
from zoneinfo import ZoneInfo

from provider import Key, Provider

HERE = Path(__file__).resolve().parent
CLAUDE_RESTS_FOR_S = 2 * 3600 + 600
GLM_RETRY_AFTER_S = 1800
SANDBOX_IMAGE = "masc-acceptance-base:latest"

KEEPERS: Mapping[str, str | None] = {
    "planner": None, "writer": None, "triage": None, "release-notes": None, "scheduler": None,
    "code-reviewer": "review", "novelist": "review", "discord-host": "quick",
}

ORDERS = """
[runtime]
default = "main"
spare = "last-resort"
max-context = 400000

[runtime.assignments]
code-reviewer = "review"
novelist = "review"
discord-host = "quick"

# Most Keepers are on this one.
[runtime.orders.main] # looked over on Mondays
steps = [
  { service = "claude-code", model = "claude-opus-5-5", effort = "high" },
  { service = "glm-coding", model = "glm-5.4" },
  { service = "codex", model = "gpt-6.2-sol", effort = "medium" },
] # the last one answers at night

[runtime.orders.review]
steps = [
  { service = "codex", model = "gpt-6.3-astra", effort = "high" },
  { service = "claude-code", model = "claude-opus-5-5", effort = "max" },
]

[runtime.orders.quick]
max-context = 200000
steps = [
  { service = "openrouter", model = "deepseek/deepseek-v4-flash" },
  { service = "codex", model = "gpt-6.2-sol", effort = "low", accounts = ["codex-b"] },
  { service = "claude-code", model = "claude-opus-5-5", effort = "low" },
  { service = "studio-box", model = "Inkling-2-Mini" },
]

[runtime.orders.last-resort]
steps = [
  { service = "studio-box", model = "Inkling-2-Base" },
]

[runtime.services.codex]
accounts = ["codex-a", "codex-b"]

[runtime.services.studio-box.models."Inkling-2-Mini"]
max-context = 131072
tools-support = true
thinking-support = false

[runtime.services.studio-box.models."Inkling-2-Base"]
max-context = 1000000
tools-support = true
thinking-support = false

# As a new workspace has it.
[runtime.exact_output_lanes.librarian_memory]
max_output_tokens = 8192

[runtime.exact_output_lanes.hitl_auto_judge]
steps = [
  { service = "claude-code", model = "claude-opus-5-5", effort = "medium" },
  { service = "codex", model = "gpt-6.2-sol", effort = "low" },
]
max_output_tokens = 8192
"""


@dataclass(frozen=True, slots=True)
class Login:
    email: str
    organization: str
    person: str
    says: str = "answers"
    resets_at: int = 0

    def as_json(self) -> str:
        return json.dumps({"email": self.email, "organization": self.organization,
                           "person": self.person, "says": self.says, "resets_at": self.resets_at})


@dataclass(frozen=True, slots=True)
class World:
    root: Path
    base: Path
    state: Path
    bin: Path
    home: Path
    claude_rests_until: int
    provider: Provider
    # What the screens call each account, by its name in the settings.
    labels: Mapping[str, str]
    glm_retry_after_s: int = GLM_RETRY_AFTER_S
    env: Mapping[str, str] = field(default_factory=dict)

    @property
    def settings(self) -> Path:
        return self.base / ".masc/config/runtime.toml"

    def cli_calls(self) -> tuple[dict[str, Any], ...]:
        log = self.state / "cli.jsonl"
        if not log.exists():
            return ()
        return tuple(json.loads(line) for line in log.read_text().splitlines())


def private_folder(path: Path) -> Path:
    path.mkdir(mode=0o700, parents=True, exist_ok=True)
    path.chmod(0o700)
    return path


def private_file(path: Path, text: str) -> Path:
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    path.write_text(text)
    path.chmod(0o600)
    return path


def claude_login(home: Path, login: Login) -> None:
    """What `claude auth login` leaves in an account folder."""
    private_folder(home)
    private_file(home / ".claude.json", json.dumps({"oauthAccount": {
        "emailAddress": login.email, "organizationUuid": login.organization,
        "accountUuid": login.person, "organizationType": "claude_max"}}))
    private_file(home / ".credentials.json", json.dumps({"claudeAiOauth": {
        "accessToken": "stand-in", "refreshToken": "stand-in", "expiresAt": 4102444800000,
        "scopes": ["user:inference", "user:profile"], "subscriptionType": "max"}}))
    private_file(home / "stand-in.json", login.as_json())


def codex_login(home: Path, login: Login) -> None:
    """What `codex login` leaves in an account folder."""
    def part(value: object) -> str:
        return base64.urlsafe_b64encode(json.dumps(value).encode()).decode().rstrip("=")

    private_folder(home)
    claims = {"email": login.email, "https://api.openai.com/auth": {
        "chatgpt_plan_type": "pro", "chatgpt_account_id": login.organization,
        "chatgpt_user_id": login.person}}
    token = ".".join((part({"alg": "none"}), part(claims), "stand-in"))
    private_file(home / "auth.json", json.dumps({"tokens": {
        "id_token": token, "access_token": "stand-in", "refresh_token": "stand-in",
        "account_id": login.organization}, "last_refresh": "2026-12-22T00:00:00Z"}))
    private_file(home / "stand-in.json", login.as_json())


# The clock of the server, of the browser and of whoever reads a time off a screen.
TIMEZONE = "Asia/Seoul"


def clock(at: float) -> str:
    return datetime.fromtimestamp(at, ZoneInfo(TIMEZONE)).strftime("%H:%M")


def accounts(root: Path, port: int) -> str:
    keys, homes = root / "keys", root / "homes"
    return f"""
[providers.claude-a]
display-name = "Claude A"
protocol = "claude-code"
command = "claude"
account-home = "{homes / "claude-a"}"
max-concurrent = 2

[providers.codex-a]
display-name = "Codex A"
protocol = "codex-app-server"
command = "codex"
account-home = "{homes / "codex-a"}"
max-concurrent = 2

[providers.codex-b]
display-name = "Codex B"
protocol = "codex-app-server"
command = "codex"
account-home = "{homes / "codex-b"}"
max-concurrent = 2

[providers.glm-a]
display-name = "GLM A"
protocol = "openai-compatible-http"
catalog-provider = "glm-coding"
endpoint = "http://127.0.0.1:{port}/glm-a/api/coding/paas/v4"
exact-body-timeout-s = 120.0
max-concurrent = 4

[providers.glm-a.credentials]
type = "file"
path = "{keys / "glm-a"}"

[providers.router-a]
display-name = "OpenRouter A"
protocol = "openai-compatible-http"
catalog-provider = "openrouter"
endpoint = "http://127.0.0.1:{port}/router-a/api/v1"
exact-body-timeout-s = 120.0

[providers.router-a.credentials]
type = "file"
path = "{keys / "router-a"}"

[providers.studio-box]
display-name = "Studio box"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:{port}/studio-box/v1"
exact-body-timeout-s = 120.0
"""


def studio_key(root: Path) -> str:
    """The server of our own asks for a key. The screen then says that it is paid per use."""
    return f"""
[providers.studio-box.credentials]
type = "file"
path = "{root / "keys" / "studio-box"}"
"""


def kept_aside(root: Path, port: int) -> str:
    """A second server of our own that is kept aside, with a step in two orders.

    Only the step of `drafts` names it. Nobody answers the one of `attic`, and the settings do not say that it goes
    with the account all the same: its service is not in the catalog, and is gone with its last account.
    """
    return f"""
[runtime.orders.attic]
steps = [
  {{ service = "codex", model = "gpt-6.2-sol", effort = "low" }},
  {{ service = "attic-box", model = "Inkling-2-Base" }},
]

[runtime.orders.drafts]
steps = [
  {{ service = "attic-box", model = "Inkling-2-Base", accounts = ["attic-box"] }},
  {{ service = "codex", model = "gpt-6.2-sol", effort = "low" }},
]

[runtime.services.attic-box]
accounts = []

[runtime.services.attic-box.models."Inkling-2-Base"]
max-context = 1000000
tools-support = true
thinking-support = false

[providers.attic-box]
display-name = "Attic box"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:{port}/attic-box/v1"
exact-body-timeout-s = 120.0

[providers.attic-box.credentials]
type = "file"
path = "{root / "keys" / "studio-box"}"
"""


def written_for_0_88(root: Path, port: int) -> str:
    """The models as the file of 0.88.0 has them: a table for each model, one for each account that takes it, and a lane.

    One Keeper goes by the default, which is one model of one account, and one by the lane. The first three accounts
    stand as in the file that came with 0.88.0, and the server of our own as the setup of 0.88.0 wrote one: a model the
    catalog does not name has to have a table of capabilities, or the server takes none of the settings.
    """
    jobs = "".join(f"""
[runtime.exact_output_lanes.{name}]
slots = ["glm-coding.glm-5-4"]
max_output_tokens = 8192
""" for name in ("librarian_exact", "librarian_memory", "hitl_auto_judge", "board_attention_exact", "verifier_exact"))
    return f"""
[runtime]
default = "codex_subscription.codex-gpt-6-2-sol"

# Tried from the top.
[runtime.lanes.coding]
candidates = [
  "claude_code.claude-code-opus-5-5-high", # rests at night
  "studio-box.inkling-2-base",
]

[runtime.assignments]
writer = "coding"
{jobs}
[providers.claude_code]
display-name = "Claude Code"
protocol = "claude-code"
command = "claude"

[models.claude-code-opus-5-5]
api-name = "claude-opus-5-5"
max-context = 1000000
tools-support = true
streaming = true
efforts = ["low", "medium", "high", "xhigh", "max"]

[claude_code.claude-code-opus-5-5]
efforts = ["low", "medium", "high", "xhigh", "max"]

[providers.codex_subscription]
display-name = "Codex ChatGPT Subscription"
protocol = "codex-app-server"
command = "codex"

[models.codex-gpt-6-2-sol]
api-name = "gpt-6.2-sol"
max-context = 500000
tools-support = true
streaming = true

[codex_subscription.codex-gpt-6-2-sol]
wizard-default = true

[providers.glm-coding]
display-name = "GLM Coding Plan"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:{port}/glm-a/api/coding/paas/v4"
connect-timeout-s = 1200.0
exact-body-timeout-s = 1200.0
admission-priority-run-limit = 3

[providers.glm-coding.credentials]
type = "file"
path = "{root / "keys" / "glm-a"}"

[models.glm-5-4]
api-name = "glm-5.4"
tools-support = true
thinking-support = true
preserve-thinking = true
streaming = true

[models.glm-5-4.capabilities]
supports-image-input = true

[glm-coding.glm-5-4]
max-concurrent = 4
wizard-default = true

[providers.studio-box]
display-name = "Studio box"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:{port}/studio-box/v1"
exact-body-timeout-s = 120.0

[providers.studio-box.credentials]
type = "file"
path = "{root / "keys" / "studio-box"}"

[models.inkling-2-base]
api-name = "Inkling-2-Base"
tools-support = true
streaming = true
max-context = 1000000

[models.inkling-2-base.capabilities]
reasoning-streaming-format = "none"

[studio-box.inkling-2-base]
max-context = 1000000
"""


@dataclass(frozen=True, slots=True)
class Start:
    """What a task starts from: who is there, and the models of the settings by the folder of the task and the provider's port."""

    keepers: tuple[str, ...]
    models: Callable[[Path, int], str]
    # Whether this computer is signed in to Claude Code and to Codex, outside any account folder of masc.
    signed_in_here: bool = False
    # Whether the server of our own answers whoever asks.
    keyless: bool = False
    # The patches by their ids.
    patches: Mapping[str, str] = field(default_factory=dict)


ON_ORDERS = Start(tuple(KEEPERS), lambda root, port: ORDERS + accounts(root, port) + studio_key(root))
WITH_ONE_KEPT_ASIDE = Start(tuple(KEEPERS), lambda root, port: ORDERS + accounts(root, port) + studio_key(root) + kept_aside(root, port))

# As a workspace is after some months: many orders, most of them left from a trial, and a few Keepers on each of the others.
TEAMS = ("docs", "store", "radio", "study", "games", "mail", "ops", "music", "search", "billing")
ROLES = ("lead", "writer", "reviewer", "tester", "reader", "planner")
CROWD = tuple(f"{team}-{role}" for team in TEAMS for role in ROLES)
USED_BY_CROWD = tuple(f"{team}-{kind}" for kind in ("quick", "careful") for team in TEAMS)
LEFT_FROM_TRIALS = tuple(f"trial-{number}" for number in range(1, 47))
CROWD_STEPS = (
    '{ service = "codex", model = "gpt-6.2-sol", effort = "medium" }', '{ service = "claude-code", model = "claude-opus-5-5", effort = "high" }',
    '{ service = "glm-coding", model = "glm-5.4" }', '{ service = "codex", model = "gpt-6.3-astra", effort = "high" }',
    '{ service = "openrouter", model = "deepseek/deepseek-v4-flash" }')


def crowded(root: Path, port: int) -> str:
    assigned = "".join(f'{keeper} = "{USED_BY_CROWD[at * 7 % len(USED_BY_CROWD)]}"\n' for at, keeper in enumerate(CROWD))
    orders = "".join(
        f"\n[runtime.orders.{name}]\nsteps = [\n" + "".join(f"  {CROWD_STEPS[(at + step) % len(CROWD_STEPS)]},\n" for step in range(1 + at % 3)) + "]\n"
        for at, name in enumerate((*USED_BY_CROWD, *LEFT_FROM_TRIALS)))
    last = 'discord-host = "quick"\n'
    return changed_once(ORDERS, last, last + assigned) + orders + accounts(root, port) + studio_key(root)


# An order that no Keeper is on, and that a patch calls all the same.
JUDGED = "trial-7"
A_JUDGE = f"""[patch]
name = "Tool call review"
enabled = true
operator_authority = true

[[judges]]
id = "review"
order = "{JUDGED}"
instructions = "Say whether the call fits the request."

[[cables]]
id = "calls"
from = "keeper:planner.out.tool_input"
to = "keeper:planner.in.tool_run"
judge = "review"
"""
CROWDED = Start((*KEEPERS, *CROWD), crowded, patches={"tool-review": A_JUDGE})
# The README shows this one: a server that wants no key is somebody's own machine, and the screen says so.
IN_THE_PICTURE = Start(tuple(KEEPERS), lambda root, port: ORDERS + accounts(root, port), keyless=True)
# A server refuses both of these when it starts: the first is written as before the orders, the second has one letter too many.
WRITTEN_BEFORE = Start(tuple(KEEPERS), written_for_0_88, signed_in_here=True)
REFUSED_AT_A_KEY = Start(tuple(KEEPERS), lambda root, port: with_a_typo(ORDERS) + accounts(root, port) + studio_key(root))


def with_a_typo(orders: str) -> str:
    return changed_once(orders, 'model = "gpt-6.2-sol", effort = "medium"', 'model = "gpt-6.2-sol", efort = "medium"')


def changed_once(text: str, old: str, new: str) -> str:
    if old not in text:
        raise RuntimeError(f"the settings do not have {old}")
    return text.replace(old, new, 1)


def before_the_models(seed: str) -> str:
    """The seeded settings without their models: all that stands before the first account or order."""
    head = re.search(r"(?m)^\[(runtime|providers\.[^\]]+)\]\s*$", seed)
    if head is None:
        raise RuntimeError("the seeded settings have no [runtime] table")
    return seed[:head.start()].rstrip() + "\n"


def corrected(world: World) -> str:
    """The settings file as a person writes it anew: what stood before the models, and the models of these days."""
    return before_the_models(world.settings.read_text()) + ON_ORDERS.models(world.root, world.provider.port)


def half_edited(world: World) -> str:
    """The first order without its first step: the server could use it, and nobody has said that it is done."""
    return changed_once(world.settings.read_text(),
                        '  { service = "claude-code", model = "claude-opus-5-5", effort = "high" },\n', "")


def install_programs(bin_dir: Path, state: Path) -> None:
    source = (HERE / "stand_in_cli.py").read_text().replace("@STATE_DIR@", str(state))
    bin_dir.mkdir(parents=True, exist_ok=True)
    # A page a person would see is written down instead: there is no browser beside a terminal here.
    opener = f'#!/bin/sh\nprintf "%s\\n" "$1" >> "{state / "opened.txt"}"\n'
    for name, words in {"claude": source, "codex": source, "open": opener, "xdg-open": opener}.items():
        program = bin_dir / name
        program.write_text(words)
        program.chmod(0o755)


def next_claude_login(state: Path, code: str | None = None) -> Path:
    """Who signs in next. With a `code` the program goes on only once that is typed."""
    login = json.loads(Login("claude-new@example.com", "org-claude-new", "person-new").as_json())
    return private_file(state / "next-claude-login.json", json.dumps({**login, "code": code}))


def keeper_meta(repo: Path, name: str) -> str:
    meta = json.loads((repo / "test/fixtures/item-http/keeper.json").read_text())
    meta.update(name=name, trace_id=f"trace-{name}", instructions="Stand-in Keeper.",
                paused=False)
    return json.dumps(meta) + "\n"


def make(root: Path, repo: Path, provider: Provider, start: Start = ON_ORDERS) -> World:
    """The files that do not need the server binary. `run.py` seeds the rest first."""
    base, state, home = root / "workspace", root / "state", root / "home"
    for folder in (state, home, root / "keys", root / "homes"):
        private_folder(folder)
    install_programs(root / "bin", state)
    rests_until = int(time.time()) + CLAUDE_RESTS_FOR_S
    claude_a = Login("claude-a@example.com", "org-claude-a", "person-a", "rests", rests_until)
    codex_a = Login("codex-a@example.com", "org-codex-a", "person-a")
    claude_login(root / "homes/claude-a", claude_a)
    codex_login(root / "homes/codex-a", codex_a)
    if start.signed_in_here:
        claude_login(home / ".claude", claude_a)
        # Without an account folder, Claude Code keeps whose login it is beside its folder.
        shutil.copy2(home / ".claude/.claude.json", home / ".claude.json")
        codex_login(home / ".codex", codex_a)
    codex_login(root / "homes/codex-b", Login("codex-b@example.com", "org-codex-b", "person-b",
                                              "signed_out"))
    next_claude_login(state)
    private_file(state / "next-codex-login.json",
                 Login("codex-new@example.com", "org-codex-new", "person-new").as_json())
    keys = {"glm-a": Key("glm-a", "glm", "busy", GLM_RETRY_AFTER_S),
            "router-a": Key("router-a", "openrouter", "refused"),
            "router-new": Key("router-new", "openrouter"),
            "studio-box": Key("studio-box", "own"),
            "kimi-new": Key("kimi-new", "kimi"),
            "glm-new": Key("glm-new", "glm")}
    for name in ("glm-a", "router-a", "studio-box"):
        private_file(root / "keys" / name, f"stand-in-key-{name}\n")
    provider.set_keys({f"stand-in-key-{name}": key for name, key in keys.items()}
                      | ({"": keys["studio-box"]} if start.keyless else {}))
    config = base / ".masc/config"
    settings = config / "runtime.toml"
    settings.write_text(before_the_models(settings.read_text()) + start.models(root, provider.port))
    labels = {name: str(account.get("display-name", name))
              for name, account in tomllib.loads(settings.read_text())["providers"].items()}
    (config / "sandbox-image-builds.toml").write_text(
        f'[images.base.docker]\nreference = "{SANDBOX_IMAGE}"\n')
    for name, text in start.patches.items():
        (config / "patches").mkdir(exist_ok=True)
        (config / "patches" / f"{name}.toml").write_text(text)
    shutil.rmtree(config / "keepers", ignore_errors=True)
    for name in start.keepers:
        toml = config / "keepers" / f"{name}.toml"
        toml.parent.mkdir(parents=True, exist_ok=True)
        toml.write_text('[keeper]\nsandbox_profile = "docker"\nsandbox_image = "base"\n'
                        'activation_mode = "on_demand"\n'
                        'instructions = "Stand-in Keeper for measuring a screen."\n')
        meta = base / ".masc/keepers" / f"{name}.json"
        meta.parent.mkdir(parents=True, exist_ok=True)
        meta.write_text(keeper_meta(repo, name))
    return World(root=root, base=base, state=state, bin=root / "bin", home=home,
                 claude_rests_until=rests_until, provider=provider, labels=labels)


def server_environment(world: World, assets: Path) -> dict[str, str]:
    """Only what the server needs. Nothing of the caller's tokens reaches it."""
    kept = {name: os.environ[name] for name in ("LANG", "LC_ALL", "LD_LIBRARY_PATH")
            if name in os.environ}
    private_folder(world.root / "xdg")
    (world.root / "tmp").mkdir(exist_ok=True)
    return {**kept, "PATH": f"{world.bin}:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": str(world.home), "XDG_CONFIG_HOME": str(world.root / "xdg"),
            "TMPDIR": str(world.root / "tmp"), "TZ": TIMEZONE,
            "MASC_ASSETS_DIR": str(assets), "MASC_HOST": "127.0.0.1",
            # Off, no Keeper is brought up at the start, and a message to one waits for ever. These Keepers are
            # on_demand: they take no turn of their own.
            "MASC_KEEPER_AUTONOMOUS_ENABLED": "1", "MASC_OTEL_ENABLED": "0"}


def tui_environment(world: World) -> dict[str, str]:
    """A terminal of 256 colours. masc_tui signs in by itself, with the key file of the workspace."""
    return {"PATH": f"{world.bin}:/usr/bin:/bin", "HOME": str(world.home), "XDG_CONFIG_HOME": str(world.root / "xdg"),
            "TMPDIR": str(world.root / "tmp"), "TERM": "xterm-256color", "LANG": "C.UTF-8", "TZ": TIMEZONE}
