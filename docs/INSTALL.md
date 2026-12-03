# Install, use and upgrade MASC

[한국어](INSTALL.ko.md)

## Quick start

Download the latest installer, then execute it only after the download succeeds.

```bash
curl -fsSL https://github.com/jeong-sik/masc/releases/latest/download/install.sh \
  -o /tmp/masc-install.sh && bash /tmp/masc-install.sh
```

The installer asks where to keep the workspace. If setup does not open after
installation, run the installed command to configure the model and sandbox.
This is the default install location; use your chosen directory if you changed
`--prefix`.

```bash
"$HOME/.local/bin/masc" setup
```

Claude Code and Codex appear when their CLI is on `PATH` or where its official
installer puts it (`~/.local/bin`, or `CODEX_INSTALL_DIR` for Codex), so a
terminal that has not picked up the installer's PATH change still finds them.
`masc runtime-client-path --client claude-code` prints what setup and the
runtime will use. A failed connection
check can offer sign-in without losing the selection. Setup offers installation
and startup actions for missing sandbox prerequisites, including verified
package installation for Apple Container and Docker Desktop on macOS.

If you accepted the shell PATH prompt, a new terminal can find `masc`. If you
skipped it or installed noninteractively, add the installation directory yourself.
For the default prefix use `export PATH="$HOME/.local/bin:$PATH"`; substitute your
chosen directory when using `--prefix`.

To read the script before running it:

```bash
curl -fsSL https://github.com/jeong-sik/masc/releases/latest/download/install.sh \
  -o /tmp/masc-install.sh &&
less /tmp/masc-install.sh && # q to exit
bash /tmp/masc-install.sh
```

Downloading first lets you inspect the script and ensures a failed download
does not execute a partial installer.

The rest of this document is reference material: what is installed, how to choose
a model, how the sandboxes differ, and how to upgrade or uninstall. Check tag
and asset availability on
[GitHub Releases](https://github.com/jeong-sik/masc/releases). Multi-selection
requires 0.35.2 or later.

## First-install sequence

On an Apple Silicon Mac, follow the release from download to the first Keeper turn.

| Tick | What happens | What can stop progress |
|---|---|---|
| N | Download the installer with `curl` and run it with Bash. A terminal install suggests `~/MASC` for a new workspace. Executables go in `~/.local/bin` by default, and workspace state goes in the selected directory's `.masc`. A Rosetta shell still selects the Apple Silicon asset. | Network access, write permissions, or a Mac outside the Apple Silicon and macOS 15 minimum. |
| N+1 | Resolve the release tag, read `SHA256SUMS`, and verify the bundled runtime archive. Run the bundled Python for the rest of the install. | Missing or mismatched checksums, archive extraction, or Python startup. This path needs no Homebrew, Xcode command-line tools, system Python, opam, OCaml, or Node.js. |
| N+2 | Verify and stage the server, TUI, companion executables, and dashboard. Check the workspace, seed configuration and the manual-start Keeper `imp`, then check `masc --version` and commit the installation. | Missing release assets, unreadable existing state, or a failed configuration write or executable check. |
| N+3 | In `masc setup`, select a model connection and check its response and tool call. Use a supported CLI login, API access, or a reachable local model server. | Authentication, usage limits, or a connection or tool-call failure. Choosing to finish later keeps the installed files. |
| N+4 | Check the sandbox service and prepare its image. Start or connect to the workspace server, establish local operator access, apply the model settings, start `imp`, and open the TUI. | A stopped Docker engine, Apple Container requirements, a failed image build, or an occupied port. |
| N+5 | In Keeper chat, confirm a reply, the output of `pwd` and `ls`, and a Board post and Task that you can find in the workspace. | A rejected tool call or a pending approval can hold up the first request. Check completion verification, model fallback, and continuity after a restart through their own workflows. |

## Platforms and prerequisites

| OS / CPU | Release asset suffix | Verified on |
|---|---|---|
| Linux x86-64 | `linux-x64` | Ubuntu 24.04 runner + fresh Ubuntu 24.04 container |
| Linux ARM64 | `linux-arm64` | Ubuntu 24.04 ARM runner + fresh Ubuntu 24.04 container |
| macOS 15 or later, Apple Silicon | `macos-arm64` | macOS 15 ARM runner |

Intel Macs are unsupported. Check the successful release candidate run and
the published assets for the version you plan to install.

The Linux binaries are built inside an Ubuntu 22.04 container, so they need
**glibc 2.35 or newer** — Ubuntu 22.04, Debian 12, RHEL 10 and anything later.
The release fails rather than publishing a binary that asks for more, so this
floor is checked and not merely intended (`scripts/check-glibc-floor.sh`). The
glibc floor is separate from the shared libraries listed below, which each
distribution still has to provide. RHEL 9 ships glibc 2.34 and is below the
floor. Alpine and other musl distributions require a different build.
Runner names follow the [official GitHub list](https://github.com/actions/runner-images).

The install script uses Bash, curl, tar, and `sha256sum` or `shasum`.
macOS includes its Python and shared-library runtime; Homebrew and a preinstalled
Python are not required. Linux x64 and ARM64 also include verified Python; the
system libraries below are still required.
OCaml/opam/Dune and Node.js/pnpm are **not needed for a binary install**.

Ubuntu 24.04:

```bash
sudo apt-get update
sudo apt-get install -y ca-certificates curl libffi8 libgmp10 libpq5 \
  libssl3t64 libzstd1 zlib1g libncurses6 libtinfo6
```

Ubuntu 22.04 and Debian 12 name the OpenSSL package `libssl3`, not `libssl3t64`:

```bash
sudo apt-get update
sudo apt-get install -y ca-certificates curl libffi8 libgmp10 libpq5 \
  libssl3 libzstd1 zlib1g libncurses6 libtinfo6
```

Apple Container requires Apple Silicon and macOS 26 or later. Setup checks
the selected sandbox service and offers actions for missing prerequisites.
On macOS it can verify and install official Apple Container and Docker Desktop
packages when you choose that action. Start the service and recheck it before
continuing.

If startup fails, use the executable path and raw stderr shown by the installer to diagnose it. A signal such as `SIGABRT` alone does not identify a missing library. `--force` refreshes the release files while preserving workspace configuration; it does not make an unsupported OS version compatible.

### PDF evidence inspection

Task and Goal verification can inspect PDF text and rendered pages when the MASC
host has Poppler's `pdftotext` and `pdftoppm`. Poppler is a host dependency; the
portable release archive does not include it.

Open `masc setup`, then choose **PDF document inspection** in **Prepare imp’s
workspace**. Setup shows whether both commands can start and offers an explicit
installation action. On macOS this uses an existing Homebrew installation
([`brew install poppler`](https://formulae.brew.sh/formula/poppler)); on Debian and
Ubuntu it uses `sudo apt-get` to install
[`poppler-utils`](https://packages.debian.org/stable/poppler-utils). Other Linux
distributions require installation through their own package manager. The default
MASC bootstrap does not install Homebrew or PDF tools automatically.

The same action is available without the setup screen:

```bash
masc prerequisite-actions pdf-tools                        # inspect tools and actions
masc prerequisite-actions pdf-tools --execute poppler_install
```

After installation, MASC runs both commands with `-v`. The result describes the
current process environment; it does not claim that a PDF has been inspected or
accepted. If MASC runs as a service, make the tools available on that service's
PATH before requesting PDF verification.

### Browser tools (ego lite)

The ego lite lane uses ego lite, which the portable release does not include.

```bash
masc prerequisite-actions ego-browser                       # state and actions
masc prerequisite-actions ego-browser --execute ego_lite_download
```

On macOS the action opens the ego lite download page. ego lite installs as an
app; its first-run onboarding links `ego-browser` into `~/.local/bin`. ego lite
has no Linux build.

The result says whether `ego-browser` answers `--version` in the current process
environment, and at which absolute path. The program runs with the same reduced
environment the PDF check uses. It does not edit `runtime.toml`: writing
`[browser.live.ego]` with `masc browser-lane-setup --mode ego` and restarting the
server are separate steps.

## Install

The quick start above covers a normal install. Name the workspace directly when
you do not want to be asked:

```bash
curl -fsSL https://github.com/jeong-sik/masc/releases/latest/download/install.sh \
  -o /tmp/masc-install.sh &&
bash /tmp/masc-install.sh --base-path "$HOME/masc-workspace"
```

To install one specific release instead of the latest one, take that tag's
installer and pin it. Set `TAG` to a tag listed on
[GitHub Releases](https://github.com/jeong-sik/masc/releases):

```bash
TAG=vX.Y.Z
curl -fsSL "https://github.com/jeong-sik/masc/releases/download/${TAG}/install.sh" \
  -o /tmp/masc-install.sh &&
bash /tmp/masc-install.sh --version "$TAG" --base-path "$HOME/masc-workspace"
```

Downloading a tag’s installer alone does not pin the installed version: pass
`--version "$TAG"` as above. Without `--version`, the installer resolves the
latest release. `main` documentation can describe changes that are not in that
release.

A new terminal finds `masc` if you accepted the shell PATH prompt. Otherwise,
add the installation directory yourself. For the default prefix, run
`export PATH="$HOME/.local/bin:$PATH"`; this command takes no installer options.

For a reinstall, append `--force` or `--wizard` to the `bash /tmp/masc-install.sh` command.

`--prefix` defaults to `$HOME/.local/bin`. A first install on a terminal asks
for the workspace path that will hold `.masc`. For a new workspace it
suggests `$HOME/MASC`, the same directory the setup journey suggests. If the
current directory already has a `.masc/config`, it suggests that workspace. An
explicit `--base-path` is used without asking, and a noninteractive run or
`--no-wizard` keeps the current directory. `.masc` is created under the given
base path. When an install on a terminal seeds the workspace configuration, it
records the workspace as the default that a later bare `masc` finds. A reinstall
that keeps an existing configuration leaves the recorded default as it is, and a
scripted install without a terminal records nothing, so a verification or CI
install does not change the machine's default. The install location and the working-data
location are independent. With an explicit `--version`, the release installer installs that
version's assets, and installer fixes are recorded in the release notes with
their source commit. The binary tag is not changed. A missing or mismatched
checksum stops the install.

`--no-wizard` skips model selection. `--provider <id>` selects a configured
provider for automation. The interactive wizard lets you select several
connections and models, then choose which imp should try first and the fallback
order. It stores environment variable names for API credentials, never their values.

## First-install wizard

Use **↑/↓ to move, Space to select several items, and Enter to continue**.
Single-choice screens use Enter. Typing filters the list, Esc clears the
filter, and Ctrl-C cancels. Terminals without cursor support show numbered
choices; enter `1,3` to select multiple items, or `q` to cancel.

The model list comes from your CLI cache, HTTP server, existing workspace
connections, and the installed catalog. Catalog suggestions are checked before
saving: every selected model must return a response and complete a harmless tool
call. On failure, retry, exclude that connection, choose again, or configure later.
Existing connections remain available when you add more models.

| Situation | Behaviour |
|---|---|
| First install on a terminal | Install the workspace, then run `masc setup` if setup did not open; configure model connections and sandbox before the first conversation |
| Piped input/automation, one usable source | Selects that source; reports a connectivity probe separately |
| Piped input/automation, no usable source or several | Automatic mode leaves selection pending; forced `--wizard` requires `--provider` |
| `--provider <id>` | Selects that configured provider, including in an existing workspace |
| `--no-wizard` | Skips model selection; cannot be combined with `--provider` |
| Regular upgrade with existing configuration | Preserves selections; use `--wizard` to choose again |

```bash
bash /tmp/masc-install.sh --version "$TAG" \
  --base-path "$HOME/masc-workspace" --wizard
```

`masc setup` checks the selected model again before preparing imp. A successful
model/tool check is not proof that Docker or the full Keeper sandbox is ready;
setup reports those stages separately. In scripted provider selection,
`MASC_INSTALL_NO_PING=1` skips the provider connectivity probe. It does not turn a
model into a verified connection. `--sandbox` is used with `--team` and does not
change existing Keeper configurations in bulk.

## Default installed contents

| Location | Contents / purpose |
|---|---|
| `<prefix>/masc` | HTTP/MCP server and the CLI for configuration, login, and Keeper management. Run on a terminal, it opens the TUI |
| `<prefix>/masc-tui` | Terminal UI for Keepers, chat, tasks, the board, approvals, and logs |
| `<prefix>/masc-deployment-preflight-helper` | Helper binary for the execution-environment preflight |
| `<prefix>/masc-check-runtime-deployment-preflight` | Script that runs the preflight |
| `<prefix>/.masc-releases/<receipt-hash>/` | Dashboard from the same commit as the server, the server executable, and the verification receipt |
| `<base-path>/.masc/config/` | Runtime configuration and the default configuration seed. The model catalog, tools, and prompts used in operation come from embedded assets; `AGENT_CORE_MODEL_CATALOG` can explicitly replace the whole model catalog (see below) |
| `<base-path>/.masc/microvm/shim/` | exec shim for Linux guests and its SHA256 sidecar. Can be skipped with `--no-guest-shim` |

### Replacing the model catalog

`AGENT_CORE_MODEL_CATALOG` points at a file that replaces the embedded catalog
whole. A replacement is not a patch: nothing from the embedded catalog is kept,
and nothing is derived from `runtime.toml` to fill a gap.

That second half is the one that stops a boot. With the embedded catalog the
server builds one exact-output target per runtime binding it finds in
`runtime.toml`; with a replacement file it builds none, and the lanes named in
`[runtime.exact_output_lanes.*]` resolve to nothing. The mandatory lanes then
fail to publish and the server exits with `exact-output resolver-and-lane
registry`.

A replacement file therefore has to declare its own `[[targets]]` rows, one per
slot any lane names. `packages/agent_core/models.toml` in the source tree has
none -- it is the provider and model half of the catalog -- so a copy of it is
not a working replacement on its own.

The **installed binary** provisions one `imp` with `activation_mode = "manual"` and the
built-in skills (including `browser-lanes`). That `imp` defaults to the Docker sandbox and is
started by hand once a model and an execution environment are ready. The
installer takes its configuration from the binary. The instructions are a starting point; edit them directly. Model weights,
model CLIs, API keys, Docker, Apple Container, SSH servers,
browsers/extensions, Slack/Discord accounts, and autostart services are not
installed. Detecting which execution environments are available does not
stand in for installing or authenticating them.

## Choosing a model connection

AWS Bedrock and GCP/Vertex connections are TODO items for a later release.
They are outside this installation and verification scope.

Select existing API providers, Claude Code, Codex, or local Ollama models.
Use **Add another server URL** for llama.cpp, vLLM, another OpenAI-compatible
server, or Ollama on another computer. Existing Antigravity connections remain
listed, but a runtime without a supported real verification adapter cannot pass
the interactive readiness check.

The wizard reads context windows from model metadata or the exact connection's
existing declaration. For a fresh Codex home, it reads the installed CLI's bundled
model catalog without authentication or a model call. API catalog suggestions
do not supply a Codex context limit; model availability is checked separately. For Ollama it reads the configured or running context and
loads only selected models when needed; it does not allocate the architectural
maximum. For a single-model llama.cpp server it can read the configured context
from `/props`. An unknown limit offers model selection again or an advanced field
for the documented server limit. No tool-support questionnaire is required.

Several models can be registered together. Choose the primary model and each
fallback in order. This order applies to the conversation lane; internal exact-output
helper lanes use the primary model. Other Keepers with explicit assignments keep
their assignments. Selecting the same connection again reuses it; changing its
model or connection settings creates a separate declaration.

The same binary validates a staged configuration and verifies every selected
connection before publishing. Validation or verification failure preserves the
existing files. Credentials use the selected shell, CLI account or private credential
store. Offered installation and sign-in actions run only when selected; model
weights are not downloaded automatically. **Configure later** defers model setup;
imp does not start automatically.

## First conversation with `imp`

Run `masc`. No `MASC_BASE_PATH` export is needed. With no saved workspace,
select the suggested `~/MASC` directory with Enter, or choose another location.
The directory is created only after you select it. Explicit `--base-path` and
existing environment configuration still take precedence over the saved default.

The setup journey then asks for model connections and a sandbox. You can select
several models and choose their fallback order. For Claude Code or Codex, a failed
connection check offers official sign-in and retry with the same selections.
Each selected model must complete an actual response and tool check before saving.

The sandbox screen shows service observations, missing prerequisites and advanced
choices. Choosing a service that is not ready opens the installation and startup
actions available for this computer; `masc prerequisite-actions <service>` lists
the same actions as JSON. A running service still needs image preparation and imp boot. The quick
path permits internet access for guest commands when choosing a new backend.
Selecting the currently configured backend preserves its network policy; Advanced
setup can explicitly change it. Disabling guest networking affects sandbox commands.
MASC model connections and WebFetch use separate server-side network controls.

Apple Container builds images in a VM that uses Rosetta unless its configuration
sets `[build] rosetta = false`. On a Mac without Rosetta the service still
answers, but every image build fails. Setup checks this and offers two choices:

- **Build images without Rosetta** writes `rosetta = false` under `[build]` in
  `~/.config/container/config.toml` (or `$XDG_CONFIG_HOME/container/config.toml`)
  and restarts the Apple Container service. Containers running in Apple
  Container stop during the restart. Builds then make arm64 images only, which
  is what MASC's sandbox image is.
- **Install Rosetta** runs `softwareupdate --install-rosetta`. It shows Apple's
  license and may ask for your password.

```bash
masc setup                     # reopen connection and sandbox selection
masc doctor                    # read-only preparation report
masc sandbox-catalog           # inspect host sandbox choices as JSON
masc runtime-client-path --client claude-code   # where an official client runs from, as JSON
```

Preparation uses the selected backend, validates it before saving the selection,
and starts or connects to the server for this workspace. It creates a local
operator credential and starts `imp`. Later, bare `masc` opens the workspace
whenever any Keeper has saved history, imp or not, without repeating model
selection; the UI observes its current server
and execution state separately. A persisted history does not prove that the
current account or sandbox is usable.

For automation, supply the workspace and selections explicitly. For example:

```bash
masc setup --base-path "$HOME/masc-workspace" --no-tui \
  --sandbox-profile docker --network-mode inherit
```

The prepared server stays running when you leave the setup journey. If another
workspace occupies the port, choose a free one with `--port 8936`. Model choices
survive sign-in/retry within the current wizard session. Choosing “Finish later”
preserves committed configuration; unverified selections have not been saved.

In the TUI, press `4` to open **Keepers**, select `imp` with `↑`/`↓` (`j`/`k`),
and press `c` to jump straight into chat (or `Enter` to dive and `i` to focus
the composer; `Esc` blurs the composer without quitting, and `Ctrl+Q` exits).
Send these requests one at a time:

- “Hello. Please reply so I can check our conversation.”
- “Create a Board post titled First conversation and show its id.”
- “Create a Task titled Explore my sandbox, with a description, and show its id.”
- “Run `pwd` and `ls` in your sandbox and show the directory listing.”
- “Use WebFetch to retrieve https://example.com now and report the HTTP status and title.”

Confirm the reply, persisted Board post (**3 Knowledge → Board**) and Task
(**2 Work → Tasks & Schedules**), and successful sandbox and web tool results.
This checks conversation and basic capabilities; Task completion is a separate
workflow. Web fetch does not require a search API key; web search needs its own
configured search provider, and `masc web-search-setup` shows which one is
missing. If a tool is waiting for approval, inspect its pending request in
**2 Work → Inbox** or on the bottom Approval Strip (`Y` / `N`, or `Alt+Y` /
`Alt+N` while typing). Do not interpret a pending request or a listening HTTP
server as successful model inference or tool execution.

To open the browser dashboard on the same computer, run
`masc dashboard --base-path "$HOME/masc-workspace"`. It opens the dashboard
already signed in. Other ways in, and the errors people meet, are in
[Signing in](guides/sign-in.md).

### Talking to `imp` by voice (macOS)

The setup journey asks **3 · Give imp a voice (optional)** between the model
connection and the sandbox. Speaking uses `say`, which every Mac has, so it
downloads nothing. Hearing is a second question and needs `whisper-cli`, a
1.6GB model file, and `sox` for the microphone; the journey offers all three.
Choosing **Stay text only** leaves the voice settings untouched.

Outside the journey, choose the voice from the list `say` prints. A name that
is not in that list is refused and nothing is written:

```bash
masc voice-local-setup --base-path "$HOME/masc-workspace" --list-voices
masc voice-local-setup --base-path "$HOME/masc-workspace" --voice "Yuna" \
  --model ~/.cache/whisper/ggml-large-v3-turbo.bin
masc voice-verify --base-path "$HOME/masc-workspace" --agent imp --audio utterance.wav
```

`voice-verify` synthesizes one sentence and transcribes the audio file, and says
`answered` or `refused` with the reason for each endpoint.

In the TUI, open `imp`'s chat (`4 Keepers` → select `imp` → `Enter`, or `Ctrl+G`).
Press `?` to view the dynamic keymap help:

| Key | What it does |
|---|---|
| `V` (unfocused) · `Ctrl+B` · `Alt+V` · `F8` · `/voice` | start/stop Push-to-Talk recording; transcribed text lands in the composer draft |
| `Enter` (composer focused) | send the draft to `imp` |
| `Esc` | blur composer / step back (never quits; press `Ctrl+B` or `V` to cancel active transcription) |

Transcribed speech lands in the focused composer draft so you can review or edit
it before pressing `Enter` to send (`[voice.stt] send_on_stop` is not currently
wired to auto-submit in TUI v2.6).

imp answers in text. It speaks only when it calls its voice tool, and the clip
is then attached to the chat line: the dashboard shows it as a player that you
start, and the TUI does not play it. Nothing plays on this computer while
`[voice.local_playback]` is absent.

[VOICE-RUNBOOK.md](VOICE-RUNBOOK.md) has the measured runs behind each step.

For an MCP-only server, use `masc start --base-path "$HOME/masc-workspace"` and follow the [client setup](../README.md#mcp-client-setup).

### Giving `imp` a browser and a GitHub login

After the sandbox, the setup journey asks **5 · Give imp tools (optional)**. It is
one checklist. The GitHub and Web search rows start marked; the ego lite
row, the z.ai row and the SearXNG row do not.
Nothing is installed or written until you confirm it. Unmark every row to continue without any of them (on a terminal
that shows numbers, type `0`).

- **GitHub.** If `gh` on this computer is logged in, the journey shows the
  account, the token's scopes and where the token lives, and asks whether `imp`
  may use that login. `imp` then pushes and opens pull requests as that account.
  It gets a copy of the token, so revoking or refreshing the token on this
  computer disconnects `imp`. Without a login, `masc keeper-github login` shows
  a one-time code for you to approve. This row runs after `masc setup`, because
  the login needs `imp` to exist.
- **Web search.** Runs `masc web-search-setup --base-path <workspace>`, which
  writes nothing. It prints each provider's state, the search order a call would
  use now, and the variable to export for a provider that has no key. A key is
  never created or stored: the server reads it from its own environment. The
  server `masc setup` starts gets this terminal's environment with
  `MASC_BASE_PATH` and `MASC_CONFIG_DIR` set to the workspace's, and a server
  that is already running keeps the one it has. After exporting a key where the
  server starts, run the command again. `masc web-search-setup --searxng-url
  <url>` is a different run: it writes `[web_search]` into `runtime.toml`.
  The next two rows are those writes, offered as choices.
- **z.ai web search (not marked).** Shown only when `ZAI_API_KEY` is set where the
  setup runs. The GLM models read the same variable. Confirming it runs
  `masc web-search-setup --provider zai`, which sets `web_search.provider = "zai"`
  and replaces a provider set there. z.ai is then tried first and the other
  providers follow in their usual order. If `web_search.provider_order` is set,
  it decides the order and the choice changes nothing. Each search spends the
  search allowance of that GLM Coding Plan. The key is not stored: the server
  reads it from its environment.
- **SearXNG (not marked).** It needs no key. SearXNG asks other search engines
  for its results, and they can refuse a server's requests, so it can answer
  with few or no results. On the arm64 Mac it was measured on (2026-10-14), one
  engine answered and two refused. masc starts SearXNG at the address
  `web_search.searxng_url` names, and keeps no address of its own. The row is
  shown only while Docker answers:
  - *The workspace names no address:* setup offers `http://127.0.0.1:8888`.
    Confirming the row saves it as `web_search.searxng_url` first. Then setup
    starts SearXNG there. If no `masc-searxng` container exists, setup pulls
    a pinned image (about 380 MB on disk), writes the settings under
    `~/.local/share/masc-searxng/` (under `$XDG_DATA_HOME` when that is set),
    and starts the container with `--restart unless-stopped`. If the container
    is stopped, setup runs `docker start` and writes nothing. If the container
    is running, setup uses it. Setup waits until a JSON search is answered. If
    the start fails, the address stays saved, and setup prints the command
    that removes it.
  - *The workspace names an address on this computer:* the row starts the
    container there and changes no setting. The address must be `http` on a
    `127.0.0.0/8` address with its port written out and no path, for example
    `http://127.0.0.1:9191`. The container is published on that address and
    port. An address that already answers needs no row.

  A container keeps the address it was created with. After you save another
  address, remove the old container with `docker rm -f masc-searxng`, and the
  row then offers a fresh one there.

  With its address saved, SearXNG is tried before the providers that need a
  key, and behind a provider named in `web_search.provider`. An explicit
  `web_search.provider_order` outranks both.

  Besides when Docker is not running, the row is not shown in these cases, and
  setup prints what it found:
  - A `masc-searxng` container is paused, restarting, or in a state Docker
    will not start from. Setup names the Docker command to run next
    (`docker unpause`, `docker logs` or `docker inspect`).
  - A `masc-searxng` container is running and does not answer at the saved
    address. Setup points to `docker logs`.
  - The saved address does not answer and is not on this computer, so there
    is nothing to start for it.

  masc does not look for an instance at an address that is not saved. To use
  a SearXNG you run some other way, save its address with
  `masc web-search-setup --searxng-url`.
- **ego lite (not marked).** When `ego-browser` answers on `PATH` or in
  `~/.local/bin`, where ego lite's onboarding puts it, one more row connects
  your [ego lite](https://lite.ego.app/). Confirming it runs
  `masc browser-lane-setup --mode ego`, which writes the `[browser.live.ego]`
  table of `runtime.toml`. The browser Add-on then opens a task space named
  `masc-keepers` in ego lite and serves it as a live connection. Setup refuses
  that name when a task space you made in ego lite already has it, and writes
  nothing when ego lite does not list its spaces, so keep ego lite open. `imp` sees only the
  tabs in that space, and clicks and types only on the pages it opened there.
  Those pages share the cookies of your ego lite profile, so `imp` reads and
  acts as you on the sites you are logged in to. The server reads the table when it starts, so a server that is
  already running needs a restart, and the journey says so.

Quick setup lists every row with the command for each and whether it would be
marked. It only looks: it runs the programs' `--version` and `gh auth status`,
asks Docker about the `masc-searxng` container, asks the saved SearXNG
address, when there is one, for an answer, and installs and writes nothing.
To run them later:

```bash
# ego lite row: a task space in your ego lite
masc browser-lane-setup --mode ego --base-path "$HOME/masc-workspace"
# Web search row: which providers have a key (writes nothing)
masc web-search-setup --base-path "$HOME/masc-workspace"
# z.ai row: z.ai is tried first for web search (reads ZAI_API_KEY from the server's environment)
masc web-search-setup --provider zai --base-path "$HOME/masc-workspace"
# SearXNG row: fill the address if unset, then show the actions available at that address.
masc web-search-setup --searxng-url-if-unset http://127.0.0.1:8888 --base-path "$HOME/masc-workspace"
masc prerequisite-actions searxng --base-path "$HOME/masc-workspace"
# GitHub row, with a login: gives imp the login gh already has (token on standard input)
gh auth token | masc keeper-github set-token --keeper imp --base-path "$HOME/masc-workspace"
# GitHub row, without a login: a one-time code you approve
masc keeper-github login --keeper imp --base-path "$HOME/masc-workspace"
```

Pass the workspace server's `--port` to `web-search-setup` if you selected a
different MASC HTTP port. If MASC uses the suggested SearXNG port, supply a
separate address with `web-search-setup --searxng-url`. If the SearXNG catalog
offers a Docker action, repeat `prerequisite-actions searxng` with `--execute`
and that action's `id`.

## Images and the Linux/microVM boundary

Choose the Keeper's execution profile before preparing its runtime. See
[Choose a Keeper sandbox](KEEPER-USER-MANUAL.md#choose-a-keeper-sandbox) for Linux,
macOS, and operator-managed hosts.

The install script neither downloads nor builds a sandbox image.
`masc sandbox-image` embeds the **recipe** for the general image, and the
first build needs network access to fetch the Debian base image and packages.

| Execution environment | Preparation | Verification scope |
|---|---|---|
| Linux + Docker Engine or macOS + Docker Desktop | Start the Linux Docker daemon, then run `masc sandbox-image` | Server install and image creation/tool execution are checked separately |
| Apple Silicon + Apple Container | macOS 26+ and `container` installed, then a build naming the runtime below. See [Apple's requirements](https://github.com/apple/container#requirements). | Check image preparation and guest startup on this backend |
| Linux + nerdctl/Kata | containerd/nerdctl/Kata with virtualization support, an explicit backend, and an image created in that store | Work volume created idempotently and confirmed with inspect; real Kata verification needed, policy networking not supported |
| remote SSH | A Linux machine, VM, or container with SSH, a shim, and tools. See the [SSH endpoint runbook](operations/ssh-endpoints-runbook.md). | Verify tool execution over SSH on that endpoint. |

```bash
# image store for Docker Keepers
masc sandbox-image

# separate image store for Apple Container Keepers
masc sandbox-image --runtime apple_container

# separate image store for nerdctl/Kata Keepers
masc sandbox-image --runtime nerdctl_kata
```

Each build gets its own tag, `masc-sandbox-base:<UTC minute>-<input hash>`,
and the command prints it. A tag already in the store is refused rather than
rebuilt, so a build never changes under a tag. A Keeper does not name the tag:
its `sandbox_image` is an image name the binary ships (`base`, `ocaml`, from
`config/sandbox-images.toml`), and this host's builds for those names are in
`<base-path>/.masc/config/sandbox-image-builds.toml`.
`masc sandbox-image promote <name> <tag>`, with the same `--runtime`, makes a
build the one that name starts from on the next turn. It records a tag only
when that store holds it, and the catalog keeps one tag per name and store.
To go back, promote an earlier tag the store still has.
`masc setup` builds `base` and promotes it when the catalog has no `base`
build for the store it sets up. Recipes other than `base` live under
`sandbox-images/` in a checkout: `masc sandbox-image --recipe ocaml --source .`.

For `nerdctl_kata` on Linux, prepare containerd, nerdctl, and a Kata shim for
`io.containerd.kata.v2`. Check virtualization support on the machine that
will run the guest. See the [Kata installation guide](https://github.com/kata-containers/kata-containers/blob/main/docs/installation.md)
and [Kata with containerd](https://github.com/kata-containers/kata-containers/blob/main/docs/how-to/containerd-kata.md).

Set `KATA_IMAGE_TAG` to the image reference printed by the build and promote it
as `base` in the server workspace's catalog. Configure the server's model and
start the local server for that workspace. For `keeper-create`, `--base-path`
locates the workspace's local-operator Admin credential
(`<base_path>/.masc/auth/local-operator.{session,key}`), and `--host` and
`--port` select the local loopback server (`127.0.0.1`, `localhost`, or `::1`).
The server saves the selected backend in the Keeper TOML.

```bash
masc sandbox-image promote --base-path "$HOME/masc-workspace" \
  --runtime nerdctl_kata base "$KATA_IMAGE_TAG"

masc keeper-create --base-path "$HOME/masc-workspace" \
  --host 127.0.0.1 --port 8935 \
  --name linux-worker \
  --sandbox-profile microvm --microvm-backend nerdctl_kata \
  --sandbox-image base \
  --network-mode none --activation-mode manual \
  --instructions "Carry out the assigned task and report the execution results and evidence."
```

`--microvm-backend` is valid only with `microvm`. Omitting it keeps the
existing backend, and a new Linux Keeper has no host default, so it has to be
named. Given together with `--edit`, it is refused as a conflict, like the
other declaration flags.

Changing `--runtime` alone installs no hypervisor or daemon. Building directly
with `--runtime nerdctl_kata` also needs
[nerdctl's BuildKit setup](https://github.com/containerd/nerdctl/blob/main/docs/build.md).
Having only containerd and Kata running does not mean the image build is
ready. An image in the Docker store is not copied to the Apple
Container/nerdctl store automatically. On Linux, nerdctl/Kata creates a
persistent named volume in that runtime and confirms its name and mountpoint
with inspect. Recreating the guest attaches the same volume. This store is a
managed directory on the host and differs from Apple's guest ext4 disk.
`MASC_KEEPER_MICROVM_WORK_VOLUME_SIZE` is not enforced by nerdctl, and the
space actually available follows the host filesystem. This difference is
shown in the boot log. Host descriptor characteristics measured on Apple are
not guaranteed to be the same on Linux. With `nerdctl_kata`, use
`network_mode = "none"` or `"inherit"`. When `network_mode = "inherit"` is
used on a host whose `/etc/resolv.conf` only lists loopback, link-local, or
unspecified resolvers, set `microvm_dns` under `[sandbox]` in `runtime.toml`
to an upstream DNS server the guest can reach. `scripts/smoke-nerdctl-kata-volume.sh`
checks Kata's volume and isolation. To verify as far as an installed Keeper,
set `release_run` of the `Kata volume smoke` workflow to the run number of a
Release whose Linux x64 job succeeded. That path installs that release's
binary and shim and confirms image creation, Keeper tool execution, the
canonical checkpoint, and file preservation after guest recreation. Passing
the plain volume check alone does not guarantee that an installed Keeper runs.
For per-Keeper destination allowlists, use the Apple Container backend. See
the [egress policy runbook](operations/egress-policy-runbook.md#availability).
For Microsandbox boot status and volume differences, see the
[microVM runbook](MICROVM-REMOTE-RUNBOOK.md#백엔드별-부팅과-작업-볼륨-계약).

`base` contains bash, CA certificates, curl, findutils, gh,
git, less, procps, Python 3, and ripgrep. **Node, pnpm, OCaml, compilers, an
SSH client, and model CLIs are not included.** To build and test a project,
build an image with the toolchain it needs, promote it under a catalog name,
and name that in the Keeper's `sandbox_image`. The repository's
`sandbox-images/ocaml/Dockerfile` is a separate
image for MASC development, not part of a regular install.

## Initial prompts, skills, and Keepers

The default installation prepares **one Keeper, `imp`, that does not start on its own** and the
built-in skills `browser-lanes`,
`diagram-in-chat`, `evidence-review`, `frontend-change`, `lane-addon-author`,
`observe-act-verify`, `root-cause-first`, `skill-authoring`, and
`verify-before-claiming-done`.
Configure a model and a sandbox, then start the Keeper.

Task and Goal verification agents can also read the instruction Skills
published in the workspace through `keeper_skill`. The default
`evidence-review` walks through comparing the contract, the execution log,
and the revision. A Skill supplies a way to look things up; it grants no new
tool and no execution permission. With no Skill installed, verification
continues with the existing evidence lookups.

For prompts, there are only three places to tell apart.

| What you want to change | Where to edit |
|---|---|
| How this world works, the same for every Keeper | `keeper` in the prompt editor |
| What this world values | `keeper.worldview` in the prompt editor |
| One Keeper's role | `instructions` in `.masc/config/keepers/<name>.toml` |
| The detailed procedure for one tool | That skill |

The shared body is [config/prompts/keeper.md](../config/prompts/keeper.md).
Open `keeper` in the prompt editor, edit the draft, then press
**오버라이드 적용** (apply override). The override changes only the shared
behaviour guidance; it does not change an individual Keeper's role
instructions or answer language.

Everything under `###` in `config/prompts/keeper.md` is a slot the runtime
renders when it is needed. It does not put all of these slots into every
turn. Write the shared behaviour rules once
in the body, and put only the assigned duties in the role instructions.

The installed `.masc/config/prompts/` is the distributed copy. The server
aligns it with the embedded copy at start, so do not edit it directly. What
you save in the editor is kept in `.masc/prompt_overrides.json` and applied
to the prompts composed from then on. A valid override takes precedence over
the distributed copy even after an upgrade, so to use the new default
guidance, clear the override. A slot override such as `keeper.identity` is a separate entry too.

Use presets to save and restore the roles, prompts, and model assignments of
several Keepers together. `constitution.xml` is a development contract, not a
Keeper's system prompt.

`browser-lanes` holds the procedures for connecting to, navigating,
controlling, and verifying a browser. It does not install a browser or
authentication. An existing skill package is not overwritten,
so on upgrade compare your changes with the new guidance and merge them in.
Before a first browser task, read the browser-lanes skill and confirm a
connection that supports the requested work. Keep the lane returned in
browserSelection, and the live connection's clientId and tabId, on subsequent
calls. When a refusal such as browser_binding_required occurs, inspect that
response and the original connection receipt, then follow the skill's
matching recovery procedure. Do not repeat the same call without confirming
the cause.

Choosing `--team classic` adds the following four Keeper TOMLs.

| Keeper | Role in its own instructions |
|---|---|
| `tech_lead` | Breaks down requirements, distributes roles, reviews diffs/evidence |
| `backend` | Backend implementation and verification |
| `frontend` | Frontend implementation and verification |
| `qa` | Tests and verification against the requirements |

This preset uses `activation_mode="autonomous"`, `sandbox_profile="docker"`,
and `network_mode="inherit"`, and follows the default model. Role instructions
do not install compilers, credentials, or additional skill packages.

The skill search path is declared by `[[skills.sources]]` in `runtime.toml`.
The default order is `<base-path>/.masc/skills`, `<base-path>/.agents/skills`,
`<user-home>/.masc/skills`, `<user-home>/.agents/skills`.
Even when the install is empty, **user skills that already exist can be found**.
Each skill consists of `<name>/SKILL.md` and the resources it needs, and the
selection is stated with `--skill` or `--no-skills` when the Keeper is
created. Not every skill installed for Codex/Claude is copied to MASC
automatically.

The `keeper_skill` Available list shows Skill names only. To list
`name: description` rows, add `available-list = "names-and-descriptions"`
under `[skills]` in `runtime.toml`, above the first `[[skills.sources]]`; the
default is `"names"`. A Keeper reads a description through
`keeper_capability_search` either way.

## Upgrade and recovery

Download the `install.sh` attached to the release again, then run it with the
same prefix/base path as before.

```bash
bash /tmp/masc-install.sh --version "$TAG" \
  --base-path "$HOME/masc-workspace" --force --no-wizard
```

Replacing an existing binary with a different release requires `--force`.
Without it, the installer proceeds only when the existing managed release
pointer's executable matches the requested release's checksum. A version
string alone cannot identify the file.
The installer and bundle helper must both support no-replace publication;
older release helpers that lack this option stop without publishing. After
checking the destination, `--force` explicitly permits replacement.

From 0.34.0, `--force` updates the binaries and preserves the existing
runtime configuration, model choice, and Keeper files. In a workspace that
already has the required runtime configuration, it only adds new embedded skills
and leaves the existing configuration and any optional configuration files
the user deleted as they are. In a new install or a workspace without the
required configuration, it seeds the defaults. Add `--reset-config` only when
the goal is to reset the configuration. That option overwrites the seeded
configuration and the selected team files, so keep a separate copy of your
configuration before using it.

The server/dashboard and the companion executables in the prefix are restored
to their previous state when an install fails. The workspace's guest shim and
configuration you explicitly reset are not part of this prefix transaction.

Some releases change a state file's contract instead of converting the old
file. The `Fresh state required` entries in `CHANGELOG.md` list those files.
Delete or rewrite them before the new server starts. Otherwise the boot log
reports the file as undecodable, and the surface that reads it (Keeper
profiles, Goals) stays empty or returns that error until you do.

Before upgrading to `v0.81.0` or later, remove any `absorb_gate = ...` key
from `[typesafeai]` in `runtime.toml`: `[typesafeai]` fails closed on unknown
keys (`#54451`), so leaving the removed key in place prevents the server from
booting.

A running server is not replaced by the install alone. Wind down the work in
progress, restart the server, and check `masc --version`, `/health?full=1`,
and the dashboard again. To go back to an earlier version, use that tag's
install script as well. An earlier version's `--force` may reset the
configuration too, so it needs a configuration backup and
`--no-seed --no-wizard`. Earlier release directories are kept for running
processes and for recovery.

## Release verification

The release candidate workflow builds and checks each supported target and
runs a checksum-verified `file://` install → config seed → installed server
health → dashboard verification. On Linux it runs the same install in a fresh
Ubuntu container without an OCaml development environment as well. It also
confirms that the dynamic loader works by running `--help` on the TUI. On the
Linux native runner it also runs a first-turn
verification: it creates a new Keeper with the installed executables and runs
the tool a local model fixture requested in real Docker. It passes only if
the ToolResult comes back in the next model request and the host files match
the durable checkpoint. Model quality, real API authentication, and long
continuity are not proven by this fixture. The `keeper-create` CLI's
successful exit and its exit on refused authentication are checked separately
as well.

The `Release` workflow publishes the verified candidate assets and
`SHA256SUMS` on an existing version tag when publication is requested.

## Uninstall

Stop the running MASC server and TUI, then use the latest installer
downloaded from the release. The default uninstall deletes only the programs
and the dashboard, and preserves configuration, Keepers, records, and the
Homebrew dependencies.

```bash
bash /tmp/masc-install.sh --uninstall --dry-run
bash /tmp/masc-install.sh --uninstall
```

If you gave `--prefix` at install time, give the same value when
uninstalling. Uninstall runs without network, Python, or Homebrew and does
not delete the prefix directory or other files. If an interrupted install
transaction is left behind, it fails with an error asking you to recover that
first.

To remove the data as well, you have to name **the workspace path you
actually installed into**. The example below deletes `.masc` under that
workspace. If you accepted the suggested workspace, that is `--base-path "$HOME/MASC"`.
Do not pass the `.masc` directory itself as the base path.

```bash
bash /tmp/masc-install.sh --uninstall --purge-data \
  --base-path "$HOME/masc-workspace" --dry-run
# check what will be deleted, then run without --dry-run
```

A `.masc` or distribution-directory symlink that points elsewhere has only
the link itself deleted.

### Existing workspace needs attention

`masc setup` checks existing Keeper profiles and Goal state before initializing the
workspace, preparing Docker, signing in, or starting a server. If a file cannot
be read with the current schema, setup prints its actual path and decoder error
and stops without rewriting the workspace. A preserved file from an older
release is not proof that the new version can read it.

Choose one of these paths:

- Start separately: choose an unused directory and run
  `bash /tmp/masc-install.sh --version "$TAG" --base-path "$HOME/masc-new-workspace" --wizard`
  with the verified installer downloaded above. After selecting your runtime, run
  `masc setup --base-path "$HOME/masc-new-workspace"`. Your original workspace remains available for review.
- Return without changes: stop setup, keep the original files, and review the
  reported paths with the `Fresh state required` entry in `CHANGELOG.md`.
  Existing logs are under the original workspace's `.masc/logs` directory.
  Rerun setup on that workspace only after you have intentionally repaired it.

Setup does not delete old Goal files, restore recovery mirrors, or silently
convert Keeper settings. It does not claim readiness for the stopped workspace.
