<p align="center">
  <img src="docs/assets/candle.svg" alt="" width="96" height="96">
</p>

<h1 align="center">MASC</h1>
<p align="center">
  <a href="README.ko.md">한국어</a> ·
  <a href="#follow-one-job">Follow one job</a> ·
  <a href="#start-here">Install</a> ·
  <a href="#before-you-leave-it-alone">Limits</a> ·
  <a href="#documentation">Documentation</a> ·
  <a href="https://github.com/jeong-sik/masc/releases">Releases</a>
</p>
<p align="center">
  <a href="https://ocaml.org/"><img src="https://img.shields.io/badge/OCaml-5.5-orange.svg" alt="OCaml 5.5"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-green.svg" alt="MIT license"></a>
</p>

**Hand a job to an AI agent on your own computer, close the window, and read what it did tomorrow.**

MASC (Multi-Agent Shared Context) is a server that you run yourself. Its agents
are called **Keepers**. Each one has a name, instructions, a conversation, a
memory and a sandbox, and answers with the subscriptions, API keys or local
models that you connect. Several Keepers share one workspace. You follow them
from a browser, a terminal or a messenger.

<p align="center">
  <picture>
    <source media="(max-width: 500px)" srcset="docs/assets/readme/phone-keeper-en.png">
    <img src="docs/assets/readme/desktop-keeper-en.png" width="960" alt="A conversation with the Keeper dawn. Asked which book is out of stock, dawn opened the order page in its browser. The run lists its steps and shows the page with a mark where dawn pressed. Below it dawn answers that Slow Walks is out of stock and that a message to the publisher is drafted but not sent.">
  </picture>
</p>

*`dawn` looked at a shop's orders in its browser. The mark on the page is where it pressed.
The shop and its books are made up, here and in the other pictures.*

## Follow one job

A small bookshop wants to know every morning which of the ordered books it has
run out of. Here is what becomes of that job.

### You ask, and the Keeper shows its steps

You write to `dawn` as you would to a colleague. It opens the order page in
[its browser](docs/INSTALL.md#giving-a-keeper-a-browser-and-a-github-login),
reads the list and answers. The run stays in the conversation with every step,
what was pressed and the screen at that moment. If a step fails, you see where
the run stopped and how many steps were left out.

### It comes back every morning

You add: "Check the orders every morning at nine." `dawn` makes a schedule, and
from then on the server wakes it at nine. The schedule is under
**Work → Schedules**, where you can change or cancel it. No browser window has
to stay open, but the server has to be running.

### Somebody else checks the work

On the **Patchbay** you connect what happens to who should hear of it. One
cable sends a new Task to a builder. A second one sends what the builder
submits to a reviewer, who is never the author.

<p align="center">
  <img src="docs/assets/readme/desktop-patchbay.png" width="880" alt="The Patchbay practice example. One cable leads from a new Task to one member of the builders group, and another from the submitted Task to one member of the reviewers group.">
</p>

A Keeper cannot declare its own Task done. It submits the work with evidence,
and a separate verifier or a person accepts it or sends it back. To try the
cables without waking anyone, open **Lanes → Workflows → Patchbay 실습 ↗**.

### It asks before it reaches outside

`dawn` has drafted a message to the publisher. Sending it means calling a
service that you connected, such as Gmail. By default such a call waits in
**Work → Inbox** until you approve it. Commands and file changes in the
workspace are read by a model first, which approves them, refuses them or hands
them to you. [You can change both](docs/KEEPER-USER-MANUAL.md#the-gate), for the
workspace or for one Keeper.

### When one account runs out, the next one answers

Models stand in an **order**. If the first account has reached its limit, MASC
calls the next one, and the screen says who is resting and until when.

<p align="center">
  <img src="docs/assets/readme/desktop-models-en.png" width="960" alt="The model screen with two orders. In main, the Claude Code account is resting, so a Codex account answers next. The order review starts with GLM.">
</p>

If a call fails after a tool has already run, MASC ends the turn instead of
trying another account, because the same tool could run twice.
[How orders work](docs/guides/models.md)

### It remembers the next day

After a turn, a model called the **Librarian** writes down what is worth
keeping, and the Keeper gets it back in later turns. **Keepers → Memory** shows
each fact and where it came from. What concerns everybody can go to the shared
memory or the wiki, where the other Keepers can look it up.

**Knowledge → Shared Memory → 세계 보기** (world view) draws the whole workspace as
one place: who is working, the Board, the shared memory, Tasks and Goals. Select
a building to follow what happened there.

<p align="center">
  <img src="docs/assets/readme/desktop-world.png" width="960" alt="The world view of a sample workspace, drawn as a city at dusk. Signs on the buildings count the Keepers, Board posts, shared memories, Tasks and Goals. A row below shows what each of six Keepers is doing.">
</p>

## Start here

> **Before 1.0.** This page follows `main`. The installer downloads the
> [latest release](https://github.com/jeong-sik/masc/releases/latest), so a
> screen can differ. `masc --version` tells you what you have.

### Install

You need an Apple Silicon Mac with macOS 26 or later, or Linux on `x86_64` or
`ARM64`, and a [sandbox](docs/INSTALL.md#platforms-and-prerequisites) such as
Docker or Apple Container.

```bash
curl -fsSL https://github.com/jeong-sik/masc/releases/latest/download/install.sh \
  -o ~/masc-install.sh &&
bash ~/masc-install.sh
```

The installer checks the download against `SHA256SUMS` and starts the setup. The
setup asks for three things:

1. **A directory** for the workspace. It suggests `~/MASC`.
2. **A model.** It lists the logins and API keys that it finds on this computer.
   You can also sign in to a service, paste a key or name a local server.
3. **A sandbox**, where the Keepers run their commands.

Then it starts the server and opens the Patchbay in your browser. If you put off
the model, it opens **Models** first. When something is in the way,
`masc doctor --base-path ~/MASC` checks the workspace and changes nothing.
[Installation, upgrades and recovery](docs/INSTALL.md)

### Your first Keeper

Most of the dashboard is in Korean so far. The names below are what you will see.

1. On the Patchbay, choose **+ Keeper 만들기** (create a Keeper) and name it `dawn`.
2. Under **개별 지시문** (instructions), write what it is for: "Look after the
   shop's orders. Say where each fact comes from."
3. Choose the sandbox that you prepared, with the `base` image for Docker or a
   microVM. Under **언제 일하나** (when it works), choose **부르면 답하기**
   (answers when called). Press **만들기** (create).
4. Open **Keepers → dawn** and ask: "Run `pwd` and `ls` in your sandbox. What do
   you see?" If no answer comes, look for a waiting approval in **Work → Inbox**.

[The same steps in detail](docs/INSTALL.md#your-first-keeper-on-the-patchbay) ·
[Building from source](docs/guides/build-from-source.md)

## Where you can reach them

- **Browser.** `masc dashboard --base-path ~/MASC` signs you in on this computer.
  [Which screen does what](docs/guides/dashboard.md)
- **Terminal.** `masc` opens the terminal UI. `Ctrl+G` picks a Keeper, `Ctrl+K`
  finds anything, `?` lists the keys. [Terminal guide](docs/TUI-GUIDE.md)
- **Messengers.** A Keeper answers in Slack, Discord, Telegram or iMessage.
  [Slack, step by step (Korean)](docs/guides/slack-keeper-app.ko.md)
- **Other agents.** Claude Code, Codex and other MCP clients can work in the same
  workspace. `masc mcp-config --client codex` prints the settings.
  [Tokens and clients](docs/guides/sign-in.md#mcp-clients)

## What they can work with

- **Services.** GitHub, Atlassian, Notion, Linear, Google Workspace, Sentry,
  Figma and others. Each Keeper gets its own login.
  [Connecting a service](docs/KEEPER-IDENTITY-MANUAL.md)
- **Mac apps.** A Keeper can click through an app that you have just built. You
  turn this on for each Keeper, and every run asks for approval.
  [Mac apps (Korean)](docs/guides/mac-apps.md)
- **Documents.** Published work can be saved as PDF, Word, PowerPoint, Excel or
  Hangul files. [Export (Korean)](docs/guides/artifact-export.ko.md)
- **Skills.** Instructions that you write once and that a Keeper opens when the
  work calls for them. [Skills (Korean)](docs/SKILLS.md)
- **Add-ons.** A [music studio](addons/music-studio/README.md), a
  [radio station](addons/radio/README.md), a
  [quiz about your own workspace](docs/guides/operator-quiz.md), a
  [table for role-playing games (Korean)](docs/guides/trpg-table.md), or
  [one that you build](docs/guides/lane-addon-first.md).

In the [design studio (Korean)](docs/guides/design-studio.md), a Keeper draws
several versions of a page. You leave notes on them or move things by hand. Then
you take the code of the version that you choose, for the web, React, iOS,
Android or React Native.

<p align="center">
  <img src="docs/assets/readme/desktop-design-by-hand.png" width="960" alt="The design studio with a draft of a weekend match page. One element is selected on the page, and a panel beside it has fields for its position, size, spacing and color.">
</p>

## Before you leave it alone

- **It is for a computer and people that you trust.** Approvals and sandboxes
  hold back particular actions. They do not make every unattended run safe, and
  an approval is not a sandbox.
- **A Keeper acts as you** in the accounts and browser profiles that you give it.
  Give it logins that reach no further than the job.
- **Two Keepers can edit the same file.** Give each its own Git worktree.
- **One server process holds a workspace.** If it stops, work waits until you
  start it again. No second server takes over.
- **Sandboxes differ.** [Compare them](docs/INSTALL.md) before you choose a
  microVM or a remote SSH host.
- **We do not promise that it runs for weeks unattended.** What has been tested
  is in the [release evidence](docs/RELEASE-EVIDENCE.md).

## Commands

| Command | What it does |
|---|---|
| `masc setup` | Sets up a workspace, starts its server and opens the dashboard |
| `masc start --base-path <dir>` | Starts the server of a workspace |
| `masc dashboard --base-path <dir>` | Opens the dashboard on this computer, signed in |
| `masc` | Opens the terminal UI |
| `masc doctor --base-path <dir>` | Checks the workspace, models and sandbox without changing them |
| `masc browser-lane-setup` | Connects a browser for the Keepers |
| `masc web-search-setup --base-path <dir>` | Shows or changes the web search |

`<dir>` is the directory that contains `.masc/`. Everything that MASC keeps is in
there: model orders in `config/runtime.toml`, each Keeper in
`config/keepers/<name>.toml`, skills in `skills/` and wiki pages in `wiki/`. You
can edit these. Change Tasks, approvals and records with MASC itself, not by hand.
`masc --help` lists the other commands.

## Documentation

| I want to… | Read |
|---|---|
| Install, upgrade or repair | [Installation](docs/INSTALL.md) · [Signing in](docs/guides/sign-in.md) |
| Find my way around the screens | [Dashboard](docs/guides/dashboard.md) · [Themes (Korean)](dashboard/docs/themes.md) · [Terminal](docs/TUI-GUIDE.md) |
| Run Keepers from day to day | [Keeper manual](docs/KEEPER-USER-MANUAL.md) · [Their files](docs/KEEPER-FILE-MODEL.md) |
| Choose who answers | [Models and orders](docs/guides/models.md) · [`runtime.toml`](docs/RUNTIME-TOML-REFERENCE.md) |
| Connect events to Keepers | [Patchbay (Korean)](docs/guides/patchbay-walkthrough.md) · [Webhooks](docs/guides/lane-webhooks.md) · [Pull request reviews (Korean)](docs/guides/keeper-review-wake.md) |
| Share a server with other people | [Account server](docs/guides/account-server-setup.md) · [Invitations](docs/guides/account-server-invitations.md) |
| Connect an MCP client | [Clients (Korean)](docs/MCP-TEMPLATE.md) · [MCP on an account server](docs/guides/account-server-mcp.md) |
| Build an Add-on | [Two small workers](docs/guides/lane-addon-first.md) · [Interface](docs/guides/lane-addon-interface.md) |
| Know how it is made | [Specifications](docs/spec/SPEC-INDEX.md) · [Configuration](docs/spec/14-configuration.md) · [Prompts](docs/PROMPT-MAP.md) |
| Change MASC itself | [Building from source](docs/guides/build-from-source.md) · [Review and CI](docs/CI-REVIEW-WORKFLOW.md) · [Agent instructions](AGENTS.md) |

## License

[MIT](LICENSE). Bundled fonts and adapted material carry their own
[third-party notices](THIRD-PARTY-LICENSES.md).
