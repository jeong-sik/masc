---
status: reference
---

# Runtime TOML Reference — accounts, services, orders, jobs, media readers

Every key of `<base-path>/.masc/config/runtime.toml` that decides which model
answers, and with which account:

- `[providers.<account>]` — an account: a login, a key or a server (§2)
- `[runtime.services.<service>]` — the accounts and models of a service (§3)
- `[runtime.orders.<order>]` — who answers first, and who next (§4)
- `[runtime]`, `[runtime.assignments]`, `[runtime.media]` — who uses which order (§5)
- `[runtime.exact_output_lanes.<job>]`, `[runtime.addon_exact_lanes]` — MASC's own
  jobs (§6)
- `[system_one]` and `[system_one.routes]` — who answers choice questions (§6.1)
- `[[media_readers]]` — external reader declarations (§10)

[guides/models.md](guides/models.md) explains how these work together and how to
change them on a screen. This page is for editing the file by hand.

Workspace administrators can edit the whole file under
**Settings → Settings file** in the Dashboard, or press **Ctrl+E** in
the TUI Runtime workspace to open the connected server's source in `$EDITOR`. The
server validates the TOML and checks the source path and revision at save time. The
Dashboard offers a preview before saving.

Related documents, so this one does not repeat them:

- Reload semantics per section: [TOML-RELOAD-MATRIX.md](TOML-RELOAD-MATRIX.md)
- Which order a Keeper is on: [spec/14-configuration.md](spec/14-configuration.md) §3
- Native MiniMax Responses setup and limits:
  [guides/minimax-responses.md](guides/minimax-responses.md)
- Environment variables the server reads at boot: [ENV-CONTRACT.md](ENV-CONTRACT.md)

An unknown key in any of these tables refuses the file, and so does a table that
nothing reads: a top-level one, or one under `[runtime]`. The readers are
`lib/runtime/runtime_toml_providers.ml` (§2), `runtime_toml_services.ml` (§3),
`runtime_toml_orders.ml` (§4 to §6) and `runtime_toml.ml` (§5, §6); the ranges of
numbers are in `runtime_number_key.ml`, and what each protocol can carry in
`runtime_adapter.ml`.

## 1. What MASC knows without the file

Two files are built into the server. They say what a service and its models are,
and `runtime.toml` says what they cannot know.

| Fact | Where it is |
| --- | --- |
| Dialect (`kind`) and request path of an HTTP service, and whether it takes a key | model catalog, `packages/agent_core/models.toml`: the `[[providers]]` row with that `id` (`request-path` may still override the row's path, §2) |
| Context window, output ceiling, effort levels, price and reasoning control of a model | model catalog: the `[[models]]` row of that model at that service |
| Models of an ACP client, with the windows and effort levels the catalog has no row for, and which of Antigravity's two quotas a model draws on | `config/model-services.toml` |
| Address, login or key, timeouts, how many calls at once, which account and model answer | `runtime.toml` |

An HTTP account is *catalogued* when its id, or its `catalog-provider`, equals the
`id` of a `[[providers]]` row. The row then answers its dialect, its request path
and whether it takes a key. A model is looked up by its whole id, in upper or lower
case: first the row written for that service (`provider_name`), then a row all
services share, when the service's row lists the model in `serves_bare_models`. An
id with something added to it, such as a release date or a quantization, is another
model: it needs a row of its own, or a table in this file (§3).

`kind` is writable **only** for an HTTP endpoint the catalog has no row for.
Everywhere else a written `kind` is refused — see §9.

## 2. `[providers.<account>]` — an account

One table is one account: one login, one key or one server. The id is the
operator's to choose, out of letters, digits, `-` and `_`, and the other tables name
the account by it. Two logins at one service are two tables.

### Required

| Key | Values | Notes |
| --- | --- | --- |
| `protocol` | see table below | names the request shape |
| `endpoint` | URL | for HTTP protocols |
| `command` | path | for official clients, instead of `endpoint` |

Protocol inventory (`lib/runtime/runtime_protocol.ml`):

| `protocol` | Transport | Wire format | Dialect source |
| --- | --- | --- | --- |
| `messages-http` | HTTP | Anthropic Messages API | catalog row, or `kind` (`anthropic`/`kimi`) when uncatalogued |
| `openai-compatible-http` | HTTP | OpenAI Chat Completions, or Responses when the request path is `/responses`/`/v1/responses` (`provider_http_codec.ml`) | catalog row, or `kind` when uncatalogued |
| `ollama-http` | HTTP | Ollama | fixed by the protocol |
| `gemini-http` | HTTP | Gemini | fixed by the protocol |
| `vertex-gemini` | HTTP | Vertex AI Gemini | fixed by the protocol |
| `claude-code` | CLI | Claude Code client | official client |
| `codex-app-server` | CLI | Codex app server | official client |
| `acp` | CLI | Persistent ACP v1 JSON-RPC 2.0 over stdio (`agy acp`, `kimi acp`, `vibe-acp`, `muse acp`, `grok agent stdio`) | official client |
| `messages-cli`, `openai-compatible-cli` | CLI | internal | not editable |

The protocol also says which service the account answers for: `claude-code`,
`codex`, the `driver` of an `acp` account, or, over HTTP, its `catalog-provider` or
its own id. Steps and service tables (§3, §4) are written with that name. An HTTP
account whose service would be called like an official client is refused.

The models of a `vertex-gemini` account are those of the catalog's `gemini`. With
`catalog-provider = "gemini"` the account answers for the service `gemini`, beside the
accounts that have a Gemini key. Without it, the account is a service of its own name.

### Optional

| Key | Type | Without it | Meaning |
| --- | --- | --- | --- |
| `enabled` | bool | `true` | `false` turns the account off: no step calls it, and a list may still name it |
| `display-name` | string | the id | what screens call the account. `provider-name` is read in its place when only that is written |
| `kind` | `anthropic`\|`kimi`\|`openai_compat`\|`ollama`\|`gemini`\|`glm` | the catalog or the protocol | dialect, **only** for an uncatalogued `messages-http`/`openai-compatible-http` endpoint; refused elsewhere (§9). `messages-http` takes `anthropic` or `kimi` and needs one of them there |
| `catalog-provider` | string | the id | HTTP only: the catalog provider row this account speaks as when its own id names no row, e.g. a second Anthropic account `[providers.claude_a]` with `catalog-provider = "claude"`. Catalog lookups (dialect, capabilities, request policy) read that row; the credential, quota scope and admission stay per account. Write the row id as the catalog spells it. Refused (`Catalog_provider_refused`) when it names no catalog row (`Names_no_row`), when the account's own id is already a catalog row (`Beside_own_row`), when it spells an alias of a row (`Names_alias`; the message gives the id to write), or beside `kind` (`Beside_kind`); checked for an account that is on and that a step calls. See [provider admission fairness](guides/provider-admission-fairness.md#several-accounts-of-one-catalog-provider) |
| `request-path` | string | catalog row, then the protocol's own | absolute path under the endpoint, without query or fragment, checked before the catalog row's path — also valid for a catalogued service reached over a different supported surface (e.g. `ollama_cloud` over OpenAI-compatible, where the catalog's native path 404s, #33652) |
| `max-context` | positive int | no limit of its own | the widest window this account is used with. It narrows every step the account answers (§7). At least 100000 for Claude Code, which takes no less |
| `max-concurrent` | positive int | no limit, no queue | how many calls of the account may run at once across all models. Every HTTP request counts. When full, a Keeper can [use another candidate before its first generation](guides/provider-admission-fairness.md#when-a-keeper-can-use-another-account). Other requests wait for a permit. Official clients count internal jobs and Keeper forks. A client that runs jobs must declare the limit (§6). A Keeper's own turn on an official client is exempt. |
| `connect-timeout-s` | positive float | unbounded | bound on the phase before response headers. Keeper turns remain bounded by the Keeper's first-event budget |
| `exact-body-timeout-s` | positive float | the account takes no jobs | bound on a whole request of an internal job (connect, headers, body), HTTP only in effect (§6) |
| `account-home` | non-empty absolute path | the one in the server's environment | where the client keeps its login, for `claude-code` and `codex-app-server`; refused elsewhere. A leading `~/` is the home of the server's user |
| `admission-account` | string | the kind, endpoint and credential | public name of the upstream capacity behind an HTTP account. Accounts with one name share one process-local queue across keys, endpoints and wire protocols, and have to agree on its size. Use the same name when rotating a key. [Provider admission guide](guides/provider-admission-fairness.md) |
| `admission-priority-run-limit` | positive int | strict `Priority` → `Standard` → `Background` | bounds consecutive `Priority` grants while a `Standard` request waits, and combined `Priority`/`Standard` grants while `Background` work (`Librarian`, `Librarian_memory`, `Workspace_memory_curator`) waits. Without it `Background` runs only when the other queues are empty (FIFO within each foreground class, rotation among waiting background lanes with FIFO within each lane). Set only to bound `Background`/`Standard` starvation on an intentionally shared account, not to protect Keepers. Refused on an official client and on an account without `max-concurrent`. See [provider admission fairness](guides/provider-admission-fairness.md) |
| `store` | bool | not sent | OpenAI Responses `store`. Refused when the account does not speak Responses |
| `truncation` | `auto`\|`disabled` | not sent | OpenAI Responses `truncation`. Refused when the account does not speak Responses |
| `explicit-context-cache-ttl-s` | positive int | not sent | lifetime of Gemini's explicit cached context, for the models that have one. A step may state its own (§4). Refused on a protocol other than `gemini-http` and `vertex-gemini` |
| `driver` | `antigravity`\|`kimi_code`\|`mistral_vibe`\|`muse_code`\|`grok_build` | | `acp` only, and **required** there: which client speaks |
| `args`, `strip-env` | string arrays | empty | `acp` only: arguments of the client, and environment variables taken from it |
| `skills-dirs` | array of absolute paths | empty | `acp` only: skill folders the client also gets |
| `mode` | string | not sent | `acp` only: the session mode asked of the client |
| `contributor-mode` | `on`\|`off` | `off` | `muse_code` only |

`connect-timeout-s` and `exact-body-timeout-s` are written with a decimal point:
`30.0` is read and `30` is refused. An `acp` account that declares `timeout-s`
does not load: no ACP request (`initialize`, `session/new`, `session/load`,
`session/prompt`, …) has a silence deadline. It ends on the agent's answer, the
agent's exit, or the caller's cancel, and a failure names the request and the
agent's last activity.

Claude Code and Codex capture their selected home and permitted credential
environment when the file is loaded. Execution, probes and verification
retain that selection until reload; changing the process environment does not
move an account that is loaded. See
[Native account selection](guides/native-account-selection.md)
for inherited versus explicit homes and Codex configuration requirements.

### ACP clients

`acp` runs a persistent ACP v1 (Agent Client Protocol) JSON-RPC 2.0 child over
stdio for official subscription CLIs, selected by `driver`: `antigravity`
(`command = "agy"`, `args = ["acp"]`), `kimi_code` (`command = "kimi"`,
`args = ["acp"]`), `mistral_vibe` (`command = "vibe-acp"`), `muse_code`
(`command = "muse"`, `args = ["acp"]`), and `grok_build` (`command = "grok"`,
`args = ["--no-auto-update", "agent", "stdio"]`). Each Keeper owns
an isolated child process and loopback HTTP MCP bridge. At native posture
`none` the host runs in an empty folder: a temporary one made for that host, or
for `muse_code` the Keeper's own, whose path stays the same from start to start
(below). A folder made for one host lies in `masc-<user id>` of the system's
temporary folder, below an empty git repository of the process that made it:
`muse` and `kimi` read files in the folders above their own, up to the nearest
repository. At `read` and `full`
it runs in a folder of the Keeper's own outside the base path, whatever the
Keeper's sandbox:
`<config-dir>/official-clients/<SHA-256 of the canonical base path>/acp-workspaces/<SHA-256
of the Keeper name>`, a `0700` folder every ACP driver of that Keeper shares.
The tree the sandbox writes is not there: a client can run git in its folder by
itself, on this host. MASC's own tools reach that tree.
`<config-dir>` is `$XDG_CONFIG_HOME/masc`, or `$HOME/.config/masc` when
`XDG_CONFIG_HOME` is not an absolute path, so the base path, with its
`.masc/auth`, is neither that folder nor a folder above it. A Codex Keeper
runs in the same place under `codex-workspaces`, and a Claude Code Keeper under
`claude-workspaces`. A Codex Keeper starts its app-server with `HOME` set to
the folder beside it, `codex-client-homes/<SHA-256 of the Keeper name>`, which
MASC leaves empty. Codex
reads `$HOME/.agents/skills` as a user skill root, so the skills the operator
installed there are not listed to the Keeper. `CODEX_HOME`, where the login
is, stays the account home; a login kept in the OS keyring
(`cli_auth_credentials_store = "keyring"` or `"auto"`) was not tried with this
`HOME`. The commands the Keeper runs through Codex at `full` have another
`HOME`, `codex-homes/<SHA-256 of the Keeper name>`, which they may write.
Settings they find through `HOME` (git, `gh`, `rustup`, `opam`) are the
Keeper's own, not the operator's. The app-server never reads that folder:
Codex starts the user's shell and git by itself too, outside the sandbox that
holds the commands, and files in `HOME` name programs for both. So skills the
Keeper puts in its `.agents/skills` are not listed, and of its zsh start-up
files only `.zshenv` acts on its commands. The commands may write in the
server's temporary folder and in `/tmp`, but not enter `masc-<user id>` in
them, which holds what MASC makes for the programs it starts. A `masc` program
started with another `TMPDIR` than the server keeps its files where these
commands may reach them, so start it with the server's `TMPDIR` or with none.
An Antigravity Keeper's hosts all start with the same
`--gemini-dir`, `antigravity-dirs/<SHA-256 of the Keeper name>` beside it: agy
1.6.3 finds a conversation only in the folder it was started with. When a host
ends, MASC leaves only the conversations there and removes the settings, the
MCP address and the copy of the login it wrote; what a killed server left is
removed when the next one starts. Deleting a Keeper removes every folder it has
in `official-clients`, its `HOME` folders among them. When that config directory
is inside the base path (a base path of `$HOME`), these Keepers, and every Codex and Antigravity
Keeper, do not start; set
`XDG_CONFIG_HOME` to a folder outside the base path. At `read` and
`full` the host also gets the `skills-dirs` folders, and no other: Kimi as
`--skills-dir`, Vibe as session folders, Muse and Antigravity as session
folders when they announce `additionalDirectories`. Vibe works in a session
folder as in its cwd: at `read` it reads there without asking, at `full` it
also writes there. A `skills-dirs` folder inside `<base-path>/.masc` or the
user's MASC config directory, or one holding either of them, stops the
Keeper's turn with a configuration error before the host starts. At `read`
MASC allows a native read or search the host asks about only when every path
the call names, in `locations` or its input's path keys, is absolute and
resolves inside the Keeper's folder or a `skills-dirs` folder; a call that
names no path is refused. At every posture an Antigravity host may read back
the tool results it saved in its own folder. Keepers get MASC's skill catalog through
`keeper_skill` at every posture. `driver` is required; `account-home` is refused. Use
`strip-env` when a host API-key variable must be removed so the client uses its
subscription login (for example, `strip-env = ["MISTRAL_API_KEY"]` on `vibe-acp`
so it uses the host OS keyring). Only `antigravity` uses a `credentials` file.
Kimi and Vibe ignore an absolute file path and use the client's login.
Muse and Grok refuse any `credentials` declaration. See §2 before updating.

`muse_code` differs from the other drivers in four ways (muse 1.4.25):

- The client signs in with `muse login`. On macOS the secret is in the Keychain
  and `~/.config/muse/auth.json` holds metadata; other platforms are not
  verified. The host does not start with the server's `HOME`: a Keeper's host
  gets `official-clients/<base path SHA-256>/muse-homes/<Keeper name SHA-256>`
  in the user's MASC config directory, kept across starts, and any other host
  an empty folder removed with it. At native posture `none` a Keeper's host
  runs in the empty folder
  `official-clients/<base path SHA-256>/muse-workspaces/<Keeper name SHA-256>`
  of that config directory at every start: muse 1.5.1 refuses to resume a
  session whose first working folder is gone. `muse-workspaces` is an empty git
  repository. muse reads `AGENTS.md` and `.mcp.json` in its folder and in the
  nearest repository above it, and starts the programs `.mcp.json` names, so a
  repository of yours that holds the config directory is not read. A
  `.gitignore` beside `muse-workspaces` keeps the folder out of that
  repository. In the empty `HOME` of any other host muse's bundled
  skills are a link into `official-clients/muse-unpacked`, which those hosts
  share and which stays (about 52 MB with muse 1.5). It can be deleted while
  none of them runs; the next one fills it again. The place of muse's built-in
  plugins is a link too, and muse writes no plugin through a link: those hosts
  (panel seats and reviewers) run without the plugins, which are skills that
  work through muse's own tools, and MASC gives those hosts none of them. `XDG_CONFIG_HOME`, `XDG_DATA_HOME`,
  `XDG_STATE_HOME`, `CODEX_HOME`, `CLAUDE_CONFIG_DIR` and
  `TBH_USER_SKILLS_HOME` are removed from its environment, so the operator's
  muse settings (hooks, permission profile, MCP servers), installed plugins,
  personal skills and rules (`AGENTS.md`, `~/.claude/CLAUDE.md`) do not load.
  Before every start MASC links three names in that `HOME` to the operator's
  files: `.config/muse/auth.json` and `.config/muse/.auth.json.lock` in the
  operator's muse settings folder, and `Library/Keychains/login.keychain-db`
  (macOS finds the login keychain only there) when the operator has one.
  Every host therefore refreshes the token under the operator's one lock.
  MASC also writes `.config/muse/settings.json` there with one setting,
  `permissions.default_profile`, from `[official_clients]
  muse_permission_profile` in `runtime.toml`.
  MASC adds these after `args`: `--trust-workspace` (the host
  connects the session's MCP server only with it), one
  `-c runtime_capabilities.<id>.enabled=false` per bundled reminder observer,
  and a `-c run.toolset=[...]` that follows the Keeper's native tool posture
  (next bullet), and `--contributor-mode` with the account's `contributor-mode`
  (below). It also sets `MUSE_NO_AUTO_UPDATE=1`. The host refuses to start when
  `args` repeats one of those `-c` keys or sets `--contributor-mode` (exit
  status 2, "cannot be used multiple times"). With the observers on, all
  5 measured turns (one tool call each) ended with one more model run, a
  prompt of 5.8 to 5.9k tokens by the host's estimate and 1.2 to 2.9 s to its
  tool call. With the observers off the run was absent in 12 of 12 turns (9
  set them with `-c`, 3 in `settings.json`, which the host reads the same
  way).
  Switching one observer at a time with the echo provider, only the goal
  reminder switch changed whether the run's tool surface appeared; the other
  five are kept without a measurement that shows they are needed.
- The host decides tool approvals, not MASC, and runs some native tools
  without asking. Its default permission profile has a model run approve MCP
  tool calls (5 measured sessions, one call to a no-argument tool each: a prompt
  of 11.6 to 13.7k tokens by the host's estimate and 1.4 to 4.8 s to its tool
  call; what it does with a call it rejects was not observed) and sends MASC no
  permission request. Workspace writes and sandboxed shell commands run without
  a request, and so does the read tool. Refusing permission requests therefore
  cannot keep native tools off, so MASC names the tools the main conversation
  may use with `-c run.toolset`:

  | Keeper `keeper.tools.native` | `run.toolset` | Tools the host offers |
  | --- | --- | --- |
  | `none` | `["mcp__<bridge>__*"]`, or `[]` when the bridge lists no tool | MASC's tools only |
  | `read` | `["read_file","search","mcp__<bridge>__*"]`, without the last entry when the bridge lists no tool | file read, file search, MASC's tools |
  | `full` | not set | the host's default tools, among them shell, file writes, memory, cron, sub-agents, web fetch and web search |

  `read_file` is not limited to the workspace: a live session read
  `/etc/hosts`. `full` takes effect only when the Keeper's tool approval mode
  is `yolo`; in any other mode MASC runs the Keeper at `read`. The host
  refuses an unknown plain tool name when a session starts, and fails the first
  turn with `invalid run configuration: unknown tool` when a name in the list
  matches no tool. A server that lists no tool, one that `session/new` did not
  carry and one the host could not connect to all end that way, so MASC lists
  `mcp__<bridge>__*` only when the bridge lists a tool. `<bridge>` is `masc_`
  and the first eight hex digits of the SHA-256 of the Keeper's name (for the
  Keeper `keeper-a`, `masc_8d902e5f`). The host refuses a session server that
  has the name of one in the operator's muse settings, in a plugin (one
  installed at user scope counted, approved or not) or in a `.mcp.json` it
  loads for the workspace (the workspace's own, or that of the repository it
  is in; `session/new` fails with `session MCP server name conflicts with a
  host or plugin server`, -32030). An entry for MASC's own server can be named
  `masc`, as it is in the settings and `.mcp.json` this was measured against,
  and an operator can write any other fixed name. The host compares names as
  written but registers a server name with `-` and `.` replaced by `_` (other
  characters were not tried): a settings server named `masc-keeper` was
  accepted next to a bridge with the fixed name `masc_keeper`, both registered
  under `mcp__masc_keeper__`, and for a tool name they shared the host gave the
  plain name to the settings server and a hash suffix to the bridge's tool,
  which the Keeper reads as a tool name its list does not have. No entry has
  the bridge's name by accident. The digits come from the Keeper's name, which
  is not secret, so an entry written to match them still conflicts or shares
  the prefix; keeping such entries out of the host is a matter of its
  configuration (the settings, plugins and `.mcp.json` it loads), not of this
  name. The same Keeper gets the same name every time its host starts, so
  the history of a session the Keeper resumes names the tools the new bridge
  serves. A session made under one name also loaded under another (echo
  provider, 2026-11-25).
  The operator's muse settings do not load (first bullet); the `.mcp.json`
  entries of the workspace do: under `none` and `read` the list leaves their
  tools out, under `full` the host offers them. `args` must not contain `run.toolset`,
  because the host refuses to start on a repeated key. Panel and runtime
  verification run Muse Code at `none`. MASC's own permission policy applies only to
  requests the host forwards. The operator's `permissions.default_profile`
  does not reach the host, whose `HOME` is its own (first bullet). With
  settings on the `:ask-me` profile and the client in the `promptUnmatched`
  mode, the host forwarded MCP tool calls in 2 of 2 measured sessions. MASC
  starts every session in `onRequest`, and `:ask-me` with `onRequest` was not
  tried.

- `contributor-mode = "on"` or `"off"` is the mode the host runs in; an account
  that omits it runs the host with `off`. Without the flag the host reads
  `contributor_mode_enabled` from the operator's `settings.json`, and with it
  on the host sends the model as `<model>-contributor`. Measured 2026-11-25
  (`MUSE_TRANSPORT_TRACE=1`, muse 1.4.25, no `--model`, model from the
  settings): `muse-ember-1.0` went out as `muse-ember-1.0-contributor`, which
  does not exist, and the turn failed with `modelError`, `retryable: false`, in
  3 of 3 sessions; the same argv with `--contributor-mode off` sent
  `muse-ember-1.0` and ended with `end_turn`. The Model API docs list
  contributor variants for Spark only (`muse-spark-1.3-contributor`,
  `muse-spark-1.2-contributor`) and call Ember Standard mode only
  ([choose a model](https://dev.meta.ai/docs/choose-a-model),
  [Muse Ember](https://dev.meta.ai/docs/muse-ember)). In contributor mode the
  plan grants more usage in exchange for Meta training on the content of the
  session, so the default `off` gives up that extra usage; the docs advise
  setting the mode with the flag on every headless run
  ([subscriptions](https://dev.meta.ai/docs/muse-code/subscriptions)). `on`
  with a model that has no contributor variant, Ember for example, fails as
  measured above. The key is refused on the other drivers.
- Muse Code takes reasoning effort when its process starts. MASC starts the host
  with the `effort` of the step (§4), as `-c reasoning_effort="<level>"`; a
  Keeper that goes on to a step with another effort gets a new host. A turn that
  asks for an effort other than the one its host started with is refused before
  the session gets a request.
- Before a step states an effort for Muse Code, remove `reasoning_effort`
  and `model_reasoning_efforts` from the `args` of its accounts. With
  `reasoning_effort` left there the host refuses to start ("one setting, one
  occurrence", muse 1.5.1). With `model_reasoning_efforts` left there it starts,
  and the effort of the step may not take effect: which of the two a model runs
  at was not measured.
- Sessions live under `.local/share/muse` in the host's own `HOME` (first
  bullet), not in the operator's store. Muse keeps every session it saved, and
  a Keeper resumes only one that its own session records name
  (`.masc/keepers/<Keeper>/official-client-runtime`). So before a new Muse host
  of a Keeper starts, MASC removes the other sessions from the Keeper's `HOME`,
  with the index and the views Muse makes from them. If a record is unreadable
  or the folder for this turn's resume is missing, all stay in place. A fresh
  start can replace the record of an interrupted turn. Its session is then
  removed unless another record still names it. The Keeper log reports how
  many session folders were removed and kept. Every run's skill catalog holds Muse's
  bundled skills and its bundled plugins' skills; the operator's personal
  skills and installed plugins are not in that `HOME`. The host reports no
  per-turn token counts over ACP, only the
  context window use. It writes the counts of every model request and every
  approval review to
  `<data root>/muse/sessions/YYYY/MM/DD/<session id>/session.jsonl`, and MASC
  reads what that file gains during each prompt. A plugin of the host can start
  observers, child sessions that call the model on their own. Their counts are
  in `subagent/<child id>/session.jsonl` under the session's directory, and MASC
  adds those of the observers that had finished when the prompt returned, each
  journal once. An observer that is still running, or that the host linked
  without a journal, adds nothing, and the log line counts them; the next turn
  does not add a running one either. The turn's cost-ledger row holds the
  requests, the reviews and the observers added up, cache writes included, the
  way the ledger holds a turn of the other ACP drivers, and the Keeper log line
  `Muse turn usage` shows the three apart. When the host reports no occupancy,
  the input of the turn's last request stands in for it. The file's format is
  the host's own and unpublished: MASC reads the record versions it was
  checked against (muse 1.4.25 and 1.5.1) and, for any other, logs
  `Muse turn usage unreadable` with the reason and leaves the turn without
  counts instead of writing zeros. The same holds when an observer's journal is
  missing, cannot be read or links observers of its own: the whole turn is
  unreadable, and the reason names that journal.

The server reads a `muse_code` account's subscription windows without a turn,
once per account at start and again after the runtime catalogue changes. It
runs `muse --version`, then `muse usage --json`, in an empty working folder
with the environment the host starts from, so the read uses the operator's
own sign-in and does not update the binary. Below muse 1.4.25 it sends no
`usage`, because muse takes an argument it does not know as a prompt. The
answer's current window and weekly window become the account's usage rows,
each at the `usedPercent` the CLI states, 100 or more included. A window at
100 percent or more rests the account until that window's reset, the way a
spent `usage-read` window does. A prompt the host refuses over a spent
subscription rests it too, until the reset the refusal states. An answer
without an allowance (`allowance` null, `reason` `server_sent_no_usage`)
leaves the rows and the rest as they are: a spent account answered so for a
day and a half (2026-12-23 and 24).

`mistral_vibe` takes the Keeper's native tool posture as its own tool
allowlist (vibe-acp 3.1.0 and 3.1.5, measured offline 2026-11-26). The host
runs some calls without asking the client. With no allowlist, an `echo` the
host allows ran with no permission request while MASC refused every request.
MASC therefore starts the host with `VIBE_ENABLED_TOOLS`, Vibe's documented
override of its `enabled_tools` setting:

| Keeper `keeper.tools.native` | `VIBE_ENABLED_TOOLS` | Tools the host offers |
| --- | --- | --- |
| `none` | `["<bridge>_*","todo"]` | MASC's tools and the session plan |
| `read` | `["<bridge>_*","todo","read_file"]` | the above and file read |
| `full` | not set | the tools the operator's Vibe settings enable |

- `<bridge>` is `masc`, the name of the Keeper's MCP bridge. A start without
  a bridge leaves that entry out.
- A builtin left off the list stays in the model's tool list. A call to it
  ends inside the host with `tool_denied` ("Tool execution denied by approval
  policy") and sends no permission request. The same holds for a call from
  `run_typescript`.
- A tool the host provides itself leaves the model's tool list: `cron`,
  `unified_harness_scratchpad`, and in 3.1.5 `create_goal`, `get_goal` and
  `update_goal`. The 3.1.5 source filters the connector tools (web search,
  news, finance, weather, `open_url`) by the same list; that was read, not
  run. Search files with MASC's `Grep` and the web with `WebSearch` and
  `WebFetch`.
- The variable beats an `enabled_tools` line in the settings file. MASC
  removes an inherited `VIBE_ENABLED_TOOLS` at every posture, so under `full`
  the settings file alone decides.
- `full` takes effect only when the Keeper's tool approval mode is `yolo`; in
  any other mode MASC runs the Keeper at `read`. Panel and runtime
  verification run Vibe at `none`.

`grok_build` runs Grok Build (`grok agent stdio`) signed in with the
operator's X subscription. Measured on grok 1.0.92 (2026-11-30):

- The client signs in with `grok login`; the token is in `$GROK_HOME/auth.json`
  (default `~/.grok/auth.json`). With a session token the host bills the
  subscription and falls back to `XAI_API_KEY` only without one, so MASC
  removes `XAI_API_KEY` from the host's environment.
- With the operator's `$HOME`, the host loads the operator's Claude and Cursor
  configuration: skills, rules, MCP servers, installed Claude plugins with
  their hooks, and the permission settings of `~/.claude/settings.json`. In
  that setup a Claude plugin hook ran at session start and at every stop, and
  a native write, an `image_gen` call and an MCP call each ran with no
  permission request to MASC. The `GROK_CLAUDE_*_ENABLED` and
  `GROK_CURSOR_*_ENABLED` switches left the plugins, the hook and the write
  in place. MASC therefore starts the host with `HOME` set to an empty
  temporary folder (`masc-<user id>/<pid>-*/grok-home-*`, removed with the
  host). The sign-in held, no hook ran, only the host's own commands
  loaded, and every write and MCP call sent a permission request.
- The operator's Grok home holds Grok's own configuration: `config.toml`
  with `[ui] permission_mode`, permission rules, hooks, MCP servers and
  per-model keys, and saved approvals. With
  `[ui] permission_mode = "always-approve"` in the host's `config.toml`,
  `read_file` read a file outside its working directory with no permission
  request, though MASC had set mode `default` and the `ask` rule below
  applied. MASC therefore also sets `GROK_HOME` to `.grok` inside the
  host's `HOME` and `GROK_AUTH_PATH` to the operator's sign-in file
  (`GROK_AUTH_PATH` from the server's environment, else
  `$GROK_HOME/auth.json`, else `$HOME/.grok/auth.json`). That file is all
  the two homes share; the sign-in held and the read asked. Grok also
  reads `GROK_*` variables above every configuration file, and some of
  them change what the host asks about (`GROK_SANDBOX_AUTO_ALLOW_BASH`) or
  carry credentials (`GROK_CODE_XAI_API_KEY`, `GROK_AUTH`). MASC therefore
  passes none of the server's `GROK_*` variables to the host and sets its
  own. The operator's `config.toml`, hooks and saved approvals and the
  server's `GROK_*` variables thus do not reach a Keeper. The machine-wide
  admin files (`/etc/grok/managed_config.toml`, `/etc/grok/requirements.toml`
  and device management) still apply, as Grok intends. A credential file
  is refused: the host signs in only through `grok login`. Grok
  unpacks its bundled
  files into the new home at start (about 15 MB). The host's sessions and
  saved pictures live there and are removed with the host. A session
  therefore cannot be reopened after the host restarts: an ordinary turn
  opens a new session that starts from the history MASC stored, and a Gate
  continuation is refused as unresumable.
- A shell command the host runs sees the empty `HOME` for settings it finds
  through `HOME`, such as git's global settings. OpenSSH finds its settings
  and keys through the password database instead, `SSH_AUTH_SOCK` passes
  through, and an `XDG_CONFIG_HOME` or `GH_CONFIG_DIR` in the server's
  environment still applies.
- The empty `HOME` alone still let the host run its read-only tools without
  asking: `read_file` read a file outside its working directory and the
  model answered with its content. Grok Build also runs `list_dir`, `grep`,
  read-only shell commands such as `cat`, `todo_write` and `search_tool`
  without asking. MASC therefore writes two files into that `HOME`.
  `.claude/settings.json` holds the rule `{"permissions": {"ask": ["*"]}}`,
  so the host asks before every tool call. `masc-agent.md` is an agent
  profile with `discoverSkills: false`, named by
  `grok agent --agent-profile`, so the host does not read its bundled skill
  files first. Below `full` the profile also lists the host's tools (the
  posture table below). MASC also sets `GROK_SUBAGENTS=0`, which removes
  `spawn_subagent`, and `GROK_GOAL=0` and `GROK_WORKFLOWS=0`, which remove
  Grok's own goal tool and background workflows with their `Execute`
  tool. `args` may hold only `--no-auto-update`, `agent` and `stdio`, and
  must name `agent`. Many of Grok's flags change what the host asks about
  (`--always-approve`, `--yolo`, `--trust`, `--leader`,
  `--agent-profile`), so MASC refuses any other word there. MASC adds
  `--no-leader` after `agent`, so a leader turned on elsewhere, for example
  by a remote setting, cannot run the tools in a process without these
  rules and the profile.
- The host advertises no session modes. MASC sets `default` (the ask mode)
  at every posture and answers each permission request by the posture.
  The host's plan list (`todo_write`) and MCP tool search (`search_tool`)
  are allowed wherever MASC's MCP tools are. Rejecting a request ends the
  turn with `stopReason` `cancelled`. An unqualified `use_tool` name, which
  the host itself refuses, also ends the turn.
- So that a refusal does not cost the turn, the profile's `tools` list keeps
  out what MASC would refuse:

  | Host started for | `tools` in `masc-agent.md` |
  | --- | --- |
  | a Keeper at `none`, or with no posture | `search_tool`, `use_tool`, `todo_write` |
  | a Keeper at `read` | the above, `read_file`, `grep` |
  | a Keeper at `full` | no list: every tool the host has |
  | a `keeper_generate_image` run | `image_gen` |
  | another panel run, which refuses every call | no list |

  `list_dir` stays out at `read` because the host asks for it with kind
  `other`, which only `full` admits. Measured on grok 1.0.92 (2026-12-01)
  with one prompt that asked for a file read and then an MCP call: with no
  list the read was refused and the turn ended `cancelled` before the MCP
  call; with the `none` list the model said it had no file or shell tool,
  made the MCP call and ended `end_turn`. A name the host does not know
  makes it ignore the whole list and keep every tool (its debug log:
  "tools allowlist had unmappable entries"). The host's docs call the
  search tool `grep_search`, which 1.0.92 does not map; its name is `grep`.
  `image_gen` alone logged "tools allowlist applied". `tools: []` logged no
  allowlist, so a run that refuses every call keeps the host's tools, as
  before. The `ask` rule still applies to every call either way, and an MCP
  call to a server other than the Keeper's still ends the turn.
- The host's web search runs on xAI's side (`"backend": true`) and asks
  nothing. MASC therefore writes `disable_web_search = true` into the
  host's `config.toml` at every posture but `full`, and when no posture is
  given. A turn told to search then answered that it had no search tool.
- The host calls an MCP tool through its own `use_tool`, with
  `rawInput.tool_name` = `<server>__<tool>`; MASC reads the server and tool
  from there. `<server>` is the bridge's per-Keeper name (`masc_` and eight
  hex digits), which has no `__`.
- The host reports the turn's tokens, summed over its model calls, in the
  prompt result's `_meta.usage`; it sends no `usage_update`.
- Effort is the session option `reasoning_effort` (`xhigh`, `high`, `medium`,
  `low`). The subscription offered `grok-4.7` (256k window by default),
  `grok-4.7-build-fast`, `grok-4.6` and `grok-4.5`.
- `/imagine` runs the host's `image_gen` tool, which asks before it draws,
  saves the picture under `$GROK_HOME/sessions/<cwd>/<session>/images/` and
  returns only its path. `$GROK_HOME` is the host's own (above), so the
  picture is removed with the host. A `keeper_generate_image` run on this
  host allows `image_gen` and refuses every other tool call the host asks
  about; the `ask` rule above makes it ask about every call, its profile
  offers `image_gen` alone (the table below), and web search is removed. Only a Grok Build host
  gets this: Grok names every tool in `_meta`, while another ACP host's
  title could be shaped by the model, so on those hosts the run still
  refuses every call. In any Grok Build turn where `image_gen` ran, which outside
  `keeper_generate_image` means the `full` posture, the client reads the
  saved file into the turn's images. It reads only a regular file that
  resolves inside that session's `images/` folder, is within
  `[vision] max_image_bytes` and reads as an image, once per tool
  call. A refused file is named with the reason in a warning log line, and
  the run returns no picture for it. The model catalog has no Grok Build
  row, so a model that should draw has `supports-image-output = true` in
  `[runtime.services.grok_build.models."<model>".capabilities]` (§3).

### `[providers.<account>.credentials]`

| Key | Meaning |
| --- | --- |
| `type = "env"`, `key = <NAME>` | read the environment variable `NAME` of the server |
| `type = "file"`, `path = <path>` | an absolute path to the account's key or OAuth file. A leading `~/` expands to the server user's home. |
| `type = "inline"`, `value = <key>` | the key itself; avoid for real secrets |

Which account takes one (`lib/runtime/runtime_credential_selection.ml`,
`lib/runtime/runtime_adapter.ml`):

- **HTTP accounts of a service that takes a key** state it here. No variable is read
  that an account does not name. Without the table the file loads, but the account has
  no key: the server sends it no call, goes on to the next account of the order, and
  says which account needs a key (#42927, #42933).
- **HTTP accounts of a service the catalog has no row for** may leave it out. They
  are called, and asked which models they have, with an empty key, which is what a
  keyless local endpoint needs.
- **`vertex-gemini`** must not declare one: it uses Google Application Default
  Credentials.
- **`claude-code`** needs none, since the client keeps its own login. A `file`
  credential makes it run on that API key instead; `env` and `inline` are refused.
- **`codex-app-server`** must not declare one: the client keeps its own login.
- **`acp`** clients keep their own login. Antigravity can use an absolute `file`
  path to its OAuth credentials. Kimi and Vibe ignore an absolute `file` setting.
  The startup log and `masc doctor` name the unused setting. Muse and Grok
  refuse declared credentials. All ACP clients refuse relative paths, `env`
  and `inline`.

Before updating, check each `[providers.<name>]` with `protocol = "acp"` and
`driver = "kimi_code"` or `"mistral_vibe"`. If it declares `credentials`, check
which login the client uses under the server's user and `strip-env` settings.
Remove the declaration if that is the intended account. If the account must
come from a file, choose a client that reads that file before using the order.

How each is read:

- `env`: while the variable is empty, the server goes past the account to the next
  one. `OLLAMA_CLOUD_API_KEY` is read from `OLLAMA_API_KEY` when it is empty.
- A `file` for an API key must be a regular file owned by the server's user,
  with no group/other permission bits. It holds a raw key on one line.

A key file that cannot be read costs only its account, as an empty variable does. So
does a Codex home whose `config.toml` MASC cannot use. The server sends the account no
call and goes on to the next account of the order. The Models screen, the log and
`/health` (`accounts_passed_over`) say which account and why. The server reads the key
file and the home again when it starts and when `runtime.toml` is saved. A save that
starts calling such an account is refused, and so is the deployment of a file that
calls one. An account that no order, assignment, default, media seat or job names stops neither. It is logged and listed with `called` as `false`.

### `[providers.<account>.headers]`

Fixed non-auth HTTP headers for each request (e.g. OpenRouter's `HTTP-Referer`),
on Keeper turns and internal jobs alike; a job writes its own `Content-Type` and
`Content-Length`. `authorization`, `x-api-key`, `api-key` and `x-auth-token` are
stripped (case-insensitively) and never reach the request — authentication uses
the credentials table only. A value that is not a string is left out with a
warning in the log.

### `[providers.<account>.capabilities]`

Three booleans, `false` when absent: `supports-inline-tools`,
`argv-prompt-preflight` and `uses-messages-caching`. No call goes by them; the
server only reports them with the declaration of the account. What a model can do
comes from the catalog or from its table (§3). Any other key is refused.

### `[providers.<account>.usage-read]`

Reads the usage windows of an HTTP account without a model call. The account has
to declare credentials.

| Key | Type | Meaning |
| --- | --- | --- |
| `shape` | `openrouter-key`\|`zai-quota-limit`\|`kimi-coding-usages`\|`ollama-balance`\|`deepseek-balance`\|`opencode-go-usage` | required: how the answer is written |
| `url` | absolute `https://` URL | required; its host has to be the host of `endpoint`, since the read sends the account's key |
| `refresh-s` | positive float, with a decimal point | seconds between two reads. Without it the account is read at the start, after a change of the settings, and when a call is refused for a limit |
| `credit` | table with one key, `url` | `openrouter-key` only: the account Credit endpoint. It uses the same credential and refresh period, and its URL follows the same rules |

`opencode-go-usage` is shown only: a spent meter does not rest the account,
because whether it blocks calls depends on the account's "Use balance" setting,
which the answer does not state.

### `[providers.<account>.shared-dispatch]`

Hands the calls of an account to one authority that several MASC servers share.
Only for an account with an `admission-account` that speaks native Ollama or OpenAI
Responses. All five keys are required.

| Key | Meaning |
| --- | --- |
| `origin` | `https://` address of the authority, without a path |
| `authority-id` | its identity, a version 7 UUID |
| `service-token-file` | file with the token this server shows it; a leading `~/` is the home of the server's user |
| `state-dir` | folder this server keeps its dispatch records in; `~/` as above |
| `timeout-s` | positive float, with a decimal point |

Accounts that are on and share an `admission-account` name the same authority, or
the file is refused. See
[provider admission fairness](guides/provider-admission-fairness.md).

## 3. `[runtime.services.<service>]` — the accounts and models of a service

The name is the one the accounts answer for (§2). A table for a service that
neither the catalog nor an account has is refused at a save.

| Key | Type | Without it | Meaning |
| --- | --- | --- | --- |
| `accounts` | array of account ids | the one account that is on | who answers the steps that name no accounts, in this order. An id may be of an account that is off. An id written twice, an unknown id and an account of another service are refused. `[]` means nobody answers such a step |
| `start` | `"first"`\|`"by_keeper"` | `"first"` | `"first"`: every walk begins at the first account. `"by_keeper"`: the name of a Keeper decides at which account it begins, always the same one, and it goes round the list from there. The accounts of one step are gone round, never the steps. A step that names its `accounts`, and a job of MASC, begin at the first |
| `models` | tables | | see below |

Without `accounts`, a service with one account that is on uses that one, and a
service with none answers nothing. With two or more, a step that names no accounts
is refused: the file has to say which comes first. An account left out of the list
is called only by a step that names it.

### `[runtime.services.<service>.models."<model>"]`

What a model is, when the catalog does not say. `<model>` is the id the service
takes, in quotes when it has a character other than letters, digits, `-` and `_`.
People who connect an account of their own at the service are offered it too.

| Key | Type | Service | Without it | Meaning |
| --- | --- | --- | --- | --- |
| `max-context` | positive int | all | catalog, or `config/model-services.toml` for an ACP client | the context window in tokens. A step on a model whose window nobody states is refused |
| `capabilities` | table | all | the catalog | what the model can do; see below |
| `tools-support` | bool | HTTP | **required** | whether the model takes tools |
| `thinking-support` | bool | HTTP | unknown | whether the model reasons. `false` refuses a step that asks it to |
| `streaming` | bool | HTTP | `true` | whether answers are streamed |
| `price-input`, `price-output` | finite number ≥ 0 | HTTP | catalog | price per million tokens; `0` is a model that costs nothing |

An official client handles tools, reasoning and streaming by itself, so its table
takes the first two only.

For a model the catalog has a row for, the row goes on deciding. The table then
narrows the window, sets the prices, and of its capabilities changes only
`max-output-tokens`, `thinking-control-format`, `accepted-reasoning-efforts`,
`reasoning-streaming-format` and the media keys: `supports-image-input`,
`supports-image-output`, `supports-audio-input`, `supports-video-input`,
`supports-document-input` and `supports-multimodal-inputs`. The others are not read
there, and the log names them once.

```toml
[providers.my-server]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:8000/v1"

[runtime.services.my-server.models."big/model:1"]
max-context = 262144
tools-support = true
thinking-support = true

[runtime.services.my-server.models."big/model:1".capabilities]
thinking-control-format = "chat-template-kwargs"
```

A step may state an `effort` for an HTTP model once somebody says which levels the
model takes: this table, its catalog row, or the catalog's word for its service. A
server that speaks like OpenAI also needs `thinking-support = true` and
`thinking-control-format = "reasoning-effort"` in the table. Claude's API and Gemini's
have a field of their own for a level, so the list is enough. For a model at Claude's
API that the catalog does not know, leave `thinking-support = true` out, or state its
`anthropic-thinking-control` as well: with the first alone, a step that states an
`effort` is refused. Kimi's API and Ollama's own have no field for a level. When you
pick a level for such a model on the Models screen, the screen writes these keys too.

### `[runtime.services.<service>.models."<model>".capabilities]`

All keys optional; absent means "the operator wrote nothing here" and each
consumer resolves it against the layer it owns — a written `false` is
different from an unwritten key (#37435).

- `thinking-control-format`: how the service is told to reason or not. `none`,
  `thinking-object`, `thinking-object-adaptive`, `thinking-object-only`,
  `chat-template-kwargs`, `chat-template-token`, `ollama-think`,
  `reasoning-effort`, `reasoning-effort-default-on` (the model reasons when nothing is
  sent), `reasoning-enabled`. `thinking-control-token` (the token string) requires
  `chat-template-token`.
- `accepted-reasoning-efforts`: array of the effort levels the model takes, out of
  `none`, `minimal`, `low`, `medium`, `high`, `xhigh`, `max` and `ultra`. A step
  with another level is refused. Without it the catalog says them, for the model or for
  its service; when it does not either, a step of an API service takes no level (§4).
- `reasoning-streaming-format`: `none`, `default`, `template_parser`,
  `delta:<field>`, `delta:<field>|<field>`, `delta_details:<field>`. The
  two-member form reads the first member, then the second when the first
  carries no text; replay writes the first.
- `anthropic-thinking-control`: `adaptive_default`,
  `adaptive_disabled_through_high`, `adaptive_between_tools`,
  `always_adaptive` (hyphen-joined spellings accepted too). Only for a model
  on the Anthropic wire that the catalog answers no policy for
  (operator-own pattern: no readable row, or a row that carries no policy);
  the loader refuses it where the catalog already declares a policy for the
  model and where the wire is not Anthropic.
- `max-output-tokens`: positive int (non-positive values are ignored with a
  warning).
- Feature booleans: `supports-tool-choice`, `supports-required-tool-choice`,
  `supports-named-tool-choice`, `supports-parallel-tool-calls`,
  `supports-image-input`, `supports-image-output`, `supports-document-input`,
  `supports-audio-input`, `supports-video-input`,
  `supports-multimodal-inputs`, `supports-response-format-json`,
  `supports-structured-output`, `supports-system-prompt`,
  `supports-assistant-prefill`, `supports-prompt-caching`, `supports-top-k`,
  `supports-min-p`, `supports-seed`, `emits-usage-tokens`.

A step that sends `top-k` or `min-p` to a model with this table needs
`supports-top-k = true` or `supports-min-p = true` in it.

Without a media key, a model of the catalog takes the images, sound and video its row
says, and a model only this table describes takes none. A document is taken only where
`supports-document-input = true` says so, whatever the catalog knows. That key is
independent of `supports-multimodal-inputs`, which declares combined media input: a PDF
alone needs document support, and a PDF plus an image needs both individual flags and
the combined-input flag. The materialized API configuration carries the same document
decision used by admission and request serialization. Native Ollama cannot acquire
document support from this file.

An official client takes no documents, sound or video. It is taken to read images unless
its catalog row or its table says no, or an ACP client itself says so. Codex makes images
unless `supports-image-output` is `false`, Claude Code makes none, and an ACP client makes
them when its catalog row or `supports-image-output = true` says so.

When a step cannot carry a document or mixed request, Keeper falls back to its
media reading projection while retaining the canonical
attachment. Declaring support does not prove that an endpoint accepts the file;
verify the configured model and wire before enabling it.

## 4. `[runtime.orders.<order>]` — who answers first

An order lists steps. A step names a service and a model, and the accounts of the
service answer it one after another before the next step is called. A model is
written once, however many accounts call it. The name of the order is what
`default`, `spare` and `[runtime.assignments]` write (§5).

```toml
[runtime.orders.main]
steps = [
  { service = "claude-code", model = "claude-opus-5-6", effort = "high" },
  { service = "codex", model = "gpt-6.2-sol", effort = "medium" },
]
max-context = 400000
```

| Key of the order | Type | Meaning |
| --- | --- | --- |
| `steps` | array of tables | required, one at least: the steps, first to last |
| `max-context` | positive int | the widest window this order uses, in place of the one in `[runtime]` (§5) |
| `spare` | boolean | `true` when absent. `false` ends a turn of this order with its own steps: it does not go on to the `spare` of `[runtime]` (§5). Internal jobs (§6) do not go by this |

| Key of a step | Type | Without it | Meaning |
| --- | --- | --- | --- |
| `service` | string | **required** | the service that answers (§2) |
| `model` | string | **required** | the model id the service takes |
| `effort` | `none`\|`minimal`\|`low`\|`medium`\|`high`\|`xhigh`\|`max`\|`ultra` | nothing is sent and the service does what it does on its own | how hard to reason; one the model takes at that service. `none` turns reasoning off: at an HTTP service by the switch of its wire, at a client when the model lists it |
| `thinking` | bool | nothing is sent | HTTP only: the switch by itself, for a model without levels. Refused beside an `effort` that says the opposite |
| `accounts` | array of account ids | the accounts of the service (§3) | who answers this step alone, in this order and from the first one. An empty array is refused |

A step may also state values that go out with its request, or that say how MASC keeps
its conversation. Without one of them the service or MASC does what it does on its own.

| Key | Type | Who reads it | Meaning |
| --- | --- | --- | --- |
| `temperature` | number 0 to 2 | HTTP | sampling temperature. Without it a Keeper turn is sampled at what the catalog row of the model recommends, and at `temperature` of `[turn]` when the row does not say |
| `top-p`, `min-p` | number 0 to 1 | HTTP | sampling |
| `top-k` | positive int | HTTP | sampling |
| `max-tokens` | positive int | HTTP | the longest answer asked for. Without it the service's default decides (ollama.com/v1 defaults to 65536) |
| `preserve-thinking` | bool | HTTP | whether earlier reasoning is sent back, at a service with a switch for it |
| `disable-parallel-tool-use` | bool | `messages-http` and `openai-compatible-http` services whose catalog row says they can | limit an answer to one tool call |
| `cache-retention` | `5m`\|`1h`, or `in_memory`\|`24h` | the first two: `messages-http`, and Chat Completions models with a prompt cache; the last two: OpenAI Responses. Where the catalog row says the service keeps one | how long the prompt cache that the request writes is kept. Without it, an hour at Kimi Code (`kimi_coding`, `kimi_coding_anthropic`), and what the service does on its own anywhere else |
| `explicit-context-cache-ttl-s` | positive int | `gemini-http`, `vertex-gemini`, for a model with an explicit cached context | its lifetime in seconds, in place of the account's |
| `provider-only`, `provider-ignore` | array of host names as the router writes them | `openai-compatible-http` routers such as OpenRouter | the hosts behind the router that may, or may not, see the prompt. A blank name, one written twice and one in both lists are refused |
| `keep-alive` | string: seconds, or a duration such as `5m` | `ollama-http` | how long the model stays loaded; `-1` keeps it |
| `num-ctx` | positive int | `ollama-http` | context the server allocates for the request |
| `repeat-penalty` | number above 0 | `ollama-http` | cost of repeated tokens; `1.0` is off |
| `repeat-last-n` | int, −1 or more | `ollama-http` | how far back the penalty looks; `-1` is the whole context, `0` turns it off |
| `return-progress` | bool | Chat Completions | asks a llama.cpp server for progress while it reads the prompt |
| `context-rollover-threshold` | number above 0, to 1 | ACP clients | how full a client's session gets before the next one starts from a summary; `[official_clients]` `context_rollover_threshold` without it |
| `compaction-keep-ratio` | number from 0, below 1 | ACP clients | how much of the newest history such a summary leaves as it is; `[official_clients]` `compaction_keep_ratio` without it |
| `tail-window-messages` | positive int | official clients | the start of the history a new session is given moves in steps of this many messages |
| `agent-compaction-threshold` | number above 0, below 1 | Muse Code | how full of the step's window the client gets before it compacts its own session |
| `speed` | `fast`\|`ultrafast` | Codex | answer faster, for more of the plan's usage ([Codex speed](https://learn.chatgpt.com/docs/agent-configuration/speed), [what it uses](https://learn.chatgpt.com/codex/pricing)). Without it MASC asks for nothing |

A step of an order, or a media seat, may write any of these but `speed` at an HTTP
service. An official client writes its own requests: it takes the four before `speed`,
and Codex takes `speed` too. A step of an internal job takes fewer (§6). A value its
reader cannot carry is refused, with one exception: `context-rollover-threshold`,
`compaction-keep-ratio` and `tail-window-messages` do nothing at a service that does
not read them.

- `effort = "none"` or `thinking = false` goes out with the request or the step
  is refused. A model described under `[runtime.services]` that reasons
  (`thinking-support = true`) needs its `thinking-control-format`. One that does
  not reason has to say `thinking-support = false`: a table that says neither is
  refused, unless the catalog knows the model.
- A model of an API service takes an `effort` only when the catalog, or
  `accepted-reasoning-efforts` in its table (§3), lists its levels. A step that
  states a level for any other model, such as `glm-5.2` of the GLM Coding Plan
  (`glm-coding`), is refused at a save, and the Models screen offers none.
- Codex and an ACP client say which levels they offer for a model when they run.
  MASC asks for the highest one that is not above `effort`. When all are above it,
  Codex gets the lowest it offers and an ACP client keeps its own. Muse Code takes
  the level when it starts (§2).
- An account of Codex says which speeds it offers for a model when it runs. MASC asks
  for the fastest one that is not above `speed`, and for none when the account offers
  none: the turn then runs as if the step had no `speed`, and is not refused. A list
  that cannot be read fails the turn, as it does for `effort`. The log line `Codex speed`
  of a Keeper's turn says what the step asked for and what MASC sent. The speed is of
  that turn alone: a turn sent without one runs at the speed the conversation has.
- Two steps that ask for the same thing share their calls. A walk calls each
  account with one model and one set of values once: a later step that comes to
  the same call goes past it.
- A step none of whose accounts is on is passed over, and the load logs which
  one. An order with no step anybody answers is refused.

## 5. `[runtime]` — who uses which order

| Key | Type | Meaning |
| --- | --- | --- |
| `default` | order name | **required**: the order of a Keeper without an assignment, and of an internal job without steps (§6) |
| `spare` | order name | the order a Keeper of the operator goes on to after every step of its own, unless its order says `spare = false` (§4). Left out are calls its own order has made, steps with a smaller window than the narrowest of its own order or with a window MASC does not know, and models on a person's own account. A person's Keeper, a fork or patch walk and a one-shot walk do not go on to it. Without it no turn goes past its own order: MASC never adds other models by itself, which could bring back a paid or a removed one |
| `max-context` | positive int | the widest window a step uses, in an order, in an internal job (§6) or in a media seat, and a model on a person's own account. The `max-context` of an order takes its place for the steps of that order, and nothing does for a person's account |

```toml
[runtime]
default = "main"
spare = "reserve"
max-context = 400000

[runtime.assignments]
scout = "quick"
```

### `[runtime.assignments]`

One line for each Keeper that uses another order than the default: the name of the
Keeper and the name of the order. A [Patchbay panel](guides/patchbay-walkthrough.md)
names its orders in the patch that uses them.

### `[runtime.media]`

| Key | Type | Without it | Meaning |
| --- | --- | --- | --- |
| `vision_reader` | one step (§4) | MASC picks: accounts that are not resting first, HTTP before clients | who reads an image for a model that takes none (`keeper_analyze_image`, and the text a Keeper is given in its place). **Strictly pinned**: when it cannot answer, no other model reads the image, so a delegated read never spills over to a paid service nobody chose |
| `image_generator` | one step (§4) | MASC picks among the models that draw | who makes an image in `keeper_generate_image`, after the model of the Keeper itself when that one draws. When it cannot, MASC goes on with the next one it finds |

```toml
[runtime.media]
vision_reader = { service = "gemini", model = "gemini-3.5-flash" }
```

The seat calls the first account of its step that is on, and a file with none on is
refused. A save refuses a model that nothing says reads images (`vision_reader`) or
makes them (`image_generator`); `supports-image-input` and `supports-image-output` in
the model's own table (§3) say it for one the catalog does not know. A server whose
catalog refuses the step comes up without the seat.

Among the models MASC finds for drawing are image models the file does not name: for
an HTTP account with a credential, each `packages/agent_core/models.toml` provider row
on the same HTTPS origin that the account's wire kind reaches (`kind` or
`identity_kinds`) and whose `default_model` is an image-generation model. A Vertex
Gemini account matches no catalog row; name a model that draws in a step there. The tool
is offered while the file declares any of these, also when nothing can call the account:
its answer then names the account and why.

## 6. `[runtime.exact_output_lanes.<job>]` — MASC's own jobs

A job is a question MASC asks a model outside a Keeper's turn, with an answer in a form
it states. The jobs are fixed; another name is refused.

| Job | Without a table | Can be turned off |
| --- | --- | --- |
| `librarian_exact` | runs | yes |
| `librarian_memory` | does not run | yes |
| `workspace_memory_curator` | runs | yes |
| `workspace_memory_reader` | does not run | yes |
| `verifier_exact` | runs | yes |
| `hitl_auto_judge` | runs | no |
| `board_attention_exact` | runs | no |
| `candle_appraiser` | runs | yes |

| Key | Type | Without it | Meaning |
| --- | --- | --- | --- |
| `enabled` | bool | `true`, and `false` for `workspace_memory_reader` | whether the job runs. `false` is refused for the two that cannot be off. `workspace_memory_reader` waits for `true` because each question sends its models every shared memory the asking Keeper may read ([size and time](spec/12-memory-systems.md#workspace-memory-ledger)) |
| `steps` | array of steps (§4) | the steps of the default order | who does the job, asked in the order written. The walk calls every account of a step before the next step |
| `max_output_tokens` | positive int | the service's default | the longest answer. `librarian_memory` needs it while it is on |

```toml
[runtime.exact_output_lanes.librarian_exact]
steps = [
  { service = "claude-code", model = "claude-haiku-5-5", effort = "low" },
  { service = "glm-coding", model = "glm-5.3-flash" },
]
max_output_tokens = 8000
```

**Accounts.** An account takes jobs when it says how long or how many: an official
client `max-concurrent`, since each call starts a process, and an HTTP account
`exact-body-timeout-s`, since a request that never ends would hold the job.
`connect-timeout-s` alone does not do it (#36979, #38573). A job that follows the
default order calls only the accounts of it that take jobs, and of their models only
those that do its work (below); it is unavailable by itself when none is left. A step
of a job's own that names no `accounts` leaves the others out too. When no account of
its service takes jobs, or the step names one that does not:

- an official client without `max-concurrent` refuses the file
  (`Exact_lane_cli_slot_seats_undeclared`, #53025). A job that is off and an account
  that is off are not checked;
- an HTTP account without `exact-body-timeout-s` is refused by the save that brings it
  in (#38779). One the file has already is passed over when the job runs, and other
  saves go through.

**What the model has to do.** A step of a job needs more than a step of an order, and a
save refuses one that does not have it:

- A job takes its answer in a form it states. At an HTTP service the catalog has
  to know the service, and the model too unless its table states `max-context`
  and, under `capabilities`, `accepted-reasoning-efforts`,
  `supports-response-format-json`, `supports-structured-output` and
  `max-output-tokens`. An official client gets the form in its prompt or as an option,
  and a reply that is not in it fails that call, so the job goes on to the next one.
- `verifier_exact` judges with the tools MASC hands it, so its model takes tools,
  and an HTTP model a system prompt too. At Codex it needs codex-cli 0.179.0 or later.
- MASC writes the request for the job's one question. Of the request values of §4 a
  step takes only `provider-only` and `provider-ignore`, and none at an official
  client. A review goes out like a turn of a Keeper, so an HTTP step of
  `verifier_exact` takes them all.

**The walk.** Calls are made in the order written, whatever the service. Before each
one the walk moves the accounts that rest (a used-up quota window, a refusal for
calling too often) behind the others, keeping the written order inside each group. An
account whose service stated a reset time is not called before that time. An account
whose `max-concurrent` is taken is passed; when all that remain are taken, the walk
waits for the first one that frees.

A save refuses to leave a job that is on without an account that is on for
any of its steps; the steps of a job that is off may wait for one. A server that
comes up goes past a refused step (§9) and walks the job's others. A job left
with nobody to call is unavailable by itself: the other jobs and the orders
work, and other changes are still saved.

### 6.1. Choosing decision models with [system_one]

Upgrading a workspace with an older decision table? Follow the
[switching instructions](INSTALL.md#moving-decision-settings-to-system-one)
before editing the live file. An old server can read it during a tool call.

The workspace chooses who receives short decisions. **There is no built-in
recipient.** With no route the Board goes straight to its full judgment.
Context review and Skill advice send nothing. An exported key or a
default Keeper model cannot select a decision route.

Use an existing model order for short decisions. This example assumes
`runtime.orders.triage` and `runtime.orders.review` already exist.

```toml
[system_one]
enabled = true
order = "triage"
board_attention = true
context_review = true
excluded_keepers = ["private-work"]

[system_one.routes]
context_review = "review"
```

Board attention asks the models in `triage`. Context review asks only
`review`. Both use the existing accounts and model settings of their order,
including HTTP and official client failover. A model must choose one offered
label for each question ID. Missing, extra, repeated or unknown answers
advance to the next eligible model. A named order never uses the Keeper's
spare or an unlisted decision server. An absent order is a configuration
error. HTTP accounts need `exact-body-timeout-s` and official clients
need `max-concurrent` to take these jobs. An order without an eligible
account is unavailable.

To grant only one job access, omit the common route. This complete example
lets the Board ask a decision server. Substitute your server and model.
The server accepts a bearer key, `state` and `questions` and returns a
choice, probabilities for every label and confidence.

```toml
[system_one.routes]
board_attention = [
  { endpoint = "https://decisions.example/v1", model = "review", api_key_env = "REVIEW_API_KEY" },
]
```

To share a route, set either `order` or `destinations` (a nonempty array
of the same server records) under `[system_one]`. Remove both keys to
withdraw the common route. A named order needs only its own account
credentials. A job override **replaces the entire route**.
A missing key skips that server. A refusal tries the next listed server.
Exhausting the list leaves that job without a decision.

| Job in `[system_one.routes]` | Switch in `[system_one]` | Default | Content sent when enabled |
| --- | --- | --- | --- |
| `board_attention` | `board_attention` | on | Board signal and Keeper interests |
| `context_review` | `context_review` | off | Original context and proposed summary |
| `skill_applicability` | `skill_applicability` | off | Skill, turn and masked tool inputs for advice |

`enabled = false` disables every first decision. Naming a route never
enables a job. `excluded_keepers` and operator account access apply to both
kinds of route. A valid configuration must load before any job can send
content. Check each enabled job’s route kind, model order and available
targets in `/health?full=1` under `system_one.jobs`. A job without a route
reports `route_unconfigured`. A server list without any usable key reports
`no_armed_destination`.

**Tracing a Board decision.** Health shows the latest outcome per target.
For one request, read `details.system_one` in the Keeper log entry for
`board_attention_event_fanout` (one request for several candidates) or
`board_attention exact_flow.execute terminal` (one candidate). Look for
`kind`, the effective `order` when present, and `requested_model`.
`provenance` identifies the endpoint and gives the digest of the HTTP
request body or submitted client prompt. A model order records the admitted
model. When a decision server reports a different model from the one
requested, the log shows `provenance.model` as `null`. The durable judgment
keeps the reported name. In a batch, match each row in `details.answers`
by `candidate_id`. A missing answer and an invalid choice leave the fixed
reasons `missing_answer` and `invalid_choice`.

`passed_over` lists earlier destinations in the order the walk reports
them. `seats_full` means every seat was in use. `account_held` means a
reset time was still in the future. Neither caused a request to that
account. `response_unusable` means the reply could not serve as an answer.
When the route produces no answer, `attempts` lists the outcomes without
any response bodies. A single-candidate `off` entry gives the gate in
`reason`.

Saving `runtime.toml` withdraws questions still waiting for an account and
stops the remaining attempts. A context review withdrawn before its first
request checks the new settings once. It can proceed if the Keeper still
has permission and the order, accounts and models remain the same. Otherwise
the review is skipped. Completed reviews record whether they resumed in
`context_review.resumed_after_settings_change`. Skipped reviews omit this
field. If a target has already refused the review, withdrawing the
reserve keeps the failure and the proposed summary stays on hold.

**Full Board review.** `[runtime.exact_output_lanes.board_attention_exact]`
sets the review steps independently. When a comment has no addressee,
a positive first decision always needs a full judgment before delivery.
This applies to model orders and decision servers. An uncertain choice, an unavailable
first judgment or a server confidence below `board_attention_confidence_floor`
(default `0.3`) sends the item for full judgment. A model order supplies no
probability, so its explicit decision needs no confidence threshold. The
single-candidate walk skips direct decision servers before a CLI-only
review lane. To use only full judgments, set `board_attention = false` in
`[system_one]`. Other jobs keep their own failure and advice behavior.

### `[runtime.addon_exact_lanes.<declaration>.<output>]`

The model of a job that a Lane Add-on brings. `<declaration>` is the id of the
installed Add-on and `<output>` the name it gives the answer: `a`-`z`, `0`-`9` and `_`,
starting with a letter. The keys and rules are those above, except that a job without a
table does not run. While the Add-on is on, the Models screen lists such a job too, and
choosing a model for it there, or having it follow the default order, writes the table.
A table for an Add-on that is not installed does nothing. See
[lane add-on TOML](guides/lane-addon-toml.md).

## 7. How wide a turn is

Each call has one window:

1. the window of the model: `max-context` of its table (§3), narrowed by the catalog's
   when that is smaller, or else the catalog's (for an ACP client first the one in
   `config/model-services.toml`). A model with neither is refused;
2. narrowed by `max-context` of the account (§2);
3. narrowed by `max-context` of the order, or of `[runtime]` when the order states none.

Nothing here makes a window wider. A turn is written once for all the steps it may walk,
so the narrowest window among them bounds how much of the conversation each is sent.
One narrow step shortens the whole order. The spare does not: its narrower steps are
left out.

Claude Code takes no window under 100000 tokens, and a step that comes to less is
refused.

## 8. Worked example — two keys of one catalogued service

The catalog already has a `[[providers]] id = "claude"` row (dialect `anthropic`,
request path `/v1/messages`), and rows for its models, so the file declares only what
the catalog cannot:

```toml
[providers.claude]
display-name = "Claude API"
protocol = "messages-http"
endpoint = "https://api.anthropic.com"
max-concurrent = 4
connect-timeout-s = 180.0
exact-body-timeout-s = 600.0

[providers.claude.credentials]
type = "env"
key = "ANTHROPIC_API_KEY_MASC"

[providers.claude_b]
display-name = "Claude API, second key"
protocol = "messages-http"
endpoint = "https://api.anthropic.com"
catalog-provider = "claude"
max-concurrent = 4
connect-timeout-s = 180.0
exact-body-timeout-s = 600.0

[providers.claude_b.credentials]
type = "env"
key = "ANTHROPIC_API_KEY_MASC_B"

[runtime]
default = "main"

[runtime.services.claude]
accounts = ["claude", "claude_b"]

[runtime.orders.main]
steps = [{ service = "claude", model = "claude-sonnet-5-6", effort = "medium" }]
```

A Keeper is answered by the first key, and by the second one while the first rests.
MASC's jobs follow `main`. Notes on what is deliberately absent:

- No `kind` and no `request-path` — the catalog row has both; writing `kind` is refused.
- No table for the model — the catalog knows its window (1M) and its levels.
- No `[runtime.exact_output_lanes]` — the jobs use the default order, and
  `librarian_memory` does not run without a table (§6). Both accounts take jobs
  because they state `exact-body-timeout-s`.

With one key, `claude_b` and `[runtime.services.claude]` go: a service with one account
needs no table. An uncatalogued Anthropic-dialect endpoint instead states `kind =
"anthropic"` and `request-path = "/v1/messages"` itself, and its models have tables (§3).

## 9. What is refused

A refused save leaves the file as it was. A server that refuses the accounts or the
orders of the file comes up without Keepers and says why (`Model setup required: …`);
the owner can still change the settings. The first save that is accepted starts the
Keepers at once: one on the Models screen, one with `masc models connect`, or one of the
whole file. When the file was corrected in an editor instead, have the Models screen
read it (`r` in the terminal), run `masc setup` once, or restart the server.

A file that cannot be opened, that is no TOML, or that has a wrong value in another
setting ends the server while it starts (`runtime.toml load failed: …`). A server that
finds no file writes the one MASC ships with and starts on that.

**By every read of the file**

| Written | Refused because |
| --- | --- |
| a top-level table, or a table or a key of `[runtime]`, that nothing reads | the message says where an account, a model that answers and a model no catalog describes are written |
| an unknown key in a table of §2 to §6 | only declared names are accepted |
| `kind` on an official client | it speaks no HTTP dialect |
| `catalog-provider` naming no catalog row, beside the account's own catalog row id, spelling a row alias, or beside `kind` | `Catalog_provider_refused` (`Names_no_row`, `Beside_own_row`, `Names_alias`, `Beside_kind`): the row must be named unambiguously (§2); checked for an account that is on and that a step calls |
| missing or unknown `driver` on `acp`; ACP-exclusive keys (`driver`, `args`, `strip-env`, `skills-dirs`, `mode`, `contributor-mode`) on another protocol | ACP options belong exclusively to `protocol = "acp"` |
| `account-home` outside `claude-code`/`codex-app-server` | the key belongs only to Claude Code and Codex |
| `usage-read` on an official client, without credentials, or with a `url` on another host than `endpoint` | the read sends the account's key |
| `max-concurrent`, `max-tokens`, `max-context` or `num-ctx` ≤ 0 | meaningless values are rejected, not downgraded |
| `max-context` under 100000 on a `claude-code` account | the client takes no less |
| `admission-priority-run-limit` on an official client, or on an account without `max-concurrent` | nothing waits in the permit queue it would order |
| `endpoint` with a query, a fragment or a user name, or a `request-path` that is not a plain path, on an HTTP account | MASC's own jobs are sent to no such address. A save that starts calling such an account is refused. A server that finds one gives the jobs the other accounts, and chats still go to it |
| a list of accounts with an unknown id, one twice, or one of another service | the list says who answers for that service |
| a step that names no accounts, of a service with two or more that are on and no `accounts` in its table | nothing says which comes first (§3) |
| `accounts = []` in a step | a step names one at least, or leaves the key out |
| `effort` and `thinking` that say the opposite; `thinking` at an official client | one of the two would win without a word; a client takes levels only |
| a step value its place or its service cannot carry | the request has no field for it (§4) |
| an order without a name or without steps, or with no step that an account that is on answers | nobody to call |
| no `[runtime].default` | a Keeper without an order has nobody to call |
| a `default`, a `spare` or an assignment that names no order of the file | the message says where the name is and which orders there are, or that there is none |
| an unknown job name; `enabled = false` on `hitl_auto_judge` or `board_attention_exact`; `librarian_memory` on without `max_output_tokens` | §6 |
| an official client in a step of a job that is on, whose account declares no `max-concurrent` | `Exact_lane_cli_slot_seats_undeclared`: the job cannot bound the client processes it starts (§6) |
| the step of a media seat that no account that is on answers | nobody to call |

**By a save, for what it changes**

| Written | Refused because |
| --- | --- |
| a step or a `[runtime.services]` table of a service that neither the catalog nor an account has | nobody answers for it |
| a model whose window neither the catalog nor its table states | a turn cannot be sized (§7) |
| an `effort` the model does not take | the message lists the levels it takes |
| an `effort` at an API service for a model whose levels nobody lists | the message names the key that lists them (§4) |
| an order, an account, or a model of one service, whose name differs from another only in upper and lower case, such as `GPT-6.2-Sol` beside `gpt-6.2-sol` | a person reads the two as one. Only a save that adds such a name is refused; a file that has both loads, and both are called |
| `effort` or `thinking` for a model of which nothing says whether, or how, it reasons | the request would go out without the switch (§4) |
| a window under 100000 at Claude Code | the client takes no less |
| a model that cannot do the job, or that nothing says reads or makes images | §5, §6 |
| `steps` of a job that is on that no account that is on answers | nobody to call |
| an HTTP account without `exact-body-timeout-s` in a step of a job | nothing bounds the request (`Missing_deadline`, #36979, #38573) |
| a call to an account whose API key file is missing, relative, open to others, or holds no raw key | nothing could call the account (§2) |
| a call to a catalogued account with a `kind` | the catalog row owns that fact |
| a call to an `ollama-http`, `gemini-http` or `vertex-gemini` account with a `kind` | the protocol already fixes the dialect |
| a call to a `messages-http` account with neither a catalog row nor a `kind` | nothing says which dialect it speaks |
| a call to a `codex-app-server` or `vertex-gemini` account, or to a Muse or Grok `acp` account, with `credentials` | the client or Google's default credentials own the login (§2) |
| a call to a `claude-code` or `acp` account with `env`/`inline` credentials, or to an `acp` account with a relative file path | the client keeps its own login or requires an absolute file path (§2) |

What the file had before the change does not stop it. Such a step can be in a file that
was edited by hand, or come to that under the catalog of a newer build. A server that
starts on one logs it, goes past it and lists it in `steps_passed_over` of `/health`. Of
a step that another of its accounts answers, it goes past the one account. An order that
has no other step refuses the file; a job or a media seat is unavailable by itself.
`masc doctor`, `masc setup` and `masc runtime-verify` judge the file as such a server
does, and say what it goes past. `masc-lane-cli-probe` and
`masc-keeper-capability-probe` come up on it the same way.

**At a call**

| State | What happens |
| --- | --- |
| an account of a service that takes a key, without `credentials` | no call goes out, and the next account answers (§2) |
| `credentials` naming a variable that is empty, or a file that gives no key | no call goes out, and the next account answers |
| an HTTP account without `exact-body-timeout-s` that a job of the file names | passed over (`Missing_deadline`) |

## 10. `[[media_readers]]` — external reader declarations

These rows declare audio/document readers in the same immutable Runtime
configuration snapshot. Loading or saving a row does not start its command,
probe a service, choose a reader, or read a document. External execution and
its original-request/Gate lifecycle are separate integration work.

```toml
[[media_readers]]
id = "office-reader"
revision = "office-reader-v1"
kind = "document"
media_types = ["application/vnd.openxmlformats-officedocument.wordprocessingml.document"]
adapter = "markitdown_mcp"
command = "python3"
args = ["-m", "markitdown_mcp"]
```

The service must be installed in the eventual Keeper execution environment.
This example does not install it or establish a working DOCX route.

| Required field | Meaning |
| --- | --- |
| `id` | Nonblank declaration identity, unique across the list. A different revision does not make a duplicate ID valid. |
| `revision` | Nonblank declaration revision. It does not authenticate installed code, dependencies, or an account. |
| `kind` | Exactly `audio` or `document`, the current media-reading kinds. |
| `media_types` | Exact nonblank strings, preserved without normalization or a built-in format whitelist. An empty list declares no supported media types. |
| `adapter` | Exactly `markitdown_mcp`, the currently declared adapter. |
| `command` | Nonblank, NUL-free executable string for the eventual Keeper environment. The loader does not expand `~`, split a shell command, or check host existence. |
| `args` | String array. Order, whitespace and empty arguments are preserved; NUL is refused. |

Omitting the section or writing `media_readers = []` declares no readers. An
array of inline tables is equivalent to the array-of-tables form. A singleton
table such as `[media_readers.docx]`, unknown keys/kinds/adapters, wrong field
types and duplicate IDs are refused.

Different IDs may declare the same kind and MIME. Every row remains present;
list order confers no priority. A later request owner must pin an explicit
declaration or report ambiguity before any effect. Changing command/arguments
while retaining an ID and revision cannot establish cache equivalence.

`Runtime.media_reader_declarations ()` returns `None` before publication and
`Some []` for a valid published empty list. A captured list keeps its original
rows after another configuration is published. Failed validation does not
publish a partial list. Successful configuration saves and restore operations
use the same atomic loaded state as the rest of Runtime.

Sources: `lib/types/media_reading_kind.mli`,
`lib/runtime/runtime_schema.mli`, `lib/runtime/runtime_toml_media_readers.ml`,
`lib/runtime/runtime.ml`, and
`lib/runtime_toml_namespace/runtime_toml_namespace.ml`.
