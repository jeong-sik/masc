# Custom Providers

agent_core accepts third-party HTTP endpoints through the same exact
`Llm_provider.Provider_config.t` used by built-in provider kinds. Agent
execution does not consult a callback-based implementation registry and does
not choose a provider when `Agent.options.provider_config` is absent.

Use one of these paths:

1. Construct `Provider_config.t` directly when the embedding application
   already owns the endpoint and credential.
2. Declare connection and capability facts in a model catalog, resolve one
   exact binding, then attach its required credential.

Both paths are single-provider. Retry, failover, and provider selection remain
caller-owned.

## Direct Exact Configuration

An OpenAI-compatible vLLM endpoint needs no provider-specific SDK registration:

```ocaml
open Agent_core

let provider_config =
  Llm_provider.Provider_config.make
    ~kind:OpenAI_compat
    ~provider_id:"vllm-local"
    ~model_id:"my-finetuned-model"
    ~base_url:"http://127.0.0.1:8000"
    ~request_path:"/v1/chat/completions"
    ()

let agent =
  Agent.create
    ~net
    ~config:(Types.default_config ~model:provider_config.model_id)
    ~options:{ Agent.default_options with provider_config = Some provider_config }
    ~tools:[]
    ()
```

For authenticated endpoints, obtain the credential at the application boundary
and pass it as `~api_key`. Missing credentials must stop configuration:

```ocaml
let anthropic_config () =
  match Sys.getenv_opt "ANTHROPIC_API_KEY" with
  | None | Some "" -> Error "ANTHROPIC_API_KEY is required"
  | Some api_key ->
      Ok
        (Llm_provider.Provider_config.make
           ~kind:Anthropic
           ~provider_id:"anthropic"
           ~model_id:"claude-sonnet-5"
           ~base_url:"https://api.anthropic.com"
           ~api_key
           ())
```

agent_core never derives provider identity from the URL or model name.

## Catalog Binding

Declare the endpoint in the model catalog when endpoint, auth mode, and
capabilities are deployment data. `models.toml` is the one catalog format; its
`[[providers]]` rows carry the connection and its `[[models]]` rows carry what
each model can do.

```toml
[[providers]]
id = "vllm-local"
kind = "openai_compat"
base_url = "http://127.0.0.1:8000"
request_path = "/v1/chat/completions"
auth = "api-key"
capabilities_base = "openai_chat"
```

Parse failure, unknown provider, missing model, and missing credential are all
errors:

```ocaml
open Agent_core

open Result.Syntax

let resolve_catalog_provider ~path ~provider_id ~model ~api_key =
  let* models = Llm_provider.Model_catalog.load_file path in
  let* snapshot =
    Llm_provider.Catalog_snapshot.of_model_catalog (Some models)
    |> Result.map_error Llm_provider.Catalog_snapshot.error_to_string
  in
  match Llm_provider.Catalog_snapshot.find snapshot provider_id with
  | None -> Error (Printf.sprintf "unknown catalog provider: %s" provider_id)
  | Some entry ->
    let policy =
      Llm_provider.Capabilities.resolve_snapshot_request_policy
        ~snapshot
        ~wire:entry.kind
        ~provider_id:entry.id
        ~model_id:model
    in
    Ok
      (Llm_provider.Provider_config.make
         ~kind:entry.kind
         ~provider_id:entry.id
         ~model_id:model
         ~base_url:entry.base_url
         ~request_path:entry.request_path
         ~api_key
         ()
       |> Llm_provider.Provider_config.with_request_policy policy)
```

This example selects without changing process-global state; application-wide
replacement uses `Catalog_snapshot.publish` on the admitted value.

The policy comes from the same snapshot as the connection, so replacing the
catalog later does not change a config already made. Credential material is
given separately and is never part of the catalog.

## Failure Contract

- `Agent.options.provider_config = None` does not mean “local” or
  “Anthropic”; execution returns a configuration error.
- `Catalog_snapshot.find` returning `None` is terminal for that
  selection. Do not fall back to a similarly named provider.
- A missing credential is terminal. Do not replace it with an empty token.
- Unknown models are not rewritten or expanded. Supply an exact model.
- Catalog parse errors reject the whole catalog; malformed rows are not
  skipped.

There is no custom response-parser callback on the Agent provider carrier.
Endpoints must implement one of the typed agent_core wire kinds. A genuinely new wire
protocol belongs in a provider backend with an explicit typed contract, not in
a process-global callback registry.
