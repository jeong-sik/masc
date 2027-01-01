# Keeper file model

Each configured Keeper has one authored TOML file (plus an optional directory for Keeper-scoped assets) under the resolved MASC config root:

```text
<config-root>/
  keepers/
    <name>.toml
    <name>/
```

`<config-root>` is `<base-path>/.masc/config`.

## Where to put an instruction

| Applies to | Source | Example |
| --- | --- | --- |
| Every Keeper in the product | Shared `keeper` body in `config/prompts/keeper.md` | How to verify a returned Task before resubmitting |
| Every Keeper in one World | `keeper.worldview` | How to follow a conversation on a shared channel |
| One team | `groups/<id>.toml`, `[group].instructions` | Whose approval the team needs and how one role hands off to another |
| One role | `keepers/<name>.toml`, `[keeper].instructions` | What to inspect, what evidence to return and where to stop |
| One current decision | Goal, Task and review records read for the turn | Current target, measurement, assignee and verdict |

Keep a rule in the narrowest shared scope that needs it. When moving a
team convention out of World, check group membership and save the group
first. Verify the next newly rendered input for a member and a nonmember.
The renderer preserves authored wording. It never infers that similar
sentences in different scopes mean the same thing.

Use `[group].goals` for the team's Goal references. See
[choosing the next action](guides/KEEPER-TASK-QUERIES.md#choosing-the-next-action)
for where a turn shows them and how to check the current owner.

## `keepers/<name>.toml` — `keeper.instructions`

`[keeper].instructions` is the Keeper's complete individual prompt. Its full UTF-8 content
is loaded into `keeper_meta.instructions` and included in newly rendered
direct and autonomous turns.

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
- `owned_by_person`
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
- `tools.mac_apps`
- `tools.deny`
- `tools.mcp_servers.<name>`
- `skills.names`
- `meter`

Any other TOML key fails closed as `unknown keeper TOML keys`.

`skills.names` and `tools.attached_allow` read an omitted key and an empty array
as opposites. Omitted includes every available item and `[]` includes none. See
[Edit one Keeper in the dashboard](KEEPER-USER-MANUAL.md#edit-one-keeper-in-the-dashboard).

`owned_by_person` marks a Person Keeper owned by a specific account (managed
by account/Person Keeper lifecycle paths rather than shared operator Keepers).

`[keeper.tools.mcp_servers]` names remote MCP servers as `name = "URL"`. The
Keeper's Claude Code turns connect to them next to masc's own server, with every
tool of each allowed. Their calls do not pass through masc tool handlers or the
Gate, so a turn starts without these servers while a patch has a person or a
judge decide the Keeper's calls. masc holds no token: sign each Claude account
home in once with
`claude mcp add -s user --transport http <name> <URL>` and
`claude mcp login <name>`, with `CLAUDE_CONFIG_DIR` set to that home. Other
clients do not receive these servers yet.

`sandbox_image` is required for `docker` and `microvm`. `microvm_backend`
belongs to the `microvm` profile and must be explicit on Linux.
`remote_endpoint` is required for `remote_ssh` and names a table under
`[exec.ssh.endpoints]` in `runtime.toml`. See
[Choose a Keeper sandbox](KEEPER-USER-MANUAL.md#choose-a-keeper-sandbox).

`meter = true` puts one line of the Keeper's own readings at the end of
every Agent Core request: which request of the turn it is, the previous
request's input size, this turn's tokens and cost, and the time since the
turn began. Absent or `false` carries none, and an official client attempt
never carries it. A value that is not a boolean fails the load.

`mention_targets` are exact direct-address tokens. `board_interests` are
semantic topics for targetless Board discovery; `[]` (and omission for a new
declaration) disables that discovery. The two fields never inherit from or
fall back to one another. Exact addressing, broadcast, and delivery to a
Keeper already participating in a thread remain active when interests are
empty.

## Runtime and tool context

Which models answer a Keeper lives only in `runtime.toml`: `[runtime.assignments]`
names the order a Keeper uses, and a Keeper without a line there uses the order of
`[runtime].default`. Tool schemas do not live in Keeper files; agent core
supplies the current tool schemas separately for each turn, so the prompt
should describe behavior and boundaries without copying a tool catalog.

```toml
[providers.codex]
protocol = "codex-app-server"
command = "codex"

[providers.glm-coding]
protocol = "openai-compatible-http"
endpoint = "https://api.z.ai/api/coding/paas/v4"

[providers.glm-coding.credentials]
type = "env"
key = "ZAI_API_KEY"

[runtime]
default = "main"

[runtime.orders.main]
steps = [
  { service = "codex", model = "gpt-6.2-sol" },
  { service = "glm-coding", model = "glm-5.3-flash" },
]

[runtime.orders.quick]
steps = [{ service = "glm-coding", model = "glm-5.3-flash" }]

[runtime.assignments]
scout = "quick"
```

[Accounts, orders and models](guides/models.md) explains these tables.

A Codex account states a command and no credentials: the Codex CLI owns the ChatGPT
login, and MASC removes API-key variables from the child environment and refuses
non-subscription accounts. An account of a service that takes a key, such as
`glm-coding`, states it in `[providers.<account>.credentials]`.
A step without `effort` omits it from the app-server request so the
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
