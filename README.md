<p align="center">
  <img src="docs/assets/candle.svg" alt="" width="96" height="96">
</p>

<h1 align="center">MASC</h1>
<p align="center">
  <a href="README.ko.md">한국어</a> ·
  <a href="#start-here">Install</a> ·
  <a href="#patchbay">Patchbay</a> ·
  <a href="#dashboard">Dashboard</a> ·
  <a href="docs/TUI-GUIDE.md">Terminal</a> ·
  <a href="https://github.com/jeong-sik/masc/releases">Releases</a>
</p>
<p align="center">
  <a href="https://ocaml.org/"><img src="https://img.shields.io/badge/OCaml-5.5-orange.svg" alt="OCaml 5.5"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-green.svg" alt="MIT license"></a>
</p>

**Autonomous workflows: patch events into AI agents that remember their work.**
MASC (Multi-Agent Shared Context) runs on your own machine. A **Keeper** is a
persistent agent with a history, instructions, a model and a sandbox. You build
a workflow in the **Patchbay** the way you patch a modular synthesizer. An event
is an output jack. A Keeper, or a group of Keepers, is an input. The cable
between them decides who wakes and when. What a Keeper produces is another
output, so the next step is one more cable.

<p align="center">
  <img src="docs/assets/patchbay-flow.svg" width="960" alt="Patchbay diagram. Events on the left are outputs: a webhook, a schedule tick, a tool failure and a submitted Task. Cables carry them into a Keeper's inbox with the wake values now, at_tick or carry, or into one member of a responder group and of a reviewer group. The Keepers' turns produce results on the right: a Task submitted with evidence, a new Board post and the end of the turn. A dashed line returns from the results to the events, because results can be patched again.">
</p>

Suppose a build fails overnight. A signed webhook wakes the Keeper that
investigates failures. When it submits a fix, the Task goes to a reviewer who
is not the author. Open **Lanes** in the morning, follow the signal to that
Keeper's chat, then open **Work** to see what it submitted and who verified it.
For routine updates, leave a note for the next turn without waking anyone.

## Why MASC?

- **Wire the workflow once.** Patch webhooks, tool failures and Task
  submissions to one Keeper or to one member of a group. A schedule wakes its
  own Keeper. Each cable picks when to deliver.
- **Pick up where you left off.** Keepers, people and external MCP clients work
  from the same Tasks, Board discussions and published artifacts. Reopen a turn
  to see what the Keeper knew and which tools it used.
- **Write each model once.** Put Claude, GPT and GLM in one order. Every
  subscription and key you connected answers in turn, and the
  [Models](#models) screen says who answers now and when the others are back.
  A Fusion panel sends one question to several models and judges the answers.
- **Check the result.** A Keeper submits a Task with evidence. A shared Goal
  has its own success criterion, verification and final human confirmation.

This is a personal, opinionated tool. Its author's taste shows in the
keyboard-driven terminal, the modular patchbay and the insistence that you
should be able to follow a decision back to the work behind it.

> **Pre-1.0.** Designed for a trusted local workspace. This page describes
> `main`. Check your release tag and the [limits](#limits) before running unattended.

## Patchbay

Think of a Eurorack patch cable. One end goes into an event output, the other
into the input that should react. In **Lanes → Workflows → Patchbay (패치베이)**, choose
the two ports, preview the route and save it. Check **List (목록)** for recent signals. In Patchbay, each
cable's **통과 기록** shows whether an event was delivered, and why not.

<p align="center">
  <img src="docs/assets/patchbay-practice-example.png" width="800" alt="Patchbay practice mode showing the completed example. A cable runs from the Task-created output of the default events to one member of the builders group. A second cable runs from the builders group's Task-submitted output to one member of the reviewer group. The dashboard text is Korean.">
</p>

The practice tab above saves nothing and wakes no Keeper. A new Task goes to
one builder. When the builder submits, the Task goes to one reviewer, and the
author is excluded. Open **Lanes → Workflows → 패치베이 실습 ↗** and pick
**완성 예시**, or add `#/lanes?view=patchbay&practice=example` to the dashboard
address. The
dashboard text is Korean.

| Output | Input | Result |
| --- | --- | --- |
| A signed [Webhook Add-on](docs/guides/lane-webhooks.md) event | Keeper inbox | Read the event now or carry it into the next turn. |
| A Task submitted by the builders | One member of a reviewer group, idle members first | Hand off the work and exclude the author. |
| A [tool failure](docs/examples/patches/02-tool-failure-tapout-and-carry.toml) | One member of a responder group | Wake an idle responder. When all are busy, the event waits in one member's queue. |
| A schedule tick with `delivery = "patchbay"` | The inbox of the Keeper named in the schedule | Route a recurring alarm through a visible cable. |
| A Task submission or a Fusion result | Webhook Add-on's `send` action | Deliver to the operator-configured HTTPS receiver. |

For a Keeper, `now` requests an immediate turn, `at_tick` waits for its next
tick, and `carry` adds context to the next turn without scheduling one.
Event hooks observe what happened. A tool output cannot force a Keeper to run
that tool. [Routing examples and supported events (Korean)](docs/guides/patchbay-walkthrough.md)

The **서버 템플릿** tab (`practice=it-studio`) opens the server's IT template,
`preset-it-studio`. It adds a branch and a condition. A submitted Task goes to
one code reviewer. A rejected verdict returns to the original author. An
approved Task reaches one member of the deploy group only while a Keeper in
that group is idle.

<p align="center">
  <img src="docs/assets/patchbay-practice-it-studio.png" width="800" alt="Patchbay practice mode showing the IT template. The app builders group sends submitted Tasks to one member of the code review group. A verdict branch splits approved and change-requested results: changes return to the original author, approvals pass a condition that opens when the deploy group has an idle Keeper, then reach one member of the deploy group. The dashboard text is Korean.">
</p>

**What happens on a retry?** In an isolated MASC 0.83.60 workspace, sending the
same signed webhook **10 times** produced **one event ID**. Nine responses
reported `already_retained`. Changing the payload under that ID returned
HTTP 409. This measures receipt only. No model ran.
[Repeat the check](docs/guides/lane-webhooks.md#check-a-retry)

<a id="how-the-workspace-fits-together"></a>

## Dashboard

[Install MASC](#start-here), then open the dashboard on the workspace host.
If the server is stopped, run `masc start --base-path /path/to/your/workspace`
in a separate terminal and leave it running.

```sh
masc dashboard --base-path /path/to/your/workspace
```

The command signs you in as the local operator. If the browser stays closed,
open the single-use link in the terminal within two minutes.

| I want to… | Open |
| --- | --- |
| Find out who is working and where an event stopped | **Lanes → Workflows**. Open a patch to inspect its cables, or a Keeper to enter chat. |
| Connect a service or inspect its inputs and outputs | **Lanes → Add-ons** |
| Read a conversation, inspect memory or change a Keeper's model | **Keepers → Chat, Memory or Config** |
| Answer a question, review a submission or follow a Goal | **Work → Inbox, Tasks or Goals** |
| Read the discussion or reopen a [published revision](docs/design/report-artifacts.md#user-flow) | **Knowledge → Board, Wiki or Artifacts** |
| Connect a model account and set which models are called, and in what order | **Models** |
| Check quota, usage and logs | **Observability** |

Use **⌘K** or **Ctrl+K** to find a screen. **Settings** holds workspace defaults.
**Account** holds your own model connections and access tokens.

## Models

Model settings are three words.

| Word | What it is |
| --- | --- |
| **Account** | What a call is charged to: a CLI login, an API key or a model server on your machine. |
| **Model** | A model name with its effort and context. |
| **Order** | The models a Keeper tries, first to last. A new Keeper uses the default order. |

<p align="center">
  <img src="docs/assets/models-screen.png" width="960" alt="The Models screen of the dashboard in a made-up workspace. On the left are four orders: main, review, quick and last-resort. In main, claude-opus-5-5 and glm-5.4 are resting and say when they are back, and gpt-6.2-sol is marked as called now. On the right are the accounts of Claude Code, Codex, GLM Coding Plan, OpenRouter and Studio box. One Codex account needs a login, and the OpenRouter account needs another key.">
</p>

An order of Claude Opus, then GPT, then GLM calls every Claude account you
connected before it moves on to Codex, and every Codex account before GLM.
You write each model once, however many accounts can answer it.

- **Connect what you already have.** `masc setup` ticks the CLI logins and API
  keys it finds on the machine, connects them in one go and asks each one a
  question. **Connect a model account** lists the rest: seven CLI subscriptions
  (Claude Code, Codex, Kimi Code, Muse Code, Antigravity, Grok Build and
  Mistral Vibe), four more subscriptions and eleven APIs by key, Ollama, and any
  server that speaks the OpenAI API.
- **See who answers now.** The first line of the screen says how many Keepers
  can answer. Each order marks the model that answers now, and a Keeper you
  click says why it is that one. An account that is resting says when it is
  back. One that needs a login, a key or a payment says which.
- **Find out before you save.** A step is refused when no account answers it,
  when nobody knows the model's context, or when the model does not take the
  effort. The refusal appears on the step.
- **Undo.** A save applies at once. `Undo` puts the previous settings back.
  Disconnecting an account cannot be undone, and the screen says so before you
  do it.
- **Same words everywhere.** The dashboard, the terminal UI (`Ctrl+L`) and
  `masc models` read and write the same file, `runtime.toml`.

Measured on 26 December 2026 by a script that works both screens of a running
server. The workspace is a made-up one with eight Keepers, four orders and six
accounts, and stand-ins took the place of the model services. A press is a click
or a key, and a field is a value you type. Scrolling is not counted. The 0.88.0
column is not a measurement: its presses are counted from the code of that
dashboard, by the shortest way, and the 68 lines are what one new model changed
in a larger settings file.

| Task | Before (0.88.0) | Dashboard | Terminal UI |
| --- | --- | --- | --- |
| Connect a second Claude Code subscription | 12 presses, 2 fields | 4 presses | 3 presses, 1 field |
| Add a GLM key and use its model | 11 presses, 2 fields | 4 presses, 1 field | 4 presses, 2 fields |
| Add a model with its context and effort | 11 presses, 2 fields | 7 presses, 1 field | 7 presses, 1 field |
| Have every Keeper try A, then B, then C | 11 presses, 5 fields | 7 presses | 12 presses, 3 fields |
| Move one Keeper to another order | 6 presses | 3 presses | 5 presses, 1 field |
| See why a Keeper answers with this model | 9 presses, 2 fields | 2 presses | 2 presses, 1 field |
| See which accounts rest and until when | 7 presses | 1 press | 2 presses |
| Replace a model everywhere | 68 lines by hand | 5 presses | 5 presses, 1 field |

In the terminal the model, its effort and its context are one line: `sol high 200k`.

MASC does not choose a model by price, difficulty or benchmark. It follows your
order. A new workspace caps contexts at 400,000 tokens, which you can change on
the screen.

## Start here

### Install

Use an Apple Silicon Mac with macOS 26 or later, or Linux on x86_64 or ARM64.
The [binary release](https://github.com/jeong-sik/masc/releases/latest)
includes the dashboard, Add-on launcher and browser worker.
[Install the Webhook Add-on](docs/guides/lane-webhooks.md#install-the-webhook-lane)
separately to receive or send webhooks. Keepers need a model connection and
a supported sandbox. See [platforms and prerequisites](docs/INSTALL.md#platforms-and-prerequisites).

```bash
curl -fsSL https://github.com/jeong-sik/masc/releases/latest/download/install.sh \
  -o /tmp/masc-install.sh &&
bash /tmp/masc-install.sh
```

The installer verifies `SHA256SUMS` and offers a setup wizard. Add the install
directory (default `~/.local/bin`) to `PATH`. To inspect the installer first,
run the download step separately and read the file before running it.

### Meet your first Keeper

1. Run `masc setup` if the wizard didn't open. It ticks the CLI logins and API
   keys it finds on this machine, and lists the model servers. Tick a server with
   Space if you want it, then press Enter to connect what is ticked. You can also
   pick a service to sign in to or paste a key for. Setup then asks each account
   a question.
2. Choose a sandbox. Setup prepares it, starts the workspace server and opens
   the [dashboard](#dashboard) on the [Patchbay](#patchbay).
3. A new workspace has no Keeper. Press **+ Keeper 만들기** in the Patchbay's
   empty Keeper slot, then give your first Keeper a name and the sandbox it runs in.
4. In its chat, ask it to list its sandbox directory and post a task idea on the Board.
   Open **Knowledge → Board** to see the post. Then connect a cable from an event
   to the Keeper's input and save the patch: work reaches it without a chat message.

If setup stalls, run `masc doctor --base-path /path/to/your/workspace`.
See [your first Keeper](docs/INSTALL.md#your-first-keeper-on-the-patchbay),
[voice on macOS](docs/INSTALL.md#talking-to-a-keeper-by-voice-macos) and
[adding Keepers](#keepers-and-configuration).

<details>
<summary>Building from source</summary>

### From source

Install Git, opam, a native C toolchain, Python 3, Node.js 22.18 or later (22.x or 24.x), Corepack and the native
libraries first:

- Debian/Ubuntu: `pkg-config m4 libgmp-dev libssl-dev libzstd-dev
  libsqlite3-dev libpq-dev libev-dev libffi-dev zlib1g-dev libncurses-dev`.
- macOS (Homebrew): install the Xcode Command Line Tools with `xcode-select --install`
  if needed. In the build shell, run:

  ```bash
  brew install pkg-config gmp libpq openssl@3 zstd
  libpq_prefix="$(brew --prefix libpq)"
  openssl_prefix="$(brew --prefix openssl@3)"
  export PATH="$libpq_prefix/bin:$openssl_prefix/bin:$PATH"
  export PKG_CONFIG_PATH="$openssl_prefix/lib/pkgconfig:$libpq_prefix/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
  export CPATH="$openssl_prefix/include${CPATH:+:$CPATH}"
  export LIBRARY_PATH="$openssl_prefix/lib${LIBRARY_PATH:+:$LIBRARY_PATH}"
  export CPPFLAGS="-I$openssl_prefix/include${CPPFLAGS:+ $CPPFLAGS}"
  export LDFLAGS="-L$openssl_prefix/lib${LDFLAGS:+ $LDFLAGS}"
  ```

The dashboard build below is required for browser access from a checkout.
Coding agents follow [the repository execution protocol](docs/constitution.xml).

```bash
git clone https://github.com/jeong-sik/masc.git
cd masc
opam init --bare
opam switch create . ocaml-base-compiler.5.5.2 --no-install
eval "$(opam env)"
scripts/opam-pin-external-deps.sh
opam install ./masc.opam --deps-only --locked
opam exec -- dune build bin/main_eio.exe bin/masc_tui.exe
corepack enable
corepack prepare pnpm@12.26.0 --activate
scripts/build-dashboard-if-needed.sh --force
```

`--no-install` keeps the switch from resolving MASC's dependencies before the
pin script has registered the ones that are not in opam-repository. The
compiler version is pinned in `dune-project`. With `--locked`, opam uses the
Dune and library versions recorded in `masc.opam.locked`. The first build
takes several minutes. Dune leaves the two programs at
`_build/default/bin/main_eio.exe` (server and CLI) and
`_build/default/bin/masc_tui.exe` (TUI). `masc` finds the TUI by the name
`masc-tui` next to itself or on `PATH`, so a bare checkout serves instead of
opening the TUI until the binaries get their installed names:

```bash
mkdir -p ~/.local/bin
ln -sf "$PWD/_build/default/bin/main_eio.exe" ~/.local/bin/masc
ln -sf "$PWD/_build/default/bin/masc_tui.exe" ~/.local/bin/masc-tui
```

Alternatively, `scripts/install-local-build.sh` builds and copies `masc`,
`masc-tui` and the deployment preflight tools into `~/.local/bin` in one step.
When pnpm or Corepack is available, it prepares the Dashboard for the same
checkout source identity (clean commit or local edits) and puts it in
`~/.local/bin/assets/dashboard`. Every workspace started with that `masc`
serves the same bundle. With `--skip-build`, prepare the server and Dashboard
from the same checkout state first; if neither the checkout nor the prefix
holds a bundle, a binary-only install is allowed.
Run it in the shell where you applied `eval "$(opam env)"`. If an update
changes `masc.opam.locked`, rerun `opam install ./masc.opam --deps-only --locked`
in that switch before rebuilding. For a new workspace:

```bash
scripts/install-local-build.sh --base-path "$HOME/MASC"
"$HOME/.local/bin/masc" setup --base-path "$HOME/MASC"
```

When other sessions pull or edit the checkout while you install, install a
commit with `--from`. It builds and installs that commit from the detached
worktree `.worktrees/deploy`, which only `--from` moves. The server, Dashboard
and guest exec shim use the selected commit.

```bash
git fetch origin main && scripts/install-local-build.sh --from origin/main
```

For a new source installation, choose Docker in setup. To use Apple Container,
first [build and install the Linux ARM64 guest shim from the same checkout](docs/MICROVM-REMOTE-RUNBOOK.md#shim-받기),
using the same workspace path. When the workspace's guest shim declares another
source identity than the build, the source installer rebuilds it from this
checkout before it replaces the server (`scripts/remote-ssh/build-shim.sh`,
which needs Docker), whether or not a release placed that shim; a failed rebuild
installs nothing. A workspace that runs no microVM Keeper needs no shim and can
remove `masc-exec-shim` instead.
Before it replaces anything, the script checks the workspace's `runtime.toml`
with the new build. A resolved workspace that observably does
not exist yet is treated as a new workspace, with that check reported as not
run. If the workspace cannot be resolved or observed, installation stops before
replacement; pass `--base-path DIR` when no workspace is found. A configuration rejection also stops installation.
Routine local installation does not scan stored history or restart the server.
It does not certify stored-state compatibility. For a storage-format change,
run the candidate's explicit audit before starting it on existing state; see
[stored-state deployment checks](docs/guides/DURABLE-STORE-HARD-CUT.md).
`masc restart` performs boot checks, not the full history audit.

The browser route runs in the browser Lane Add-on, so the script also builds
and installs `masc-native-addon-launcher`, `masc-browser-addon-worker` and
`masc-addon-worker` into the same prefix. The masc it installed then runs
`masc browser-lane-setup --mode addon` for the workspace: when the workspace
runs ego lite, it writes the package that build carries to
`.masc/packages/browser-ego` and declares it in `browser-ego.toml` when the
workspace has no declaration of it.
The server attaches them when it starts. Pass `--no-browser-addon` to leave the
Add-ons out: the programs are not built or installed, the workspace's
declarations are left as they are, and no browser route works. See
[Browser Addon setup](addons/browser/README.md).

`./quickstart.sh` seeds a workspace under `~/masc-quickstart`, starts the
server, and writes an MCP bearer to `.masc/config/mcp-client.env`. It starts
no Keeper and needs no provider key. `--team classic` seeds a Keeper preset
that uses the configured default runtime and needs that runtime’s credentials.
The fresh quickstart configuration defaults to `[runtime.orders.main]` over
`claude-code` and `codex` (or connect another provider via `masc setup` /
`masc models connect`).

To rebuild and restart a running source TUI, inspect the target processes first:

```bash
bash scripts/tui-graceful-restart.sh --dry-run
DUNE_ROOT="$PWD" bash scripts/tui-graceful-restart.sh --build --base-path /path/to/your/workspace
```

The script builds before sending SIGTERM, reads the old TUI’s per-PID
`exit: normal` log, and starts the fresh binary. It restarts every running TUI
it finds. Add TUI options after `--`, for example `-- --port 8935`.
See [the TUI guide](docs/TUI-GUIDE.md#troubleshooting) for the exit log details.

</details>

## Terminal UI

Run `masc` in a terminal. Use `1`–`6` to switch workspaces and `Enter` for
details. Select a Keeper and press `c` to chat. Press `?` for keys in the current
view. See the [TUI guide](docs/TUI-GUIDE.md) and [approval queue](docs/TUI-GUIDE.md#approvals).

## MCP client setup

Connect an existing agent to the same workspace. Issue a token and print the
configuration for your client.

```bash
masc mcp-config --client codex           # a block for ~/.codex/config.toml
masc mcp-config --client claude-desktop  # an entry for claude_desktop_config.json
masc mcp-config --client env             # shell exports, for any other client
```

The command issues a personal access token (PAT) to you, the local operator.
With the workspace's server running it asks that server, and only after the
kernel names it as the owner of the workspace; with no server it issues the
PAT in the workspace directly. It saves the PAT in
`.masc/auth/local-operator.pat` (mode 0600) and prints it inside the
configuration. It does not edit your client's settings. Copy the printed
configuration into that client, and for Codex also run the printed export in
the shell that starts it.

The PAT does not expire unless you pass `--expiring` (24 hours) or
`--expiry-hours N`. Each run issues another PAT and replaces the saved one; the
earlier PAT keeps working until you revoke it in the dashboard under Account → Access Tokens.

<details>
<summary>Claude Code configuration and connection checks</summary>

For Claude Code, run `masc mcp-config --client env`, export the printed
`MASC_TOKEN` in the shell that starts Claude Code, and add this to `.mcp.json`
(Claude Code reads `${MASC_TOKEN}` from the environment, so the file holds no
token):

```json
{
  "mcpServers": {
    "masc": {
      "type": "http",
      "url": "http://127.0.0.1:8935/mcp",
      "headers": { "Authorization": "Bearer ${MASC_TOKEN}" }
    }
  }
}
```

Use `--base-path /path/to/your/workspace` to select another workspace and
`--port` when the server uses another port. The endpoint is
`http://127.0.0.1:8935/mcp`; a request without a token gets `401`.
An MCP client can join, claim Tasks, post to the Board and submit evidence.
Use the tool inventory returned by your session as the authoritative list.

The Claude Desktop bridge uses `npx mcp-remote` and requires Node.js/npm.

See [MCP templates](docs/MCP-TEMPLATE.md) for other clients and a connection
probe, and [Signing in](docs/guides/sign-in.md) for every way into the server.

</details>

## Keepers and configuration

The native OCaml server runs on your machine. Configuration and working records
live under `<base-path>/.masc/`.

One Keeper's instructions and operational settings live in
`.masc/config/keepers/<name>.toml`. Accounts and the order of [models](#models)
are in `runtime.toml`. A new workspace has no Keeper; you create the first one
on the Patchbay. A Keeper needs an order of models and a sandbox before it
starts. Each Keeper can have its own role, Board interests, schedules and order
of models.

To add Keepers, use `masc keeper-create --help` for the creation options.
Give each Keeper a concrete role in `instructions`, and choose its sandbox and
network access. It uses the default order of models unless you give it another
on the **Models** screen. Creating a Keeper starts it immediately; using an
existing name reconfigures that Keeper.

<details>
<summary>Activation, groups, sandbox access and configuration files</summary>

`manual` activation requires an explicit start, while `autonomous` enables
periodic turns. Optional `group` under `[keeper]` is the id of a group file
(`config/groups/<id>.toml`); **Pulse**, **Keepers**, and **Runtime** spend
views group Keepers by it, and a Keeper without it is ungrouped. The server
saves the id only when that group file exists. It stays separate from Board
routing. Board mentions use `mention_targets`;
`board_interests` routes unaddressed posts for relevance judgement. An empty
interest list still allows explicit mentions and replies in threads the Keeper
has joined.

| Location under `<base-path>/.masc/` | Purpose |
|---|---|
| `config/runtime.toml` | Model accounts, the orders they are called in, internal jobs and TUI settings |
| `config/keepers/<name>.toml` | Keeper instructions, optional `group`, activation, sandbox and tool settings |
| `config/sandbox-image-builds.toml` | Promoted sandbox builds on this host, managed by `masc sandbox-image` |
| `config/repositories.toml` | Repositories shown in **Infra → Repos & Changes** |
| `skills/<name>/SKILL.md` | Procedures a Keeper can use by name |
| `wiki/` | Shared workspace wiki pages (`index.md`, `log.md`, and topic pages) |

Image names are shipped with the binary; the host build file records which
local build each name uses.

Keepers execute in Docker, a supported microVM backend or a configured remote
SSH endpoint. Network access is explicit: `none`, `inherit` or `policy`.
Each Keeper names its sandbox profile and image when it is created. For a
container or microVM backend, setup builds the `base` image in that backend's store. A Keeper that names no network mode
takes its sandbox profile's default.
New sandbox workspaces start empty: a repository listed in the TUI is not
automatically mounted into a Keeper’s sandbox. See the
[Keeper playground](docs/KEEPER-USER-MANUAL.md#the-work-surface-playground).
Calls requiring approval are judged by a model or approved or rejected by a
person, according to the configured policy. Calls needing a human decision
appear in the approval queue.
The [Keeper manual](docs/KEEPER-USER-MANUAL.md) and
[file contract](docs/KEEPER-FILE-MODEL.md) explain these settings.

`--base-path` names the directory **containing** `.masc/`. To check which
workspace a running server actually owns:

```bash
curl -fsS -H "Authorization: Bearer $MASC_TOKEN" http://127.0.0.1:8935/health \
  | jq '.paths | {effective_base_path, effective_masc_root, roots_diverge}'
```

`MASC_TOKEN` is the PAT from `masc mcp-config` ([MCP client setup](#mcp-client-setup)).
Without a credential the server answers only its name, version and sign-in
methods.

Apart from authored configuration and skills, `.masc/` is runtime-owned.
Use MASC's tools to change tasks, records and approval state.

</details>

## Run

| Command | Purpose |
|---|---|
| `masc` | Open the TUI on a terminal; run the server in a noninteractive context |
| `masc setup --base-path <dir>` | Configure a workspace, start its server and open the Patchbay |
| `masc start --base-path <dir>` | Run the server explicitly |
| `masc-tui --base-path <dir>` | Open the TUI explicitly |
| `masc dashboard --base-path <dir>` | Open the browser dashboard on this computer, signed in |
| `masc doctor --base-path <dir>` | Show workspace, model and sandbox preparation without starting models or changing files |
| `masc browser-lane-setup` | Configure the browser lane (`addon` or `ego`) |
| `masc web-search-setup --base-path <dir>` | Inspect or configure workspace web search (`searxng`, `zai`, etc.) |
| `masc --help` | List commands; use `<command> --help` for details |

See [server startup ownership](docs/guides/server-startup-ownership.md) for
workspace lease and occupied-port behavior.

The TUI starts a local server when nothing answers the port (unless
`--no-auto-start` is passed). Closing the TUI with `Ctrl+Q` leaves an
externally started server (`masc start` / `masc setup`) running so Keepers can
continue working, while a server auto-started and owned by that TUI session is
stopped on exit (`/restart` preserves an owned server). To stop a Keeper on a
persistent server before closing the UI, use `masc_keeper_down`.

## Limits

- **The dashboard is experimental.** Some controls are available only in the [TUI](docs/TUI-GUIDE.md).
- **Local and trusted.** Tool approvals and sandboxes constrain specific actions;
  they do not make unattended operation safe in every situation. Loopback defaults
  are not a remote deployment policy.
- **Concurrent edits can conflict.** Shared claims and records do not serialize
  writes to a repository. Isolate concurrent changes with separate worktrees.
- **Provider fallback is not server failover.** One process holds a workspace;
  clustering and service availability guarantees are not promised.
- **Backend support varies.** Check the [sandbox guide](docs/INSTALL.md) before
  choosing a microVM or SSH backend. Tools and credentials must exist where used.
- **Continuity needs evidence.** A successful install or turn does not prove
  hours of uninterrupted collaboration. See the [roadmap](docs/RELIABLE-CHANGE-ROADMAP.md)
  and [release evidence requirements](docs/RELEASE-EVIDENCE.md).

## Documentation

| I want to… | Read |
|---|---|
| Install, upgrade or recover a workspace | [Installation](docs/INSTALL.md) |
| Sign in to the dashboard, the TUI or an MCP client | [Signing in](docs/guides/sign-in.md) |
| Let people sign in and run Keepers on their own subscriptions | [Account server setup](docs/guides/account-server-setup.md) · [Invitations](docs/guides/account-server-invitations.md) · [MCP of a person](docs/guides/account-server-mcp.md) |
| Learn the terminal interface | [TUI guide](docs/TUI-GUIDE.md) |
| Connect my own agent | [MCP templates](docs/MCP-TEMPLATE.md) |
| Listen to a station or route script reviews | [Radio guide](addons/radio/README.md#listen-without-opening-a-provider-for-each-song) · [한국어 라디오 설명서](addons/radio/README.ko.md) |
| Configure and operate Keepers | [Keeper manual](docs/KEEPER-USER-MANUAL.md) · [File model](docs/KEEPER-FILE-MODEL.md) |
| Route events | [Patchbay examples (Korean)](docs/guides/patchbay-walkthrough.md) · [Webhooks](docs/guides/lane-webhooks.md) |
| Connect external services | [Keeper identity](docs/KEEPER-IDENTITY-MANUAL.md) |
| Add procedures and skills | [Skills](docs/SKILLS.md) |
| Understand runtime settings and prompts | [Configuration](docs/spec/14-configuration.md) · [Environment](docs/ENV-CONTRACT.md) · [Prompt map](docs/PROMPT-MAP.md) |
| Explore architecture specs | [Specifications](docs/spec/SPEC-INDEX.md) |
| Find research, evidence, reports and run output | [Storage guide](docs/guides/WORKSPACE-STORAGE.md) |
| Follow repository review and CI rules | [Source review & CI](docs/CI-REVIEW-WORKFLOW.md) · [Agent instructions](AGENTS.md) |

## License

[MIT](LICENSE). Bundled fonts and adapted material have their own
[third-party notices](THIRD-PARTY-LICENSES.md).
