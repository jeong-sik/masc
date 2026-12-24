---
status: reference
---

# Runtime TOML Reference — providers, models, bindings, lanes, media readers

Key-by-key reference for the provider-to-lane axis of
`<base-path>/.masc/config/runtime.toml`: `[providers.<id>]`, `[models.<id>]`,
binding tables `[<provider>.<model>]`, `[runtime]` orders and lanes, exact-output lanes,
`[runtime.assignments]`, and `[[media_readers]]` declarations.

Workspace administrators can add and edit declarations in **Runtime → Config**
in the Dashboard, or press **Ctrl+E** in the TUI Runtime workspace to open the
connected server's source in `$EDITOR`. The server validates the TOML and
checks the source path and revision at save time. The Dashboard offers a
preview before saving.

Related documents, so this one does not repeat them:

- Reload semantics per section: [TOML-RELOAD-MATRIX.md](TOML-RELOAD-MATRIX.md)
- Keeper runtime selection and context-window precedence:
  [spec/14-configuration.md](spec/14-configuration.md) §3
- Native MiniMax Responses candidate setup and limits:
  [guides/minimax-responses.md](guides/minimax-responses.md)
- Environment variables the server reads at boot: [ENV-CONTRACT.md](ENV-CONTRACT.md)

Every rule below cites the source that enforces it. Parser:
`lib/runtime/runtime_toml.ml`; adapter: `lib/runtime/runtime_adapter.ml`;
catalog: `packages/agent_core/models.toml` with
`packages/agent_core/lib/llm_provider/{model_catalog,model_provider_catalog,capabilities}.ml`.

## 1. Division of labor with the AGENT_CORE catalog

The catalog (`packages/agent_core/models.toml`) and `runtime.toml` answer
different questions. Knowing which side owns a fact decides what you write.

| Fact | Owner |
| --- | --- |
| Provider dialect (`kind`), request path, default API-key env | catalog `[[providers]]` row with a matching `id` (`request-path` may still override the row's path, §2) |
| Model context window, output ceiling, effort ladder, pricing, thinking-control policy | catalog `[[models]]` rows, matched by longest `id_prefix` |
| Endpoint URL, credentials, timeouts, concurrency | `runtime.toml` |

A provider whose `id` equals a catalog `[[providers]]` `id` is *catalogued*:
the catalog row answers its dialect, request path, and default credential env,
and — when the row declares served bare families such as
`serves_bare_rows = ["claude-"]` — matching bare model rows also answer lookups
for it. The original row's `id_prefix` must belong to a declared family; a
requested model name alone does not grant authority (the native `claude` provider
reads the `claude-*` rows this way; before that declaration it fell to the
Anthropic preset and refused every reasoning effort, #37849).

`kind` is writable **only** for an HTTP endpoint the catalog has no row for
(an install-wizard provider id carries a hash, so no catalog row can match it).
Everywhere else a written `kind` is refused at load — see §9.

Context window precedence (binding `max-context` > provider `max-context` >
model `max-context` > catalog, `lib/runtime/runtime_instance.ml`) is
documented with examples in
[spec/14-configuration.md](spec/14-configuration.md) §3. A runtime that
resolves a window from **neither** the TOML nor the catalog fails at load.

## 2. `[providers.<id>]` — how to connect

Only declared fields are accepted; unknown keys are load errors. Provider ids
that name a reserved top-level namespace (`runtime`, `models`, `exec`, …) are
refused (#39539).

### Required

| Key | Values | Notes |
| --- | --- | --- |
| `protocol` | see table below | names the request shape |
| `endpoint` | URL | for HTTP protocols |
| `command` | path | for CLI protocols, instead of `endpoint` |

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
| `acp` | CLI | Persistent ACP v1 JSON-RPC 2.0 over stdio (`agy acp`, `kimi acp`, `vibe-acp`, `muse acp`) | official client |
| `messages-cli`, `openai-compatible-cli` | CLI | internal | not editable |

Optional:

| Key | Type | Meaning |
| --- | --- | --- |
| `display-name` | string | UI label |
| `kind` | `anthropic`\|`kimi`\|`openai_compat`\|`ollama`\|`gemini`\|`glm` | dialect, **only** for an uncatalogued `messages-http`/`openai-compatible-http` endpoint; refused elsewhere (§9) |
| `catalog-provider` | string | HTTP protocols only: the AGENT_CORE catalog provider row this account speaks as when its own provider id names no row, e.g. a second Anthropic account `[providers.claude_a]` with `catalog-provider = "claude"`. Catalog lookups (dialect, capabilities, request policy) read that row; the credential, quota scope, runtime ids and admission stay per account, so two accounts of one row are separate exact-output slots. Write the row id as the catalog spells it. Refused at load (`Catalog_provider_refused`, reported under `Undeclared_bindings`) when it names no catalog row (`Names_no_row`), when the provider's own id is already a catalog row (`Beside_own_row`), when it spells an alias of a row (`Names_alias`; the message gives the id to write), or when `kind` is stated beside it (`Beside_kind`); the check runs only for an enabled provider that an enabled binding names (a disabled provider or binding is skipped first). An official-client protocol may not declare it. See [provider admission fairness](guides/provider-admission-fairness.md#several-accounts-of-one-catalog-provider) |
| `request-path` | string | request path override, checked before the catalog row's path — also valid for a catalogued provider reached over a different supported surface (e.g. `ollama_cloud` over OpenAI-compatible, where the catalog's native path 404s, #33652) |
| `enabled` | bool | default `true` |
| `max-context` | positive int | provider-level window default (precedence in spec/14 §3). At least 100000 for Claude Code, which takes no less |
| `connect-timeout-s` | positive float | bound on the phase before response headers. **No default**: absent means unbounded. Keeper turns remain bounded by the keeper's first-event budget |
| `exact-body-timeout-s` | positive float | bound on the whole exact-output request (connect, headers, body). See §7 for when it matters |
| `driver` (+ `args`, `strip-env`, `skills-dirs`, `effort`, `mode`, `contributor-mode`) | `antigravity`\|`kimi_code`\|`mistral_vibe`\|`muse_code`\|`grok_build` (string arrays; `low`\|`medium`\|`high`; string; `on`\|`off`) | `acp` only — refused on every other protocol. `driver` is **required**; `args`, `strip-env`, `skills-dirs` (absolute paths), `effort`, `mode` and `contributor-mode` are optional. An `acp` provider that declares `timeout-s` fails to load: no ACP request has a silence deadline. `contributor-mode` is accepted for `muse_code` only and is `off` when absent. An ACP request (`initialize`, `session/new`, `session/load`, `session/prompt`, …) has no silence deadline: it ends on the agent's answer, the agent's exit, or the caller's cancel, and a failure names the request and the agent's last activity |
| `account-home` | non-empty absolute path | accepted for `claude-code`/`codex-app-server`; refused elsewhere |
| `admission-account` | string | Optional public name of an HTTP provider's upstream capacity. Capped bindings for the same name share one process-local queue across keys, endpoints and wire protocols. Use the same name when rotating a key. [Provider admission guide](guides/provider-admission-fairness.md) |
| `max-concurrent` | positive int | how many calls the account may have running at once, over all its runtimes. A binding of the account that states another number is refused. When a step (§5) calls an HTTP account, a limit stated only in one of its bindings is refused too: state it here |
| `admission-priority-run-limit` | positive int | bounds consecutive `Priority` grants while a `Standard` request waits, and combined `Priority`/`Standard` grants while `Background` work (`Librarian`, `Librarian_memory`, `Workspace_memory_curator`) waits. Omitted means strict `Priority` → `Standard` → `Background` ordering (FIFO within each class; `Background` runs only when `Priority` and `Standard` queues are empty). Set only to bound `Background`/`Standard` starvation on an intentionally shared account, not to protect Keepers. Refused on official-client providers and when neither the provider nor any of its bindings declares `max-concurrent`. See [provider admission fairness](guides/provider-admission-fairness.md) |

Claude Code and Codex capture their selected home and permitted credential
environment when the binding is materialized. Execution, probes and verification
retain that selection until reload; changing the process environment does not
retarget an existing binding. See [Native account selection](guides/native-account-selection.md)
for inherited versus explicit homes and Codex configuration requirements.

`acp` runs a persistent ACP v1 (Agent Client Protocol) JSON-RPC 2.0 child over
stdio for official subscription CLIs, selected by `driver`: `antigravity`
(`command = "agy"`, `args = ["acp"]`), `kimi_code` (`command = "kimi"`,
`args = ["acp"]`), `mistral_vibe` (`command = "vibe-acp"`), `muse_code`
(`command = "muse"`, `args = ["acp"]`), and `grok_build` (`command = "grok"`,
`args = ["--no-auto-update", "agent", "stdio"]`). Each Keeper owns
an isolated child process and loopback HTTP MCP bridge. At native posture
`none` the host runs in an empty temporary folder; for `muse_code` that
folder's path stays the same from start to start (below). At `read` and `full`
it runs where a Codex Keeper does, never in the base path: the Keeper's sandbox
host tree when its sandbox mounts one, otherwise
`<config-dir>/official-clients/<SHA-256 of the canonical base path>/acp-workspaces/<SHA-256
of the Keeper name>`, a `0700` folder every ACP driver of that Keeper shares.
`<config-dir>` is `$XDG_CONFIG_HOME/masc`, or `$HOME/.config/masc` when
`XDG_CONFIG_HOME` is not an absolute path, so the base path, with its
`.masc/auth`, is neither that folder nor a folder above it. A Codex Keeper with no host tree runs in the same
place under `codex-workspaces`. Every Codex Keeper, with a host tree or
without, starts its app-server with `HOME` set to the folder beside it,
`codex-homes/<SHA-256 of the Keeper name>`, which MASC leaves empty. Codex
reads `$HOME/.agents/skills` as a user skill root, so the skills the operator
installed there are not listed to the Keeper. `CODEX_HOME`, where the login
is, stays the account home; a login kept in the OS keyring
(`cli_auth_credentials_store = "keyring"` or `"auto"`) was not tried with this
`HOME`. The commands the Keeper runs through Codex see the same `HOME`, so
settings they find through `HOME` (git, `gh`, `rustup`, `opam`) are not the
operator's. When that config directory is inside the base
path (a base path of `$HOME`), these Keepers, and every Codex Keeper, do not
start; set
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
names no path is refused. Keepers get MASC's skill catalog through
`keeper_skill` at every posture. `driver` is required; `account-home` is refused. Use
`strip-env` when a host API-key variable must be removed so the client uses its
subscription login (for example, `strip-env = ["MISTRAL_API_KEY"]` on `vibe-acp`
so it uses the host OS keyring). `credentials` may be omitted or a `file`
credential naming an absolute path (`oauth_source` for Antigravity); `env` and
`inline` credentials are refused.

`muse_code` differs from the other drivers in four ways (muse 1.4.25):

- The client signs in with `muse login`. On macOS the secret is in the Keychain
  and `~/.config/muse/auth.json` holds metadata; other platforms are not
  verified. The host does not start with the server's `HOME`: a Keeper's host
  gets `official-clients/<base path SHA-256>/muse-homes/<Keeper name SHA-256>`
  in the user's MASC config directory, kept across starts, and any other host
  an empty folder removed with it. At native posture `none` a Keeper's host
  runs in the empty folder
  `masc-muse-workspace-<base path SHA-256>-<Keeper name SHA-256>` of the
  system's temporary folder, at every start: muse 1.5.1 refuses to resume a
  session whose first working folder is gone. The folder is made again when
  the system has cleaned it away. A server started with another `TMPDIR` uses
  another folder. In the empty `HOME` of any other host muse's bundled
  skills are a link into `official-clients/muse-unpacked`, which those hosts
  share and which stays (about 52 MB with muse 1.5). It can be deleted while
  none of them runs; the next one fills it again. The place of muse's built-in
  plugins is a link too, and muse writes no plugin through a link: those hosts
  (Fusion seats and reviewers) run without the plugins, which are skills that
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
  (next bullet), and `--contributor-mode` with the runtime's `contributor-mode`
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
  because the host refuses to start on a repeated key. Fusion and runtime
  verification run Muse Code at `none`. MASC's own permission policy applies only to
  requests the host forwards. The operator's `permissions.default_profile`
  does not reach the host, whose `HOME` is its own (first bullet). With
  settings on the `:ask-me` profile and the client in the `promptUnmatched`
  mode, the host forwarded MCP tool calls in 2 of 2 measured sessions. MASC
  starts every session in `onRequest`, and `:ask-me` with `onRequest` was not
  tried.

- `contributor-mode = "on"` or `"off"` is the mode the host runs in; a runtime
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
- Muse Code takes reasoning effort when its process starts. Declare it as for the
  other drivers (provider or binding `effort`, model `reasoning-effort`, effort
  variants) and MASC starts the host with `-c reasoning_effort="<level>"`; a
  Keeper whose runtime changes effort gets a new host. The levels are `none`,
  `minimal`, `low`, `medium`, `high`, `xhigh`, `max` and `ultra`; any other is
  refused at load. A turn that asks for an effort other than the one its host
  started with is refused before the session gets a request.
- Before declaring an effort for a Muse Code account, remove `reasoning_effort`
  and `model_reasoning_efforts` from its `args`. With `reasoning_effort` left
  there the host refuses to start ("one setting, one occurrence", muse 1.5.1).
  With `model_reasoning_efforts` left there it starts, and the declared effort
  may not take effect: which of the two a model runs at was not measured.
- Sessions live under `.local/share/muse` in the host's own `HOME` (first
  bullet), not in the operator's store. Every run's skill catalog holds Muse's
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
  checked against (muse 1.4.25) and, for any other, logs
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
100 percent or more rests every Muse runtime of the account until that
window's reset, the way a spent `usage-read` window rests its provider. A
prompt the host refuses over a spent subscription rests them too, until the
reset the refusal states.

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
  any other mode MASC runs the Keeper at `read`. Fusion and runtime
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
  temporary folder (`masc-process-<pid>-grok-home-*`, removed with the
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
  binding is refused: the host signs in only through `grok login`. Grok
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
  | another Fusion run, which refuses every call | no list |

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
  row, so a binding that should draw declares `supports-image-output = true`
  under `[models.<id>.capabilities]`.

### `[providers.<id>.credentials]`

| Key | Meaning |
| --- | --- |
| `type = "env"`, `key = <NAME>` | read the environment variable `NAME` |
| `type = "file"`, `path = <abs>` | read a raw key from a file |
| `type = "inline"`, `value = <key>` | the key itself; avoid for real secrets |

Resolution (`lib/runtime/runtime_adapter.ml` and `lib/runtime/runtime_toml.ml`):

- Keyed providers (whose catalog row declares a non-empty `api_key_env`) **must** declare an explicit `[providers.<id>.credentials]` block (`type = "env", key = "..."`, `file`, or `inline`). The file loads without one, but the account then has no key: the server sends it no call and goes on to the next account of the order, and says which account needs a key (#42927, #42933). A catalog row with an **empty** `api_key_env` declares a provider that takes no key.
  An uncatalogued provider with no credentials still loads — with an empty
  key, which is what a keyless local endpoint needs — and model discovery
  (`Runtime_model_discovery.resolve_credential`) likewise queries an
  uncatalogued endpoint with an empty key when no credential is declared
  (a catalogued provider whose catalog row requires a key still refuses
  discovery without one).
- `env`: the first non-empty variable is used. `OLLAMA_CLOUD_API_KEY` also
  falls back to `OLLAMA_API_KEY`.
- `file`: must be absolute, owned by the current user, with no group/other
  permission bits, and contain a raw key — a JSON document is refused.
- A key file that cannot be read costs only its account, as an empty environment
  variable does. So does a Codex home whose `config.toml` MASC cannot use. The
  server sends the account no call and goes on to the next account of the order.
  The log and `/health` (`accounts_passed_over`) say which account and why. The
  server reads the key file and the home again when it starts and when
  `runtime.toml` is saved. A save that starts calling such an account is refused,
  and so is the deployment of a file that calls one. An account that no order,
  assignment, default, media seat, job or Fusion seat names stops neither. It is
  logged and listed with `called` as `false`.
- Official clients: `codex-app-server` must **not** declare credentials (the
  client owns subscription login). `claude-code` and `acp` accept no credentials
  or a `file` credential (`env` and `inline` are refused); for `claude-code` the
  file holds an API key, and the account then runs on that key and not on the
  login of its home.

### `[providers.<id>.healthcheck]`, `.headers`, `.usage-read`, `.capabilities`

- `healthcheck` declares one of `path` or `url`; any other key is refused.
  The dashboard and installer reachability probes send a GET there with the
  provider's credentials. Runtime startup does not use it for admission.
  - `path` starts with `/` and follows the configured HTTP endpoint path. For
    example, an endpoint of `https://api.openai.com` with
    `healthcheck.path = "/v1/models"` probes `https://api.openai.com/v1/models`.
  - `url` is an absolute `https://` URL on any host with no whitespace, probed
    as written. Use it when the endpoint's own surface costs money to answer.
    A Runpod Serverless endpoint starts a worker for `GET /v1/models`, while
    `url = "https://api.runpod.ai/v2/<endpoint-id>/health"` reports its workers
    without starting one. The probe sends the provider's key to this host.
- `headers` injects fixed non-auth HTTP headers per request (e.g.
  OpenRouter's `HTTP-Referer`), on Keeper turns and exact-output slots alike;
  an exact request writes its own `Content-Type` and `Content-Length`. `authorization`, `x-api-key`, `api-key` and
  `x-auth-token` are stripped (case-insensitively) and never reach the
  request — authentication uses the credentials table only.
- `usage-read` reads usage windows without a model call: `shape` is one of
  `openrouter-key`, `zai-quota-limit`, `kimi-coding-usages`, `ollama-balance`,
  `opencode-go-usage`; plus `url` and `refresh-s`. With `shape = "openrouter-key"`, an optional
  `[providers.<id>.usage-read.credit]` table adds `url` for the account Credit
  endpoint. It uses the same credential and refresh period; its URL follows
  the same HTTPS and provider-host checks as the primary `url`.
  `opencode-go-usage` is shown only: a spent meter does not rest the
  provider, because whether it blocks calls depends on the account's
  "Use balance" setting, which the answer does not state.
- `capabilities`: `supports-inline-tools`,
  `argv-prompt-preflight`, `uses-messages-caching`.

## 3. `[models.<id>]` — what a model is

Unknown keys are load errors. The table id is the local model id used by
bindings and lanes.

| Key | Type | Default | Meaning |
| --- | --- | --- | --- |
| `api-name` | string | the table id | model id sent on the wire (`model-name` is an accepted alias) |
| `max-context` | positive int | catalog | operator window override; fail-close at load when no source resolves |
| `tools-support` | bool | `false` | whether a turn may carry tools. An official-client row is answered by this key. An Agent Core row is answered by its AGENT_CORE catalog row when the catalog has one for this provider and model; the key is read only for a model the catalog has no row for, together with `[models.<id>.capabilities]` |
| `thinking-support` | bool | absent | absent = follow the caller's policy; on a `reasoning-uncontrolled` row it only says the model thinks and sends no request. When set on an Agent Core row, every turn sends it, so the configuration is refused at load (`Thinking_requests_inadmissible`, naming each runtime) when request admission refuses the request it builds, for example `true` on a `reasoning-effort` wire with no effort to send |
| `preserve-thinking` | bool | absent | replay policy for prior-turn reasoning |
| `streaming` | bool | `true` | |
| `temperature`, `top-p`, `top-k`, `min-p` | float/int | absent | sampling; `top-k`/`min-p` are validated against the declared capabilities |
| `reasoning-effort` | `none`\|`minimal`\|`low`\|`medium`\|`high`\|`xhigh`\|`max`\|`ultra` | absent | |
| `reasoning-uncontrolled` | bool | `false` | send no reasoning control, including the enable or disable `thinking-support` would ask for; **cannot** coexist with `reasoning-effort` (load error) |

### `[models.<id>.capabilities]`

All keys optional; absent means "the operator wrote nothing here" and each
consumer resolves it against the layer it owns — a written `false` is
different from an unwritten key (#37435).

- `thinking-control-format`: `none`, `thinking-object`,
  `thinking-object-adaptive`, `thinking-object-only`,
  `chat-template-kwargs`, `chat-template-token`, `ollama-think`,
  `reasoning-effort`, `reasoning-effort-default-on`, `reasoning-enabled`.
  `thinking-control-token` (the token string) requires
  `chat-template-token`.
- `accepted-reasoning-efforts`: array of the levels the model takes. A step that
  asks for another is refused.
- `reasoning-streaming-format`: `none`, `default`, `template_parser`,
  `delta:<field>`, `delta:<field>|<field>`, `delta_details:<field>`. The
  two-member form reads the first member, then the second when the first
  carries no text; replay writes the first.
- `anthropic-thinking-control`: `adaptive_default`,
  `adaptive_disabled_through_high`, `adaptive_between_tools`,
  `always_adaptive` (hyphen-joined spellings accepted too). Only for an
  Anthropic-wire binding the model catalog answers no policy for
  (operator-own pattern: no readable row, or a row that carries no policy);
  the loader refuses it where the catalog already declares a policy for the
  binding's model and where the wire is not Anthropic.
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

Media keys are opt-in: an absent key does not grant that modality.
`supports-document-input` declares native document input independently of
`supports-multimodal-inputs`, which declares combined media input. A PDF alone
needs document support; a PDF plus an image needs both individual flags and
the combined-input flag. The materialized API configuration carries the same
document decision used by admission and request serialization. Native Ollama
and the official-client transports cannot acquire document support from TOML.

When the candidate cannot carry a document or mixed request, Keeper uses its
[media reading projection](KEEPER-MEDIA-FALLBACK-H5.md), retaining the canonical
attachment. Declaring support does not prove that an endpoint accepts the file;
verify the configured model and wire before enabling it.

## 4. `[<provider>.<model>]` — bindings

A binding is the runtime unit: `<provider>.<model>` is the runtime id used by
`[runtime] default`, lane candidates, exact-output slots, and keeper
assignments. Unknown keys are load errors.

| Key | Type | Meaning |
| --- | --- | --- |
| `max-context` | positive int | per-binding window override |
| `max-concurrent` | positive int | static client-side cap. **Omitted means no cap and no admission at all**: the binding dispatches straight out and stops only when the provider itself refuses (HTTP 429). Whether HTTP bindings should be required to declare it is open (#25401); the exception is an official-client runtime an enabled exact-output lane lists in `slots` (a CLI slot), whose binding **must** declare it (the seats: client processes the lane may run at once) — omitting it refuses the load with `Exact_lane_cli_slot_seats_undeclared` (§7). `0` or negative is a load error |
| `max-tokens` | positive int | per-request output budget; omitted lets the provider default decide (ollama.com/v1 defaults to 65536) |
| `disable-parallel-tool-use` | bool, default `false` | limit responses to one tool call |
| `price-input`, `price-output` | finite float ≥ 0 | per-million pricing override (catalog otherwise); `0` is a model that costs nothing |
| `keep-alive`, `num-ctx` (≥ 1), `repeat-penalty` (> 0), `repeat-last-n` (≥ −1), `return-progress` | | Ollama-family knobs |
| `enabled`, `is-default`, `wizard-default` | bool | internal flags; not hand-written |

## 5. `[runtime]` — routing roots

| Key | Meaning |
| --- | --- |
| `default` | the runtime binding id used when nothing more specific applies. May name a lane or a runtime — lanes resolve first, and a lane name enters on the lane's head (`lib/runtime/runtime.ml`) |
| `spare` | optional. A `[runtime.lanes.<name>]` id. An operator Keeper's turn walks its candidates after its own route's; a person's Keeper, a fork or patch walk and a one-shot walk do not. A candidate whose context window is smaller than the smallest of the route's own is left out. Omitted, no turn walks past its own route |
| `max-context` | optional. The widest context window a step may use, in an order, in an internal job (§7) or in a media seat, and a Runtime on a person's own account. An order's own `max-context` takes its place, and nothing does for a person's account. Refused in a file without steps |

### `[runtime.orders.<name>]` — which model answers first

An order lists steps. A step names a service and a model, and the accounts of
that service answer it one after another before the next step is called. A
model is written once, however many accounts call it. `default`, `spare` and
`[runtime.assignments]` name an order the way they name a lane.

```toml
[runtime]
default = "main"
max-context = 400000

[runtime.orders.main]
steps = [
  { service = "codex", model = "gpt-6.2-sol", effort = "medium" },
  { service = "claude-code", model = "claude-opus-5-6", effort = "high" },
]
```

| Key of the order | Meaning |
| --- | --- |
| `steps` | the steps, first to last |
| `max-context` | positive int, optional. The widest window this order may use |

| Key of a step | Meaning |
| --- | --- |
| `service` | `claude-code`, `codex`, an ACP driver (`antigravity`, `kimi_code`, `mistral_vibe`, `muse_code`, `grok_build`), or for HTTP the catalog provider id. An HTTP account the catalog does not know is a service of its own id |
| `model` | the model id the service takes |
| `effort` | optional reasoning level, one the model takes at that service. `none` turns reasoning off: at an HTTP service by the switch of its wire, at a client when the model lists it |
| `thinking` | bool, optional, HTTP only: the switch by itself, for a model without levels |
| `accounts` | optional account ids that answer this step, in order. Omitted, the service's accounts answer |
| request values | `temperature`, `top-p`, `top-k`, `min-p`, `max-tokens`, `preserve-thinking`, `cache-retention`, `disable-parallel-tool-use`, `provider-only`, `provider-ignore`, the Ollama knobs of §4, `context-rollover-threshold`, `tail-window-messages`, `compaction-keep-ratio` and `agent-compaction-threshold`, as a model or a binding states them. An official client writes its own requests, so its step takes only the last four. An internal job takes fewer (§7) |

- A step without `effort` and `thinking` sends no reasoning control: the
  provider does what it does on its own.
- A step without `temperature` samples a Keeper turn at what the catalog row of
  the model recommends, and at `temperature` of `[turn]` when the row does not
  say.
- `effort = "none"` or `thinking = false` goes out with the request or the load
  is refused. A model described under `[runtime.services]` that reasons
  (`thinking-support = true`) needs its `thinking-control-format`. One that does
  not reason has to say `thinking-support = false`: a table that says neither is
  refused, unless the catalog knows the model.
- A step none of whose accounts is on is passed over, and the load logs which
  one. An order with no step anybody answers is refused.
- A save refuses a step it adds whose service nobody knows, whose window
  neither the catalog nor a model table states, or whose `effort` the model does
  not take. A step the file has already can come to that under the catalog of a
  newer build. The server logs it and goes past it, and other changes are still
  saved. A server does not start on an order that has no other step.
- Two steps that ask for the same thing share their runtimes, and a walk calls
  each runtime once.

### `[runtime.services.<service>]` — the accounts and models of a service

| Key | Meaning |
| --- | --- |
| `accounts` | account ids in the order they answer. Needed when two or more accounts of the service are on and a step does not name its own. An empty list means no account answers for the service |
| `start` | `"first"` (default): every Keeper starts at the first account. `"by_keeper"`: each Keeper starts at its own and goes round |
| `models."<model>"` | what a model is, when the catalog does not know it. A step that names such a model needs its `max-context` here. People are offered it for their own accounts too, and not a model that only `[models.<id>]` describes |

A model table takes `max-context` and `capabilities` (§3). For an HTTP service
it also takes `tools-support` (required), `thinking-support`, `streaming`,
`price-input` and `price-output`:

```toml
[runtime.services.my-server]
accounts = ["my-server"]

[runtime.services.my-server.models."big/model:1"]
max-context = 262144
tools-support = true
thinking-support = true

[runtime.services.my-server.models."big/model:1".capabilities]
thinking-control-format = "chat-template-kwargs"
```

A step may state an `effort` for an HTTP model once somebody says which levels
the model takes: this table, its catalog row, or the catalog's word for its
provider. `accepted-reasoning-efforts` in the capabilities says it here. A
server that speaks like OpenAI also needs `thinking-support = true` and
`thinking-control-format = "reasoning-effort"`. Claude's API and Gemini's have a
field of their own for a level, so the list is enough. For a model at Claude's
API that the catalog does not know, leave `thinking-support = true` out, or
state its `anthropic-thinking-control` (§3) as well: with the first alone, a
step that states an `effort` is refused. Kimi's API and Ollama's own have no
field for a level.

### `[runtime.media]` — optional media overrides

Both keys are optional. Vision reading and image generation capabilities are
derived automatically from each configured binding's model catalog row,
transport contract, live ACP probe, and explicit `[models.<id>.capabilities]`
overrides. (`[runtime].media_failover` was removed and is rejected at load.)

Either key may hold one step (the keys of an order's step, above) instead of a
runtime binding id, as in
`vision_reader = { service = "gemini", model = "gemini-3.5-flash" }`. The seat
then calls the first account of that step that is on, and a file with none on is
refused. A save refuses a model that nothing says reads images (`vision_reader`)
or makes them (`image_generator`);
`supports-image-input` and `supports-image-output` in the model's own table say
it for one the catalog does not know. A server whose catalog refuses the step
comes up without it. No other model reads images in place of the one chosen;
images are made by the next model MASC finds.

| Key | Type | Meaning |
| --- | --- | --- |
| `vision_reader` | runtime binding id | optional explicit vision fallback binding for text-only runtimes (`keeper_analyze_image` and text-only attempt projection). When explicitly set, delegated vision fallback is **strictly pinned** to this binding so calls never spill over to unchosen paid providers. When omitted, MASC auto-discovers configured healthy vision-capable runtimes. |
| `image_generator` | runtime binding id | optional preferred image-generation binding for `keeper_generate_image`. When omitted, MASC resolves from the active runtime, other configured image-output bindings, and sibling image models: for a credentialed HTTP binding, each `packages/agent_core/models.toml` provider row on the same HTTPS origin that the binding's wire kind reaches (`kind` or `identity_kinds`) and whose `default_model` is an image-generation model. A Vertex Gemini binding matches no catalog row; declare an image-output binding and name it here. The tool is offered while the file declares any of these, also when nothing can call the account: its answer then names the account and why. |

## 6. `[runtime.lanes.<name>]` — keeper lanes

| Key | Meaning |
| --- | --- |
| `candidates` | ordered binding ids; later entries are failover targets |
| `order` | optional `"fixed"` (default) or `"spread_by_keeper"`. `"fixed"` starts every Keeper at `candidates[0]`. `"spread_by_keeper"` deterministically rotates the starting candidate per Keeper name (cyclic left-rotation), distributing concurrent Keepers across distinct primary candidates while keeping each Keeper sticky to its own primary and preserving full failover and quota/backpressure demotion |

Lane behavior to plan around: after a turn breaks on repeated output, the lane
skips candidates whose `api-name` equals the one that repeated; the lane's turn
budget is bounded by the **smallest** window among its candidates, so one
narrow candidate shrinks the whole lane.

Keeper assignments (`[runtime.assignments]`, keeper name → binding id) may
name a lane instead of a single runtime.

## 7. `[runtime.exact_output_lanes.<name>]` — exact-output slots

| Key | Meaning |
| --- | --- |
| `enabled` | bool, default `true` (a required lane cannot be disabled) |
| `steps` | services and models, asked in the order written, with the keys of an order's step (§5). The walk calls every account of a step before the next step. A step without `accounts` goes to the accounts of its service that take jobs |
| `slots` | runtime ids, walked in the order written. HTTP and official-client ids share this one list. Refused beside `steps` |
| `max_output_tokens` | positive int output budget |
| `thinking` | bool thinking control. Refused beside `steps`, and in a lane that follows the default order: a step says itself how its model thinks |

```toml
[runtime.exact_output_lanes.librarian_exact]
steps = [
  { service = "claude-code", model = "claude-haiku-5-5", effort = "low" },
  { service = "glm-coding", model = "glm-5.3-flash" },
]
max_output_tokens = 8000
```

A lane that names no model follows the order `[runtime].default` names, and so
does a built-in lane the file has no table for. `librarian_memory` is the
exception: it runs only once its table states `max_output_tokens`. Turn a lane
off with `enabled = false`. In a file whose default is not an order a built-in
lane without a table does not run, and an enabled table that names no model is
refused at load.

An account takes jobs when a client states `max-concurrent`, or an HTTP account
`exact-body-timeout-s`. A lane that follows the order calls only the accounts of
it that do, and of their models only those that do its work (below). It is
unavailable by itself when none is left. A step of a lane's own that names no
`accounts` leaves out the other accounts too. When no account of its service
takes jobs, or the step names one that does not, the rules below apply.

`[runtime].max-context` caps the window of these runtimes as it does for an
order. A save refuses to leave an enabled lane without an account that is on for
any of its steps; the steps of a disabled lane may wait for one. A server that
comes up goes past a refused step (§5) and walks the lane's others. A lane left
with nobody to call is unavailable by itself: the other lanes and the orders
work, and other changes are still saved.

A step of a lane needs more than a step of an order, and a save refuses one that
does not have it:

- A lane takes its answer in a form it states. At an HTTP service the catalog has
  to know the provider, and the model too unless its table states `max-context`
  and, under `capabilities`, `accepted-reasoning-efforts`,
  `supports-response-format-json`, `supports-structured-output` and
  `max-output-tokens`.
- `verifier_exact` judges with the tools MASC hands it, so its model must
  support tools, and an HTTP model must also take a system prompt.
- MASC writes the request for the lane's one question. Of the request values a
  step takes only `provider-only` and `provider-ignore`, and none at an official
  client. A review goes out like a turn of a Keeper, so an HTTP step of
  `verifier_exact` takes them all.

A table may list runtime ids instead:

```toml
[runtime.exact_output_lanes.librarian_exact]
slots = [
  "glm-coding.glm-5.3-flash",        # HTTP slot
  "claude_code_a.claude-haiku-5-5",  # CLI slot
  "openai-responses.gpt-5-6-luna",   # HTTP slot
]
```

An empty `slots` names no model. `cli_slots` is not a key of this table: a lane
table that has it is refused at load, and the error names the table and the key.
Move its entries to the end of `slots` to keep the order the lane walked before.

**Slot kind.** Load looks each id up in the runtime table, not in the target
list:

| What the id names | Slot |
| --- | --- |
| an official-client runtime (`claude-code`, `codex-app-server`, `acp`) | CLI slot: one client run per call |
| an Agent Core runtime (Messages, Chat Completions, Ollama, Gemini, Vertex) | HTTP slot. One whose provider declares no `exact-body-timeout-s` stays degraded (Deadline rule below) |
| a declared binding or provider switched off with `enabled = false` | not admitted, whatever its kind: the projection lists it in `dropped_slots` and boot logs it as turned off. Neither boot nor the install preflight refuses it |
| nothing | load error naming the id |

An ACP client (`protocol = "acp"`) has no output-schema channel. It is a CLI
slot like the other official clients: the runner puts the answer's JSON
Schema in the prompt and parses the reply strictly, and a reply that is not
the asked JSON fails that slot, so the lane moves to the next one.

**Walk order.** The walk calls slots in the order written, whatever their
kind: `["claude_code_a.claude-haiku-5-5", "glm-coding.glm-5.3-flash"]` calls
the CLI slot first. Before every step it moves the slots MASC rests (a used-up
quota window, a 429 inside the rest window) behind the others, keeping the
written order inside each group. A slot whose provider stated a reset time is
not called before that time. A slot whose seats are full is passed, whatever
its kind; when every remaining slot is full the walk waits for the first seat
that frees.

**Seats rule** (#53025): an enabled lane that walks an official client whose
account declares no `max-concurrent` is refused at load, built-in and add-on
lanes alike, whether `slots` or `steps` name it. The refusal is
`Exact_lane_cli_slot_seats_undeclared`
(`lib/runtime/runtime_config_error.ml`); it names the lane table and the key to
add, `[providers.<account>].max-concurrent`. A raw-config save is refused the
same way. A lane with `enabled = false` is not checked, nor is a slot whose
binding or provider is switched off. See
[lane add-on TOML](guides/lane-addon-toml.md) and
[provider admission fairness](guides/provider-admission-fairness.md).

**Deadline rule**: a `slots` entry that newly adds an HTTP runtime whose
provider declares no `exact-body-timeout-s` is refused at save time
(rule 3, #38779); gaps the file already has are grandfathered — unrelated
saves stay allowed and boot keeps them degraded. Plan admission requires
the body deadline specifically (`Missing_deadline`, #36979, #38573):
`connect-timeout-s` alone never qualifies a provider for exact-output
slots. A keeper turn is not affected — it keeps its own first-event
budget.

## 8. Worked example — catalogued Anthropic provider

The catalog already has a `[[providers]] id = "claude"` row (dialect
`anthropic`, request path `/v1/messages`, env `ANTHROPIC_API_KEY`,
`serves_bare_rows = ["claude-"]`), so the runtime side declares only what the catalog
cannot:

```toml
[providers.claude]
display-name = "Claude API"
protocol = "messages-http"
endpoint = "https://api.anthropic.com"
connect-timeout-s = 180.0

[providers.claude.credentials]
type = "env"
key = "ANTHROPIC_API_KEY_MASC"

[models.claude-sonnet-5-5]
api-name = "claude-sonnet-5-5"
tools-support = true
thinking-support = true
streaming = true

[claude.claude-sonnet-5-5]
max-concurrent = 4
```

Notes on what is deliberately absent:

- No `kind` — the catalog row owns the dialect; writing one is a load error.
- No `request-path` — the catalog row's `/v1/messages` is used.
- No `max-context` — the catalog's `claude-*` row answers (1M).
- No `exact-body-timeout-s` — this provider serves no exact-output slot; a
  `slots` entry naming it is refused at save until the key is added
  (rule 3, #38779).

An uncatalogued Anthropic-dialect endpoint instead states `kind =
"anthropic"` and `request-path = "/v1/messages"` itself.

## 9. Load-time refusal summary

| Written | Refused because |
| --- | --- |
| `kind` on a catalogued provider | the catalog row owns that fact |
| `kind` on `ollama-http`/`gemini-http`/`vertex-gemini` | the protocol already fixes the dialect |
| `kind` on a CLI protocol | an official client speaks no HTTP dialect |
| provider id naming a reserved namespace | reserved top-level namespace (#39539) |
| an order, an account, or a model of one service, whose name differs from another only in upper and lower case | a person reads the two as one. Only a save that adds such a name is refused; a file that has both loads, and both are called |
| unknown key in provider/model/binding tables | only declared fields are accepted |
| credential file missing / relative / not owner-private / JSON | file credentials must be a raw, private, owned key. A save that starts calling such an account is refused, and a server goes past an account whose file it cannot read (§2) |
| `endpoint` with a query, a fragment or a user name, or a `request-path` that is not a plain path, on an HTTP provider | MASC's own jobs are sent to no such address. A save that starts calling such an account is refused. A server that finds one gives the jobs the other accounts, and chats still go to it |
| credentials on `codex-app-server`; `env`/`inline` credentials on `claude-code`/`acp` | the official client owns subscription login (`claude-code` and `acp` accept only a `file` credential or none) |
| missing or unknown `driver` on `acp`; ACP-exclusive keys (`driver`, `args`, `strip-env`, `skills-dirs`, `mode`) on another protocol | ACP options belong exclusively to `protocol = "acp"` |
| `account-home` outside `claude-code`/`codex-app-server` | the key belongs only to Claude Code and Codex official clients |
| `healthcheck.path` not starting with `/` | must be absolute |
| `healthcheck.url` that is not an absolute `https://` URL, or holds whitespace | the probe sends the provider's key, and the installer hands curl the string as written |
| `healthcheck` with both `path` and `url`, or another key | one probe target, and a misspelled key must not fall back to the model list |
| `reasoning-effort` + `reasoning-uncontrolled` together | two contradictory requests |
| `max-concurrent` ≤ 0, `max-tokens` ≤ 0, non-positive `max-context` | meaningless values are rejected, not downgraded |
| `admission-priority-run-limit` on an official-client provider, or with no `max-concurrent` on the provider or a binding | nothing waits in the permit queue it would order |
| exact-output lane with an empty `slots` and no `steps`, while enabled, in a file whose `[runtime].default` is not an order | nothing to run, and no order to follow (§7) |
| `cli_slots` key in an exact-output lane table | every slot goes in the one `slots` list; move the entries to the end of `slots` (§7) |
| `[runtime].spare` naming no declared `[runtime.lanes]` table | `Spare_lane_refused` (`Spare_names_exact_lane`, `Spare_names_runtime`, `Spare_not_declared`): the spare is a conversation lane |
| `[runtime].spare` that is not a string, a `[runtime.spare]` table included | the key holds one lane id |
| official client an enabled exact-output lane walks whose account declares no `max-concurrent` | `Exact_lane_cli_slot_seats_undeclared`: the lane cannot bound the client processes it starts (§7); not checked for a disabled lane |
| `slots` or `thinking` beside `steps` in an exact-output lane table | a step names its model and says how it thinks (§7) |
| the step of a media seat that no account that is on answers | nobody to call |
| `steps` of an enabled exact-output lane that no account that is on answers | nobody to call. A save refuses a change that comes to this, and a server that comes up goes on without the lane (§7) |
| `catalog-provider` naming no catalog row, beside the provider's own catalog row id, spelling a row alias, or beside `kind` | `Catalog_provider_refused` (`Names_no_row`, `Beside_own_row`, `Names_alias`, `Beside_kind`): the row must be named unambiguously (§2); checked only for an enabled provider named by an enabled binding |

Discovery (not load-time): `Runtime_model_discovery.resolve_credential`
queries an uncatalogued endpoint (`Anonymous_endpoint`) with an empty key
when no credential is declared, and refuses discovery with
`Credential_unavailable` when an explicit credential cannot be resolved or a
catalogued keyed provider (`Named_provider`) has no available key.

Runtime (not load-time): an exact-output slot whose provider lacks
`exact-body-timeout-s` is refused at plan admission with `Missing_deadline`
(#36979, #38573) — `connect-timeout-s` alone never qualifies — and a
`slots` entry that newly adds such a gap is refused already at save time
(rule 3, #38779); gaps the file already has are grandfathered.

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
types and duplicate IDs are refused. `media_readers` is a reserved provider ID.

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
