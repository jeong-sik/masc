# Keeper file model

Each configured Keeper has one authored TOML file (plus an optional directory for Keeper-scoped assets) under the resolved MASC config root:

```text
<config-root>/
  keepers/
    <name>.toml
    <name>/
```

`<config-root>` is `MASC_CONFIG_DIR` when explicitly set. Otherwise it is
`<base-path>/.masc/config`.

## `keepers/<name>.toml` — `keeper.instructions`

`[keeper].instructions` is the Keeper's complete individual prompt. Its full UTF-8 content
is loaded into `keeper_meta.instructions` and included in autonomous turns.

`instructions` is mandatory whenever `keepers/<name>.toml` exists. Missing, empty,
or placeholder content is a typed profile error.

## `keepers/<name>.toml`

The TOML file contains both `instructions` and operational configuration. The filename is the
canonical Keeper name; `[keeper].name` is optional.

```toml
[keeper]
instructions = "Review the current change and report concrete evidence."
activation_mode = "autonomous"
sandbox_profile = "docker"
sandbox_image = "base"
mention_targets = ["operator"]
board_interests = []
```

Current `[keeper]` fields:

- `name`
- `group`
- `instructions`
- `activation_mode`
- `mention_targets`
- `board_interests`
- `sandbox_profile`
- `sandbox_image`
- `network_mode`
- `remote_endpoint`
- `microvm_backend`
- `microvm_memory`
- `microvm_cpus`
- `observation_run`
- `max_context_override`
- `telemetry_feedback_enabled`
- `telemetry_feedback_window_hours`
- `always_allow`
- `voice_always_allow`
- `tools.native`
- `tools.masc_enabled`
- `tools.attached_allow`
- `tools.deny`
- `tools.mcp_servers.<name>`
- `skills.names`
- `meter`

Any other TOML key fails closed as `unknown keeper TOML keys`.

`[keeper.tools.mcp_servers]` names remote MCP servers as `name = "URL"`. The
Keeper's Claude Code turns connect to them next to masc's own server, with every
tool of each allowed. Their calls do not pass through masc tool handlers or the
Gate. masc holds no token: sign each Claude account home in once with
`claude mcp add -s user --transport http <name> <URL>` and
`claude mcp login <name>`, with `CLAUDE_CONFIG_DIR` set to that home. Other
clients do not receive these servers yet. See
[RFC-keeper-declares-remote-mcp-servers](rfc/RFC-keeper-declares-remote-mcp-servers.md).

`sandbox_image` is required for `docker` and `microvm`. `microvm_backend`
belongs to the `microvm` profile and must be explicit on Linux.
`remote_endpoint` is required for `remote_ssh` and names a table under
`[exec.ssh.endpoints]` in `runtime.toml`. See
[Choose a Keeper sandbox](KEEPER-USER-MANUAL.md#choose-a-keeper-sandbox).

`meter = true` puts one line of the Keeper's own readings at the end of
every Agent Core request: which request of the turn it is, the previous
request's input size, this turn's tokens and cost, and the time since the
turn began. Absent or `false` carries none, and an official client attempt
never carries it. A value that is not a boolean fails the load. See
[RFC-keeper-sees-a-meter-each-step](rfc/RFC-keeper-sees-a-meter-each-step.md).

`mention_targets` are exact direct-address tokens. `board_interests` are
semantic topics for targetless Board discovery; `[]` (and omission for a new
declaration) disables that discovery. The two fields never inherit from or
fall back to one another. Exact addressing, broadcast, and delivery to a
Keeper already participating in a thread remain active when interests are
empty.

## Runtime and tool context

Runtime assignment lives only in `runtime.toml` under
`[runtime.assignments]`. Tool schemas do not live in Keeper files; agent core
supplies the current tool schemas separately for each turn, so the prompt
should describe behavior and boundaries without copying a tool catalog.

An official Codex subscription runtime declares a CLI transport and no
credentials. The Codex CLI owns ChatGPT login; MASC removes API-key variables
from the child environment and refuses non-subscription accounts. Model IDs
containing dots must be quoted as TOML table keys.

```toml
[providers.codex_subscription]
display-name = "Codex ChatGPT Subscription"
protocol = "codex-app-server"
command = "codex"

[models."gpt-5.3-codex-spark"]
api-name = "gpt-5.3-codex-spark"
max-context = 131072
tools-support = true

[codex_subscription."gpt-5.3-codex-spark"]

# A Keeper assignment must still name a materialized runtime. To add an ordered
# candidate order, give the lane the same ID; runtime resolution prefers the lane.
[runtime.lanes."codex_subscription.gpt-5.3-codex-spark"]
candidates = [
  "codex_subscription.gpt-5.3-codex-spark",
  "glm-coding.glm-5-turbo",
]

[runtime.assignments]
sangsu = "codex_subscription.gpt-5.3-codex-spark"
```

The fallback candidate must already be a valid binding in the same file, and any keyed HTTP provider referenced in `runtime.toml` (such as `glm-coding`) must declare an explicit `[providers.<id>.credentials]` block.
There is intentionally no `[providers.codex_subscription.credentials]` table because `codex-app-server` uses the Codex CLI subscription login.
An unspecified reasoning effort is omitted from the app-server request so the
official client can choose a value supported by the selected model. MASC does
not project the provider-neutral `enable_thinking` toggle into official
clients. A hook that needs control must supply a typed `reasoning_effort`;
supplying `enable_thinking` at that boundary fails before dispatch.

## Creation and update

`masc_keeper_up` accepts `name` and, for first creation or an explicit prompt
update, `instructions`. Persistence writes the operational values and the
prompt atomically to `keepers/<name>.toml`.

On a multi-account server the engine runs an operator Keeper only when
`authz.jsonl` registers its name. The lifecycle `up` route
(`POST /api/v1/keepers/<name>/up`) and the dashboard's new Keeper form register
a new name before they write its definition. A direct `masc_keeper_up` call
for a name `authz.jsonl` does not register is refused.

```text
masc_keeper_up(
  name: "reviewer",
  instructions: "Review the current change and report concrete evidence.",
  sandbox_profile: "docker",
  activation_mode: "autonomous"
)
```

The system-owned runtime snapshot remains separate under the Keeper state
directory. It is not an authored configuration source.
