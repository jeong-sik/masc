# Provider Catalog

agent_core supports an external provider catalog for adding or overriding provider
connection metadata without changing SDK code. This is the provider-side
companion to `Capability_manifest`: capabilities describe what a model can do,
while the provider catalog describes how a runtime connects to that model.

The catalog is intentionally coordinator-neutral. It must not contain
downstream orchestration concepts such as domain roles, workflow queues,
operator-facing UI, or product-specific routing policies. Coordinators may
project their own configuration into this catalog shape, but agent_core only consumes
generic provider/runtime facts.

## Loading

Load both explicit input catalogs, admit the complete pair, then publish it
once during application bootstrap:

```ocaml
let ( let* ) = Result.bind

let install_provider_catalog path =
  let* models = Model_catalog.load_default () in
  let* providers = Provider_catalog.load_file path in
  let* snapshot =
    Catalog_snapshot.of_catalogs ~models:(Some models) ~providers:(Some providers)
    |> Result.map_error Catalog_snapshot.error_to_string
  in
  Catalog_snapshot.publish snapshot;
  Ok ()
```

The JSON overlay replaces a whole same canonical seed id, including its old
aliases. Other id/alias collisions reject admission. Failed parsing or admission
leaves the previous publication intact. Provider and model catalogs have no
individual global setters. Captured selections retain their complete old value;
new selections read one complete current publication.

The agent_core-owned `models.toml` also carries shareable provider identity rows under
`[[providers]]`. Those rows are data, not OCaml vendor branches: agent_core embeds that
file at build time and uses it to register default provider entries. A selected
provider id is carried separately from its endpoint in `Provider_config`; agent_core
never reverse-matches a URL, request path, or model id to choose a provider.
Linked applications need no catalog file beside their executable.

agent_core never discovers a provider or model catalog from the process environment.
File selection, reload policy, and parse-error handling belong to the embedding
application. A caller that needs a custom file loads it explicitly with
`Provider_catalog.load_file`, supplies its chosen model catalog explicitly to
`Catalog_snapshot.of_catalogs`, then publishes that successfully admitted value.
Use `providers=None` to select no JSON overlay and `models=None` to capture
explicitly absent model facts. `Catalog_snapshot.reset ()` selects the immutable
embedded default; explicit absence does not select a fallback.

Admission replaces embedded providers only for the same canonical id under
ASCII case equality; it does not merge the replaced provider's fields.
`Provider_registry` registers only the declared `id`; aliases remain selector
names at the catalog/runtime-binding boundary.

## Lookup and collisions

| Surface | Collision rule |
|---|---|
| `Provider_catalog.of_entries` / `of_json` | **Reject the whole catalog.** Ids and aliases share one case-insensitive identity namespace. |
| `Catalog_snapshot.of_catalogs` (JSON vs. model seeds) | Replace the same canonical provider completely, then reject every remaining id/alias collision. |
| `Provider_registry.default ()` | Project one already admitted complete publication. Aliases remain selection names, not registry keys. |

`Provider_catalog.lookup` remains a catalog-local, case-insensitive id/alias
query. `Provider_registry.find` is deliberately different: it accepts a
declared registry id, while `Provider_runtime_binding.find` accepts the
validated id or alias.

Invalid identifiers are rejected:

- Empty or padded ids/aliases → `Error`.
- Duplicate ids, duplicate aliases, and id/alias collisions → `Error`.
- Aliases are not inserted into `Provider_registry`, whether the catalog came
  from JSON or was constructed programmatically.

## Schema

Embedded TOML provider rows:

```toml
[[providers]]
id = "mimo"
kind = "openai_compat"
base_url = "https://token-plan-sgp.xiaomimimo.com/v1"
request_path = "/chat/completions"
auth = "api-key"
default_model = "mimo-v2.5-pro"
capabilities_base = "mimo"
```

Each TOML provider row requires `id`, `kind`, `base_url`, `request_path`, `auth`
and `capabilities_base`. Capability policy is an explicit preset or
`capabilities_base = "models_only"`. A missing field is rejected even when the
provider id happens to name a known preset. Preset spellings decode into the
closed `Capability_preset` type; wire kind and provider identity are separate.

`models_only` gives unknown models no provider-wide policy. Exact admitted
model rows still supply their own capabilities and prices. The packaged OpenAI
Chat provider makes this choice explicitly. A model-only provider cannot also
declare `capabilities_base_by_identity_kind` overrides. Registry and runtime
binding metadata retain absent provider capabilities as `None`; capability
predicates do not turn that absence into a preset.

`default_cache_retention` (`"5m"`, `"1h"`, `"in_memory"` or `"24h"`) is the
prompt-cache lifetime to ask for when the caller names none. The first two need
`supports_extended_cache_ttl = true` in the same row, the last two
`supports_prompt_cache_retention = true`; a row without it is refused.

JSON overlay rows require the same explicit connection and capability decisions.
An admitted JSON overlay retains its explicitly resolved selected policy, while
raw id lookup does not acquire a JSON provider-wide preset. Both paths retain
exact admitted model facts. A JSON `models_only` replacement revokes the seed's
provider-wide preset rather than inheriting it.

`auth` states whether the endpoint takes an API key (`"api-key"` or `"none"`,
exactly); the row never names where the key lives. Selection uses the row's
exact `id` or alias and stores its canonical id in
`Provider_config.provider_id`.

Runtime JSON overlay:

```json
{
  "schema_version": 1,
  "providers": [
    {
      "id": "vllm-local",
      "aliases": ["subscriber-local"],
      "kind": "openai_compat",
      "base_url": "http://127.0.0.1:8000",
      "request_path": "/v1/chat/completions",
      "auth": {"type": "none"},
      "default_model": "local-model",
      "capabilities_base": "openai_chat",
      "capabilities": {
        "max_context_tokens": 131072,
        "supports_tools": true,
        "supports_tool_choice": true
      }
    }
  ]
}
```

Required fields:

| Field | Type | Description |
|---|---|---|
| `schema_version` | integer | Must be `1`. |
| `providers[].id` | string | Opaque provider id. This is config identity, not a vendor branch in code. |
| `providers[].kind` | string | Explicit HTTP wire kind. |
| `providers[].base_url` | string | Exact, nonempty endpoint base URL. |
| `providers[].request_path` | string | Explicit request path; only Gemini permits an empty path. |
| `providers[].auth` | object | Explicit credential decision; `type` is required. |
| `providers[].capabilities_base` | string | Named preset or `models_only`. |

Important provider fields:

| Field | Type | Description |
|---|---|---|
| `kind` | string | Existing HTTP wire/runtime kind, for example `openai_compat`, `anthropic`, or `gemini`. |
| `base_url` | string | HTTP endpoint base URL. |
| `request_path` | string | Explicit completion request path. |
| `auth` | object | Credential mode. See below. |
| `default_model` | string | Used when a caller selects the provider without a model. |
| `discovery_timeout_s` | number | Optional positive finite total deadline for one discovery HTTP request, including its response body. No value is inferred from provider kind, URL, or connect timeout. |
| `aliases` | string array | Catalog-local lookup names. They are not provider registry ids. |
| `capabilities_base` | string | Closed `Capability_preset` spelling or explicit `models_only`. |
| `capabilities` | object | Optional overrides for a named preset. `models_only` permits only absent, null or empty overrides. |
| `credential_scope` | string | Human-readable credential scope label. |

Auth modes:

| `auth.type` | Extra field | Use case |
|---|---|---|
| `none` | | Local unauthenticated endpoints. |
| `api_key_env` | `env` | Cloud APIs using an API key environment variable. |
| `setup_token_env` | `env` | Setup/bootstrap token environment variable. |

Catalog entries describe HTTP execution only. A caller that owns a managed,
OAuth, or subprocess transport must inject that typed transport explicitly;
the catalog does not claim an execution mode that agent_core cannot perform.

Required provider fields and `auth.type` cannot be absent or null. No wire kind,
request path, no-auth decision or provider preset is inferred. `auth` is also
the sole credential carrier in the typed `Provider_catalog.entry`; keyed modes
carry their exact environment name in their constructor. A typed models-only
entry uses `capabilities=None` and preserves that absence through admission.

The JSON parser is fail-closed: root, provider, `auth`, and `capabilities`
objects reject duplicate or unknown fields; scalar and list values must have
their declared types; lists declared as non-empty must contain exact item
types; and positive integer fields must fit the OCaml native integer range.
JSON `null` is accepted only where the schema defines it as an omitted optional
value. A malformed provider entry rejects the catalog instead of being skipped.

## Cloud API Example

```json
{
  "schema_version": 1,
  "providers": [
    {
      "id": "acme-cloud",
      "kind": "openai_compat",
      "base_url": "https://api.acme.example/v1",
      "request_path": "/chat/completions",
      "auth": {"type": "api_key_env", "env": "ACME_API_KEY"},
      "default_model": "acme-large",
      "capabilities_base": "openai_chat",
      "capabilities": {
        "supports_tools": true,
        "supports_response_format_json": true
      }
    }
  ]
}
```

Use this for OpenAI-compatible cloud providers, hosted vLLM gateways,
OpenRouter-style aggregators, and private model APIs that already follow the
chat-completions contract.

## Capability Overrides

The `capabilities` object accepts the same capability field names used by
`Capabilities.capabilities`, including:

- `max_context_tokens`, `max_output_tokens`
- `supports_tools`, `supports_tool_choice`, `supports_parallel_tool_calls`
- `assistant_tool_content_format`
- `chat_output_budget_field`, `tool_schema_conformance`, `content_inline_reasoning`
- `responses_system_prompt_carrier`
- `supports_reasoning`
- `accepted_reasoning_efforts`
- `thinking_control_format`, `preserve_thinking_control_format`
- `reasoning_output_format`, `reasoning_streaming_format`
- `supports_response_format_json`, `supports_structured_output`, `json_schema_dialect`
- `supports_image_input`, `supports_audio_input`, `supports_video_input`, `supports_document_input`
- `modality_priority`
- `supports_native_streaming`, `supports_system_prompt`, `supports_assistant_prefill`
- `supports_prompt_caching`, `prompt_cache_wire`, `supports_explicit_cache_opt_out`
- `supports_top_k`, `supports_min_p`, `supports_seed`, `ignored_sampling_parameters`
- `emits_usage_tokens`, `supported_models`

Model-specific facts should live in the embedded/explicit model catalog or an
`Capability_manifest` composed into that immutable model catalog. Provider catalog capabilities
should describe runtime/provider defaults.

Accepted `thinking_control_format` values are:

- `none`
- `thinking_object` (top-level `thinking` object plus `reasoning_effort`)
- `thinking_object_adaptive` (top-level `thinking` object with `type: "adaptive"` / `type: "disabled"`)
- `thinking_object_only` (top-level `thinking` object only)
- `chat_template_kwargs`
- `chat_template_token` (inject the catalog/manifest `thinking_control_token` into the chat template)
- `ollama_think` (Ollama native `/api/chat` top-level `think`)
- `reasoning_effort`

Accepted `preserve_thinking_control_format` values are:

- `none`
- `chat_template_kwargs_preserve_thinking`
- `always_preserved` (historical reasoning must be replayed; no request field)
- `thinking_object_clear_thinking` (`thinking.clear_thinking` carries the toggle and gates replay)

Accepted `reasoning_output_format` values are:

- `none`
- `split_reasoning_fields` (emit provider split control such as `reasoning_split=true`)

Accepted `reasoning_streaming_format` values are:

- `default`
- `none`
- `template_parser`
- `delta:<field>` (parse the named streaming delta field as reasoning)
- `delta:<field>|<field>` (an endpoint that streams one model's reasoning
  under either member, such as a gateway routing the model to upstreams
  that spell it differently. The first member is read first and is the one
  replay writes; the second is read only when the first carries no text.
  A repeated name or a third name is refused.)
- `delta_details:<field>` (parse that field *and* the sibling
  `reasoning_details` array). Use it when a model can send the typed item
  without readable text: gpt-5.5 through OpenRouter streams
  `reasoning: null` with its encrypted item in `reasoning_details`, so a
  plain `delta:` row reads the null and drops the item.

Accepted `accepted_reasoning_efforts` values are:

- `none`
- `minimal`
- `low`
- `medium`
- `high`
- `xhigh`
- `max`
- `ultra`

Accepted `modality_priority` values are:

- `preserve_input_order`
- `preserve-input-order`
- `preserve`
- `visual_first`
- `visual-first`

Accepted `assistant_tool_content_format` values are:

- `null` (`content: null` for assistant tool-call messages with no visible text)
- `empty_string` (`content: ""` for assistant tool-call messages with no visible text)

## External Design References

The catalog shape follows a common pattern in current agent tools:

- Hermes Agent separates primary/fallback providers and provider credentials.
- OpenClaw exposes model/provider status, auth modes, and fallback chains.
- OpenAI Agents SDK separates `Model` from `ModelProvider`.
- Claude Agent SDK supports SDK and CLI-driven agent loops.
- Google ADK uses provider connectors such as LiteLLM for broad model coverage.

References were checked on 2026-05-12:

- https://hermes-agent.nousresearch.com/docs/user-guide/features/fallback-providers/
- https://docs.openclaw.ai/concepts/model-failover
- https://docs.openclaw.ai/cli/models
- https://docs.openclaw.ai/gateway/authentication
- https://openai.github.io/openai-agents-js/guides/models/
- https://code.claude.com/docs/en/agent-sdk
- https://adk.dev/agents/models/litellm/

OpenAI-compatible usage decoding preserves a finite, nonnegative numeric
`usage.cost` as the provider-reported account charge, including authoritative
zero. Ordinary responses and final usage-only SSE chunks use the same parser;
the typed stream delta and final accumulator retain that charge. Missing,
negative or nonnumeric costs stay unknown. Catalog pricing only estimates an
unreported cost and cannot overwrite a reported charge.

[OpenRouter usage accounting](https://openrouter.ai/docs/cookbook/administration/usage-accounting)
reports this field in full responses and the last SSE message; its upstream
inference-cost detail is a separate amount and is not substituted here. This
per-call accounting does not establish the state of a live account balance or
the amount drawn by an installed TUI.
