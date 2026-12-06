---
status: reference
---

# Environment Variable Contract

This document defines the operator-facing contract for environment variables in
`masc`.

The core rule is simple:

- Environment variables are a process boot contract.
- Accessor-shaped code such as `let foo () = Sys.getenv_opt ...` does not imply
  shell-level hot reload.
- A running process only observes new env values when the process itself calls
  `Unix.putenv`, when an in-process boot override store is consulted, or when
  the value is modeled as separate runtime parameter state such as
  `Runtime_params`.

Use this document together with [`TOML-RELOAD-MATRIX.md`](./TOML-RELOAD-MATRIX.md).

## Reload Classes

| Class | Meaning | Typical mechanism |
| --- | --- | --- |
| `boot_static` | Requires process restart | socket bind, config root resolution, startup seeding |
| `sweep_dynamic` | Applied on next supervisor sweep or periodic reconcile | running keeper declarative profile sync |
| `request_dynamic` | Applied on next request/turn/lookup | `runtime.toml` `[fusion]`, some runtime getters |
| `immediate_dynamic` | Applied immediately inside the running process | `Runtime_params.set`, in-process override mutation |

## Default Policy

Every environment variable is treated as `boot_static` unless one of the
following is true:

1. The process mutates its own effective config inside the process, such as
   `Unix.putenv` or a boot override store.
2. The effective value is mediated through `Runtime_params`.
3. The consumer explicitly re-reads the source on the next request/turn and the
   surrounding subsystem is not already structurally fixed at boot.

The important operational distinction is:

- `runtime-readable` is an implementation detail.
- `reload_class` is the supported contract.

## Environment Variable Matrix

### 1. Boot-static environment inputs

These values decide process structure, roots, or startup-loaded policy and
should be treated as restart-required.

| Scope | Examples | Why |
| --- | --- | --- |
| Runtime root and config root | `MASC_BASE_PATH`, `MASC_CONFIG_DIR`, `HOME` | `Config_dir_resolver` caches the resolved root for the life of the process (`<base-path>/.masc/` owns all runtime state) |
| Server bind and socket topology | `MASC_HTTP_PORT`, `MASC_HTTPS_PORT` (`[transport] https_port`; the shipped `config/runtime.toml` holds `8938`), `MASC_TLS_CERT_FILE`, `MASC_TLS_KEY_FILE` | listeners and advertised base URLs are fixed during server startup |
| HTTP listener address and connection ceiling | `MASC_HOST` (`[transport] host`), `MASC_HTTP_MAX_CONNECTIONS` (`[transport] max_connections`) | the server takes its address before the workspace lease: `--host`, then `MASC_HOST`, then the workspace's `runtime.toml`, then the shipped `config/runtime.toml`, which binds `127.0.0.1`. `restart`, `mcp-config` and `keeper-create` find the same address. The address is an IPv4 or IPv6 address; a name such as `localhost` is refused. The ceiling is read when the listener starts, after the server applies `runtime.toml`; the shipped file holds `512`, and a value below 1 refuses the start |
| Backend/bootstrap wiring | `[bootstrap] startup_stall_sec`, `MASC_JSONL_RETENTION_DAYS` | boot-time stall watchdog setup (seconds without boot progress before the process ends; `runtime.toml` only, the shipped `config/runtime.toml` holds `240.0`, clamped to `[30, 600]`) and unified dated JSONL retention (default `30` days; `[maintenance] jsonl_retention_days` in `runtime.toml`) |
| Sandbox DNS | `[sandbox] microvm_dns` | the nameserver a microVM guest is booted with (`runtime.toml` only; one IPv4 or IPv6 address) |
| OpenTelemetry export | `MASC_OTEL_ENABLED` (`[otel] enabled`), `OTEL_EXPORTER_OTLP_ENDPOINT` (`[otel] endpoint`) | read once, right after the server applies `runtime.toml` at startup, when the exporter is installed. When neither the environment nor the workspace's `runtime.toml` names one, the shipped `config/runtime.toml` does: export off, `http://127.0.0.1:4318`. A blank environment value counts as unset. The exporter reads the effective collector address only when enabled. The endpoint is an http(s) base address with a host, an optional port from 1 to 65535, and no userinfo, query or fragment; the exporter appends `/v1/traces`, `/v1/metrics` and `/v1/logs`, and `OTEL_EXPORTER_OTLP_TRACES_ENDPOINT` and the other per-signal variables still replace one signal's address |
| Local dev-server write origins | `MASC_HTTP_DEV_MUTATION_ORIGINS` (`[transport] dev_mutation_origins`) | the request authorization policy is fixed at startup, right after the server applies `runtime.toml`. Comma-separated origins; blank allows none. When neither the environment nor the workspace's `runtime.toml` names them, the shipped `config/runtime.toml` names the dashboard's Vite dev server on port 5173 at `127.0.0.1`, `localhost` and `[::1]` |
| Startup-only TOML seeding | every `MASC_KEEPER_*` value sourced from `runtime.toml` | TOML is loaded into the process-local boot override store. A registry row marked `Toml_only` reads only that store and never the process environment. `MASC_KEEPER_AUTONOMOUS_ENABLED`, `MASC_OTEL_ENABLED` and `MASC_KEEPER_HEARTBEAT_INTERVAL_SEC` are `Toml_and_env`: an explicit process env value takes precedence |

To write a `runtime.toml` key from a script, for example before a workspace's
first start, run `masc config set KEY=VALUE --base-path <path>`. `KEY` is a
dotted key the settings registry names, such as `autonomous.enabled`. A
workspace that has no `runtime.toml` is seeded the way server start seeds it,
then the key is edited in place with comments kept. A key the registry does not
name, or a value that is not the kind the key holds, is refused and nothing is
written. What a value means is checked when the server starts.

Floating-point values reach boot readers at their parsed precision. This also
applies to existing files: a provider-call deadline that is shorter than an
explicit first-event or stream-idle timeout is refused when Keeper runtime
settings freeze, even if older six-digit rounding made the pair appear equal.
Check these timeout relationships before upgrading. `config set` checks each
setting's type and range; it does not check that relationship. The settings
view retains the existing short display when it round-trips; otherwise it shows
enough digits to distinguish the parsed float. Application status compares the
actual parsed numbers.

Representative code paths:

- [`server_runtime_bootstrap.ml`](../lib/server/server_runtime_bootstrap.ml)
- [`config_dir_resolver.ml`](../lib/config_dir_resolver/config_dir_resolver.ml)
- [`server_bootstrap_http.ml`](../lib/server/server_bootstrap_http.ml)
- [`keeper_runtime_config.ml`](../lib/keeper_runtime/keeper_runtime_config.ml)
- [`keeper_tool_policy.ml`](../lib/keeper/keeper_tool_policy.ml)

### 2. Env-backed defaults that become runtime-dynamic through `Runtime_params`

These settings enter the system as boot inputs: a `runtime.toml` key, plus the
process env for the few settings the registry marks `Toml_and_env`. The
effective runtime parameter authority is `Runtime_params`, not the parent shell
env.

| Effective contract | Examples | Operator path |
| --- | --- | --- |
| `immediate_dynamic` | `keeper.keepalive_interval_sec`, `keeper.supervisor_sweep_sec`, `keeper.work_as_hb_enabled` | update via the typed `Runtime_params` dashboard endpoints |
| `request_dynamic` | keeper temperature/max_tokens and similar registered params | next `Runtime_params.get` call observes the override |

Representative code paths:

- [`runtime_params.ml`](../lib/core/runtime_params.ml)
- [`keeper_config.ml`](../lib/keeper/keeper_config.ml)
- [`server_routes_http_routes_activity.ml`](../lib/server/server_routes_http_routes_activity.ml)

### 3. Accessor-shaped env readers with limited live effect

Some accessors are functions and therefore can re-read the process env.
Operationally, they should still be treated conservatively unless their
consumer is known to act on every request/turn.

| Pattern | Contract |
| --- | --- |
| Top-level `let foo = ...` | `boot_static` startup snapshot |
| `let foo () = ...` but consumer already allocated sockets/pools/fibers | still `boot_static` |
| `let foo () = ...` and consumer reads per request/turn | `request_dynamic` at most |

Examples:

- Transport boolean flags in
  [`env_config_runtime.ml`](../lib/config/env_config_runtime.ml)
  are accessor-shaped, but listener lifecycles remain boot-static.
- `Config_dir_resolver` helpers read env accessors, but
  [`resolve()`](../lib/config_dir_resolver/config_dir_resolver.ml)
  caches the result, so root changes are boot-static.

#### Keeper auxiliary JSONL rotation

The `[metrics]` keys `max_bytes` and `max_rotated` configure the auxiliary
JSONL writer used for decision logs and runtime manifests.
The typed
[`runtime setting registry`](../lib/config/keeper_runtime_setting_registry.ml)
owns their defaults, bounds and operator-facing descriptions.

At the next size-triggered rotation, `max_rotated = 0` discards old versions;
reducing the count removes excess numbered backups. `max_bytes = 0` disables
both rotation and that cleanup. TOML changes require restart to reload the
boot override store; these readers observe the loaded value on each append.

Date-sharded turn and heartbeat metrics under
`keepers/<name>/metrics/YYYY-MM/DD.jsonl` use `Dated_jsonl.append` separately.
These two settings do not limit that store's size or retention.

#### Date-sharded Keeper metrics

`metrics.store_max_bytes` sets a
separate per-Keeper byte target for date-sharded turn and heartbeat metrics.
The default `0` preserves every record. A positive value is captured when
the store opens, so changing this setting requires restart.

Both producers use the same writer and store mutex. File segments use half
the target (at least one byte), leaving room for a preceding segment alongside
the current one. When the next record would exceed that segment size, the
writer rotates the current day file and appends the record, then removes the
oldest completed files until the store fits. Retention removes whole files;
it does not promise an exact number of historical records. The latest record
always lands, even if that single record exceeds the byte target, and cleanup
remains best effort on filesystem errors. Auxiliary logs, turn records,
provider-input snapshots and other Keepers' histories have separate stores.

### 4. WebSearch provider selection (`boot_static` seed, request-time read)

The WebSearch backend reads these values while handling each search request.
They are authored in `<resolved-config-root>/runtime.toml` under `[web_search]`.
Runtime TOML values are loaded into the process-local boot override store at
startup, so `runtime.toml` edits require a process restart. No `[web_search]` key is
read from a process env var. API keys are env-only.

`masc web-search-setup` prints which providers a call can reach and, for the
rest, what is missing: an API key to export or a `[web_search]` key to set. It
writes the `[web_search]` keys below. It never writes an API key: those stay in
the environment of the process that starts the server.

Precedence:

1. `[web_search]` value from `runtime.toml`
2. Built-in default, except for the provider addresses below

Each provider's address is a `[web_search]` key read from `runtime.toml`
alone, with no built-in default. Use an HTTP(S) base with an optional port
and path prefix. Leave out queries and fragments so masc can append the API
path.
An unset address fails that provider only when a search reaches it, and the
failure names the key. `masc init` writes the hosted providers' shipped
addresses into a new workspace. A workspace whose `runtime.toml` was written
before these keys existed needs them added. SearXNG's address ships unset:
SearXNG takes no API key, so setting its address is what admits it.

Use `masc web-search-setup --check-searxng` to check the saved SearXNG
address with one JSON search. Use `--base-path` to select the workspace
and `--port` to identify its running server. The command reads the
workspace's configuration and prints `masc.searxng_connection.v1` JSON with
`url` and `endpoint`. The endpoint is `answers`, `engines_unavailable`,
`refuses_json`, or `unreachable`. `answers` means a usable result or a
valid empty response. `engines_unavailable` means SearXNG responded but its
search engines failed. Both fields are `null` when no address is saved. Any of
these observations exits successfully. The check is independent of Docker
and cannot be combined with settings edits.

`masc prerequisite-actions searxng` reads `web_search.searxng_url` from the
workspace's `runtime.toml`, as the server does. Its `dependency_readiness`
names that key in `setting`. It reports the address in `url`, and what
answered a JSON search there in `endpoint`. Both are `null` when the key is not
set: masc then asks no address and offers no start.

The installed CLI offers a Docker start for an `http` address on
`127.0.0.0/8` with an explicit port and no path, such as
`http://127.0.0.1:8888`. Run the action reported by the catalog with
`--execute <id>`.

- `searxng_docker_run` creates `masc-searxng` when it is absent. It writes
  `settings.yml` if needed in `$MASC_SEARXNG_CONFIG_DIR`,
  `$XDG_DATA_HOME/masc-searxng`, or `~/.local/share/masc-searxng`, in that
  order. It mounts the directory at `/etc/searxng`, pulls the pinned image,
  sets `--restart unless-stopped`, and publishes the saved address and port.
- `searxng_docker_start_existing` resumes the specific stopped container
  whose Docker port binding matches the saved address. The CLI checks the
  binding again before starting. A mismatch is reported in
  `dependency_readiness.container_binding_issue`.

Both actions read the existing setting. Use
`masc web-search-setup --searxng-url http://127.0.0.1:8888` to save your
address. Use the IPv4 address explicitly because `localhost` can resolve to
`::1`. The checkout helper `scripts/searxng-local.sh start` prints the URL
selected from its Docker bind host and port.

| Key or variable | Default | Effect |
| --- | --- | --- |
| `[web_search] searxng_url` | `(none)` | Base address of a SearXNG instance. Setting it admits the `searxng` provider and gives it first priority in the default order. An explicit search through `searxng` reports this key when its address is unset. |
| `[web_search] provider` | `auto` | Pins one provider instead of auto order selection. |
| `[web_search] provider_order` | built-in order | Sets the provider order for auto mode. |
| `[web_search] fallbacks` | built-in fallback order | Sets the fallback providers after the primary provider fails. |
| `[web_search] timeout_sec` | `15` | Per-provider request timeout. |
| `[web_search] cache_ttl_sec` | `900.0` | In-process WebSearch cache TTL. |
| `[web_search] brave_url` | `(none)` | Base address of the Brave Search API, for `brave` and `brave_llm_context`. The shipped `runtime.toml` sets `https://api.search.brave.com`. |
| `[web_search] tavily_url` | `(none)` | Base address of the Tavily API. Shipped: `https://api.tavily.com`. |
| `[web_search] exa_url` | `(none)` | Base address of the Exa API. Shipped: `https://api.exa.ai`. |
| `[web_search] ollama_url` | `(none)` | Base address of Ollama's hosted web search API, not a local Ollama. Shipped: `https://ollama.com`. |
| `[web_search] zai_url` | `(none)` | Base address of the z.ai Web Search MCP server. Shipped: `https://api.z.ai`. |
| `BRAVE_SEARCH_API_KEY` | `(none)` | Env-only credential; presence admits the `brave` and `brave_llm_context` providers. |
| `TAVILY_API_KEY` | `(none)` | Env-only credential; presence admits the `tavily` provider. |
| `EXA_API_KEY` | `(none)` | Env-only credential; presence admits the `exa` provider. |
| `OLLAMA_API_KEY` | `(none)` | Env-only credential; presence admits the `ollama` provider. |
| `ZAI_API_KEY` | `(none)` | Env-only credential; the `zai` provider (z.ai Web Search MCP, GLM Coding Plan) reads it when named in `provider`, `provider_order` or `fallbacks`. It is not in the default order. A `zai` search is three requests, each under `timeout_sec`. The `glm-coding` model provider reads the same variable. |

Web artifact corpus: every truncation offload stores the full
extraction as a content-addressed blob in the `Tool_blob_store`
(`<base>/.masc/tool_blobs/<sha[0..1]>/<sha256>`) — the exact store
`keeper_artifact_read` resolves (#28820) — and appends one
`masc.web_artifact.v1` fact row (`sha256`, `source_url`, optional `title`,
`bytes`, `fetched_at`) to `<base>/.masc/artifacts/web-fetch/index.jsonl`.
The index is a projection — deleting it changes no behavior. Lane note: a
keeper re-reads a body with the sha carried by its `[TRUNCATED ...
full_text_sha256=<sha>]` marker; discovering shas by `Grep`-ing the index is
an agent/operator-lane path (keeper sandboxes do not expose `.masc` as a
file surface — keeper-lane cross-session discovery is tracked in #28820).
MASC never deletes blobs or index rows; retention is operator-managed
(#28759).

Equivalent `runtime.toml` keys:

```toml
[web_search]
searxng_url = "http://127.0.0.1:8888"  # only where an instance answers
provider = "auto"
provider_order = "searxng,brave,tavily,exa"
fallbacks = "tavily,exa"
timeout_sec = 15
cache_ttl_sec = 900.0
brave_url = "https://api.search.brave.com"
tavily_url = "https://api.tavily.com"
exa_url = "https://api.exa.ai"
ollama_url = "https://ollama.com"
zai_url = "https://api.z.ai"
```

Representative code paths:

- [`tool_misc_web_search.ml`](../lib/tool_misc_web_search.ml)
- [`web_search_provider.ml`](../lib/config/web_search_provider.ml)
- [`env_config_runtime.ml`](../lib/config/env_config_runtime.ml)
- [`keeper_runtime_config.ml`](../lib/keeper_runtime/keeper_runtime_config.ml)

### 5. Test-only boot overrides

The following flags exist only to make OCaml test executables deterministic:

| Variable | Default test behavior | Opt-in behavior |
| --- | --- | --- |
| `MASC_TEST_ALLOW_CONFIG_PATH_OVERRIDE` | ignore inherited `MASC_CONFIG_DIR` captured from the parent shell | preserve an explicit config-root override for resolver coverage |

These are not operator-facing runtime controls and should not be used as
production launch knobs.

Representative code paths:

- [`workspace_utils_backend_setup.ml`](../lib/workspace/workspace_utils_backend_setup.ml)
- [`config_dir_resolver.ml`](../lib/config_dir_resolver/config_dir_resolver.ml)

## Rules for New Environment Variables

1. New env vars default to `boot_static`.
2. If operator live tuning is needed, add a `Runtime_params` entry instead of
   relying on shell env mutation.
3. Document the `reload_class` at the declaration site and in the relevant
   operator doc.
4. Do not use the phrase `runtime-readable` in operator-facing docs. Use one of
   the four reload classes instead.
