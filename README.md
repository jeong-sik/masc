<p align="center">
  <img src="docs/assets/candle.svg" alt="" width="96" height="96">
</p>

<h1 align="center">MASC</h1>
<p align="center">
  <a href="README.ko.md">한국어</a> ·
  <a href="#start-here">Install</a> ·
  <a href="#dashboard">Dashboard</a> ·
  <a href="#patchbay">Patchbay</a> ·
  <a href="#models">Models</a> ·
  <a href="#add-ons">Add-ons</a> ·
  <a href="#terminal-ui">Terminal</a> ·
  <a href="https://github.com/jeong-sik/masc/releases">Releases</a>
</p>
<p align="center">
  <a href="https://ocaml.org/"><img src="https://img.shields.io/badge/OCaml-5.5-orange.svg" alt="OCaml 5.5"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-green.svg" alt="MIT license"></a>
</p>

**Run a team of AI agents on your own machine. Pick up their work tomorrow.**

MASC (Multi-Agent Shared Context) gives each agent, called a **Keeper**, a name,
instructions, a conversation history and a sandbox. Connect a local or hosted
model. Ask one Keeper to update an observing log and another to review it.
You can follow the same Task and its evidence from the dashboard, terminal
or an MCP client.

<p align="center">
  <picture>
    <source media="(max-width: 500px)" srcset="docs/assets/keeper-chat-phone.png">
    <img src="docs/assets/keeper-chat.png" width="960" alt="Keeper chat with dawn. The operator asks about a missing photo. After checking the Task history, dawn reports that the log was resubmitted and is awaiting verification.">
  </picture>
</p>

*In this sample workspace, `dawn` found the photo on the back of the page.
The revised entry is [waiting for review](#why-masc).*

## Start here

> **Pre-1.0.** This page and its screenshots follow `main` and use sample data.
> The installer downloads the [latest release](https://github.com/jeong-sik/masc/releases/latest).
> Check `masc --version` if the screens differ. Read the [limits](#limits)
> before leaving a workspace unattended.

### Install

Use an Apple Silicon Mac (macOS 26 or later) or Linux (`x86_64` or `ARM64`).
The release includes the server, dashboard, terminal UI, Add-on launcher and
browser worker. To run a Keeper, you need a model account and a
[supported sandbox](docs/INSTALL.md#platforms-and-prerequisites).

```bash
curl -fsSL https://github.com/jeong-sik/masc/releases/latest/download/install.sh \
  -o ~/masc-install.sh &&
bash ~/masc-install.sh
```

The installer verifies the download against `SHA256SUMS` and opens setup.
If you skipped the `PATH` prompt, add the install directory (default
`~/.local/bin`) to your `PATH`. See [installation and upgrades](docs/INSTALL.md)
to inspect the script first or update an existing workspace.

### Meet your first Keeper

If the wizard did not open, run `masc setup`. In a new workspace, follow these
steps.

1. **Choose a workspace.** Pick the directory that will hold `.masc/`.
   If offered, **Start quick setup** accepts the suggested directory and
   sandbox together. **Choose each step** lets you pick them separately.
2. **Connect your models.** Review the selected CLI logins and API keys.
   Press Space to mark a local model and Enter to connect the marked accounts.
   To defer this step, choose **Later, on the Models screen** if available.
3. **Prepare a sandbox.** Quick setup tries the suggested sandbox. If prompted,
   select an execution environment and follow the preparation steps.
4. **Open Patchbay.** Setup starts or connects to the workspace server. With
   a model connected, it opens **Patchbay**. If you deferred the connection,
   it opens **Models**. Connect your first account there to create the `main`
   order, then open **Lanes → Workflows → Patchbay**.

**Create a Keeper.** As an operator, choose **+ Keeper 만들기** and name the
Keeper `dawn`. In **개별 지시문** (instructions), enter “Keep an observing log.
Cite the source for each entry and flag missing details.” Choose the environment
you prepared. For Docker or microVM, choose the `base` image. Keep the default
model order, select **Answers when called** (부르면 답하기) under **언제 일하나**
and press **만들기**.

**Check a result.** Open **Keepers → dawn → Chat** and ask “Run `pwd` and
`ls` in your sandbox. What do you see?” Then ask for a Board post titled
*First observation*. Check **Work → Inbox** for any pending approvals and
**Knowledge → Board** for the post.

If setup stalls, run `masc doctor --base-path /path/to/your/workspace`.
See [the first Keeper walkthrough](docs/INSTALL.md#your-first-keeper-on-the-patchbay),
[voice on macOS](docs/INSTALL.md#talking-to-a-keeper-by-voice-macos) and
[Keeper configuration](#keepers-and-configuration).

<details>
<summary>Setup opened Models. How do I connect my first account?</summary>

In **Connect a model account**, search for your service. Sign in through
the browser, paste a key or enter a server address, depending on the service.
The options depend on your workspace and host. Once the new `main` order
appears, open **Lanes → Workflows → Patchbay** and select **+ Keeper 만들기**.

<p align="center">
  <img src="docs/assets/models-first-connection.png" width="760" alt="The first connection screen lists browser sign-in, API key and local server options.">
</p>

[Choosing a model connection](docs/INSTALL.md#choosing-a-model-connection) ·
[How orders work](#models)

</details>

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

On a terminal the installer shows one line for each step, then what was left
undone and what to do next. It names the log that holds everything the steps
printed. `--verbose` prints all of it as it happens, as every run without a
terminal does.

With Docker running, it also builds the image that exports documents and
artifacts to Word, Excel, PDF and other formats, when this build needs a new
one. A server that still runs an older build exports again after
`masc restart`. All installations on a computer share the image; pass
`--no-document-image` to a trial installation beside a running server.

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

## Why MASC?

Suppose you ask `dawn` to check February’s log every Friday. A reviewer needs
to see the source photo before they can accept an entry.

1. **Set a schedule** in **Work → Schedules**. Give `dawn` a recurring time to
   check the log. Record each missing entry as a Task.
2. **Hand off the review.** On [Patchbay](#patchbay), connect Task submissions
   to one member of the reviewer group. Turn on **작성자 본인 제외** to keep
   the author out of the review rotation.
3. **Check the record.** Open **Work → Tasks** and select the Task. Look at the
   submission, evidence and verdict. If you have access, **검증기 실행 기록 조회**
   opens the verifier’s run history. A request for changes can lead to another
   submission on the same Task.
4. **Decide when the work is done.** For a shared Goal such as “Every February
   entry has a photo and a timestamp”, set the success criterion in **Work → Goals**.
   After verification passes, a person confirms completion.

<a id="how-the-workspace-fits-together"></a>

## Dashboard

To return to a running workspace, use the directory that contains `.masc/`.
If the server is stopped, run `masc start --base-path /path/to/your/workspace`
in a separate terminal first.

```sh
masc dashboard --base-path /path/to/your/workspace
```

The command signs you in as the local operator on the host. If the browser
stays closed, open the printed single-use link in Chrome or Firefox within
two minutes. Press **⌘K** or **Ctrl+K** to find a screen or action.
Available menus depend on your permissions.

| I want to… | Open |
| --- | --- |
| See who is working or follow a signal | **Lanes → Workflows** |
| Connect a worker or open a studio | **Lanes → [Add-ons](#add-ons)** |
| Plan work, review submissions or answer an approval | **Work → Goals, Tasks, Schedules, Inbox** |
| Inspect Candle rewards | **Work → Candle** |
| Review issues and pull requests from connected services | **Keepers → Connector Timeline** |
| Continue a conversation or inspect a Keeper’s memory | **Keepers → Chat, Memory** |
| See the Keeper’s files, activity or received prompts | **Keepers → Workspace** |
| Change its portrait, instructions or sandbox | **Keepers → Portrait & Candle, Settings** |
| Read discussions, [published files](docs/design/report-artifacts.md#user-flow) or shared knowledge | **Knowledge → Board, Wiki, Artifacts, Shared Memory, Skills** |
| [Export a shared draft to HWPX (Korean guide)](docs/guides/draft-hwpx-export.ko.md) | **Knowledge → Artifacts → 공동 편집 (Draft) → 내보내기 (Export) → HWPX** |
| [Edit an Excel attachment in the dashboard (Korean guide)](docs/guides/excel-editing.ko.md) | An `.xlsx` attachment → **엑셀 편집 (Edit Excel)**; needs a separate ONLYOFFICE Docs server |
| [Save a published artifact as PDF, Hangul or Word (Korean guide)](docs/guides/artifact-export.ko.md) | **Knowledge → Artifacts → 내보내기 (Export)** |
| Check usage, quotas, tools, sandboxes or logs | **Observability → Pulse, Usage & Quotas, Tools, Infra** |
| See which account will answer next | **[Models](#models) → Model Orders & Accounts** |
| Register a repository | **Settings → Git repositories** |
| Manage personal models or tokens | **Account & Members → My Account** |
| [Choose a picture or share a palette](#themes-and-palettes) | **Theme** in the top bar |

In **Lanes → Workflows**, the list is the starting view. On a wide screen,
**그림 선택** lets you see the same activity as a picture. A narrow window
shows the list and keeps your saved choice for when you widen it.

Use **필터** beside the picture picker to hide flows or Goals, show only your
selection, or focus on Keepers, groups and activity. A flow card also offers
**이것만 보기** (show only this flow) and **숨기기** (hide). Your browser remembers
the selection per account and workspace. Filters leave execution unchanged.

The Goal filter follows signals through gates and switches to the recipient.
A shared connection stays visible until you hide all its Goals. If it also carries
signals without a Goal, it stays visible. Delivery totals cover visible connections.
Clear filters with **×** beside **필터** to edit connections in the picture.
You can still undo an edit you saved just before filtering.

<p align="center">
  <img src="docs/assets/workflows-quiet.png" width="49%" alt="Still landscape shows the album workflow’s destinations in their configured order, starting with moon.">
  <img src="docs/assets/workflows-lodge.png" width="49%" alt="Midnight Lodge shows the same deliveries with tide first because it refused one.">
</p>

*Two views of the same `album` workflow. Still landscape lists destinations
in their configured order. Midnight Lodge puts `tide` first because the
receiver refused a delivery. Open the flow in [Patchbay](#patchbay) to trace it.*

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

## Patchbay

A cable connects an event output to an input. For example, a new Task can
wake one builder. When the builder submits the result, a second cable sends it
to one reviewer, excluding the author.

Try **Lanes → Workflows → Patchbay 실습 ↗ → 완성 예시** (completed example).
You can also open `#/lanes?view=patchbay&practice=example` in your dashboard.
Select **신호 다시 보기** to replay the signal. Practice saves nothing and wakes
no Keepers.

<p align="center">
  <img src="docs/assets/patchbay-practice-example.png" width="880" alt="Two orange cables in Patchbay practice. A new Task goes to one builder, then the builder’s submission goes to a reviewer.">
</p>

For a live workflow, open **Patchbay**, pick the two ports, preview the route
and save. Inspect a cable’s history to see which events passed and why others
were held.

**When does a Keeper wake up?** The cable’s [`wake` setting (Korean)](docs/guides/patchbay-walkthrough.md#keeper에게-전달하는-시점)
controls when to request a turn after queuing an event. `now` requests one
immediately. `at_tick` waits for the next tick, or requests a turn immediately
if ticks are off. `carry` leaves the event for the next turn. A named Add-on
output wired directly to one Keeper’s inbox also supports `steer`. It requests
a turn immediately and gives the event preview priority in the next MASC
tool result of a running turn.

Connect GitHub's `pull_request` webhook directly to an inbound `github_v1`
connection. Choose actions, repository and draft status in
[`deliver_when`](docs/guides/lane-webhooks.md#deliver-only-some-events).
Choose the receiving Keeper and wake mode in Patchbay. Set
[`turn_context`](docs/guides/lane-webhooks.md#choose-what-a-keeper-receives)
to pass selected fields or compare the received commit with the current
state of a public GitHub.com PR before the Keeper reads the request.
[Trace a PR delivery (Korean)](docs/guides/keeper-review-wake.md) by its
`X-GitHub-Delivery` ID to check which turn received it and which reviews
GitHub recorded for that commit.

<details>
<summary>Follow an approval or a request for changes through the IT template</summary>

Choose **서버 템플릿** in practice (`practice=it-studio`). The shipped
`preset-it-studio` sends submissions to code review. A request for changes
returns to the original author. An approval can reach the deployment group
only when it has an idle Keeper. Select an output to highlight possible paths.

<p align="center">
  <img src="docs/assets/patchbay-practice-it-studio.png" width="960" alt="The IT practice template branches after review. Changes go back to the author and approved work passes through an availability check before reaching the deployment group.">
</p>

</details>

<details>
<summary>More routes for webhooks, schedules, tool failures and reviews</summary>

<p align="center">
  <img src="docs/assets/patchbay-flow.svg" width="960" alt="Patchbay diagram. Events on the left are outputs including a webhook, a schedule tick, a tool failure and a submitted Task. Cables carry them into a Keeper's inbox with the wake values now, at_tick or carry, or into one member of a responder group and of a reviewer group. The Keepers' turns produce results on the right: a Task submitted with evidence, a new Board post and the end of the turn. A dashed line returns from the results to the events, because results can be patched again.">
</p>

| Output | Input | Result |
| --- | --- | --- |
| A [Radio script](addons/radio/README.md) submission | Dedicated reviewer or rotation group | Return revision notes to the author and schedule approved speech with its track. |
| A signed [Webhook Add-on](docs/guides/lane-webhooks.md) event | Keeper inbox | Wake the Keeper immediately or carry context into its next turn. |
| A Task submitted by the builders group | One member of a reviewer group, idle members first | Hand off review while excluding the author. |
| A [tool failure](docs/examples/patches/02-tool-failure-tapout-and-carry.toml) | One member of a responder group | Wake an idle responder, or queue on one member when all are busy. |
| A schedule tick with `delivery = "patchbay"` | Inbox of the scheduled Keeper | Route recurring schedules through a visible cable. |
| A Task submission or panel deliberation result | Webhook Add-on's `send` action | Deliver the outcome to an operator-configured HTTPS endpoint. |

For a multi-model review, a panel can send its answers to a judge. Tool hooks
report events without making the recipient run the same tool.
[See the routing examples](docs/guides/patchbay-walkthrough.md),
[install the Webhook Add-on](docs/guides/lane-webhooks.md#install-the-webhook-lane)
or [check duplicate webhook delivery](docs/guides/lane-webhooks.md#check-a-retry).

</details>

## Models

An **account** is a login, an API key or a local endpoint. A service such as
Codex can have several accounts. A workspace Keeper follows an **order** of
steps, each naming a service and a model. List a model once, even if two accounts
can serve it.

<p align="center">
  <img src="docs/assets/models-screen.png" width="960" alt="Model Orders &amp; Accounts. Six Keepers use main, where Claude Code is resting and Codex is next. Two use review, which starts with GLM. The Codex service has Studio and Review accounts.">
</p>

- **`dawn` follows `main`.** Claude Code is resting until the time shown, so
  Codex is next. With **From account 1** selected, MASC tries Studio, then
  Review. If neither can answer, the next step is GLM.
- **`moon` follows `review`.** Its first step is GLM. Type `moon` in search to
  find the order.
- **If a call fails after a tool has run**, MASC ends the turn. Replaying it
  on another account could run the same tool twice.
  See [when MASC tries another account](docs/guides/models.md#who-is-called-and-when-the-next-one-is).

Workspace administrators can change shared orders under **Models** or with
`Ctrl+L` in the terminal. Both screens and `masc setup` use
`.masc/config/runtime.toml`. Saves apply from the next turn.

<details>
<summary>Connect accounts, edit orders and undo changes</summary>

- Choose **Connect a model account** to add another CLI login, key, Ollama
  server or OpenAI-compatible endpoint. For a personal connection, open
  **Account & Members → My Account → My Model Accounts**. A personal Keeper
  uses the model its owner chose for that account.
- Press `/` to search. To set a model, effort and context window, enter them
  on one line, such as `sol high 200k`. The smallest window in an order limits
  how much context every step receives.
- Move a Keeper to an order, set one order for all Keepers, replace a model
  everywhere or remove unused orders. The editor flags missing accounts,
  unknown context sizes and unsupported effort settings before saving.
- **Undo** and **Redo** work one save at a time. Disconnecting an account
  requires confirmation and cannot be undone.
- For automation, see [`masc models` commands](docs/guides/models.md#from-the-command-line)
  and the [runtime settings reference](docs/RUNTIME-TOML-REFERENCE.md).

</details>

<details>
<summary>How many clicks or keystrokes? A separate test workspace, 28 December 2026</summary>

A script exercised both interfaces on a running server with eight Keepers,
four orders, six accounts and simulated model services. One press is a click
or keystroke. A field is one value typed. The count excludes scrolling.
The 0.88.0 figures are estimates from the shortest paths in that version’s
source. The 68 lines count the edits needed for one new model in a larger
configuration file.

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

</details>

## Add-ons

Open **Lanes → Add-ons** to register a package and choose what it can read.
Each package has its own prerequisites. For example, [Design Studio](docs/guides/design-studio.md)
needs Node.js and Chrome or Chromium on the server.

Ask a Keeper for two versions of a schedule card. Put a draft next to its
reference, select the time and leave a note on that element. Once you choose
a version, open it and press **코드 받기**. Pick web, React, iOS, Android or
React Native to see the lines to copy into your project, and inspect individual
files, including React components, CSS and design tokens when present.

<p align="center">
  <img src="docs/assets/design-studio.png" width="960" alt="Design Studio compares a local league schedule with a draft. Selecting the 2 pm heading shows its font size, colors, contrast and dimensions alongside feedback controls.">
</p>

| Try | What you can do |
| --- | --- |
| [Operator Quiz](docs/guides/operator-quiz.md) | Choose source material, answer questions about changes and review missed answers against the cited passages. |
| [Music Studio](addons/music-studio/README.md) | Edit a MIDI project, compare parts in the [score](docs/guides/MUSIC-STUDIO-SCORE.md) and work with [GP notation and TAB](docs/guides/MUSIC-STUDIO-GP.md). |
| [Radio](addons/radio/README.md) | Configure your own station, route scripts for review and schedule approved segments. |
| [Mac apps](docs/guides/mac-apps.md) | Ask a Keeper to click through the app that you have just built. It leaves the app in the background, does several steps and shows the screen in between and at the end. An install on a Mac brings it, and only the Keepers that you turn it on for can use it. |

<details>
<summary>Review a missed quiz question with its source</summary>

Choose the material and the models for writing and grading questions.
When a Wiki page changes after the quiz, you can still compare your answer
with the passage cited when the question was written.

<p align="center">
  <img src="docs/assets/operator-quiz.png" width="880" alt="Operator Quiz review shows the previous answer, the criterion, the explanation and the passage from the Wiki version used for the question.">
</p>

</details>

To build your own, [connect two small workers](docs/guides/lane-addon-first.md)
and check the [Add-on interface](docs/guides/lane-addon-interface.md).

## Terminal UI

Run `masc` in a terminal. Press `Ctrl+G` and pick `dawn` to continue the
conversation, or `Ctrl+K` to find a Task, Keeper or command. Use `1`–`6` to
switch workspaces, `Enter` for details, `Ctrl+L` for Models and `?` for the
current shortcuts. See the [TUI guide](docs/TUI-GUIDE.md) and
[approval queue](docs/TUI-GUIDE.md#approvals).

## MCP client setup

Connect an external agent to the same workspace by issuing a personal access
token (PAT). Print the settings for your client.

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
**Account & Members → My Account → Access Tokens**.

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

`--base-path` names the directory **containing** `.masc/`. To check which
workspace a running server owns, query its health endpoint.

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
| `masc setup --base-path <dir>` | Configure a workspace, start its server, and open Patchbay or Models |
| `masc start --base-path <dir>` | Run the server explicitly |
| `masc-tui --base-path <dir>` | Open the TUI explicitly |
| `masc dashboard --base-path <dir>` | Open the browser dashboard on this machine, signed in |
| `masc doctor --base-path <dir>` | Read-only check of workspace, model, and sandbox readiness |
| `masc browser-lane-setup` | Configure the browser lane (`addon`, `ego` or `masc`) |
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
| Install, upgrade, or recover a workspace | [Installation](docs/INSTALL.md) · [Upgrade and recovery](docs/INSTALL.md#upgrade-and-recovery) |
| Choose which model answers a Keeper | [Accounts, orders and models](docs/guides/models.md) · [Runtime settings](docs/RUNTIME-TOML-REFERENCE.md) |
| Sign in to the dashboard, TUI, or an MCP client | [Signing in](docs/guides/sign-in.md) |
| Customize the dashboard or terminal | [Dashboard themes (Korean)](dashboard/docs/themes.md) · [Adding a picture](dashboard/CSS-ARCHITECTURE.md#adding-a-picture) · [TUI themes](docs/TUI-THEMES.md) |
| Run multi-account workspaces with personal subscriptions | [Account server setup](docs/guides/account-server-setup.md) · [Invitations](docs/guides/account-server-invitations.md) · [MCP of a person](docs/guides/account-server-mcp.md) |
| Learn the terminal interface | [TUI guide](docs/TUI-GUIDE.md) |
| Check a Direct post or retry a schedule note after losing the reply | [Recover a send in the dashboard or TUI (Korean)](docs/guides/board-and-schedule-recovery.ko.md) |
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
| Connect and trace GitHub PR review requests | [Webhook settings, receiving turns and reviews (Korean)](docs/guides/keeper-review-wake.md) |

## License

[MIT](LICENSE). Bundled fonts and adapted material carry their own
[third-party notices](THIRD-PARTY-LICENSES.md).
