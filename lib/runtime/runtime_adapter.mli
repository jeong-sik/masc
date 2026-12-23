val normalize_http_request_path :
  kind:Llm_provider.Provider_config.provider_kind -> base_url:string -> request_path:string -> string
val default_http_request_path :
  kind:Llm_provider.Provider_config.provider_kind -> base_url:string -> string
(** The uncatalogued HTTP surface, normalized against the endpoint. *)

(** Single-binding → hot-path [Provider_config.t] materialization.

    Covers only the binding materialization path. Routing layers — aliases, routes,
    system_targets, capability profiles, [Runtime_strategy] mapping, the
    [adapted_catalog] aggregate, and the typed [adapter_error] list — are
    intentionally dropped (a Runtime is one pre-selected binding, not a
    routed catalog). Types are owned by {!Runtime_schema}.

    @stability Internal *)

(** Header keys that carry a credential. Stripped from
    [Provider_config.headers] so a declared auth header is not duplicated
    next to [api_key]. Matching is case-insensitive on the trimmed key. *)
val is_auth_header_key : string -> bool

(** TOML spellings of [capabilities] keys a catalogued model does not read
    from its deployment block (#37435), in declared order. *)
val dropped_capability_key_names : Runtime_schema.model_capabilities -> string list

val http_protocol_metadata :
  ?declarations:Llm_provider.Catalog_snapshot.t -> Runtime_schema.provider ->
  ((Llm_provider.Provider_config.provider_kind * string), string) result
(** Resolve the HTTP kind and request path without a model or credential.
    Supplying [declarations] keeps a multi-step selection on one snapshot.
    Otherwise the current publication is used. *)

type http_request =
  { config : Llm_provider.Provider_config.t
  ; has_catalog_model_row : bool
      (** An exact catalog [Model_row] answered for the model, not a preset of
          its provider. *)
  }
(** What the catalog and the declaration decide of the requests for one model:
    the wire, the path, what the model takes and the effort it is asked for. It
    holds no credential. *)

val http_request :
  ?declarations:Llm_provider.Catalog_snapshot.t ->
  Runtime_schema.provider ->
  Runtime_schema.model_spec ->
  (http_request, string) result
(** Resolved as {!materialize_provider_binding} resolves it, so what is asked of
    this request about thinking holds for the one a turn sends. The values that
    one adds ([keep_alive], [num_ctx], [max_tokens], [repeat_penalty] and the
    like) are not here: nothing that judges the thinking reads them. No
    credential is read: a model can be asked about before an account calls
    it. *)

val http_model_declares_tools : Runtime_schema.provider -> Runtime_schema.model_spec -> (bool, string) result
(** Whether [spec] on HTTP [provider] resolves [supports_tools = true] through
    the AGENT_CORE catalog and TOML capabilities without reading credentials. *)

(** Capture a fresh named-provider selection from admitted current declarations. *)
val materialize_credentials : provider_id:string -> credential:Runtime_schema.credential option ->
  Runtime_credential_selection.materialized
(** A credential that gives no value and an unknown provider requirement remain
    explicit observations. Fresh discovery applies
    [Runtime_credential_selection.require_key] to refuse them; runtime
    missing-auth projection may retain them. References and values are selected
    together. *)

type construction
val create_construction : unit -> construction
(** One construction lifetime for a single binding or a complete batch.
    Its first HTTP binding captures admitted declarations before credential
    I/O; all subsequent HTTP bindings share that immutable selection, including
    missing policy. Creating an owner reads no catalog. [Runtime_instance]
    filters native-only, empty, disabled and unresolved cases before unused
    HTTP declarations would be forced; direct adapter callers own validation.
    Create another owner when selecting from newly published catalogs. *)

val declarations : construction -> Llm_provider.Catalog_snapshot.t
(** The catalog selection every binding of this construction reads. *)

(** Why a provider's [catalog-provider] is refused. *)
type catalog_provider_refusal =
  | Names_no_row  (** It names no AGENT_CORE catalog provider row. *)
  | Beside_own_row
      (** The provider's own id is a catalog provider row; one provider speaks
          as one row. *)
  | Names_alias of string
      (** It names an alias or another spelling of the row with this id. The
          catalog lookup accepts it, but an exact-output target matches the
          row id as written, so the slot would be left out. *)
  | Beside_kind
      (** The provider states [kind] too, which the catalog row answers. *)

val catalog_provider_refusal_text :
  provider_id:string -> catalog_provider:string -> catalog_provider_refusal -> string

val check_catalog_row
  :  construction:construction
  -> Runtime_schema.provider
  -> (unit, string * catalog_provider_refusal) result
(** Whether the catalog can answer for the row this provider speaks as, read
    from the same declarations [construction] materializes the binding from,
    and the way every catalog lookup in this module reads it. [Error] carries
    the [catalog-provider] the provider wrote. A provider with no
    [catalog-provider] always passes: its id is the row or it has none. *)

type provider_materialization = private
  { provider_config : Llm_provider.Provider_config.t
  ; credential_admission : Runtime_credential_selection.admission
  ; has_catalog_model_row : bool
      (** [true] only when an exact catalog [Model_row] (not a provider-wide
          preset or absence) answered for this binding at materialization. *)
  }

type execution_materialization = private
  { execution : Runtime_execution.t
  ; credential_admission : Runtime_credential_selection.admission option
  ; has_catalog_model_row : bool
      (** [true] only for HTTP [Agent_core] bindings backed by an exact catalog
          [Model_row]; [false] for provider presets, uncatalogued HTTP models,
          and official clients. *)
  }
(** HTTP executions always carry [Some] selected admission. [None] belongs
    only to official clients, which own their credentials separately. *)

val materialize_provider_binding
  :  construction:construction
  -> Runtime_schema.config
  -> Runtime_schema.binding
  -> (provider_materialization, string) result
(** Materialize one binding into the hot-path {!Llm_provider.Provider_config.t}.

    Catalog-derived model policy, pricing authority and their absence are
    captured from the construction owner's immutable admitted selection before
    credential I/O. Catalog replacement affects another construction owner;
    it does not change later bindings using this owner.

    HTTP file credentials contain one raw API key at an absolute path. The
    process-owned regular file is read at materialization; whitespace is
    trimmed. A file that gives no key leaves the binding with an empty key and
    the reason in its admission ({!Runtime_credential_selection.unread}), which
    names neither the path nor the contents.

    Resolution chain (no routing):
    - [binding.provider_id] -> {!Runtime_schema.provider_of_id}
    - [binding] -> {!Runtime_schema.model_of_binding}
    - provider transport + model spec -> {!Llm_provider.Provider_config.make}

    Context declarations resolve binding > provider > model; a genuine catalog
    context ceiling still clamps the result. Synthetic custom-model capabilities
    carry the selected window rather than treating the model default as a cap.

    An explicitly declared model output-token ceiling overrides the catalog
    or provider-base ceiling. An absent declaration preserves the catalog;
    neither ceiling becomes a request-side [max_tokens] default.

    Document input is frozen from [supports-document-input] for catalogued and
    uncatalogued models alike. An absent declaration withholds it; a native
    wire without document representation (Ollama) cannot enable it. The same
    frozen capability reaches admission and request serialization.

    The binding's [disable_parallel_tool_use] is request policy. It reaches
    [Provider_config] without replacing the model's catalog capability.
    The canonical provider must declare suppression support in its catalog;
    HTTP wire compatibility alone is not a support contract.
    Native Ollama and Gemini cannot carry it and refuse [true].

    The binding's [cache_retention] is request policy too. A Messages runtime
    whose catalog provider row declares [supports_extended_cache_ttl], or a
    Chat Completions runtime whose catalog provider row declares
    [supports_extended_cache_ttl] and whose catalog model row declares
    [prompt_cache_wire = Openrouter_top_level_cache_control | Kimi_prompt_cache_options],
    carries ["5m"] / ["1h"] as [Provider_config.cache_extended_ttl]. An OpenAI
    Responses runtime whose catalog provider row declares
    [supports_prompt_cache_retention] carries ["in_memory"] / ["24h"] as
    [Provider_config.prompt_cache_retention] only for pre-5.6 models without
    [supports_explicit_cache_opt_out] (models that declare
    [supports_explicit_cache_opt_out] use [prompt_cache_options] instead and
    fail closed on legacy [prompt_cache_retention]). Every other combination
    fails closed. A binding that states none asks for the
    [default_cache_retention] of its catalog provider row, where the model
    carries that lifetime.

    OpenAI Responses [store] and [truncation] on [provider] are accepted only
    on Responses API targets. Gemini/Vertex [explicit-context-cache-ttl-s] on
    [provider] or [model] is wired to
    [Provider_config.explicit_context_cache_ttl_s] only when the resolved
    model declares [Gemini_explicit_cached_content]; non-Gemini protocols and
    explicit model-level declarations on unsupported models (such as Gemini 4)
    fail closed.

    The binding's [provider_only] and [provider_ignore] lists are request
    policy too. Only a Chat Completions runtime whose catalog provider row
    declares [supports_provider_routing_filter] carries them as
    [Provider_config.provider_only] / [Provider_config.provider_ignore]; every
    other runtime refuses non-empty lists.

    Returns [Error reason] (no silent fallback) when the provider or model id
    is unresolved, or when the provider transport/kind cannot be mapped to a
    concrete provider config. *)

val validate_official_subscription_declaration
  :  Runtime_schema.provider
  -> Runtime_schema.model_spec
  -> Runtime_schema.binding
  -> (unit, string) result
(** The static Claude Code and Codex subscription checks used during runtime
    materialization. The provider's credentials are replaced at verification.
    This check does not look up a client executable or read an account home. *)

val materialize_execution
  :  construction:construction
  -> Runtime_schema.config
  -> Runtime_schema.binding
  -> (execution_materialization, string) result
(** Materialize the owner of a complete turn. HTTP model APIs become
    {!Runtime_execution.Agent_core}. The exact [codex-app-server] protocol over
    a credential-free CLI transport becomes
    {!Runtime_execution.Codex_app_server}; [claude-code] becomes
    {!Runtime_execution.Claude_code}; and [acp] becomes
    {!Runtime_execution.Acp}. These clients have no supported
    [disable_parallel_tool_use] or [cache_retention] control here, so bindings
    declaring either are refused. Other CLI protocols remain rejected.

    Official-client credentials retain their adapter-specific interpretation.
    The command is spawned from where {!Runtime_official_cli_install.locate}
    finds it at this call: PATH first, then the vendor installer's directory
    for the client's own name. A command found nowhere is kept as configured;
    its absence surfaces when the client is spawned, not here. *)

val materialize_person_execution
  :  construction:construction
  -> provider_account_id:Authz_types.Provider_account_id.t
  -> integration_id:Authz_types.Integration_id.t
  -> account_home:string option
  -> Runtime_schema.config
  -> Runtime_schema.binding
  -> (execution_materialization, string) result
(** Materialize an execution for a person's account using the explicit
    [~account_home] (never the provider declaration's [account_home]), without
    reading key files, home configuration, or process environment at build time.
    - Official clients ([Claude_code], [Codex_app_server]) require
      [Some home] and hold credential-free person seals
      ({!Runtime_account_access.seal_person}).
    - HTTP [Agent_core] providers ([Messages_api], [Chat_completions_api],
      [Ollama_api], [Gemini_api]) require [account_home = None], drop any
      custom headers, and carry a credential-free person API seal
      ({!Runtime_account_access.seal_person_api}).
    - Providers declaring [credentials], [Vertex_gemini_api], and [Acp] are
      refused. *)
