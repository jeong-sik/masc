---
status: runbook
---

# MASC TUI Guide

MASC TUI (`masc-tui`, launched automatically when you run `masc` on an
interactive terminal) is an OCaml 5.5 + Eio terminal interface over a running
MASC server. It is organized around **6 workspaces** (`1`–`6`), 1-hop entity
dives, a 2-pane categorized **Settings** overlay (`,`), and an event-driven
SSE + on-demand HTTP architecture with **zero idle timer polling**.

Header clocks and row timestamps use the terminal's local timezone offset.
Provider usage trends and 24h rollups follow server-reported UTC windows.

New here? The [install guide](INSTALL.md) and its
[first-Keeper section](INSTALL.md#your-first-keeper-on-the-patchbay) walk from
install to your first Keeper, Task and Board post.

## What can I do here

Press `?` anywhere in the TUI (or type `/help` in the composer) to open the
context-aware dynamic keymap help generated directly from the keymap SSOT
(`lib/masc_tui/keymap/keymap.ml`). You can also print the full static reference
table from a checkout with `bin/masc_tui_keys_doc_cli.exe`.

Press `Ctrl+K` to open the **Universal Command & Entity Palette** — filter across
all 9 sections (Commands, Workspaces, Keepers, Companies, Goals/Tasks, Board/Wiki,
Sandboxes, Settings Keys, and slash commands including `/wake`, `/up`,
`/resume`, `/pause`, `/down`, `/ctl`, `/gate`, `/exec`, `/skill`, `/prompt`,
`/preset`, `/addon`, `/browser`, `/theme`, `/lang`, `/btw`, `/clear`,
`/context`, `/discord-reply`, `/restart`) and press `Enter` to execute or jump directly. Use
`Ctrl+G` to jump straight to any Keeper's chat, and `Ctrl+L` to see or change
the models that answer. Over a Keeper it opens at that Keeper.

## Quick Start

From an installed release, run `masc` (or `masc-tui` explicitly). For human
contributors building from source:

```bash
dune build --root . bin/masc_tui.exe
./_build/default/bin/masc_tui.exe --base-path /path/to/your/workspace
```

`.masc/` must live directly below `--base-path`. Point the TUI at the same
workspace root as the MASC server; the port then follows.

## Options

Run `masc-tui --help` for the exact CLI flags (`lib/masc_tui/app/cli_args.ml`):

| Flag | Default / Purpose |
|---|---|
| `--port <int>` | MASC server port (`1..65535`; without it: `MASC_HTTP_PORT`, then the port saved for the workspace, then `8935`) |
| `--host <host>` | MASC server host, an IP address or a name alone (without it: `MASC_HOST`, then `127.0.0.1`). A server that listens on every interface is called on this computer: `0.0.0.0` at `127.0.0.1`, `::` at `::1`. For a server on another computer give `--port` as well: without it, the port is the one this computer resolves (see `--port`) |
| `--url <http(s)://host[:port]>` | Full server base URL (no path or query) |
| `--base-path <path>` (`--base`) | Workspace base path containing `.masc/` (without it: a current directory holding `.masc/config`, then the recorded default; with neither, the TUI only connects to a server that already runs) |
| `--workspace <name>` | Workspace display label (defaults to basename of `--base-path`) |
| `--theme <midnight\|arcade\|paper\|mono\|muted\|muted_warm\|muted_green\|muted_dusk\|muted_graphite\|solarized_dark\|nord\|dracula\|gruvbox_dark\|catppuccin_mocha>` | Color theme preset (default `midnight`) |
| `--themes-dir <path>` | Directory of `<preset>.toml` palette override files (default `<base-path>/.masc/config/themes`; see [TUI-THEMES.md](TUI-THEMES.md)) |
| `--lang <ko\|en>` | UI language (default `ko`) |
| `--token <token>` | PAT (overrides `MASC_TOKEN` and the local operator files under `<base-path>/.masc/auth/`) |
| `--no-auto-start` | Do not auto-start a local `masc` server when the port is offline |
| `--version` | Print executable build version with embedded 8-char Git commit SHA (e.g. `0.90.0 (2a58dc57)`) and exit |
| `--build-commit` | Print full embedded 40-char Git commit SHA and exit (exits `1` if unembedded) |
| `-h`, `--help` | Print usage and exit |

Switch reasoning display at runtime with `Alt+T`, and tool call detail with
`Ctrl+O` or `/tools compact|results|full` (in Memory Explorer, `Ctrl+O` opens
the Formation Tree diagram).

## Navigation & Keybindings

MASC TUI is **monitor-first**: when the composer, filter box, or a text modal
is not focused, bare keys execute navigation and action shortcuts immediately.
All shortcuts come from `lib/masc_tui/keymap/keymap.ml`; VT100 control aliases
(`Ctrl+I`, `Ctrl+M`, `Ctrl+H`) are never bound.

### Core Navigation

| Key | Scope | Action |
|---|---|---|
| `b` / `Ctrl+B` / `Alt+B` | Unfocused / Global | Toggle or focus the **Collapsible Left Navigation Sidebar** (auto-docked when `cols >= 132`, floating drawer overlay when `cols < 132`): lists all 6 workspaces, every 1st-class sub-tab (including `Work → Harness` and `Infra → Code`), Fleet + all 6 Keeper tabs (`Chat`, `Trace`, `Memory`, `Work & Sandbox`, `Config`, `Identity`), and System overlays (`Account`, `Settings`, `Incidents`, `Queue/Context`, `Help`) — 33 targets (`↑`/`↓`/`j`/`k` live-preview, `Enter`/`→`/`l` focus body, `Tab`/`Shift+Tab` unified focus ring, `Esc` return to main pane) |
| `1`–`6` (or `Ctrl+1`–`6`, `Alt+1`–`6`, `F1`–`F6`) | Unfocused / Global | Switch to workspace `1 Pulse`, `2 Work`, `3 Knowledge`, `4 Keepers`, `5 Runtime`, `6 Infra` |
| `7` / `8` / `9` / `0` | Unfocused | Quick utility overlays: `7` Settings (`,`), `8` Incidents (`I`), `9` Queue/Context (`Ctrl+T`), `0` Help (`?`) — never hijack focused text inputs |
| `←` / `→` | Unfocused | Spatial pane movement ONLY: move between Left Navigation Sidebar ↔ Pane 0 ↔ Pane 1 across every workspace and dive (never cycles sub-tabs; inside text inputs moves cursor; in Settings Tree collapses/expands categories; in Settings Inspector / Keeper Config ONLY adjusts enum/bool/numeric values — never teleports focus back to the Tree) |
| `[ / ]` (or `Alt+[` / `Alt+]`) | Unfocused / Overlay / Global | Cycle sub-tabs / modes / questions ONLY (Workspaces, Keepers fleet modes, 6-tab Keeper Dive or Keepers split right pane, Settings tabs, Queue/Context drawer, and multi-question Ask modal) |
| `< / >` (`{` / `}` alias on Artifacts) | Unfocused / Overlay | Step secondary items, history, and revisions (Context Inspector turns, Tools Surface keepers, Prompts & Presets sections, Board Thread comments, and Published Artifact revisions) |
| `+ / -` | Unfocused (Board / Thread) | Two-press armed upvote / downvote on Board posts and comments |
| `↑` / `↓` or `j` / `k` | Unfocused / Overlay | Move list selection or scroll Keeper Chat |
| `PgUp` / `PgDn`, `Home` (`g`) / `End` (`G`) | Unfocused / Overlay / Composer (`PgUp`/`PgDn`) | Scroll by page or jump to the top or bottom. With the composer focused, `PgUp`/`PgDn` scroll the active view while preserving the draft. In `Infra → Code`, `g` cycles Git views and `Home` jumps to the top. |
| `Tab` / `Shift+Tab` | Unfocused / Overlay | Cycle active focus panes on multi-pane views (including `Goal_dive` Linked Tasks ↔ Verifier Runs and `Task_dive` Description ↔ Verification; omitted on single-pane views and narrow layouts; cycles tabs in Queue/Context, questions in multi-question Ask modal, selection in Palette, or Tree / Inspector in Settings) |
| `Enter` | Unfocused | Open the **Ask Answer Modal** on pending Asks (`Pulse` / `Work → Inbox`), toggle OAuth on `Keeper → Identity`, 1-hop Dive into selected entity (Keeper, Goal, Task, Verification, Board Thread, Wiki, Artifact, Memory Diff, Tool Detail, Internal Job Run, Sandbox, Runtime Trace, Log Detail), dive from `Goal_dive` Linked Tasks / Verifier Runs directly into `Task_dive` / `Verification_dive` (or from `Task_dive` Verification into `Verification_dive`), or expand/open files, catalog packages, Facts Tree categories, Provider Input Parts, and Tool Results |
| `Space` | Unfocused / Overlay | Strictly safe local view/expand/selection toggle — **never sends a network POST** (Work > Goals phase filter All/Active/Verifying/Held/Closed, Board succession chain expand/collapse, Tasks status chip, Addons & Browser Clients/Tabs subfocus, log level filter, Keeper Chat turn details, Keeper Trace Context **Prompt Blocks** 4-mode cycle `Block Text` / `Block Diff` / `System Prompt` / `Assembled`, File Peek wrapped source toggle on text formats, multi-select Ask choice toggle, local bool toggle in Settings/Keeper Config; dry-run diff is explicit `d`, Keeper Identity OAuth toggle is `a` / `Enter`) |
| `v` | Unfocused | Cycle view mode (Artifacts Doc vs Raw, Verification Dive Evidence/Summary/Rocq, Knowledge Memory Diff/Health & Ledger/Context, Keeper Memory Diff/Health/Facts Tree/Journal, Keeper Trace Context 6 sub-tabs including Prompt Blocks, Keeper Logs Metrics vs Sandbox Logs, Runtime Tools Usage/Catalog/Skills, Work Pipeline verification filter) |
| `/` | Unfocused / Settings / Incidents | Focus inline filter box or in-document search inside Artifact Dive (`n`/`N` step matches; `↑`/`↓` move selection live, `Enter`/`Tab` apply & blur, `Esc` clear & blur; on views without a filter bar such as Pulse or Keeper Chat, focuses the composer with `/`) |
| `z` | Unfocused | Focus the current Keeper detail tab by hiding the menu and secondary status badges. Press `z` again to restore the layout or `b` to open the menu. On the Keepers and Knowledge workspaces, toggle the preview pane zoom. |
| `r` | Unfocused | Refresh the active view. |
| `n` | Unfocused / Settings | Create new item in current workspace (Board post, `#goals` proposal, Schedule, Connector bind, Repo, or new Keeper; inside Artifact Dive with active search, steps to next match) |
| `o` | Unfocused / Settings | Open linked `http(s)` URL externally (Repos, Wiki, Browser Lane tabs), export & open HTML/Markdown artifact in the default browser on Artifacts / Artifact Dive / Media Viewer, or open local TOML in `$EDITOR` from Settings |
| `.` / `Ctrl+O` / `v` | Memory Explorer (Unfocused) | `.` opens the Pele 3-stage SVG card (with adaptive Mermaid fallback) from any keeper-scoped Memory subview (`Diff/Flow`, `Facts Tree`, `Journal`, `Health`, `Context`) and compact widths for a matching journal event. With no journal event or fact selected, `.` opens nothing and reports it. `Ctrl+O` opens its Formation Tree (Pele Graph / `Memory_tree`). An ordinary fact outside the loaded activity window opens as a single current fact in both views. While a diagram is open, `v` cycles `Auto (Pele)` → `Mermaid` → `Tree`, `y` copies diagram source, `r` retries, and `Esc` closes back to the prior subview |

### Open-book quizzes

Press `F7` to open a pending Add-on question. In a [quiz with notes](guides/operator-quiz.md),
`B` opens the topic summary and excerpts saved when the question was written.
The current question comes first. Use `J` and `K` to scroll, `[` and `]` to
switch questions, and `B` to return to your draft. While typing, press `Esc`
to leave the editor before using these keys.

### `Esc` vs `Ctrl+Q`

- **`Esc` never quits MASC TUI.** Pressing `Esc` walks back one layer at a time:
  1. Disarm an active 2-press confirmation guard (`[D]` Keeper stop or `Ctrl+Q` quit) without popping `Dive_keeper` or closing an open overlay.
  2. Exit free-text editing inside the Ask Answer Modal (preserving the typed draft), cancel inline field editing in Settings, or close an open overlay (Palette, Settings, Incidents, Queue/Context, Ask Answer Modal, Help, Inline Action modal, Media Viewer).
  3. Exit the `/` filter box or blur the bottom composer (`i`).
  4. In **Keeper Chat** with an active turn/stream running, send a turn-interrupt request (`Post_keeper_turn_interrupt`; `Ctrl+X` also interrupts directly).
  5. Pop one level off the dive stack back to the parent workspace (restoring the exact previous focus pane and zoom state).
  6. Restore the split layout when a panel is zoomed with `z`.
  7. Clear an active workspace filter query when at top level.
  8. Return the Work > Tasks status chip or Work > Goals phase filter to All.
- **`Ctrl+Q` (pressed twice within 2.5 seconds)** (or `/quit` in the composer, or a double `Ctrl+C`) exits MASC TUI
  cleanly — the first `Ctrl+Q` arms quit with a warning toast, any other key cancels the arm, and pressing `Ctrl+Q` again within 2.5 seconds exits. An externally started server (`masc start` / `masc setup`) keeps
  running; a local server auto-started and owned by this TUI session is stopped
  via `SIGTERM` on quit (use `/restart` in the composer to re-exec `masc-tui`
  while preserving a TUI-owned server).

### Global Overlays & Pickers

| Key | Slash Twin | Action |
|---|---|---|
| `Ctrl+K` | — | Universal Command & Entity Palette (strictly separated from Approvals) |
| `Ctrl+G` | `/keeper [name]` | Keeper/Chat quick switcher |
| `Ctrl+L` | `/model` | **Models** screen (`5` Runtime → Models), at the Keeper on screen when there is one |
| Left Sidebar (`b` → Account) | `/account` | Account, Session, Token & Multi-Account Provider overlay |
| `7` / `,` (unfocused), `Ctrl+,`, `Alt+,`, `F10` | `/config [query]` | 2-pane **Settings** overlay (header shows running TUI & Server build version/commit) |
| `9` (unfocused), `Ctrl+T` | `/queue`, `/context` | 3-tab **Queue / Context / Schedules** drawer (`[`/`]` or `Tab` switches tabs); the Context tab shows the selected Keeper's context fill per turn over its last 60 turns, and its latest compaction and history reset |
| `8` / `I` (unfocused), `Alt+I` | `/incidents` | Historical Incidents drawer (`d` dismiss, `c`/`D` clear all, `Space` show dismissed, `o`/`Enter` dive) |
| `J` (unfocused), `Alt+J` | `/jump` | Teleport to the highest-priority blocked item (for an Ask, jumps to `Work → Inbox` focused on that Ask and opens the **Ask Answer Modal** immediately) |
| `0` / `?` (unfocused) | `/help` | Dynamic keymap help overlay (top bar shows TUI & Server build version/commit and flags commit mismatch) |

### Chatting with a Keeper

Because the TUI is monitor-first, typing bare letters before focusing the
composer dispatches navigation or overlay shortcuts (`1`–`6`, `,`, `I`, `?`,
`j`/`k`, etc.). To talk to a Keeper:

1. Press `4` (**Keepers**), select the Keeper with `↑`/`↓` (`j`/`k`), and press
   `Enter` to enter the 6-tab **Keeper Dive** (opens on **Chat**).
   - Shortcut: press `c` on a selected Keeper (or use `Ctrl+G`) to jump straight
     into Chat with the composer already focused.
2. Press `i` to focus the bottom composer.
3. Type your message (or paste directly — bracketed paste while unfocused also
   focuses the composer and inserts text cleanly):
   - **`Enter`** — Send message. While the Keeper is in a turn, the message waits in the queue (`Queued`) and runs after that turn ends; the running reply is not cut. When the `/` or `@` popup is open, `Enter` executes or inserts the highlighted item.
   - **`Alt+Enter`** or **`Ctrl+Enter`** — **Steer**: cut the reply to your own running request and send this message in its place. When the running turn is not one you sent (another Keeper's delegated request, an autonomous or scheduled turn), nothing is cut: the message is queued and a toast says so.
   - **`Ctrl+T` → Work & Queue** shows the observed turn, its recorded start reasons, and the Task and Goal linked by the planning records. It reads queued chats in the server's sequence order and identifies batch bindings when reported. The next scheduled work is in **Schedules**.
   - The drawer shows a separate entry for a local transmission until its operation appears in the server queue. A failed read displays its error. After a stream disconnect, the TUI looks up the original operation to confirm its state. It asks again on every reconnect, when the chat is opened, and on `r`. If the Keeper reports that this exact ID has no status record, the message stays visible. A later matching receipt can still update it.
   - A message that failed, or that has no status record, says why in full. **`↑`** in the empty composer, or `e` while the composer is not focused, puts the last such message back into the composer, with its files and in front of anything already written there. `X` dismisses these messages. Sent again unchanged, the message is the same request, so the server cannot run it twice. Changed, or written anew, it is a new one.
   - Reconnecting to the same workspace with the same login keeps unsent messages and completed uploads. Attach any interrupted upload again. Signing out, replacing the token, or changing the account, role, credential or workspace clears local drafts, attached files and pending delivery checks. A new session cannot recover them.
   - Compact chat groups adjacent tool calls with the same turn identity and confirmed successful live calls from the same stream. Use **`Ctrl+O`** to see individual calls and results.
   - **`Ctrl+J`** or **`Shift+Enter`** — Insert a literal newline inside the composer.
     To use `Shift+Enter` in tmux 3.5a or later, set `set -s extended-keys on`
     in tmux and open the TUI in a terminal that reports extended keys.
   - **`/` or `@` popup** — Type `/` (command or argument completion) or `@` (Keeper mention) to open the interactive popup: `↑`/`↓` (`PgUp`/`PgDn`, `Home`/`End`) move selection, `Tab` completes, `Enter` executes or inserts, and `Esc` dismisses the popup while keeping the composer focused (second `Esc` blurs).
   - **`Ctrl+W`** / **`Alt+Backspace`** — Delete the previous word; **`Ctrl+U`** clears to line start; **`Ctrl+A`/`E`** jump to line start/end.
   - **`←` / `→` / `Home` / `End`** — Move the editing cursor inside the draft (`Ctrl+←/→` or `Alt+←/→` jump by word, `Ctrl+Home`/`End` to the ends of the whole draft).
   - These editing keys do the same in every place that takes text: forms, settings, Keeper Config, and the answer of an Ask. Filters, the palette, the access token, and the reason of a retraction are typed only at their end, so there `Backspace`, `Ctrl+W`, and `Ctrl+U` apply. A word ends at a space or at `/`, and `Backspace` takes a whole character as it is drawn, such as a flag or a joined emoji.
   - **`PgUp` / `PgDn`** — Scroll the Keeper Chat transcript (or underlying scrollable view) without leaving the composer or losing your draft/cursor.
   - **`Esc`** — Dismiss open `/` or `@` popup first, then blur the composer while preserving your per-Keeper draft.
4. While reading Chat (unfocused):
   - **`Ctrl+O`** or **`/tools [compact|results|full]`** — Cycle or set tool call detail mode (in Memory Explorer, opens the Formation Tree diagram).
   - **`Alt+T`** — Cycle thinking/reasoning display (`folded` → `full` → `hidden`).
   - **`Ctrl+F`** — Cycle origin display mode (`bare` → `inline` → `row`).
   - **`Space`** — Toggle inline turn details.
   - **`Ctrl+X`** — Interrupt the active Keeper turn.
   - **`y`** — Copy the Keeper's latest reply to the clipboard via OSC 52.

### Inline Forms

Use `Tab` to move between fields and `Enter` to submit. In text bodies such as
Board posts, Wiki pages and words for a Keeper's next turn, press `Shift+Enter`
or `Ctrl+J` to insert a line break. Pasting multiple lines preserves their line
breaks.

### Mouse & Copy

- **Native terminal drag-select is ON by default** (`default_mouse_capture = false`
  in `lib/masc_tui/app/app.ml`). You can drag-select and copy text with your
  terminal's native mouse selection immediately without toggling anything.
- Press **`m`** (while unfocused, with no overlay or text input active) to
  toggle **mouse-wheel capture** ON/OFF:
  - When ON, scrolling the mouse wheel moves list selections and scrolls Keeper
    Chat (`Wheel_up` / `Wheel_down`).
  - Press **`m`** again to turn mouse capture OFF and return to native terminal
    drag-select.
- Press **`y`** (while unfocused) to copy the selected entity via **OSC 52**
  clipboard escape sequence:
  - **Keeper Chat**: latest assistant reply
  - **Board**: post body or the visible comment in the thread reader
  - **Wiki**: open page Markdown (or selected page slug)
  - **Artifacts / Artifact Dive / Media Viewer**: `y` copies full raw HTML/Markdown body via OSC 52 (fetching `GET /api/v1/published-artifacts/<id>` on demand if not yet cached); `H` copies SHA-256; `e` saves locally as `.html`/`.md` to `$HOME/Downloads/masc-artifacts/` (or `<base-path>/.masc/exports/` if `Downloads` is absent); `o` exports and opens the file in your default browser
  - **World Memory / Memory Diagram**: briefing text or top claim; when a Memory Diagram is open, copies its Mermaid source or Formation Tree text
  - **Sandboxes / Repos / Logs**: keeper name, repository URL, or selected log message / MASC event detail
  - **Work / Runtime**: goal/task title, schedule ID, ask ID, candle keeper, internal job run ID, addon instance ID, or selected browser tab URL

  OSC 52 has no acknowledgement channel; terminal clipboard support depends on
  your terminal emulator (and `allow-passthrough` / `set-clipboard` inside
  `tmux`).

### Slash Commands

Type a `/` command in the focused composer and press `Enter`
(`lib/masc_tui/keymap/slash.ml`):

| Command | Action |
|---|---|
| `/pulse`, `/work`, `/knowledge`, `/keepers`, `/runtime`, `/infra` | Jump directly to the named workspace |
| `/keeper [name]` | Open Keeper switcher, or dive directly into `<name>`'s Chat |
| `/model` | Open the **Models** screen, at the Keeper on screen when there is one |
| `/config [query]` | Open 2-pane Settings overlay (optionally pre-filtered by `<query>`) |
| `/incidents` | Open Historical Incidents drawer |
| `/jump` | Jump to highest-priority blocked item |
| `/voice` | Toggle Voice Push-to-Talk |
| `/attach <path>` | Attach a local image, PDF, audio, MIDI, or video file to the composer draft |
| `/detach [index\|all]` | Remove draft attachment(s) |
| `/paste-image` (alias `/paste-img`) | Attach image from the system clipboard (`Ctrl+V`) |
| `/play [index\|att_id\|path]` | Play latest chat audio/MIDI/video attachment or a local media file |
| `/stop` | Stop active audio/MIDI playback |
| `/music [midi <path>]` | Open the music workbench (sequencer/arranger via `masc-alphatex --music`) or import a MIDI file |
| `/score [N]` | Open the N-th newest alphaTex score from chat (default `1`; accepted directly, unlisted in `/` popup) |
| `/discord-reply` | Reply to a recorded Discord message in the current Keeper chat |
| `/btw <question>` | Ask the target Keeper for a short answer in a separate panel. The question and answer are recorded in chat. Closing the panel leaves the history intact. |
| `/wake [name]` | Smart wake / bring online / resume the target Keeper (same logic as `W`) |
| `/up [name]` (alias `/boot [name]`) | Bring the target Keeper online (auto-resumes if paused, otherwise boots) |
| `/resume [name]` | Explicitly resume a paused or stopped Keeper (with idempotent `operator_operation_id` and `expected_workspace`) |
| `/pause [name]` | Pause the target Keeper (with `expected_workspace`) |
| `/down [name]` | Explicitly shut down the target Keeper to offline (persisting paused state; immediate typed command like `/quit` — use `[D]` for the 2-press arm or `Ctrl+K` / `[x]` for the confirmation modal) |
| `/queue`, `/context` | Open the Queue or Context tab of the Queue/Context drawer |
| `/ctl <action> [keeper]` | Keeper lifecycle & context control (`boot`, `shutdown`, `pause`, `resume`, `reset`, `clear`, `directive`, `note`, `run-next`, `checkpoints`) — destructive actions prompt 2-step confirmation |
| `/gate <subcmd>` | HITL Gate & Always-Approve operator controls (`rules`, `mode`, `external-mode`, `del-rule`, `approve-always`, `retry`, `keeper-mode`, `ack-uncertain`, `restore-late`) |
| `/exec <tool> [args_json]` | Invoke an MCP tool directly via stateless MCP `2026-07-28` (`POST /mcp`) |
| `/skill <subcmd>` | Skill catalog & SKILL.md editor (`refresh`, `new`, `read`, `edit`, `delete`) |
| `/prompt <subcmd>` | System prompt overrides (`set`, `clear`) |
| `/preset <subcmd>` | Workspace preset management (`list`, `show`, `save`, `create`, `restore`, `delete`) |
| `/addon <subcmd>` | Lane Add-on operator controls (`attach`, `detach`, `observe`, `retain`, `act`, `status`, `forget`, `evidence`, `decl-read`, `decl-new`, `slice`, `asks`, `answer`, `operator`) |
| `/browser <subcmd>` | Browser (Ego) operator controls (`scene`, `screenshot`, `interact`, `command`) |
| `/tools [compact\|results\|full]` | Cycle or set tool call detail mode |
| `/clear` | Clear active composer draft and reset chat scroll (also clears active view filter when draft is empty) |
| `/theme [midnight\|arcade_hi\|paper_light\|mono\|muted\|muted_warm\|muted_green\|muted_dusk\|muted_graphite\|solarized_dark\|nord\|dracula\|gruvbox_dark\|catppuccin_mocha]` | Cycle or set color theme preset (persisted via `/api/v1/tui/preferences`) |
| `/lang [ko\|en]` | Toggle or set UI language (persisted via `/api/v1/tui/preferences`) |
| `/account` | Open Account, Session, Token & Multi-Account Provider overlay |
| `/help` | Open dynamic keymap help |
| `/restart` | Request graceful TUI restart (re-execs `masc-tui` while preserving owned server) |
| `/quit` | Quit MASC TUI cleanly |

### Korean IME Support

When your keyboard layout is set to Korean 2-set Hangul while **unfocused**
(navigation, Ask choices, or Approval Strip), single-key Latin shortcut mapping
(`Keymap.allows_ime_replay`) lets bare navigation keys continue to work without
switching input methods. Inside focused text inputs (composer, filter, modals),
Korean input is preserved verbatim.

From Keeper Chat, open `/discord-reply` in the command palette and select a
Discord message from loaded history. The reply form shows the original message
ID. Enter sends the reply to Discord. While delivery is pending, Enter checks
the same operation. A completed receipt shows the Discord message ID for your
reply. A same-connection retry uses the original operation ID and text. After a
reconnect, the TUI can still check that operation within the current session.


## Surfaces: 6 Workspaces & Sub-Tabs

### `1` Pulse

The organization cockpit (`lib/masc_tui/screens_core/screen_pulse.ml`):

- **4-KPI Hero Band**: live fleet counts (`running/total`), 24h turn volume,
  sandbox infra mix (`vm · ssh · dk`), and 24h verification / spend summary.
- **Attention Queue**: live pending Asks, held Tool Approvals, Gate items, and
  Goal confirmations.
- **Group Overview**: Keepers grouped by `keeper.group` with 24h activity
  sparklines and health/spend rollups.
- **Goals, Scorecard & 24h World Pulse**: active Goals summary and workspace
  health snapshot.
- Selecting a Keeper row and pressing `Enter` dives straight into that Keeper's
  6-tab view.

### `2` Work

Six 1st-class sub-tabs (`[` / `]`, and Left Navigation Sidebar `b`):

1. **Goals** (Goals & Verifications): side-by-side Goals list and
   Verification requests (`Tab` switches pane; `Space` cycles the Goals phase
   filter All → Active → Verifying → Held → Closed; `S` cycles Goals sort
   Phase → Progress → Recent; `Enter` dives into Goal or Verification detail;
   `v` toggles Verification view between `Pending` and `All`; `n` opens `#goals`
   proposal modal). Inside **Goal Dive**, use `Tab` / `←` / `→` to switch
   between **Linked Tasks** and **Verifier Runs & Evidence**, `↑`/`↓` to select
   any linked task or verifier run, and `Enter` to dive straight into
   **Task Dive** or **Verification Dive**.
   - Goal hotkeys: `a` advance/approve (when `Awaiting_confirmation`, shows the
     proof, and `Enter` confirms the Goal with it; resumes when `Paused`,
     unblocks when `Blocked`, reopens when `Completed`/`Dropped`), `c` request
     completion verification (when `Executing`), `x` pause (or opens the
     drop-reason modal when already `Paused`).
   - With the **Goals** list focused, `B` blocks a goal and `a` unblocks it.
     To record progress, select a goal and press `T`. Enter a value such as
     `12 of 30`, press `Tab` and enter evidence such as `note:west shelf count`.
     To cite a workspace Board post, type `board:` and paste the post number
     copied with `#`. Press `Enter` to save. This leaves the goal's phase
     unchanged. If the criterion changes while you type, review the new
     criterion and reopen the form. The detail shows the latest value for
     the current criterion, who recorded it, when and the evidence.
   - Verification hotkeys: `a` approve verdict, `x` reject modal (both guarded
     locally when already resolved or superseded). Press `h` or `X` to
     correct the model verdict for the selected verification request.
     The task and request IDs must both match. A pending submission with no
     verdict cannot open a correction for an earlier submission. Inside
     **Verification Dive**, press `v` to switch between **Evidence**
     (GraphQL `Query.verificationEvidence`, which needs `CanAdmin`), **Summary**
     (GraphQL `Query.verificationSummary`), and **Rocq**
     (GraphQL `Query.verificationRocq`). The Rocq tab reads the current source
     comparison on entry and when the server reports input changes.
2. **Tasks**: workspace task backlog (`Space` cycles the status chip
   All → Active → AwaitingVerify → Todo → Unlinked → Done, `/` narrows by title
   or id within the chip, `Enter` dives into Task detail, `n` opens new
   Task form, `x` opens Task cancel modal). Press `h` or `X` to correct a
   verdict. A task awaiting verification uses its current request. Otherwise,
   the shortcut needs a complete sample with one matching submission.
   Use **Harness** to choose among recent verdicts. Selecting a task inside
   a Goal never opens a correction for another task in the same Goal.
3. **Schedules**: dedicated 1st-class scheduled automations list (always
   reachable even when tasks or schedules are empty; `n` opens new Schedule
   form).
   - Choose the Keeper and write the prompt it should receive.
   - For `once` or `every 30m`, set **First run** to a positive delay
     such as `90s`, `10m`, `2h` or `1d`. The delay starts when the server
     receives the request.
   - For a daily wake, enter `daily 09:00 Asia/Seoul`. Seconds are optional,
     as in `daily 09:00:30 +09:00`. For weekdays at 9 a.m. in Seoul, enter
     `cron 0 9 * * 1-5 KST`. The five fields are minute, hour, day of month,
     month and day of week. End either rule with a region the server knows,
     such as `America/New_York`, or a fixed zone like `UTC`, `KST` or `+09:00`.
   - For daily or cron, leave **First run** blank for the next matching time.
     Enter a date (`YYYY-MM-DD`) to start on or after that day in the rule's
     time zone. For example, a weekday rule starting Saturday `2027-01-02`
     first runs on Monday `2027-01-04` if you submit it before the weekend.
     A delay like `10m` overrides the first wake only. Invalid input leaves
     the form open for correction.
4. **Inbox** (Action Inbox): unified operator triage queue (see
   [Approvals](#approvals) below).
5. **Candle & Scorecard**: fleet Candle ledger (`Query.candleLedger`),
   policy/half-life status, Keeper balances, unattributed payout diagnostics,
   and group/fleet performance scorecard.
6. **Harness** (Harness Health): the recent verdicts, evaluator calibration
   metrics with the time of the last verdict, and selected verdict detail (`Query.harnessHealth` via `GET /graphql`)
   including exact 64-hex `notes_hash`. A review that ended without a verdict is
   not on this tab; its request says so in the Verification pane of **Goals**.
   Press `/` to find a verdict by verification request ID when the review
   recorded one. Select the verdict and press `y` (approve) or `n` (reject).
   Enter your reason. The correction stays attached to the selected
   `notes_hash` even if the list changes while you type. It leaves task
   status unchanged. Saving from the terminal withdraws any previously
   shared excerpt for that submission from future examples. The title and
   verdict can still appear. To share an excerpt, open **Work → Tasks** in
   the dashboard, preview the submission and select it before you save.

#### Approvals

When Patchbay asks a person to approve a tool and `[approval].wait_sec` is
zero, the Keeper leaves the question in Gate and releases the turn. The
server checks who can decide each request. A personal Keeper owner can
answer a human review for that Keeper. Slack reviews require the registered
owner. Ordinary Gate decisions still require administrator access.

Pending decisions appear in two places.

- **Fast Approval Strip**: whenever an actionable item is waiting (held Tool
  Approval, Gate request, Ask, or Goal confirmation), a 1-row strip appears
  above the composer on every workspace.
  - For **Tool Approvals** and **Gate** items: press **`Y`** (unfocused) or **`Alt+Y`** (from composer) to approve, and **`N`** / **`Alt+N`** to deny (opening the reason modal for Gate rejection).
  - For **Asks**: the strip displays honest Ask actions (`[Y] Answer Ask · [N] Skip · [J] Inbox`). Pressing **`Y`** / **`Alt+Y`** opens the dedicated **Ask Answer Modal** (never blindly submitting choice #1, and preserving any composer draft). Pressing **`N`** / **`Alt+N`** skips **all** questions in that Ask honestly.
  - **One press answers one request.** A key that is held down does not go on to
    the next request, whether it is `Y`, `N`, `a` on a verification or a Goal,
    or a letter or `Enter` on an Ask.
  - **A request that comes up by itself takes no answer in its first 1.2 s**: an
    arrival, the next one after an answer, or what the strip shows on a screen
    you just opened. A row you select and a window you open take one at once.
    A toast says when a press was not taken. Let go of the key, wait half a
    second and press again.
  - An Ask with several questions takes them one press at a time. With `Enter`
    alone each question waits 1.2 s for its press; a letter in between shows
    that you let go, and then there is no wait.
  - A Tool Approval answer toasts what the server did with it: the waiting
    call took it, the call had stopped waiting and the answer applies when
    the same call is retried, or no call was waiting. In the last case
    nothing is recorded, the item stays, and the held approvals are read
    again.
  - For **Goal confirmations**, `Y` confirms nothing: it opens **Goal Dive**.
    There `a` shows who verified the Goal, when, and the evidence, and `Enter`
    confirms the Goal with the proof on screen. When nothing proves the Goal,
    the dialog says so and `Enter` sends nothing.
- **Dedicated Ask Answer Modal** (opened via `Y`/`Alt+Y` on an Ask, `J` teleport on an Ask, or `Enter` on an Ask in `Pulse` / `2 Work → Inbox`):
  - Supports **single-select**, **multi-select** (`Space` toggles checkboxes), **multi-question** Asks (`[`/`]` or `Tab`/`Shift+Tab` switch questions with per-question progress chips `✓`/`⊘`/`○`), **UTF-8 free-text** (`i` enters text editing when `allow_free_text` is enabled; `Esc` exits editing while preserving the draft), and **skip** (`⊘`).
  - Press `↑`/`↓` (`j`/`k`) to move the cursor across all choices (scrollable, never capped at 4), `J`/`K` (or `Shift+↑`/`↓`) to scroll long prompts, quick-pick letters (`a..f`, `h`, `l..z`) to select/toggle choices, `Enter` to confirm/advance/submit, `Ctrl+Enter` / `Alt+Enter` to submit all questions at once, `C` to jump directly to the Keeper's Chat, and `Esc` to close while preserving the underlying view and composer draft.
  - What you picked or typed stays with its question until the server has the answer, whatever closed the modal: open the Ask again and it is there. Only the marked choices, or the marked text, are sent.
  - **Live Status Guard**: if the Ask is already answered, withdrawn, or in-flight in live attention state, the modal displays a clear banner and disables duplicate submission.
- **Action Inbox (`2 Work → Inbox`)**: press `J` (`Alt+J` or `/jump`) from
  anywhere to teleport to the highest-priority blocked item (opening the Ask Answer Modal immediately for an Ask; pressing `Esc` leaves you focused on that Ask in Inbox). When a **single-question, single-select** Ask is focused, press **`a`–`d`** for instant submission (multi-question or multi-select Asks open the Ask Answer Modal pre-selected instead); press **`C`** to jump directly to the Keeper's Chat. In-flight submissions stay visibly tracked until acknowledged by the server.

### `3` Knowledge

Four 1st-class sub-tabs (`[` / `]`, and Left Navigation Sidebar `b`):

1. **Board**: workspace posts with Signal-only vs All filtering (`s`), Sort
   cycle (`S`: `recent` / `hot` / `trending` / `updated` / `discussed`), live Hearth picker (`h` via
   `Query.boardHearths` over `GET /graphql`), and Succession Chain folding (`Space` strictly
   expands/collapses chains). Press `Enter` to open the thread. Use `Tab` to go
   between the post and the full comment reader. In the reader, `<`/`>` selects
   a comment and the arrow or page keys scroll through its Markdown.
   Use `c` to reply, `y` to copy what you are reading, and two presses of
   `+`/`-` to vote. Press `#` to copy the post number, even while reading a
   comment. In a post or comment form, `Ctrl+Y` copies the current field.
   - **Workspace post.** Press `n`, fill in the title and body, then press
     `Enter` to publish. An `@mention` alone leaves the post visible to the
     workspace. A sub-board's writing rules do not restrict who can read it.
   - **Direct post.** After `n`, press `Ctrl+D`. Put the Board addresses
     (`@name`) in the title or body. Press `Enter` to check the readers.
     Use the arrow keys or `Page Down` to see a long list. Press `Esc` to
     edit and check again, or `Ctrl+P` to publish to the confirmed readers.
     The author, the recipients and the owners of the addressed Keepers can
     read the thread.
     Direct posts take text only. While editing, `Ctrl+O` switches the draft
     back to workspace visibility.
   - **Your personal Keeper.** From outside the form, press `@` then `p`.
     Select a Keeper by name with `j` or `k` and press `B`. This opens a
     Direct draft with that Keeper's Board address on the first line.
     Type a title, press `Tab` and add your message below the address.
     Check the recipients with `Enter` before pressing `Ctrl+P`. This works
     before assigning a Runtime. Posting does not start a chat or wake a
     personal Keeper.
   - **If a Direct post gets no confirmation**, press `Ctrl+P` on **Check
     publication**. This checks the original text, recipients and submission
     number. It cannot create a post. If the Board finds the post, the TUI
     shows its number. Press `Esc` to close the form and `n` on the Board to
     resume the check. The TUI keeps one pending send in memory. Quitting,
     switching accounts or workspaces, or losing posting access clears it.

     A failed check does not tell you whether the original post was saved.
     For example, an address may now refer to a different Keeper. Check
     the Board before starting over. Once the request has finished, `Ctrl+N`
     keeps the text as a new draft and discards the old submission number.
     Check the recipients with `Enter` again. Pressing `Ctrl+P` on that new
     recipient list can publish a second copy.
   - **Your own posts.** Focus the post and press `e` to edit its title and
     body, or `x` to close it with a summary. To link a follow-up, paste just
     its post number. Closing keeps the existing comments and stops new ones.
     To reopen a closed post, press `x` and confirm with `Enter`. If asked to
     reload, read the current version before pressing the key again.

   Use the TUI and server from the same build. Checking and publishing a
   Direct post requires the server's `boardDirectRecipients` query and
   `createDirectBoardPost` mutation. The v0.92.0 server lacks both.

2. **Wiki**: shared `.masc/wiki/` index, lint status, and Markdown preview
   (`Enter` opens Wiki Dive with outgoing links, backlinks, and revision log;
   `e` opens inline Markdown edit modal; `Ctrl+E` opens in `$EDITOR`; `y`
   copies Markdown body; `o` opens the first `http(s)` URL). A save toasts the
   revision it wrote, as a warning when the journal or index write failed, and
   the page is read again. With the page card focused or zoomed, `<`/`>`
   selects a body link to another existing page (reversed, with the target's
   summary under the title), `Enter` opens it, and `Esc` returns to the page
   and link it was followed from.
3. **Artifacts**: dedicated 1st-class tab for live published artifacts
   (`Query.publishedArtifacts` + on-demand detail). Structured HTML DOM
   rendering (`Html_doc`: strips `<script>`/`<style>`/`hidden`/`aria-hidden`,
   renders headings, CJK-wrapped paragraphs, aligned tables, links, image
   badges), rich Markdown (`Markdown`), and pretty-printed JSON. Press `v` to
   toggle Rendered Document vs Raw Source, `< / >` (`{` / `}` alias) to step revisions, `c` to
   toggle confirmation check (`/api/v1/published-artifact-checks`), `P` to
   toggle external sharing (`/api/v1/published-artifact-shares`), `Y` to copy
   the reader link, `y` to copy raw body, `e` to export locally, `o` to export and
   open in browser, `H` to copy SHA-256, `z` to zoom, and `Enter` for
   **Artifact Dive** (`/` + `n`/`N` in-document search).

   An administrator can press `P` in the artifact viewer to share the
   publication. Anyone with the link can read the latest revision while
   sharing is on. `Y` copies the server's `/shared/artifacts/<id>` link
   using `http_base_url` in the `[transport]` section of `runtime.toml`.
   Copying leaves sharing unchanged. Private documents and servers without
   a configured address leave the clipboard alone. If the viewer needs a
   fresh reading, try `Y` again after the document loads. Press `P` again
   to revoke access. This does not erase copies already made.

4. **Memory**: World Memory overview, Claims/Conflicts, Librarian writer status
   (`a` quick `resume`, `A` recovery act modal supporting `resume`, `adopt`,
   `restart_reading`, `skip_item`, `skip_line`), plus `[v]` sub-views:
   - **Diff & Flow**: **Memory Flow** Braille time-series chart (`g` toggles
     `Flow ▲/▼` vs `Net Total`, overriding the global `Home` / jump-to-top
     binding on Memory screens including `Memory_diff_dive` and `Keeper_memory`;
     use `Home` to jump to top) and **Temporal Diff Scrubber** (`w` cycles
     `24h` → `7d` → `30d`, `m` toggles World vs Keeper scope, `Enter` dives
     into `rev A..B` revision diff).
   - **Health & Ledger**: memory health of every Keeper you may read
     (`Query.keeperMemoryHealthFleet` via `GET /graphql`) and workspace memory
     ledger (`Query.workspaceMemoryLedger` via `GET /graphql`).
   - **Context**: workspace-wide ordinary & source-bound memory context summary
     (`Query.workspaceMemoryContext` via `GET /graphql`).

### `4` Keepers

Three fleet modes (`[` / `]` when pane 0 is focused):

1. **Companies**: Keepers grouped by `keeper.group` (`Space` folds/unfolds the
   selected group).
2. **Attention**: triage-first ordering putting Keepers needing operator action
   or failing at the top.
3. **24h Wall**: fleet-wide 24-hour activity sparkline wall with turns and cost
   columns.

The **Ctx** column shows the context fill the server measured for the Keeper's
newest turn. `~42%` marks the server's estimate. A short word in its place
(`대화 누적` / `cumulative`, `기록 없음` / `no record`, ...) says why the turn has
no measured fill. Cost and tokens come from `keeper-costs` over the window
the label names (`24h`).

A Keeper whose TOML did not read shows as a red `✕ <name>: <error>` line under
the list instead of a row. Fix the TOML; the Keeper returns as a row on the
next roster refresh.

Press `n` on **Keepers** to open Settings targeted at creating a new Keeper.
On **4 Keepers** or inside **Keeper Dive**, press `W` to smartly wake, boot online,
or resume the selected Keeper (automatically matching paused/offline/running
state), or press `D` twice within 2.5 seconds (`Esc` cancels without popping the
dive) to shut down the selected Keeper to offline. Shutdown guards: `[D]` uses a
2.5-second 2-press arm, `Ctrl+K` (`Keeper: Shutdown`) and `[x]` open the
confirmation modal requiring the exact Keeper name, and `/down [name]` in the
composer is an explicitly typed immediate command (consistent with `/quit`).
The same lifecycle controls are available from `Ctrl+K` (`Keeper: Wake / Online`,
`Pause`, `Resume`, `Shutdown`) and slash commands (`/wake`, `/up`, `/boot`,
`/resume`, `/pause`, `/down`).
When focusing the right split pane (`Tab`) or diving into any Keeper (`Enter`,
or `c` straight into Chat), the top sub-tab bar syncs to all **6 Keeper tabs**
(`[` / `]` cycles tabs; `lib/masc_tui/core/nav.mli`):

1. **Chat** (`Keeper_chat`): live streaming conversation (`POST /api/v1/keepers/chat/stream`),
   per-Keeper durable drafts, pending-delivery states (`Queued`, `Sending`,
   `Pending_processing`, `Confirming_delivery`), tool/thinking/origin toggles,
   and turn interrupt (`Ctrl+X` or `Esc` during an active turn).
2. **Trace** (`Keeper_trace`): unified 4-section inspector (`t` or `{` / `}` cycles sections):
   - **Context** (`Trace_context`): per-turn context window & execution-flow inspector backed
     by live `/turn-records`, `/turn-flow`, `/provider-input`, `/cache-outcome`,
     `/next-request`, `Query.keeperPromptCaptures`, `/prompt-capture`, `/prompt-diff`,
     `/turn-transcript`, `Query.keeperToolCallsByExecutionIds`, `Query.keeperCheckpoints`, and
     `/operator-note`, with SSE auto-refresh and live retry/checkpoint/native-tool
     progress tracking. Press `<`/`>` to step turns and `v` to cycle all **6 views**:
     **Composition** (context occupancy bar, carried history reach, stacked
     prompt/tool/message composition, and Next-Request Forecast band), **Turn Flow**
     (per-turn Intake · Failover attempts · parallel tool batches · block diff
     details · `memory_os` recall waterfall), **Exact Input** (wire-captured parts
     list, lazy `Enter` part viewer, access notice for denied reads, and Cache
     Outcome TTL + message-diff diagnosis), **Input Map** (SHA-256/bytes proof
     table), **Response** (turn transcript joined by `execution_ids`), and
     **Prompt Blocks** (multi-turn Time-Machine & Turn Diff). The selected turn
     supplies the block list. `Query.keeperPromptCaptures` lists captured turns.
     The TUI requires an Admin session to display capture text (`/prompt-capture`)
     and turn comparisons (`/prompt-diff`). Press `Space` to cycle `Block Text` →
     `Block Diff` → `System Prompt` → `Assembled`, `w` to jump to `Block Diff`
     and cycle the comparison turn, and `<`/`>` to step through
     captured turns. `Ctrl+T` → **Context** opens a summary drawer. Press
     `Enter` there to open the full view. Keeper lifecycle and context actions
     are available via `/ctl`.
   - **Tools** (`Trace_tool_calls`): per-Keeper tool statistics summary (`Query.keeperToolStats`), `Query.keeperToolCalls` table,
     unfolded `Json_tree` payload viewer, and lazy `Enter` `/tool-result` fetch.
   - **Logs** (`Trace_metrics_logs`): remote-safe HTTP telemetry & sandbox stdout/stderr viewer (`v`
     toggles `Query.keeperMetrics` vs
     `/api/v1/gate/keeper-sandbox-logs`; zero local filesystem reads).
   - **Runtime** (`Trace_runtime`): per-Keeper runtime execution trace
     (`/api/v1/keepers/:name/runtime-trace`).
3. **Memory** (`Keeper_memory`): `[v]` cycles 4 per-Keeper sub-views — **Diff & Flow** (scoped
   Temporal Diff `[w]`, **Memory Flow** Braille chart where `[M]` toggles
   between `Flow ▲/▼` and `Net Total`,
   **Retrieval Heat** stacked bar, Librarian recovery `[a]`/`[A]`), **Health**
   (`Query.keeperMemoryHealth`), **Facts Tree**
   (`/api/v1/keepers/:name/memory-facts` with `Enter` category expand/collapse),
   and **Journal** (`/api/v1/keepers/:name/memory-journal?limit=50&activity=1`).
4. **Work & Sandbox** (`Keeper_work_sandbox`): split overview combining Keeper's
   work (Board judging counts, turn cadence, assigned Tasks, Goals, Schedules,
   Board posts, and Candle balance/equipped portrait items) and
   Sandbox (backend, network mode, agent socket, shim parity, 24h tool metrics,
   and on-demand probe `[p]`). In the detail pane, press `<` or `>` to try
   on the previous or next catalog item. The cycle includes the current
   outfit. Each preview shows the slot, observed price, ownership and any
   Candle shortfall. The terminal draws from the selected Keeper’s Items
   response. Press `S` to cycle Auto, Classic, Gothic and Gore. Auto picks the
   Keeper’s name-derived style. Press `w` to visit the Keeper’s chapel,
   then its eclipse, then return to the portrait. Each visit gives the image
   model the server’s local date and time, the Keeper’s current ordinary
   memories and its worn outfit. Return at night and the model can imagine
   what the same Keeper is doing then.

   While the scene is open, candlelight or an eclipse shadow moves across
   the painting. At each quarter hour the wardrobe requests a new moment.
   Reduced motion leaves the light still. Clothing try-ons and the style
   control apply to the square portrait. With no ordinary memories, the
   wardrobe shows an empty scene.
   When an item shows `R  Draft request in Chat`, press `R` to prepare a message
   to the selected Keeper. For a purchase, the draft includes the displayed
   maximum price in milli-Candles and the equipment slot. An owned item only
   requests equipping. Review, edit and send the message in Chat. Existing
   draft text and attachments stay with that Keeper.
5. **Config** (`Keeper_config`): in-place editor of Keeper TOML fields (`↑`/`↓`, `←`/`→`,
   `Enter`, `d` dry-run diff, `Ctrl+S` save, `Delete`/`Ctrl+D` remove, `/`
   filter, `e` full Settings, `a` this Keeper on the **Models** screen). Works
   identically in both Keeper Dive and the `4 Keepers` split preview right pane.
6. **Identity** (`Keeper_identity`): per-Keeper OAuth & GitHub identity manager (`l` OAuth login or
   GitHub SSE device flow login, `L` poll OAuth attempt status, `r` refresh
   identity, `a` / `Enter` switch OAuth enabled/disabled, `U` twice within 2.5 seconds
   disconnect OAuth, `K`
   masked GitHub PAT modal — secrets are never echoed or logged, `y` copy OAuth
   authorize URL or GitHub device code; graceful `CanAdmin` notice on 401/403).
   A service held under an account other than `default`, or with an account
   whose tool list does not read, lists each account on a row under the
   service's row. `r` and `U` act on the selected account's row; on the
   service's row they reach no account. `l` on the service's row or the
   `default` row logs `default` in; the service's row says `no default` when
   `default` is not held. A login under another account starts from the
   dashboard's Keeper settings. The selection stays on the row it names as rows
   come and go; when an account's row goes, it moves to the service's row, and
   when the service's row goes, nothing is selected until a key moves.
   When the account folders cannot be listed, the service's row says so and
   acts on `default`.

### `5` Runtime

To wire a multi-model panel deliberation preset, open **Lanes → Workflows** (Patchbay view) in the [web dashboard](guides/patchbay-walkthrough.md).

Six 1st-class sub-tabs (`[` / `]`, and Left Navigation Sidebar `b`):

1. **Models**: which model answers each Keeper, and which account pays. One
   sentence on top says whether every Keeper can be answered now. Below it:
   - **Orders**: the models to try, first to last, with the Keepers that use them.
     The dot tells whether a model can answer, and the one that answers now is
     marked. A resting model says when it returns. Orders that no Keeper and no
     patch uses are folded into one line, and `d` on it removes all of them.
   - **Shared model accounts**: each service with its accounts in the order they
     are called, their 5-hour and weekly use, when a resting account returns, and
     how long ago an account that needs you refused.
   - **Internal jobs**: the models for work that is not a Keeper's answer. A job
     without models of its own follows the default order. `Enter` on that line
     copies the models of the order that can do the job into it, `+` gives it
     one model instead, and the settings of the job make it follow the order
     again. A job that does not run says what it lacks: a limit on its answers,
     a model, or an account that can do the job. The jobs that somebody does now,
     and those that are off, are folded into one line, and `Enter` shows them. The
     top of the screen counts the jobs that nobody does.

   The last lines of the screen name the keys that work on the selected line:

   | Key | Action |
   |---|---|
   | `Tab` / `Shift+Tab` | Go to the next / previous part |
   | `/` | Go to an order, a model, an account or an internal job by its name, also when it is folded away |
   | `f` | Go to the next line that needs you: an account to sign in to, a key to replace, a job nobody does. The key line says how many there are, and which one you are on |
   | `Enter` | Change the selected model, or open the settings of the order, account or job |
   | `+` | Add a model after the last one |
   | `<` / `>` | Move the model or the account earlier / later |
   | `e` | Replace the selected model everywhere it is used, or choose the one to replace |
   | `d` | Take the model out, disconnect the account, or remove the order. Before an account goes, the models that only it answers are listed |
   | `x` | Stop sending the values set on this model, such as a temperature |
   | `*` | Set the models for all Keepers: they are called in the order they are added with `+` |
   | `n` | Make a new order, and leave the Keepers on theirs |
   | `w` | Move Keepers to another order |
   | `c` | Set the context limit of the orders that have none of their own |
   | `a` | Connect a model account |
   | `l` | Sign in to the account again, or see the command that does it, or replace its key |
   | `t` | Ask the models of the order, or the account, for one short answer |
   | `u` | Undo the last change |

   Type to narrow the list. Use the arrow keys to choose a row, then press
   `Enter`. A full model ID with one match is enough. If two services offer
   the same ID, choose one or type the service ID before the model ID. A
   second match arriving while you type clears an automatic choice.

   For a new order you can type the first model, its effort and the order's
   context limit together, as in `gpt-6.2-sol high 200k`. Use the ID that
   your service lists. `←` and `→` change the effort. To call a model
   outside the list, select its service or name it explicitly, as in
   `codex gpt-nova-7 high 300k`. For a model with no known context size
   the size you give is the model's own. The window asks for any missing
   size and whether the model reads images.

   To see more models, choose the account's `Find more on …` row and press
   `Enter`. A change of settings retires replies from the old file. Press
   `Tab` to review the remaining steps of a new order, then `Enter` to save
   them. A refused change reopens the list with the reason. While a list
   or field is open, what you paste goes into it or nowhere.

   `a` lists what can be connected: first the logins, keys and model servers
   that are on this computer already, which `Enter` connects, and then every
   service. A client's login opens in the window, or the window names the
   command that signs in. A key is pasted there. When nothing comes of it, the
   window says why and still holds what you wrote. When no order would call
   the new account, the window asks where to put it. In a settings file without an
   order the account makes the first one, and every Keeper goes by it. A server by its
   address cannot do that, as its model is not known yet: press `n` to make an order
   first. The new account is asked for one short answer right away. The window says
   what came of it and what calls the account now, and `u` takes the connection
   back. When steps call nothing but an account you take out, the window lists
   them, and `y` takes them out with it. A login that was made here stays on this
   computer when its account is taken out: `a` lists it again, and `Ctrl+D` on it
   removes it.

   The screen reads `Query.modelSettings` and `Query.modelConnections`, and
   writes under `/api/v1/runtime/models`. A login goes to
   `/api/v1/setup/host-accounts/login`, and another key for an account to
   `/api/v1/setup/credential`. All of it is for operators only.

   | Before | Now |
   |---|---|
   | Runtime → Quotas & Credits | **Shared model accounts** on this screen |
   | Runtime → Failover Lanes | **Orders** and **Internal jobs** on this screen, and **Internal job runs** for the runs |
   | `/lane` | The keys above, for an order and for an internal job |
   | Settings → Providers & Models, Routing & Failover | This screen. For anything it does not show `runtime.toml`: press `,` and then `Ctrl+E` |
2. **Efficiency & Spend**: 4-KPI summary strip, 24h **Prompt Cache Hit Rate
   (%)** Braille chart, 24h dual-axis throughput/spend chart, and group/keeper
   cost efficiency table (live updates via view-scoped `models/metrics/stream`
   SSE).
3. **Internal job runs**: the recent runs of the internal jobs, newest first.
   `Enter` opens a run with its input and output, and `/` filters the list.
4. **Tools & Usage**: live tool telemetry, HITL quality, skills, prompts & presets
   (`v` cycles **5 sub-views**):
   - **Usage Calls**: `w` cycles `24h/1h`, `7d/1d`, `14d/1d` with totals strip,
     `Calls`/`Failed`/`p95` Braille curves, newest-first bucket table, and
     failure-class breakdown. Press `y` to copy the selected period's totals,
     latency percentiles, observation time and freshness as JSON. The daily
     view receives `tool-metrics/series/stream` frames. A bucket with no calls
     has no latency sample. Failure rates count settled calls only and are
     unavailable when every call is deferred. A metrics notice
     refreshes an open longer period or tool detail with its own GraphQL read.
   - **Catalog Tree**: Domain → Family → Tool 6-column table, each tool with
     its measured calls (GraphQL `Query.dashboardTools`); press `Enter` for **Tool
     Detail Dive** (description, schema, live per-tool series, and `[e]`
     stateless MCP `2026-07-28` Tool Executor).
   - **Keeper Surface & Skills**: `<`/`>` steps keepers to inspect live
     `effective_keeper_surface` budgets/origins alongside GraphQL `Query.skills`
     (`Enter` opens **Skill Dive** for SKILL.md read/edit/preview/delete/create/refresh;
     `n` creates a skill, `R` refreshes the skill catalog).
   - **Quality & Gate**: tool-quality success/latency/failure telemetry
     (GraphQL `Query.toolQuality`), gate tool events
     (GraphQL `Query.gateToolEvents`), and per-keeper waiting inventory
     (GraphQL `Query.keeperWaitingInventory`).
   - **Prompts & Presets**: 3-section manager (`< / >`) for system
     **Prompts** (`e` override, `x` reset), **Presets** (`n` create, `x`
     delete, `a` opens the detail and asks, a second `a` there restores),
     and live
     **Async Requests** (GraphQL `Query.asyncRequests`).
5. **Connectors**: dedicated 3-pane screen (`Tab` switches panes). Left top:
   Channel Gate Connectors with their bound channels and binding count (`n`
   opens the Connector bind form: connector name such as `discord`, channel ID
   with live names picker (GraphQL `Query.gateConnectorNames`) via `←`/`→`, and the Keeper
   to bind via `?name=<connector>`). Left bottom: the selected connector's
   bindings (channel name, channel ID, Keeper); `U` twice within 2.5 seconds
   unbinds the selected row. Right: Connected MCP Clients + Browser/Addons
   summary. A connector with a gateway socket (Discord, Slack) shows its gateway
   state, bot token presence, last READY and trigger policy above the bindings;
   Discord adds the bot name, server count, directory state and the directory
   reads that were denied or failed. Slack's token line says each Keeper app
   has its own token, and its bindings pane says Slack keeps no bindings: each
   Keeper answers through its own app. A binding row or gateway state the client
   cannot decode fails the connector read, and a binding store the server cannot
   read is shown as unreadable, not as empty.
6. **Addons & Browser (Operator)**: dedicated 2-pane operator cockpit (`Tab`
   switches panes; press **`p`** to toggle the **Package Catalog** backed by
   `/api/v1/lane-addons/package-catalog` & `/api/v1/lane-addons/package-preview`.
   The catalog lists the installed packages under the workspace packages folder,
   one line per package as `id @ revision`, with refused manifests grouped after
   them; it takes no directory, never lists workspace folders, and `Enter` loads
   the package preview):
   - **Left pane — Addon Lanes**: `GET /api/v1/lane-addons` table (`Addon`,
     `Presence` `LIVE`/`RETAINED`, `Phase`, `Exec`, `Obs#/Rows`, `Decl`) with
     bottom detail & operator status strip (`instance_id`, `host_requests`,
     `visibility`, `action_schema`, latest action receipt, slice rows, and
     pending addon asks). Operator hotkeys: `n` attach, `e` declaration create/save,
     `c` execute addon action, `O` observe, `D` inspect slice, `x` open detach confirmation and enter the instance ID, `y`
     copy ID (full CLI via `/addon`).
     The action form and `/addon act` share pending requests. The detail pane
     shows `/addon status <instance_id> <request_id>` for a read-only check.
     The TUI rechecks queued and running requests on Add-on updates while
     their worker is live. If it leaves the list, the Installations detail
     pane keeps the original IDs and manual commands, even on an empty list.
     Repeating the same input on the same worker checks the old request first. A known
     queued request that has finished allows a new execution. After a lost
     response, a lookup rejected with HTTP 400 can lead to admission under
     the original ID, only when you resubmit that input. The server decides
     whether it already accepted it. If a refusal of the original submission
     arrives while you are checking it, the editor keeps your input and the
     next submission starts a new request. A late refusal or confirmation
     can also correct a failed lookup on the same open form. For queued
     work, a subsequent Add-on refresh can report the result and clear the
     old lookup error without closing the editor. After an edit or close,
     the final result still appears as a notification without changing your
     draft. Another action or status request takes over the notification.
     If a refresh confirms the same tracked request while `/addon status`
     is waiting, a later connection error from that read leaves the confirmation
     visible. You can find the failed manual lookup in the incident history.
     Pending IDs and input digests survive a reconnect to the same account,
     credentials and workspace in this process. A change of owner or workspace,
     signing out or closing the TUI clears them. An `outcome_unknown` result
     may already have had an effect. After checking the external result,
     `/addon forget <instance_id> <request_id> --allow-duplicate` drops only
     the local record. It cannot cancel the action. A new execution may
     duplicate it.
   - **Right pane — Browser Clients & Open Tabs**: top table shows connected
     clients (`GET /api/v1/dashboard/browser-lane/clients`) plus
     `inventoryIssues` warning rails; bottom table shows per-tab listings
     (`POST /api/v1/dashboard/browser-lane/read`) fetched on client selection and
     on-demand with `t` (zero idle polling). Operator hotkeys: `Space` toggles
     Clients/Tabs focus, `c` interact modal, `O` capture scene, `W` capture
     screenshot, `y` copy tab URL, `o` open tab URL (full CLI via `/browser`).

### `6` Infra

Four 1st-class sub-tabs (`[` / `]`, and Left Navigation Sidebar `b`):

1. **Sandboxes**: fleet inventory of MicroVM guests (presence, agent socket,
   shim parity, volume), SSH pools (reachability, active/max sessions), and
   Docker keepers (`Enter` opens Sandbox Dive inspector; `p` probes selected
   keeper or all).
2. **Repos & Changes**: registered repositories (`n` opens add-repo modal, `o`
   opens repository URL, `y` copies repository URL) and the selected
   repository's file-writing tool calls from the last 24 hours, with the
   recorded text in the preview pane. Calls the server could not read are
   counted in the changes card's subtitle.
3. **Code**: workspace file browser, syntax viewer, and Git inspector backed by
   `/api/v1/workspace/{children,files,search,file}` and
   `/api/v1/git/{status,branches,worktrees,blame,log,diff}`:
   - **Left pane**: lazy collapsible directory tree (`Enter` expands folders or
     opens files; `s` cycles workspace scope across `project`, registered repos,
     and keepers).
   - **Right pane**: syntax-highlighted source viewer (`Code_lexer`, line
     numbers, `y` copies file path/content), `[p]` fuzzy file finder modal,
     `[f]` ripgrep code search modal (`Enter` jumps to file & line), and `[g]`
     cycles File vs Git Status / Branches / Worktrees / Blame / Log / Diff.
   - **File Peek** (`Nav.File_inspector`, opened when inspecting a workspace file
     from a tool call): classifies files into 6 modes (`Peek_code`, `Peek_json`,
     `Peek_diff`, `Peek_markdown` including Obsidian/GFM callouts, `Peek_alphatex`,
     and `Peek_media`; targeting `line > 1` stays in 1:1 `Peek_code` so target-line
     highlighting and scroll offsets match exact line numbers). Press `Space` on
     text formats to toggle wrapped source, `Enter` to open in `Infra → Code`, and
     `Esc` to close. Kitty-protocol inline PNG images also scroll cleanly inside
     Markdown/chat/diagram viewports.
4. **Activity & Logs**: unified chronological **All / Server Logs / MASC
   Events** timeline merging initial `/api/v1/activity/events` backfill, live
   `logs/stream` SSE (`LOG`), and `observer/stream` activity events (`EVT`),
   with `SRC` badge column and scrollable right-hand **Structured K/V Detail**
   pane (`Tab` to scroll). Press `s` to cycle `ALL` → `LOGS` → `EVENTS`, `a` to
   toggle the **Acting Keepers** side-rail (`Enter` dives into
   **Runtime Trace Dive** via `/api/v1/keepers/:name/runtime-trace` or
   **Log Detail Dive**), `Space` to cycle log level filter (`All` / `ERR` /
   `WRN` / `INF`; a level reads its own newest lines), `/` to filter text
   across both logs and events, and `y` to
   copy the selected log message or event detail (`Stream_gap` pill surfaces any
   dropped events honestly).

### Global 2-Pane Settings Overlay (`,`)

Press `,` (or `Ctrl+,`, `Alt+,`, `F10`, or `/config [query]`) to open the
categorized TOML editor backed by `GET /api/v1/config/schema` and
`POST /api/v1/config/patch`:

- **Left Pane (Tree)**: 5 category groups (`1` General & UI, `2` Keepers &
  Companies, `3` Sandbox & SSH, `4` Voice & Integrations, `5` Board, Memory &
  Candle). Navigate with `↑`/`↓`, expand/collapse with `←`/`→` (`h`/`l`), or
  jump directly with `1`–`5` / `[ / ]`. Accounts, models and orders are not
  here: press `Ctrl+L` for the **Models** screen.
- **Right Pane (Inspector)**: press `Tab` to switch between Tree and Inspector
  (preserving your selected row in the current section); `←`/`→` (`h`/`l`) ONLY
  adjust the selected field's value (enum, boolean, or numeric — never
  teleporting back to the Tree); `Enter` cycles enums/toggles booleans
  immediately or opens inline text editing for string/numeric/list fields;
  `tui.theme`, `tui.language`, and `tui.board_sort` apply live and persist via
  `/api/v1/tui/preferences` without leaving false unsaved-change warnings on
  `Esc`; `Delete` or `Ctrl+D` toggles key removal; **`d`** runs a server-side
  **dry-run diff** preview; **`Ctrl+S`** saves atomically and reports the
  effective reload scope (`hot_reload`, `next_turn`, or `restart_required`).
- **`Ctrl+E` or `o`**: escape hatch to edit local `runtime.toml` or an
  existing `<keeper>.toml` in `$EDITOR` (pauses and restores the terminal
  cleanly; unavailable for new-keeper creation, which must be submitted in
  Settings). If something else changed the file while the editor was open,
  nothing is written; press the key again to open the current file with your
  draft beside it.
- **`n`** (on `2 Keepers & Companies` tab): begins creating a new Keeper TOML.

## Operator Tips & Practical Recipes

### Setting Keeper Groups (`keeper.group`)

Add an optional `group` string under `[keeper]` in
`<base-path>/.masc/config/keepers/<name>.toml`. It is the id of a group: the
file name of `<base-path>/.masc/config/groups/<id>.toml`. The server saves
it only when that file exists and reads:

```toml
[keeper]
group = "platform"
```

For an existing Keeper, edit `keeper.group` directly in **4 Keepers → Dive →
Config** (or in the `4 Keepers` split preview Config tab: `↑`/`↓` to select,
`Enter` to edit, `d` for dry-run diff, `Ctrl+S` to save via
`POST /api/v1/config/patch` with `target=keeper:<name>`, `next_turn` reload
scope), in the dashboard Keeper Settings panel (the `keeper.group` field), or
edit `<base-path>/.masc/config/keepers/<name>.toml`. When creating a new
Keeper via `n` on **4 Keepers** (or the `2 Keepers & Companies` tab in
Settings `,`), you can set `keeper.group` directly in the creation form.
In every one of these places the id has to name an existing group file; any
other value is refused with `group '<id>' has no group file; create the
group first`. The TUI has no group editor: write the file, or use the
dashboard **Keepers** tab, which creates the group when a Keeper is assigned
to a new id and edits it from the group chip's **설정**.

- The server trims group names and sends `null` for an absent or blank
  `keeper.group`. In the TUI fleet list, Keepers without an explicit group
  are shown under a shared dash prefix when at least two share one, or under
  `"Other"`.
- **Pulse**, **Keepers (`Companies` mode)**, and **Runtime → Efficiency &
  Spend** group Keepers by this label.
- `keeper.group` only groups Keepers for those views. It is completely
  separate from `mention_targets` (Board `@mention` addresses) and
  `board_interests` (topic keywords for targetless Board discovery).

### Viewing & Editing Addon Lanes, Browser Clients & Open Tabs

- **Models of an Addon's jobs**: open **`5` Runtime → Models** and go to
  **Internal jobs**. A job an Addon declares stands there beside MASC's own,
  and its models are changed the same way.
- **Addon Lanes & Browser Lane Runtime (`5` Runtime → Addons & Browser)**:
  - **Left pane**: live `GET /api/v1/lane-addons` table (`LIVE`/`RETAINED`,
    `phase`, `execution_authority`, `observation_seq`/`rows_count`, declaration
    status) with a detail strip showing `instance_id`, `host_requests`,
    `visibility`, and declared `action_schema` actions. `lane_addon*` events on
    `observer/stream` automatically refresh the table when viewing `5 Runtime`.
  - **Right pane**: connected browser clients (`GET /api/v1/dashboard/browser-lane/clients`)
    with `inventoryIssues` warning rails on top, and per-tab listings
    (`POST /api/v1/dashboard/browser-lane/read`) for the selected client below.
    Press `Tab` to switch panes, `Space` to switch Clients/Tabs focus, `t` to
    refresh open tabs on demand, `y` to copy the selected addon ID or tab URL,
    and `o` to open the selected tab's `http(s)` URL.
- A 2-line Browser & Addons status summary also appears on **`5` Runtime →
  Connectors**.

### Viewing Memory Evolution

- **Workspace-wide**: open **`3` Knowledge → Memory**. Each row groups the
  public records for one shared memory. Press **`s`** to sort by recent
  change, number of changes, or contributing Keepers. **`Enter`** opens the
  selected record. **`M`** cycles the list and the Flow and Net Total charts.
  **`w`** changes the history window, **`D`** pins a revision range and
  **`m`** selects World or Keeper scope. Inspect Librarian writer states
  and press `a` (quick `resume`) or `A`
  (recovery modal for `adopt`, `restart_reading`, `skip_item`, `skip_line`)
  when a writer is stopped.
- **Per-Keeper**: open **`4` Keepers → select Keeper → `Enter` → Memory** tab
  (`[ / ]`, or focus the right split pane with `Tab` and switch to **Memory**).
  Start with the Keeper's memory statements. **`w`** switches between the last
  10 and 100 captured turns. **`s`** switches between recent activity and
  retrieval frequency. **`Enter`** opens the selected memory and its linked
  turn. **`t`** moves through that memory's other linked turns. The reader
  distinguishes ordinary facts included in the captured input from search
  results returned during the turn. Period Diff shows the **Memory Flow** chart (`M` switches
  between Flow and Net Total) and **Retrieval Heat**. Press `v` to reach
  **Health** for Memory OS diagnostics. It charts age and count when the pane
  has room.
- **Pele / Mermaid / Formation Tree Diagrams** (in **`3` Knowledge → Memory**
  with a Keeper selected, or **`4` Keepers → Keeper → Memory**, across all
  keeper-scoped subviews — `Diff/Flow`, `Facts Tree`, `Journal`, `Health`,
  `Context` — and compact widths `< 104` cols):
  - Press **`.`** on an evolution event or ordinary fact to open the **Pele
    3-stage SVG card** (renders live Kitty/iTerm2 pixels on Ghostty, WezTerm,
    Kitty, and iTerm2 — falling back to the active TUI theme palette when
    terminal `OSC 11` was not observed — and falls back deterministically to
    adaptive `Mermaid` text with automatic `LR`/`RL` → `TD` reflow otherwise).
    Ordinary facts outside the last 50 activity events open as an honest
    single-fact current-snapshot chart with no fabricated transition history.
    With no journal event or fact selected, **`.`** opens nothing and reports
    it instead of drawing an unselected memory.
  - Press **`Ctrl+O`** to open the **Formation Tree** (Pele Graph PNG or
    `Memory_tree` text fallback).
  - Inside an open diagram: press **`v`** to cycle `Auto (Pele)` → `Mermaid` →
    `Tree`, **`j`/`k`/`PgUp`/`PgDn`/`g`/`G`** to scroll text lines, **`y`** to
    copy diagram source, **`r`** to retry/refresh, and **`Esc`** to close back
    to the exact prior Memory subview.
  - Opening a Memory diagram in Auto mode starts a Pele render with no time
    limit by default. While it runs, the diagram shows the last confirmed
    render stage and the time since opening. Close the diagram, choose another
    mode, or retry to cancel that render. To set a deadline, add `pele_timeout_s = 45` under
    `[tui]` in the server's `runtime.toml`. The value is in seconds and accepts
    positive integers or decimals. Set it to `0` to run until cancelled.
    Restart the TUI to read a manual edit to this file.
- **Inline ` ```mermaid ` Markdown Rendering**: fenced `mermaid` code blocks in
  Board posts/comments, Wiki pages, Artifacts, Tasks/Goals, and Keeper Chat
  render directly as Unicode box-and-arrow diagrams (with automatic `LR`/`RL` →
  `TD` reflow on narrow viewports and safe code-block fallback for unsupported
  or oversized diagrams).

### Viewing Unified Logs & Live Events

Open **`6` Infra → Activity & Logs**. The left pane merges live server logs
(`GET /api/v1/dashboard/logs/stream`, tagged `LOG`) and MASC `observer/stream`
activity events (tagged `EVT`) into one chronological feed; the right pane
shows structured key/value details for whichever entry is selected (`Tab` to
scroll). Press `s` to cycle `ALL` → `LOGS` → `EVENTS`, `Space` to cycle log
severity filters (`All` / `ERR` / `WRN` / `INF`), `/` to filter text across
both sources, and `y` to copy the selected log message or event detail.

### Viewing, Copying & Exporting Artifacts

Open **`3` Knowledge → Artifacts** (1st-class tab, reachable via `[`/`]`,
`Ctrl+K` Palette, or the Left Navigation Sidebar `b`/`Ctrl+B`). Selecting an
artifact automatically fetches its full content
(`GET /api/v1/published-artifacts/<id>`) and renders a structured HTML
(`Html_doc`: headings, emphasis, code blocks, aligned tables,
`<script>`/`<style>` stripped), Markdown, or formatted JSON preview in the
right pane (`Tab` to scroll). Across the Artifacts list, **Artifact Dive**
(`Enter`), and **Media Viewer**:

- **`v`** — Toggle rendered view vs raw source. Raw source has line numbers, and long lines go on in the next row.
- **`< / >`** (`{` / `}` alias) — Step artifact revisions (older / newer).
- **`/`** — Search within **Artifact Dive** (`Enter` to dive, then `n` / `N` jump to next / previous match).
- **`c`** — Toggle verification check (`POST /api/v1/published-artifact-checks`).
- **`P`** — Toggle CAS share status (`POST /api/v1/published-artifact-shares`); **`Y`** copies the share URL via OSC 52.
- **`y`** — Copy the full raw HTML or Markdown body to your clipboard via OSC 52
  (fetching on demand if detail has not loaded yet; toasts byte count).
- **`e`** — Atomically export `.html`/`.md` to `$HOME/Downloads/masc-artifacts/`
  (or `<base-path>/.masc/exports/` when `$HOME/Downloads` does not exist) and
  toast the exact saved path.
- **`o`** — Export to the safe export directory and open the `.html`/`.md` file
  in your default browser.
- **`H`** — Copy the artifact's SHA-256 digest via OSC 52.

## Streaming vs On-Demand Architecture (Zero Idle Polling)

MASC TUI v2.6 enforces a strict connection budget in
`lib/masc_tui/store/subscriptions.ml` and `lib/masc_tui/store/update.ml`, and
reflects the **actual** data mode of the active view in the top bar and footer:

- **What keeps the view in front fresh (`View_freshness.mode`)**:
  - **`● LIVE SSE`** — active view is directly fed by a live SSE stream (`1 Pulse`, `4 Keepers` fleet/chat, `5 Runtime → Efficiency & Spend`, `5 Runtime → Tools & Usage`, `6 Infra → Activity & Logs`), showing stream count or `↻ RECON` / `⚠ STALE` honestly on degradation.
  - **`◐ SYNCED · <age>`** — snapshot view whose datasets are invalidated and refreshed by `observer/stream` events (e.g., `2 Work`, `3 Knowledge → Board / Wiki / Artifacts / Memory`, `5 Runtime → Models / Internal job runs / Connectors / Addons & Browser`, `6 Infra → Sandboxes`).
  - **`○ SNAPSHOT <age> · r`** — pure on-demand snapshot view with no active SSE or observer invalidation for that surface (`6 Infra → Repos & Changes`, `6 Infra → Code`, and any view whose stream the signed-in account may not open); press `r` to refresh. Mixed-mode views (`Tools & Usage`, `Connectors`, `Addons & Browser`) also show per-pane `LIVE SSE` / `SYNCED` / `SNAPSHOT` badges.

- **2 Persistent SSE Streams (`max_persistent_streams = 2`)** — open whenever
  the server is healthy and not gated:
  1. `Stream_observer`: `GET /api/v1/auth/events` (dataset invalidations,
     heartbeats, turn completions, tool calls, approvals, board/memory/config
     notifications).
  2. `Stream_fleet`: `GET /api/v1/stream/fleet` (live fleet counts, and
     whether an operator has to act).
- **At Most 1 View-Scoped SSE Stream (`max_view_scoped_streams = 1`, total cap
  `max_streams = 3`)** — reconciled automatically whenever you switch workspace
  or sub-tab:
  - `5 Runtime → Efficiency & Spend`: `GET /api/v1/models/metrics/stream`
  - `5 Runtime → Tools & Usage`: `GET /api/v1/tool-metrics/series/stream`
  - `6 Infra → Activity & Logs`: `GET /api/v1/dashboard/logs/stream[?since_seq=<n>]`
  - All other views run **0** view-scoped streams (only the 2 persistent
    streams).
  - When blocked by `Server_offline`, `Auth_gate`, or `Workspace_mismatch`,
    `Subscriptions.plan` returns `[]` (0 active streams).
- **Zero Idle HTTP Polling**: `Msg.Tick` (`lib/masc_tui/store/update.ml`) emits
  **zero** HTTP commands — it only updates the minute wall clock, expires
  toasts, and ticks elapsed seconds during active voice recording. Between
  minute boundaries with no incoming events, the UI loop (`Wake_bell`) sleeps
  at **0 Hz**.
- **On-Demand Fetches & Invalidation Refreshes**:
  - After `/health` succeeds, `View_fetches.bootstrap_fetches` loads core state
    plus the current view once.
  - Switching workspaces, sub-tabs, dives, or overlays fetches only missing or
    stale datasets required by that view (`View_fetches.fetches_for_current_view`).
  - `observer/stream` invalidation events (`Update_sse`) mark affected datasets
    stale and immediately re-fetch only global attention surfaces (approvals,
    asks, gate, keepers) or datasets visible in the currently active view.
  - Press **`r`** at any time to force-refresh the active view manually.
The shared read panels show a one-line notice with the reason and the named
read when the server declines it before its handler. This covers a workspace
precondition failure and a server that is still starting. A read suppressed
before dispatch has no server response. The affected slot follows its existing
retry and data-retention policy.


## Themes, Language, and Voice

- **Themes**: fourteen WCAG 2.1 AA contrast-verified presets (`lib/masc_tui/core/theme.ml`):
  `midnight` (default cool slate), `arcade_hi` (CLI alias `arcade`),
  `paper_light` (warm paper, CLI alias `paper`), `mono`, and five down-tone (다운톤)
  presets with softer text for long sessions: `muted` (slate blue-gray),
  `muted_warm` (warm gray-brown), `muted_green` (moss gray-green), `muted_dusk`
  (purple-gray), and `muted_graphite` (neutral gray). Five more use the
  colors of well-known palettes: `solarized_dark`, `nord`, `dracula`,
  `gruvbox_dark`, and `catppuccin_mocha`. A published color that falls below
  the AA contrast floor is lightened, so the dimmest text of these presets is
  brighter than in a Solarized or Dracula terminal. Switch at runtime via
  `/theme [preset]` or at launch via `--theme`, or override palette colors with
  TOML files under `<base-path>/.masc/config/themes` (`--themes-dir`; see
  [TUI-THEMES.md](TUI-THEMES.md)). `/theme` without an argument
  steps through them in that order and returns to `midnight` after
  `catppuccin_mocha`.
- **Theme preview**: In Settings → General & UI, focus **Theme Preset** in
  the Inspector to see text, selection, and status colors from the resolved
  palette. `←`/`→` or `Enter` applies the selected preset immediately.
- **Language**: `ko` (default) or `en`. Switch at runtime via `/lang [ko|en]`
  or at launch via `--lang`.
- **Persistence**: runtime `/theme` and `/lang` changes persist to `[tui]` in
  `runtime.toml` over `POST /api/v1/tui/preferences` (requires a running MASC
  server; CLI flags apply session-only overrides).
- **Voice**: at boot, the TUI probes local audio capture (`rec` / `sox` /
  `ffmpeg`) and server voice endpoints (`/api/v1/voice/config`). Toggle
  Push-to-Talk with `V` (unfocused), `Alt+V`, `F8`, or `/voice`;
  transcribed text lands in the composer draft of the Keeper whose chat was
  open when the recording started, and `[voice.stt] send_on_stop = true` sends
  that draft. See [VOICE-RUNBOOK.md](VOICE-RUNBOOK.md) for host setup.

## Server Connection & Auto-Start

TUI v2.6 communicates with the MASC server over HTTP/SSE. It signs in with the
first of these that is set:

1. `--token <token>` (a PAT, on `masc-tui`)
2. the `MASC_TOKEN` environment variable (a PAT)
3. `<base-path>/.masc/auth/local-operator.session`
4. `<base-path>/.masc/auth/local-operator.pat`

It reads the two files only for a loopback host, and not for an explicit
`--url` without `--base-path`. When the server refuses the saved session, the
TUI reads the file again and uses a newer session that another terminal saved.
If there is none and the server offers local operator sign-in, the TUI signs in
again with `.masc/auth/local-operator.key`.
When you connect to a remote server with a PAT, the TUI reads snapshots
within your permissions. Observer SSE requires a session cookie.
[Signing in](guides/sign-in.md) covers the other clients.

- **Auto-start**: when `/health` fails with connection refused on initial boot
  (and `--no-auto-start` was not passed), the TUI attempts to start a local
  server once per session (`masc start --base-path <base> --host <host>
  --port <port>`) and connects once that server is ready. If the server ends
  first or refuses the health check, the TUI says why. `s` pressed while it
  starts waits for the same server. That TUI-owned server is stopped via
  `SIGTERM` on `Ctrl+Q` / `/quit` (preserved across `/restart`). The TUI gives
  the terminal back and exits once that server has ended, at most 5 seconds
  past its `[shutdown] force_timeout_sec`; `Ctrl+C` leaves it to end by itself.
  A server started separately with `masc start` or `masc setup` stays running
  after the TUI exits. While offline, the `Server_offline` gate offers `s`
  (start local server), `r` (retry health), and `Ctrl+Q` (quit). It also shows
  why the last start failed. Without a workspace the TUI starts no server.
- **Workspace identity guard**: after `/health` returns the server's
  `instance_id` and `workspace_sha256`, every subsequent HTTP and SSE request
  enforces workspace parity. A `409 workspace_mismatch` halts streams and
  prompts you to verify `--base-path` / `--port` before pressing `r` to retry
  handshake.
- **UI preferences**: runtime theme, language, and board sort persist under
  `[tui]` in `runtime.toml` via `/api/v1/tui/preferences`.

## Requirements

- Interactive TTY `stdin` and `stdout`, and `TERM` other than `dumb` (otherwise
  `masc-tui` exits with code `2`).
- The TUI uses Truecolor when `COLORTERM` is `truecolor` or `24bit` or
  terminfo advertises 24-bit color. This includes Ghostty's terminfo `Tc`
  flag. Other terminals use the indexed color depth reported by terminfo.
- Synchronized output (CSI 2026), bracketed paste, and Kitty keyboard protocol
  are negotiated cleanly and torn down on exit or `$EDITOR` handoff.
- Exit signals (`SIGINT`, `SIGTERM`) restore terminal raw mode, alt-screen, and
  cursor state. `SIGWINCH` dynamically resizes the frame; viewports below the
  minimum chrome budget display a **Micro Viewport Guard** that preserves
  drafts and accepts only `Ctrl+Q` until the terminal grows.

## Troubleshooting

**`masc` started a server instead of the TUI.** `masc` hands off to `masc-tui`
beside itself or on `PATH`. Release installs place both names together; a
source checkout builds `_build/default/bin/masc_tui.exe`, which does not match
`masc-tui`. Run `_build/default/bin/masc_tui.exe` directly or symlink both
binaries into `~/.local/bin` (see [Building from source](guides/build-from-source.md)).

**The TUI does not show a change that is already on `main`.** The TUI is its
own binary. Check its embedded build commit with `masc-tui --version`,
`masc-tui --build-commit`, or inside the `?` Help and `,` Settings overlays
(which show both TUI and connected Server build commits and flag mismatches).
Rebuilding or restarting `bin/main_eio.exe` does not replace an
already-running TUI. Rebuild `bin/masc_tui.exe`, quit with `Ctrl+Q`, and
reopen — or use `scripts/tui-graceful-restart.sh --dry-run` followed by
`scripts/tui-graceful-restart.sh --build --base-path <dir>`.

**Why a TUI session ended.** Every session redirects stderr to
`.masc/logs/masc-tui-<pid>.log` in the workspace (without one, to a
`masc-tui-*.log` below `masc-<user id>` in the system's temporary folder, which
the next start of a server removes) and writes a single final exit line
(`lib/masc_tui/core/exit_reason.ml`):

```text
[masc-tui] exit: normal (quit key)
[masc-tui] exit: normal (interrupt)
[masc-tui] exit: normal (signal SIGTERM)
[masc-tui] exit: abnormal (exception Failure("..."))
```

A normal exit comes from `Ctrl+Q` / `/quit` (`quit key`), a confirmed double
`Ctrl+C` (`interrupt`), or a terminate signal (`signal SIGTERM`, `EOF`). An
abnormal exit records the exception or `abnormal (no cause was recorded)`.
Summarize session exits with:

```bash
grep -h '\[masc-tui\] exit:' .masc/logs/masc-tui-*.log | sort | uniq -c | sort -rn
```

Sessions killed with `SIGKILL` or power loss run no release handler and write
no exit line.

**`Server_offline` gate appears.** Nothing is answering on `--host`:`--port`.
Press `s` to start a local server (or run `masc start --base-path <dir> --port
<port>`), check `.masc/logs/masc-server-<port>.log` if startup fails, and press
`r` to retry `/health`.

**`Auth_gate` appears.** The server refused every credential the TUI found.
Press `t` to paste a PAT, or `f` to go back to the files and `MASC_TOKEN`. When
`.masc/auth/local-operator.key` is gone, run `masc auth rotate-local-key
--base-path <dir> --port <port>` while the server runs. It writes a new one.
Then press `r` to retry.

**`Workspace_mismatch` halts streams.** The server listening on `--port`
belongs to a different workspace instance than the one established at boot.
Confirm the server's workspace via `curl -fsS -H "Authorization: Bearer $MASC_TOKEN" http://127.0.0.1:8935/health | jq '.paths'` (a PAT from `masc mcp-config`),
re-point `--base-path` or `--port`, and press `r` to re-run handshake.

**A Keeper reply stops mid-stream.** When the chat stream drops after the
server accepted the message (network loss, an idle cut), the TUI posts the
same message again with the last event it received, and the reply continues
from there. It retries for about 30 seconds (after 1, 2, 4, 8 and 15 s), and
only while the server instance that accepted the message is still running.
After that the message shows as failed; the finished reply still appears in
Chat history once the Keeper's turn ends. A restarted server puts the message
back where it stood in the queue and runs it again. The TUI asks that server how
the message stands and shows it as queued, running, delivered or failed, and the
reply is written again from its start.

**A field or card shows loading, unreported (`—`), or failed instead of `0`.**
TUI v2.6 tracks every dataset with an explicit `Observed.t` state (`Loading`,
`Value`, `Absent`, `Unreported`, `Failed`) so missing or failed reads are never
fabricated as zero. Press `I` to inspect HTTP/SSE failure details in the
Historical Incidents drawer and `r` to force-refresh.

### Board judging counts

A Keeper's **Work & Sandbox** tab reads GraphQL `Query.keeperBoardAttention` and shows three counts: roots waiting for their lane (with the oldest), judgment failures the ledger still holds (with the latest), and roots held on masc's own record failure, per reason. A ledger the server could not read is shown as an error line, never as zero. If the request itself fails, the section shows the failed read; until the counts arrive it says it is reading. The view is read only: nothing in the TUI requeues or judges again.
