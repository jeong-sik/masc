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
persistent agent with conversation history, instructions, a model order, and a
sandbox. You wire workflows in **Patchbay** the way you patch a modular
synthesizer: an event is an output jack, a Keeper or Keeper group is an input
jack, and the cable between them decides who wakes and when. What a Keeper
produces becomes another output, so chaining the next step is one more cable.

<p align="center">
  <img src="docs/assets/patchbay-flow.svg" width="960" alt="Patchbay diagram. Events on the left are outputs: a webhook, a schedule tick, a tool failure and a submitted Task. Cables carry them into a Keeper's inbox with the wake values now, at_tick or carry, or into one member of a responder group and of a reviewer group. The Keepers' turns produce results on the right: a Task submitted with evidence, a new Board post and the end of the turn. A dashed line returns from the results to the events, because results can be patched again.">
</p>

Suppose a build fails overnight. A signed webhook wakes the Keeper that
investigates failures. When it submits a fix, the Task routes to a reviewer who
is not the author. Open **Lanes** in the morning, follow the signal to that
Keeper's chat, then open **Work** to inspect what it submitted and who verified
it. For routine updates, leave a note for the next turn without waking anyone.

## Why MASC?

- **Wire the workflow once.** Patch webhooks, tool failures, and Task
  submissions to one Keeper or to one member of a group. Schedules wake their
  assigned Keeper. Each cable chooses when to deliver.
- **Pick up where you left off.** Keepers, people, and external MCP clients work
  from the same Tasks, Board discussions, Wiki pages, and published artifacts.
  Reopen any turn to inspect what the Keeper knew and which tools it ran.
- **Configure each model once.** List Claude, GPT, and GLM in one order. Every
  connected subscription and API key answers in turn, and the
  [Models](#models) screen shows which model is active and when resting accounts
  return. Inside Patchbay, you can also run multi-model panel deliberation
  (`panel` + judge) on a single question.
- **Verify the result.** Keepers submit Tasks with evidence for independent
  verification. Shared Goals declare an explicit success criterion, verification
  pass, and final human confirmation.

This is a personal, opinionated tool shaped around a keyboard-driven terminal, a
modular patchbay, and traceable decisions backed by recorded work.

> **Pre-1.0.** Designed for a trusted local workspace. This page describes
> `main`. Check your installed release tag and the [limits](#limits) before
> running unattended.

## Patchbay

Think of a Eurorack patch cable: connect an event output to the input that
should react. Open **Lanes → Workflows** and switch to **Patchbay**, pick two
ports, preview the route, and save. Check the list view for recent signals, and
open a cable's pass history to inspect whether each event was delivered or why
it was held.

<p align="center">
  <img src="docs/assets/patchbay-practice-example.png" width="800" alt="Patchbay practice mode showing the completed example. A cable runs from the Task-created output of the default events to one member of the builders group. A second cable runs from the builders group's Task-submitted output to one member of the reviewer group.">
</p>

Practice mode saves nothing and wakes no Keeper. In the example above, a new
Task routes to one builder; when that builder submits, the Task routes to a
reviewer who is not the author. Open **Lanes → Workflows → Practice** (or visit
`#/lanes?view=patchbay&practice=example`) to try it interactively.

| Output | Input | Result |
| --- | --- | --- |
| A [Radio script](addons/radio/README.md) submission | Dedicated reviewer or rotation group | Return revision notes to the author and schedule approved speech with its track. |
| A signed [Webhook Add-on](docs/guides/lane-webhooks.md) event | Keeper inbox | Wake the Keeper immediately or carry context into its next turn. |
| A Task submitted by the builders group | One member of a reviewer group, idle members first | Hand off review while excluding the author. |
| A [tool failure](docs/examples/patches/02-tool-failure-tapout-and-carry.toml) | One member of a responder group | Wake an idle responder, or queue on one member when all are busy. |
| A schedule tick with `delivery = "patchbay"` | Inbox of the scheduled Keeper | Route recurring schedules through a visible cable. |
| A Task submission or panel deliberation result | Webhook Add-on's `send` action | Deliver the outcome to an operator-configured HTTPS endpoint. |

For a Keeper input, `now` requests an immediate turn, `at_tick` waits for the
next scheduled tick, and `carry` adds context to the next turn without
scheduling one. Event hooks observe what happened; a tool output never forces a
Keeper to invoke that tool. [Routing examples and supported events (Korean)](docs/guides/patchbay-walkthrough.md).

The server template tab (`practice=it-studio`) previews the shipped IT preset,
`preset-it-studio`, adding branches and conditions: a submitted Task routes to a
code reviewer, rejected verdicts return to the author, and approved Tasks reach
the deploy group only when a Keeper in that group is idle.

<p align="center">
  <img src="docs/assets/patchbay-practice-it-studio.png" width="800" alt="Patchbay practice mode showing the IT template. The app builders group sends submitted Tasks to one member of the code review group. A verdict branch splits approved and change-requested results: changes return to the original author, approvals pass a condition that opens when the deploy group has an idle Keeper, then reach one member of the deploy group.">
</p>

**What happens on a retry?** In an isolated MASC 0.83.60 workspace, sending the
same signed webhook **10 times** produced **one event ID**: nine retries
returned `already_retained`, and altering the payload under the same ID returned
HTTP 409. This verifies receipt deduplication only; no model ran.
[Repeat the check](docs/guides/lane-webhooks.md#check-a-retry).

<a id="how-the-workspace-fits-together"></a>

## Dashboard

[Install MASC](#start-here), then open the dashboard on the workspace host. If
the server is not running yet, start it in a separate terminal with
`masc start --base-path /path/to/your/workspace`.

```sh
masc dashboard --base-path /path/to/your/workspace
```

The command signs you in as the local operator. If the browser does not open
automatically, open the single-use link printed in the terminal within two
minutes.

| I want to… | Open |
| --- | --- |
| See who is working and trace Patchbay signals | **Lanes → Workflows** |
| Connect an external worker or inspect Add-on inputs and outputs | **Lanes → Add-ons** |
| Answer pending approvals/questions, manage Tasks, or track Goals | **Work → Inbox, Tasks, or Goals** |
| Chat with a Keeper, inspect its memory, or edit its configuration | **Keepers → Chat, Memory, or Settings** |
| Browse discussions, Wiki pages, or [published artifacts](docs/design/report-artifacts.md#user-flow) | **Knowledge → Board, Wiki, or Artifacts** |
| [Export a shared draft to HWPX (Korean guide)](docs/guides/draft-hwpx-export.ko.md) | **Knowledge → Artifacts → 공동 편집 (Draft) → 내보내기 (Export) → HWPX** |
| Check fleet pulse, usage and quotas, tools, or sandboxes and logs | **Observability → Pulse, Usage & Quotas, Tools, or Infra** |
| Connect model accounts and arrange model orders | **Models** |
| Edit workspace defaults and tracked repositories | **Settings → Git repositories** |
| Manage personal model connections and access tokens | **Account** |
| [Change the theme or share a palette](#themes-and-palettes) | **Theme** in the top bar |

Press **⌘K** or **Ctrl+K** to jump to any screen.

### Themes and palettes

Open **Theme** (the palette icon) in the top bar. Your browser remembers
your choice. You can keep **Still landscape** on the dashboard and use
**Chat picture → Midnight Lodge** to look into a failed Keeper turn.
Choose **Dashboard theme** in that chat to follow the dashboard again.

<p align="center">
  <img src="dashboard/src/styles/looks/quiet/panorama.svg" width="32%" alt="Still landscape, sunrise over misty green hills">
  <img src="dashboard/src/styles/looks/dusk/panorama.svg" width="32%" alt="Afterglow, a crescent moon above a lake at dusk">
  <img src="dashboard/src/assets/illustrations/lodge.svg" width="32%" alt="Midnight Lodge, red curtains framing a cabin in the woods">
</p>

Each picture gives you a different bookmark in a workspace Keeper chat.
The button appears only when the chat shows a matching entry. Select it
to jump there without losing your draft.

- **Still landscape** takes you to the last message from you or the Keeper.
- **Afterglow** finds a pending or streaming reply.
- **Midnight Lodge** finds the latest error, retry, or interrupted connection.

To keep the artwork and change the colors, open **Theme → My palettes → Create palette**.
Give it a name and a unique ID, choose a base theme, and preview the background,
panel, text, accent, and button colors.

- **Save and apply** keeps the palette in this browser.
- **Download JSON** lets you share it without changing your theme. The recipient
  opens the file under **My palettes → Import palette**.
- **Download schema** gives you the [file format and examples](dashboard/CSS-ARCHITECTURE.md#palette-files) for your editor.

**Building a plug-in?** Shared cards and buttons follow the theme automatically.
For custom elements and HTML previews, see the [plug-in styling guide](dashboard/CSS-ARCHITECTURE.md#styling-a-plug-in).

## Models

Model routing is built from three concepts:

| Concept | Meaning |
| --- | --- |
| **Account** | A credential or local endpoint that serves calls: a CLI login, an API key, or a local model server. |
| **Model** | A model name paired with its reasoning effort and context window. |
| **Order** | The sequence of models a Keeper tries from first to last. New Keepers follow the default order. |

<p align="center">
  <img src="docs/assets/models-screen.png" width="960" alt="The Models screen of the dashboard in a made-up workspace. On the left are four orders: main, review, quick and last-resort. In main, claude-opus-5-5 and glm-5.4 are resting and say when they are back, and gpt-6.2-sol is marked as called now. The line on top says that two places need you. On the right are the accounts of Claude Code, Codex, GLM Coding Plan, OpenRouter and Studio box. One Codex account needs a login, and the OpenRouter account needs another key.">
</p>

An order listing Claude Opus, then GPT, then GLM tries every connected Claude
account before moving to Codex, and every Codex account before GLM. You declare
each model once regardless of how many accounts back it.

- **Auto-discover local logins and keys.** `masc setup` detects CLI logins and
  API keys already on your machine, connects them together, and verifies each
  account with a short probe. The **Models** screen also connects seven CLI
  subscriptions (Claude Code, Codex, Kimi Code, Muse Code, Antigravity, Grok
  Build, Mistral Vibe), API-key providers, Ollama, and custom OpenAI-compatible
  servers.
- **Live routing visibility.** The summary line shows how many Keepers currently
  have an available model, and how many places need you. The links beside that
  number, or `f` in the terminal, take you to where you fix them. Each order
  highlights its active step, resting accounts show when their quota resets, and
  accounts needing re-login, a key, or billing action state why.
- **Change many at once.** Set the models of every Keeper, replace a model
  everywhere, or remove the orders nobody uses. The dashboard has a button for
  each. In the terminal they are `*`, `e`, and `d` on the line of unused orders.
  Each is one save, and one undo takes it back.
- **Validation before save.** Steps with no backing account, unknown context
  size, or unsupported reasoning effort are flagged inline before saving.
- **Undo, step by step.** Saves apply immediately. **Undo** takes back one save
  after the other, and **Redo** applies them again. Disconnecting an account
  cannot be undone and prompts before proceeding.
- **One source of truth.** The Dashboard **Models** screen, TUI (`Ctrl+L`), and
  `masc setup` all read and write `runtime.toml`. For automation, the low-level
  `masc models` plumbing CLI reads and writes JSON on stdin/stdout (and
  `masc models check-default` prints plain text).

Measured on 28 December 2026 by a script that works both screens of a running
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
| Add a model with its context and effort | 11 presses, 2 fields | 4 presses, 1 field | 3 presses, 1 field |
| Have every Keeper try A, then B, then C | 11 presses, 5 fields | 6 presses | 5 presses, 3 fields |
| Move one Keeper to another order | 6 presses | 3 presses | 4 presses, 1 field |
| See why a Keeper answers with this model | 9 presses, 2 fields | 2 presses | 2 presses, 1 field |
| See which accounts rest and until when | 7 presses | 1 press | 2 presses |
| Replace a model everywhere | 68 lines by hand | 5 presses | 5 presses, 2 fields |

On both screens the model, its effort and its context are one line: `sol high 200k`.
`/` finds an order, a model, an account or an internal job by its name.

MASC follows the exact order you declare rather than picking models by price or
benchmarks. New workspaces cap context at 400,000 tokens by default, adjustable
on the **Models** screen.

## Start here

### Install

MASC supports Apple Silicon Macs (macOS 26 or later) and Linux (`x86_64` and
`ARM64`). The [binary release](https://github.com/jeong-sik/masc/releases/latest)
bundles the server, TUI, dashboard, Add-on launcher, and browser worker.
[Install the Webhook Add-on](docs/guides/lane-webhooks.md#install-the-webhook-lane)
separately if you need inbound or outbound webhooks. Keepers require a model
connection and a supported sandbox. See
[platforms and prerequisites](docs/INSTALL.md#platforms-and-prerequisites).

```bash
curl -fsSL https://github.com/jeong-sik/masc/releases/latest/download/install.sh \
  -o ~/masc-install.sh &&
bash ~/masc-install.sh
```

The installer verifies `SHA256SUMS` and launches the setup wizard. Add the
install directory (default `~/.local/bin`) to `PATH`. To inspect the installer
before running it, download it first and review `~/masc-install.sh`.

### Meet your first Keeper

1. Run `masc setup` if the wizard did not open automatically. It pre-selects
   detected CLI logins and API keys and lists local model servers (press Space
   to select a local server, Enter to connect). Setup verifies each connected
   account with a short probe. With no login or key yet, choose **Later, on the
   Models screen**: setup finishes and opens that screen.
2. Choose a sandbox. Setup prepares the image, starts the workspace server, and
   opens the [dashboard](#dashboard) on [Patchbay](#patchbay).
3. In the empty Keeper slot on Patchbay, click **+ Keeper 만들기**. Name the Keeper
   `scout`. In **개별 지시문** (instructions), enter “Complete the requested work
   and report the result with supporting evidence.” This field is required.
4. Choose the execution environment you prepared. For Docker, select the `base`
   image. For a first conversation, try **언제 일하나 → 부르면 답하기** (Answers
   when called). Click **만들기** to create the Keeper.
5. Open `scout` under **Keepers** and ask it to list its sandbox directory.
   Ask it to post a task idea to the Board and check **Knowledge → Board** for
   the post. To give it work when an event arrives, connect the event output
   to the Keeper's input on Patchbay.

If setup stalls, run `masc doctor --base-path /path/to/your/workspace`. See
[your first Keeper](docs/INSTALL.md#your-first-keeper-on-the-patchbay),
[voice on macOS](docs/INSTALL.md#talking-to-a-keeper-by-voice-macos), and
[Keepers and configuration](#keepers-and-configuration).

<details>
<summary>Building from source</summary>

### From source

Install Git, opam, a native C toolchain, Python 3, Node.js 22.18 or later (22.x
or 24.x), Corepack, and the native libraries first:

- Debian/Ubuntu: `pkg-config m4 libgmp-dev libssl-dev libzstd-dev
  libsqlite3-dev libpq-dev libev-dev libffi-dev zlib1g-dev libncurses-dev`.
- macOS (Homebrew): install the Xcode Command Line Tools with
  `xcode-select --install` if needed, then run:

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

The dashboard build below is required for browser access from a source checkout.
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

`--no-install` prevents opam from solving dependencies before the pin script
registers packages outside opam-repository. The compiler version is pinned in
`dune-project`, and `--locked` uses the exact dependency versions in
`masc.opam.locked`. Dune builds `_build/default/bin/main_eio.exe` (server and
CLI) and `_build/default/bin/masc_tui.exe` (TUI). Because `masc` looks for
`masc-tui` beside itself or on `PATH`, symlink both into `~/.local/bin`:

```bash
mkdir -p ~/.local/bin
ln -sf "$PWD/_build/default/bin/main_eio.exe" ~/.local/bin/masc
ln -sf "$PWD/_build/default/bin/masc_tui.exe" ~/.local/bin/masc-tui
```

Alternatively, `scripts/install-local-build.sh` builds and installs `masc`,
`masc-tui`, the deployment preflight tools, the matching dashboard bundle
(`~/.local/bin/assets/dashboard`), and the Add-on binaries in one step. Run it
in a shell where `eval "$(opam env)"` is active. When `masc.opam.locked`
changes, rerun `opam install ./masc.opam --deps-only --locked` first.

```bash
scripts/install-local-build.sh --base-path "$HOME/MASC"
"$HOME/.local/bin/masc" setup --base-path "$HOME/MASC"
```

On a clean `main` in the primary checkout, the installer builds the starting
commit in `.worktrees/deploy`. Pulling new commits during the build leaves its
inputs unchanged. Other branches and checkouts with local edits build in
place. To select a specific commit, use `--from`:

```bash
git fetch origin main && scripts/install-local-build.sh --from origin/main
```

For a new source install, choose Docker in setup. To use Apple Container, first
[build and install the Linux ARM64 guest shim from the same checkout](docs/MICROVM-REMOTE-RUNBOOK.md#shim-받기).
Routine local installs validate `runtime.toml` but do not scan stored history or
restart a running server. For storage-format changes, run the candidate build's
audit first; see [stored-state deployment checks](docs/guides/DURABLE-STORE-HARD-CUT.md).

Pass `--no-browser-addon` to `install-local-build.sh` to skip building and
configuring the browser Lane Add-on (`masc-native-addon-launcher`,
`masc-browser-addon-worker`, `masc-addon-worker`). See
[Browser Add-on setup](addons/browser/README.md).

`./quickstart.sh` seeds a workspace under `~/masc-quickstart`, starts the
server, and writes an MCP bearer token to `.masc/config/mcp-client.env` without
starting any Keepers (`--team classic` seeds a starter team using the default
order).

To rebuild and gracefully restart running source TUI sessions:

```bash
bash scripts/tui-graceful-restart.sh --dry-run
DUNE_ROOT="$PWD" bash scripts/tui-graceful-restart.sh --build --base-path /path/to/your/workspace
```

The script builds before sending `SIGTERM`, verifies the old TUI's
`exit: normal` log, and starts the new binary. Pass extra TUI flags after `--`
(for example `-- --port 8935`). See
[the TUI troubleshooting guide](docs/TUI-GUIDE.md#troubleshooting).

</details>

## Terminal UI

Run `masc` in an interactive terminal. Press `1`–`6` to switch workspaces,
`Enter` to drill into details, `c` on a Keeper to chat, `Ctrl+L` to open Models,
and `?` for context-sensitive keys. See the [TUI guide](docs/TUI-GUIDE.md) and
[approval queue](docs/TUI-GUIDE.md#approvals).

## MCP client setup

Connect an external agent to the same workspace by issuing a personal access
token (PAT) and printing the client config:

```bash
masc mcp-config --client codex           # block for ~/.codex/config.toml
masc mcp-config --client claude-desktop  # entry for claude_desktop_config.json
masc mcp-config --client env             # shell exports for any other client
```

The command saves the PAT to `.masc/auth/local-operator.pat` (mode `0600`) and
prints the configuration without modifying your client files. Tokens expire
after 90 days unless you pass `--expiring` (24 hours), `--expiry-hours N` or
`--no-expiry`. Each run issues another token and the earlier ones keep working;
`--replace` revokes those of the same name. List and revoke tokens anytime with
`masc auth pat list` and `masc auth pat revoke PAT_ID`, or in
**Account → Access Tokens**.

<details>
<summary>Claude Code configuration and connection checks</summary>

Run `masc mcp-config --client env`, export `MASC_TOKEN` in the shell that starts
Claude Code, and add this to `.mcp.json`:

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

Pass `--base-path /path/to/your/workspace` or `--port` if your server uses a
different workspace or port. Requests to `http://127.0.0.1:8935/mcp` without a
valid token receive `401`. The Claude Desktop bridge uses `npx mcp-remote` and
requires Node.js/npm.

See [MCP templates (Korean)](docs/MCP-TEMPLATE.md) for other clients and
connection probes, and [Signing in](docs/guides/sign-in.md) for all sign-in
paths.

</details>

## Keepers and configuration

The native OCaml server runs locally and stores configuration and state under
`<base-path>/.masc/`.

Each Keeper's instructions and operational settings live in
`.masc/config/keepers/<name>.toml`. Model accounts and orders live in
`.masc/config/runtime.toml`. Create your first Keeper in Patchbay or see
`masc keeper-create --help` for the command line options. The command starts
a new Keeper immediately. By default, an existing name updates that Keeper's
settings, including its sandbox and network mode. Add `--create-only` to
refuse an existing name. This also works with `masc keeper-create --create-only --edit`.

<details>
<summary>Activation, groups, sandbox access and configuration files</summary>

`manual` activation stays stopped until started explicitly, `on_demand` wakes
only on incoming messages, mentions, events, or schedules, and `autonomous`
also runs periodic turns. Optional `group` under `[keeper]` references a group
file (`config/groups/<id>.toml`) used to group Keepers across **Keepers**,
**Observability → Pulse**, and **Observability → Usage & Quotas** (and TUI
`1 Pulse`, `4 Keepers`, `5 Runtime`). Board routing is configured separately via
`mention_targets` (direct mentions) and `board_interests` (unaddressed topic
relevance).

| Location under `<base-path>/.masc/` | Purpose |
|---|---|
| `config/runtime.toml` | Model accounts, orders, internal jobs, and TUI settings |
| `config/keepers/<name>.toml` | Keeper instructions, optional `group`, activation, sandbox, and tool settings |
| `config/sandbox-image-builds.toml` | Promoted local sandbox builds managed by `masc sandbox-image` |
| `config/repositories.toml` | Repositories configured under **Settings → Git repositories** |
| `skills/<name>/SKILL.md` | Reusable instruction skills loaded by name |
| `wiki/` | Shared workspace Wiki pages (`index.md`, `log.md`, and topic pages) |

Keepers execute inside Docker, a supported microVM backend, or a configured
remote SSH endpoint with explicit network policy (`none`, `inherit`, or
`policy`). New sandbox workspaces start empty; repositories registered in
Settings are not mounted automatically. See the
[Keeper playground](docs/KEEPER-USER-MANUAL.md#the-work-surface-playground),
[Keeper manual](docs/KEEPER-USER-MANUAL.md), and
[file contract](docs/KEEPER-FILE-MODEL.md).

`--base-path` names the directory **containing** `.masc/`. To verify which
workspace a running server owns:

```bash
curl -fsS -H "Authorization: Bearer $MASC_TOKEN" http://127.0.0.1:8935/health \
  | jq '.paths | {effective_base_path, effective_masc_root, roots_diverge}'
```

Apart from authored configuration and skills, `.masc/` is runtime-owned. Use
MASC tools or APIs to modify tasks, records, and approval state.

</details>

## Run

| Command | Purpose |
|---|---|
| `masc` | Open the TUI on a terminal, or run the server when noninteractive |
| `masc setup --base-path <dir>` | Configure a workspace, start its server, and open Patchbay |
| `masc start --base-path <dir>` | Run the server explicitly |
| `masc-tui --base-path <dir>` | Open the TUI explicitly |
| `masc dashboard --base-path <dir>` | Open the browser dashboard on this machine, signed in |
| `masc doctor --base-path <dir>` | Read-only check of workspace, model, and sandbox readiness |
| `masc browser-lane-setup` | Configure the browser lane (`addon` or `ego`) |
| `masc web-search-setup --base-path <dir>` | Inspect or configure workspace web search (`searxng`, `zai`, etc.) |
| `masc --help` | List commands; pass `<command> --help` for details |

See [server startup ownership](docs/guides/server-startup-ownership.md) for
workspace lease and occupied-port behavior.

The TUI starts a local server when nothing answers the port unless
`--no-auto-start` is passed. Quitting with `Ctrl+Q` leaves an externally started
server (`masc start` / `masc setup`) running, while a server auto-started by the
TUI stops on exit (`/restart` keeps it running). Stop an individual Keeper on a
persistent server with `masc_keeper_down`.

## Limits

- **The dashboard is experimental.** Some controls are available only in the
  [TUI](docs/TUI-GUIDE.md).
- **Local and trusted.** Tool approvals and sandboxes constrain specific
  actions, but do not make unattended operation safe in every situation.
  Loopback defaults are not a remote deployment policy.
- **Concurrent edits can conflict.** Shared claims and records do not serialize
  Git writes. Isolate concurrent changes with separate worktrees.
- **Provider fallback is not server failover.** One process holds a workspace;
  clustering and high-availability failover are not provided.
- **Backend support varies.** Check the [installation guide](docs/INSTALL.md)
  before choosing a microVM or SSH backend. Tools and credentials must exist in
  the target environment.
- **Continuity needs evidence.** A single successful install or turn does not
  prove unattended long-running reliability. See
  [release evidence requirements](docs/RELEASE-EVIDENCE.md).

## Documentation

| I want to… | Read |
|---|---|
| Install, upgrade, or recover a workspace | [Installation](docs/INSTALL.md) |
| Sign in to the dashboard, TUI, or an MCP client | [Signing in](docs/guides/sign-in.md) |
| Customize the dashboard or terminal | [Dashboard themes (Korean)](dashboard/docs/themes.md) · [Adding a picture](dashboard/CSS-ARCHITECTURE.md#adding-a-picture) · [TUI themes](docs/TUI-THEMES.md) |
| Run multi-account workspaces with personal subscriptions | [Account server setup](docs/guides/account-server-setup.md) · [Invitations](docs/guides/account-server-invitations.md) · [MCP of a person](docs/guides/account-server-mcp.md) |
| Learn the terminal interface | [TUI guide](docs/TUI-GUIDE.md) |
| Connect external MCP clients | [MCP templates (Korean)](docs/MCP-TEMPLATE.md) |
| Listen to a Radio station or route script reviews | [Radio guide](addons/radio/README.md#listen-without-opening-a-provider-for-each-song) |
| Configure and operate Keepers | [Keeper manual](docs/KEEPER-USER-MANUAL.md) · [File model](docs/KEEPER-FILE-MODEL.md) |
| Wire Patchbay events and webhooks | [Patchbay examples (Korean)](docs/guides/patchbay-walkthrough.md) · [Webhooks](docs/guides/lane-webhooks.md) |
| Connect external services (OAuth / MCP) | [Keeper identity](docs/KEEPER-IDENTITY-MANUAL.md) |
| Author skills and procedures | [Skills](docs/SKILLS.md) |
| Understand runtime settings and prompts | [Configuration](docs/spec/14-configuration.md) · [Environment](docs/ENV-CONTRACT.md) · [Prompt map](docs/PROMPT-MAP.md) |
| Explore architecture specs | [Specifications](docs/spec/SPEC-INDEX.md) |
| Organize research, evidence, and reports | [Workspace storage guide](docs/guides/WORKSPACE-STORAGE.md) |
| Follow repository review and CI rules | [Source review & CI](docs/CI-REVIEW-WORKFLOW.md) · [Agent instructions](AGENTS.md) |

## License

[MIT](LICENSE). Bundled fonts and adapted material carry their own
[third-party notices](THIRD-PARTY-LICENSES.md).
