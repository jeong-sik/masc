(** Lightweight provider configuration for standalone LLM calls.

    Decoupled from agent_state/agent_config. Consumers can
    construct this directly and pass it to {!Complete.complete}.

    @since 0.46.0

    @stability Internal
    @since 0.93.1 *)

(** Provider kind determines request/response wire format.

    Re-exported from {!Provider_kind} — the underlying type now lives there so
    it can be shared with {!Types} without creating a dependency cycle. *)
type provider_kind = Provider_kind.t =
  | Anthropic
  | Kimi (** Kimi direct API: Anthropic-compatible [/v1/messages]. @since 0.169.0 *)
  | OpenAI_compat
  | Ollama
  (** Ollama native [/api/chat] wire format with [think] control and no
      [tool_choice]. @since 0.112.0 *)
  | Gemini
  | Glm
  (** ZhipuAI GLM native: OpenAI_compat wire format + JWT auth + GLM error parsing. @since 0.83.0 *)

(** Authentication is independent of the inference wire. Vertex uses the
    Gemini codec with OAuth bearer tokens; Gemini Developer API uses its key. *)
type auth_scheme = Provider_default | Bearer_token

module Admission_account : sig
  type t [@@deriving show, eq]

  val of_string : string -> (t, string) result
  val to_string : t -> string
end

type credential_refresh_error = Credential_unavailable | Invalid_credential_response
type credential_source =
  | Static_credential
  | Refreshable_credential of (unit -> (Secret.t, credential_refresh_error) result)

(** Construct a {!Refreshable_credential} optionally paired with an invalidation
    callback (e.g. to evict a cached OAuth access token after HTTP 401).
    The association is held via a weak ephemeron so unreachable credential
    sources are reclaimed automatically without memory leaks. *)
val make_refreshable_credential
  :  ?invalidate:(unit -> unit)
  -> (unit -> (Secret.t, credential_refresh_error) result)
  -> credential_source

type request_policy_snapshot
(** Internal request-owned catalog resolution, including absent entries. *)

type provider_authentication = No_auth | Api_key | Setup_token

type provider_identity = private
  { authentication : provider_authentication
  ; credential_scope : string option
  }
(** Attribution facts from the admitted provider selection. No credential
    material or mutable catalog handle is retained here. *)

(** OpenAI Responses API [prompt_cache_retention] policy.
    Ref: https://developers.openai.com/api/docs/guides/prompt-caching *)
type prompt_cache_retention =
  | Prompt_cache_in_memory
  | Prompt_cache_24h

val prompt_cache_retention_to_string : prompt_cache_retention -> string
val prompt_cache_retention_of_string : string -> prompt_cache_retention option

(** OpenAI Responses API [truncation] policy controlling server-side context
    overflow handling.
    Ref: https://developers.openai.com/api/reference/cli/resources/responses/methods/create *)
type responses_truncation =
  | Truncation_auto
  | Truncation_disabled

val responses_truncation_to_string : responses_truncation -> string
val responses_truncation_of_string : string -> responses_truncation option

(** Typed per-request options for in-turn image generation (Gemini
    [generationConfig.imageConfig], OpenAI Responses [image_generation] tool,
    OpenRouter Chat [modalities] + [image_config]). *)
type image_generation_options =
  { aspect_ratio : string option
  ; size : string option
  ; quality : string option
  ; count : int option
  }
[@@deriving show, eq]

val default_image_generation_options : image_generation_options

(** List the option names inside [opts] (e.g. ["aspect_ratio"], ["size"],
    ["quality"], ["count"]) that have no wire representation under [contract]
    and would otherwise be ignored. Pure and exhaustive on
    {!Capabilities.image_output_contract}. *)
val unsupported_image_generation_options
  :  contract:Capabilities.image_output_contract
  -> image_generation_options
  -> string list

type t =
  { kind : provider_kind
  ; provider_id : string option
    (** Exact provider/catalog identity carried independently from [model_id]
        and endpoint location. [None] means only the generic wire [kind] is
        known; AGENT_CORE never reconstructs a provider id from URL or model syntax. *)
  ; model_id : string
  ; base_url : string
  ; credential_source : credential_source
  ; auth_scheme : auth_scheme
    (** Credential header contract, independent of request-body wire. *)
  ; api_key : Secret.t
    (** API key / token as an abstract secret.  Never log or serialize
        this field directly; use {!auth_headers_for_config} at HTTP request
        time. *)
  ; headers : (string * string) list
  ; request_path : string
  ; max_tokens : int option
    (** [None] = resolve from model capabilities at request time. @since 0.123.0 *)
  ; max_context : int option
    (** Provider's context window limit in tokens. When set, downstream callers may truncate messages to fit before dispatch. @since 0.120.0 *)
  ; temperature : float option
  ; top_p : float option
  ; top_k : int option
  ; min_p : float option
  (* Ollama's own repetition samplers. A model that falls into an R1-style
     loop -- re-evaluating its own reasoning without ever answering -- is
     caught by penalising verbatim repetition over a window, and the provider
     supports both knobs natively. Without them the loop had nothing in the
     request that could end it. *)
  ; repeat_penalty : float option
  ; repeat_last_n : int option
  ; system_prompt : string option
  ; enable_thinking : bool option
  ; preserve_thinking : bool option
    (** Request historical reasoning preservation when the selected provider
        exposes a preserve toggle. The concrete wire field is selected by
        [Capabilities.preserve_thinking_control_format]: chat-template kwargs,
        [thinking.clear_thinking] (carried as the inverse of this toggle), or
        no request field for always-preserved models.
        @since 0.205.12 *)
  ; reasoning_effort : Reasoning_effort.t option
    (** Explicit effort value for provider wires that accept categorical
        reasoning effort. [None] omits the field. *)
  ; reasoning_uncontrolled : bool
    (** Declared intent to send no thinking control at all and take whatever
        the provider does on its own. Only a wire that turns reasoning on when
        the request carries no control asks for this: there, silence and this
        declaration produce the same request, and nothing else says which one
        was meant. [false] elsewhere and by default. *)
  ; tool_stream : bool
  ; tool_choice : Types.tool_choice option
  ; disable_parallel_tool_use : bool
  ; response_format : Types.response_format
  ; output_media : image_generation_options option
    (** Opt-in in-turn image generation options. [None] leaves text/tool turns
        unchanged (unless a model's declared {!Capabilities.image_output_contract}
        is {!Capabilities.In_turn_gemini_modalities}, which always emits
        [responseModalities]). *)
  ; cache_system_prompt : bool
  ; system_prompt_cache_prefix : string option
    (** Caller-issued stable System prefix. With Anthropic caching enabled,
        serialization verifies this exact sanitized prefix before splitting the
        System into two cached text blocks. All suffix text keeps System
        authority. An absent, empty or nonmatching prefix keeps the single-block
        representation. Other provider wires ignore this internal hint. *)
  ; cache_extended_ttl : bool
  ; prompt_cache_retention : prompt_cache_retention option
    (** OpenAI Responses API [prompt_cache_retention] (["in_memory"] | ["24h"]).
        [None] omits the field so the server uses its default. Honored only by
        {!Backend_openai_responses}. *)
  ; store : bool option
    (** OpenAI Responses API [store] flag controlling server-side persistence
        (e.g. [Some false] for stateless ZDR workflows with encrypted reasoning).
        [None] omits the field. Honored only by {!Backend_openai_responses}. *)
  ; truncation : responses_truncation option
    (** OpenAI Responses API [truncation] policy (["auto"] | ["disabled"]).
        [None] omits the field. Honored only by {!Backend_openai_responses}. *)
  ; explicit_context_cache_ttl_s : int option
    (** Opt-in explicit context-cache TTL in seconds for providers whose
        declared {!Capabilities.prompt_cache_wire} uses a resource-based cache
        API (such as Gemini [cachedContents]). [None] leaves caching implicit.
        Must be positive when declared; non-positive values fail closed at
        request admission. *)
  ; cache_session_key : string option
    (** Optional caller-supplied session identifier used to bind multi-turn
        requests to a prompt-cache routing key (for example OpenRouter
        ["session_id"] or OpenAI/Mistral ["prompt_cache_key"]). Emitted only
        when the selected provider declares a matching {!Capabilities.cache_session_wire}
        and the trimmed key is non-empty and within the 256-byte wire limit.
        [None] omits the field. *)
  ; provider_only : string list
    (** Optional upstream provider allowlist (for example OpenRouter
        [provider.only], including endpoint sub-tags such as
        ["alibaba/us-east-1"]). Emitted only when the selected provider
        declares [supports_provider_routing_filter = true] and the list is
        non-empty. Empty list omits the field. *)
  ; provider_ignore : string list
    (** Optional upstream provider denylist (for example OpenRouter
        [provider.ignore], such as ["amazon-bedrock"]). Emitted only when the
        selected provider declares [supports_provider_routing_filter = true]
        and the list is non-empty. Empty list omits the field. *)
  ; model_capabilities_override : Capabilities.capabilities option
    (** Explicit capability declaration for this concrete provider endpoint.
        This is projected from provider catalog entries that have verified the
        endpoint/runtime contract. It lets declared OpenAI-compatible runtimes
        opt into non-default thinking/reasoning dialects without forcing raw
        OpenAI-compatible endpoints to infer those dialects from model-id
        prefixes alone.

        [None] uses the normal provider/model catalog resolution policy.

        @since 0.208.4 *)
  ; model_anthropic_thinking_control_override : Capabilities.anthropic_thinking_control option
    (** Deployment-declared Anthropic thinking-control policy for this concrete
        provider endpoint. This is the operator-own counterpart of the catalog's
        [anthropic_thinking_control] row: an endpoint the model catalog answers
        no policy for cannot read one from it, so the deployment states the
        policy its endpoint speaks and [{!anthropic_thinking_control}] answers
        with it instead of resolving the catalog. A deployment must not restate
        a policy the catalog already declares; MASC refuses such a declaration
        at load, so the two never rival.

        [None] uses the normal provider/model catalog resolution policy. Read
        only on the Anthropic wire; other wires ignore it. *)
  ; request_policy_snapshot : request_policy_snapshot option
    (** Set by request preparation, never a caller capability override or
        configuration option. [None] resolves the current process catalogs. *)
  ; keep_alive : string option
  ; return_progress : bool
    (** Ollama [keep_alive] request field. Accepted values: integer
      seconds ({"-1"}, {"0"}, {"3600"}) or duration strings ({"5m"},
      {"30m"}, {"24h"}). [None] omits the field. Agent Core does not
      invent a residency policy; callers that require permanent residency
      must explicitly provide {"-1"}. Honored only by the Ollama backend;
      ignored by other kinds.
      @since 0.171.0 *)
  ; internal_model_rotation_count : int option
    (** Number of model attempts the subprocess CLI is configured to
      cycle through internally before yielding a final response.
      [None] = Agent Core has no opinion (the default for non-CLI providers
      and CLI providers that do not expose rotation visibility).

      Some vendor CLIs cycle through multiple candidate models and return only
      the final attempt's outcome. Without this hint a single CLI call appears
      as one provider attempt to the downstream observer even though the vendor
      may perform multiple internal attempts with its own delay policy.
      Consumers can render that declared rotation in traces without hard-coding
      a vendor-specific count.

      Agent Core does not enforce or schedule the rotation; it remains
      the CLI binary's responsibility. This field is purely
      declarative metadata for observing one [Complete.complete] call.

      Honored only as an advisory hint; ignored for non-CLI kinds.
      @since 0.182.0 *)
  ; num_ctx : int option
    (** Ollama [num_ctx] option. Per-request context window allocation
      in tokens. Drives KV cache RAM allocation. [None] leaves the
      field unset so Ollama uses its own default. Non-positive explicit
      values are rejected at request construction.
      Honored only by the Ollama backend; ignored by other kinds.
      Profiles may surface this field so small-model configurations
      can pick a smaller window than long-context configurations.
      @since 0.171.0 *)
  ; seed : int option
    (** Deterministic seed for providers that support it. When [Some n],
      injected into the request body as ["seed": n] when the model's
      {!Capabilities.t.supports_seed} is [true], otherwise rejected.
      [None] omits the field.
      @since 0.185.0 *)
  ; previous_response_id : string option
    (** OpenAI Responses API conversation-state pointer. When [Some id] and
      [request_path] targets [/v1/responses], the Responses request includes
      ["previous_response_id": id]. This is intentionally separate from manual
      item replay: callers choose the state strategy explicitly instead of the
      agent core inferring one from message history. Ignored by non-Responses request
      builders.
      @since 0.207.10 *)
  ; connect_timeout_s : float option
    (** Explicit connect + initial-response-headers wall-clock timeout.
      [None] applies no agent-core-owned deadline. [Some s] forces [s] seconds for
      the connect/headers phase only — it is independent of the body deadline and
      the inter-chunk stream-idle deadline.

      Those two are {b not fields of this record}: they are per-request arguments
      of {!Complete.complete} ([?body_timeout_s] / [?stream_idle_timeout_s]),
      because a deadline for one call is a property of that call rather than of
      the endpoint. Naming them in brackets here read as sibling fields and sent
      readers looking for them in this type.

      The consumer declares any deadline; AGENT_CORE never selects one from provider
      kind, URL, model, or process environment.
      @since 0.207.9 *)
  ; max_concurrent_requests : int option
    (** Per-endpoint bound on concurrent in-flight completion dispatches.
      [None] applies no bound. [Some n] admits at most [n] concurrent
      dispatches process-wide for this endpoint identity
      (the named [admission_account], or the endpoint and credential); excess dispatches wait for a
      permit (see {!Provider_admission}). Must be [>= 1] when declared;
      {!Complete.complete} rejects the request otherwise.

      The consumer declares the allowance its provider account grants; AGENT_CORE
      never selects one from provider kind, URL, model, or process
      environment.
      @since 0.216.0 *)
  ; admission_account : Admission_account.t option
    (** Public name of the upstream capacity shared by this binding. *)
  ; generation_authority : Generation_dispatch.authority option
    (** Optional caller-owned authority for generation POSTs on a named
        admission account. See {!supports_shared_generation_dispatch}. *)
  ; admission_priority_run_limit : int option
    (** How many permits in a row this endpoint identity may hand to
      [Priority] requests while a [Standard] request waits (see
      {!Slot_scheduler.create}). [None] keeps one arrival-order queue for
      every request. Like [max_concurrent_requests] it describes the
      endpoint, so every config naming one endpoint identity must declare
      the same value. Must be [>= 1] when declared, and declared only with
      [max_concurrent_requests]: without it the endpoint has no queue to
      order, and [Complete] rejects the config before dispatch. *)
  ; admission_class : Admission_class.t
    (** Which queue this request joins while the endpoint's permits are all
      held. It only orders the queue when the endpoint declares
      [admission_priority_run_limit]. *)
  }

(** Default config for quick construction. Only [kind], [model_id],
    [base_url], and [request_path] are required; rest use safe defaults. *)
val make
  :  kind:provider_kind
  -> model_id:string
  -> base_url:string
  -> ?provider_id:string
  -> ?credential_source:credential_source
  -> ?auth_scheme:auth_scheme
  -> ?api_key:string
  -> ?headers:(string * string) list
  -> ?request_path:string
  -> ?max_tokens:int
  -> ?max_context:int
  -> ?temperature:float
  -> ?top_p:float
  -> ?top_k:int
  -> ?min_p:float
  -> ?repeat_penalty:float
  -> ?repeat_last_n:int
  -> ?system_prompt:string
  -> ?enable_thinking:bool
  -> ?preserve_thinking:bool
  -> ?reasoning_effort:Reasoning_effort.t
  -> ?reasoning_uncontrolled:bool
  -> ?tool_stream:bool
  -> ?tool_choice:Types.tool_choice
  -> ?disable_parallel_tool_use:bool
  -> ?response_format:Types.response_format
  -> ?output_media:image_generation_options
  -> ?cache_system_prompt:bool
  -> ?system_prompt_cache_prefix:string
  -> ?cache_extended_ttl:bool
  -> ?prompt_cache_retention:prompt_cache_retention
  -> ?store:bool
  -> ?truncation:responses_truncation
  -> ?explicit_context_cache_ttl_s:int
  -> ?cache_session_key:string
  -> ?provider_only:string list
  -> ?provider_ignore:string list
  -> ?model_capabilities_override:Capabilities.capabilities
  -> ?model_anthropic_thinking_control_override:Capabilities.anthropic_thinking_control
  -> ?keep_alive:string
  -> ?return_progress:bool
  -> ?internal_model_rotation_count:int
  -> ?num_ctx:int
  -> ?seed:int
  -> ?previous_response_id:string
  -> ?connect_timeout_s:float
  -> ?max_concurrent_requests:int
  -> ?admission_account:Admission_account.t
  -> ?generation_authority:Generation_dispatch.authority
  -> ?admission_priority_run_limit:int
  -> ?admission_class:Admission_class.t
  -> unit
  -> t

(** Lowercase string representation of the wire-format kind.
    Returns the variant name in lowercase (e.g. [Anthropic] -> ["anthropic"]).
    Exhaustive match: adding a new variant triggers a compile error.
    @since 0.100.0 *)
val string_of_provider_kind : provider_kind -> string

(** All provider kinds in canonical order. Re-export of
    {!Provider_kind.all} — see that module's docs for intent.
    @since 0.166.0 *)
val all_provider_kinds : provider_kind list

(** Canonical inverse of {!string_of_provider_kind}.

    Accepts every lowercase form produced by {!string_of_provider_kind}.

    The match is case-insensitive; leading and trailing whitespace is
    trimmed. Returns [None] for any other input so callers fail fast
    rather than silently falling back to a default provider.

    Use this instead of scattered ad-hoc string-to-kind matches to keep all
    string drift in one place.
    @since 0.165.0 *)
val provider_kind_of_string : string -> provider_kind option

(** {1 Serializers}

    Hand-written to emit the wire-format produced by
    {!string_of_provider_kind} (for example ["anthropic"]) rather than the
    capitalised constructor name that [\[@@deriving yojson\]] would default
    to (["Anthropic"]).

    Records that embed [provider_kind] (for example
    [Types.inference_telemetry]) can therefore add it to a derived-yojson
    record without breaking the current on-disk / over-the-wire format.
    @since 0.165.0 *)

val pp_provider_kind : Format.formatter -> provider_kind -> unit
val show_provider_kind : provider_kind -> string
val provider_kind_to_yojson : provider_kind -> Yojson.Safe.t

val provider_kind_of_yojson
  :  Yojson.Safe.t
  -> provider_kind Ppx_deriving_yojson_runtime.error_or

(** OpenAI-compatible reasoning effort levels accepted on the wire.
    [reasoning_effort_to_string] is the only string serialization surface for
    these values. *)
type reasoning_effort = Reasoning_effort.t =
  | None_
  | Minimal
  | Low
  | Medium
  | High
  | XHigh
  | Max
  | Ultra

val reasoning_effort_to_string : reasoning_effort -> string
val reasoning_effort_of_string : string -> reasoning_effort option

(** Capability catalog provider identity for [config]. Uses the explicitly
    carried [provider_id], otherwise the typed wire kind. Endpoint URLs and
    model-id syntax never participate. *)
val capability_provider_label : t -> string

val provider_reference : t -> Model_catalog.provider_reference
(** Preserve explicit provider identity, including ids that equal a wire label;
    an absent identity remains an anonymous wire. *)

(** Resolve model capabilities using the explicit provider/model pair. A
    config with [provider_id] accepts an exact scoped row or a bare catalog row
    when that provider declares [serves_bare_models]. Without
    [provider_id], native typed provider kinds may use a provider-independent
    model row; [OpenAI_compat] never does, because its wire kind alone cannot
    select a vendor/model dialect. Generic compatibility callers can provide
    [model_capabilities_override] or an exact [provider_id]. Explicit overrides
    retain precedence; a request snapshot otherwise fixes the lookup result,
    including [None]. *)
val capabilities_for_config_model : t -> Capabilities.capabilities option

val supports_deferred_tool_loading : t -> bool
(** Whether this exact provider/model may receive deferred tool definitions and
    tool_reference results. True only on the direct Anthropic wire with an
    explicit model capability declaration. *)

val cache_write_lifetime : t -> Types.cache_write_lifetime
(** The lifetime this request's cache writes keep: [One_hour] when
    [cache_extended_ttl] is set (the Anthropic body then writes [ttl = "1h"]
    on every breakpoint), otherwise [Provider_default]. Pricing
    ({!pricing_source}) and the response telemetry both read it here. *)

val cache_session_wire : t -> Capabilities.cache_session_wire
(** The prompt-cache session routing wire field declared by this config's
    selected provider policy, or {!Capabilities.No_cache_session_wire} when
    undeclared or anonymous. *)

val validated_cache_session_key : t -> string option
(** Trimmed {!field-cache_session_key} when present, non-blank, and at most
    256 bytes (the documented OpenRouter [session_id] wire limit). Returns
    [None] otherwise so invalid keys are silently omitted instead of producing
    a 400 wire rejection. *)

val cache_session_header : t -> string option
(** Optional lowercase HTTP header name declared by this config's selected
    provider policy for per-session prompt-cache routing (for example
    ["x-opencode-session"]), or [None] when undeclared or anonymous. *)

val validated_cache_session_header_value : t -> string option
(** Trimmed {!field-cache_session_key} when present, non-empty, at most 256
    bytes, and composed strictly of visible ASCII bytes ([0x21..0x7e],
    rejecting CR/LF, whitespace, control characters, and non-ASCII bytes so it
    is safe for HTTP header emission). Returns [None] otherwise. *)

val effective_request_headers : t -> (string * string) list
(** Request headers derived from {!field-headers}. When the selected provider
    declares {!cache_session_header} and {!validated_cache_session_header_value}
    returns [Some value], strips any existing header matching that name
    case-insensitively and prepends [(header_name, value)]. Otherwise returns
    {!field-headers} unchanged (preserving static fallback headers when
    [cache_session_key = None] or invalid). *)

val supports_provider_routing_filter : t -> bool
(** Whether this config's selected provider policy declares upstream provider
    routing filter support ([provider: { only; ignore }]), or [false] when
    undeclared or anonymous. *)

val pricing_source : t -> Pricing.source
(** Read request-owned price authority from a matching policy snapshot. An
    unfrozen config resolves its first source from the current catalog; request
    preparation freezes it before dispatch. Endpoint changes retain authority;
    provider/kind/model changes invalidate the old request snapshot. The
    source prices cache writes at {!cache_write_lifetime}. *)

type capability_source = Model_capability | Provider_default_capability

val resolve_request_capabilities : t -> Capabilities.capabilities * capability_source

(** Derive the closed bidirectional {!Capabilities.media_capabilities} view
    directly from {!resolve_request_capabilities} and [config]'s wire/path. *)
val media_capabilities : t -> Capabilities.media_capabilities
(** One capability resolution for request admission, observation and runtime
    projection. Explicit declarations and frozen model policies answer first.
    Missing model facts use the typed wire's existing request defaults. An
    anonymous OpenAI-compatible config retains its chat protocol defaults,
    reported as [Provider_default_capability], without acquiring catalog model
    facts. An explicitly identified provider with missing policy remains
    conservative. Other undeclared native models retain their wire defaults
    and conservative tool-choice flags. A frozen absence never reopens catalog
    or registry state. *)


val with_request_policy : Capabilities.request_policy -> t -> t
(** Attach an already selected policy, preserving existing provider identity
    when it still matches. This does not look up any catalog or credential. *)

val with_binding_policy
  :  authentication:provider_authentication
  -> credential_scope:string option
  -> Capabilities.request_policy
  -> t
  -> t
(** Attach the admitted binding's policy and attribution facts together.
    Requires an explicit canonical [provider_id]. This is not a lookup;
    the caller supplies facts from its already selected declaration. *)

val selected_provider_identity : t -> provider_identity option
(** Read only selection-owned authentication and credential scope. Changing
    [provider_id] or [kind] invalidates that selection. Model or endpoint
    overrides do not change provider identity. An unselected config never
    acquires attribution facts from a later global catalog. *)

val freeze_for_request : t -> t
(** Capture the catalog resolution for this request without changing explicit
    overrides. Idempotent while provider/model identity is unchanged. *)

val http_supports_initial_system : kind:provider_kind -> request_path:string -> bool
(** Whether the resolved HTTP codec can apply initial-System control lowering. *)

val request_policy_for_http :
  kind:provider_kind -> request_path:string -> Capabilities.request_policy -> Capabilities.request_policy
(** Project a selected catalog policy before merging a runtime capability
    declaration for this exact HTTP request. *)

val anthropic_thinking_control : t -> Capabilities.anthropic_thinking_control option
(** Policy from the same authoritative row as capabilities. Missing scoped
    policy stays absent. Bare rows require provider permission; only anonymous
    native wires can consult a manifest. Request snapshots preserve absence.
    A [model_anthropic_thinking_control_override] answers first: it is the
    deployment's own declaration for an endpoint the catalog has no row for,
    and the loader refuses it wherever the catalog already declares a policy,
    so an override never rivals a catalog row. *)

(** Context window, in tokens, that a request with [config] is sized against:
    the caller's [max_context] when set, otherwise the window of the model row
    {!capabilities_for_config_model} finds. [None] when neither declares one;
    a provider-level default is not a window for a model it has no row for.
    Context-limit admission and response telemetry both read this. *)
val context_window : t -> int option

(** Derive a provider-safe schema name for native structured-output APIs
    that require one (for example Openai's [json_schema.name]). *)
val structured_output_name_of_schema : Yojson.Safe.t -> string

(** Validate whether [response_format = JsonSchema _] can be sent natively for
    this config.
    Returns [Ok ()] when no schema was requested or when the provider kind
    is wired for native schema output. Returns [Error reason] for
    unsupported provider/model combinations so callers can fail fast
    before making an HTTP request.

    Conservative policy:
    - [OpenAI_compat] is accepted only when the selected model capability
      record reports [supports_structured_output] and the concrete endpoint is
      declared schema-capable. [None] uses the built-in official
      OpenAI/Ollama Cloud endpoint policy; [Some true] admits verified
      self-hosted/OpenAI-compatible endpoints; [Some false] fail-closes.
    - [Ollama] is accepted only when the selected model capability record
      reports [supports_structured_output]; Ollama-family model rows can differ
      even when the transport accepts a JSON-format field.
    - [Gemini] and [Anthropic] are accepted.
    - [Kimi] follows the same endpoint declaration path, but the native Kimi
      capability profile currently does not advertise strict schema output.
    - [Glm] is rejected: Z.AI's current official docs document JSON mode
      ([json_object]) only; [response_format.json_schema] is not listed.
    - CLI kinds are rejected.

    @since 0.163.0 *)
val validate_output_schema_request : t -> (unit, string) result

(** True when [request_path] targets the OpenAI Responses API item-based wire
    format rather than Chat Completions. *)
val request_path_targets_responses_api : string -> bool

(** Whether the physical HTTP sender recognizes this protocol's terminal evidence. *)
val supports_shared_generation_dispatch : kind:provider_kind -> request_path:string -> bool

(** Validate that [request_path] names a wire format implemented by this
    provider kind. OpenAI Responses API paths require [OpenAI_compat] and use a
    Responses-specific sync serializer/parser. *)
val validate_request_path : t -> (unit, string) result

(** Validate provider-specific [tool_choice] constraints before request-body
    construction. This catches unsupported runtime/provider contracts at the
    typed config boundary instead of letting serializers raise exceptions after
    a turn has started. *)
type tool_choice_request_rejection =
  | Unsupported_named_tool_choice of
      { provider_kind : provider_kind
      ; model_id : string
      ; tool_name : string
      }
  | Unsupported_required_tool_choice of
      { provider_kind : provider_kind
      ; model_id : string
      }
  | Unsupported_named_tool_choice_with_thinking of
      { provider_kind : provider_kind
      ; model_id : string
      ; tool_name : string
      }
  | Unsupported_required_tool_choice_with_thinking of
      { provider_kind : provider_kind
      ; model_id : string
      }

val tool_choice_request_rejection_to_message : tool_choice_request_rejection -> string
val validate_tool_choice_request_typed : t -> (unit, tool_choice_request_rejection) result

val validate_tool_choice_request : t -> (unit, string) result

(** Validate provider/model-specific reasoning effort subsets before request
    serialization. The canonical effort vocabulary lives in
    {!Reasoning_effort}. A categorical effort is valid only when the selected
    model or explicit capability override declares an accepted subset; an
    absent declaration fails closed.

    The value checked is the one the wire will carry: on a
    categorical effort row ([Reasoning_effort] or [Reasoning_effort_default_on])
    an explicit [enable_thinking = Some
    false] travels as the effort [none] ({!Reasoning_effort.under_explicit_toggle}),
    so a ladder without [none] rejects that disable with
    [Explicit_disable_outside_ladder] instead of letting the request keep the
    caller's effort. *)
type reasoning_effort_request_rejection =
  | Unsupported_reasoning_effort of
      { provider_kind : provider_kind
      ; model_id : string
      ; effort : reasoning_effort
      ; accepted : reasoning_effort list
      }
  | Undeclared_reasoning_effort_capability of
      { provider_kind : provider_kind
      ; model_id : string
      ; effort : reasoning_effort
      }
  | Explicit_disable_outside_ladder of
      { provider_kind : provider_kind
      ; model_id : string
      ; accepted : reasoning_effort list option
      }
  | Reasoning_undeclared_on_auto_enabling_wire of
      { provider_kind : provider_kind
      ; model_id : string
      }
      (** The wire enables reasoning when no control is sent, the model
          reasons, and the request declared neither an effort nor
          [reasoning_uncontrolled]. Both of those are admitted; only saying
          nothing is not. *)

val reasoning_effort_request_rejection_to_message
  :  reasoning_effort_request_rejection
  -> string

val validate_reasoning_effort_request_typed
  :  t
  -> (unit, reasoning_effort_request_rejection) result

val validate_reasoning_effort_request : t -> (unit, string) result

(** Whether the provider config points at a local loopback endpoint.
    This is the SSOT for locality checks derived from runtime configuration. *)
val is_local : t -> bool

(** Return only the auth-specific headers for a config.
    Callers merge this into [config.headers] at HTTP request time so that
    [Provider_config.t.headers] never carries sensitive tokens like API keys.
    Gemini keys are sent in the [x-goog-api-key] header and are never placed
    in the URL query string. *)
val auth_headers_for_config : t -> (string * string) list

(** Same as {!auth_headers_for_config} but takes the provider kind and raw key
    as separate arguments, so a caller does not need to construct a full
    [Provider_config.t] just to compute auth headers. *)
val auth_headers_for_kind_and_key
  :  kind:provider_kind
  -> api_key:string
  -> (string * string) list

val resolve_auth_headers : t -> ((string * string) list, string) result
(** Resolve credentials for a new HTTP request or frozen exact-output preflight.
    Refresh failures return fixed safe messages; no stale token fallback occurs.
    Exact-output plans freeze the resolved headers into their fingerprint and
    do not refresh during execution. After a delay that may outlive a token,
    prepare a new exact-output plan rather than reuse the old plan. *)

(** Whether [config]'s credential source carries an explicit invalidation hook
    (for example a cached ADC/OAuth token that can be evicted on HTTP 401). *)
val can_invalidate_credential : t -> bool

(** Evict any cached credential state associated with [config]'s
    {!Refreshable_credential} source. Returns [true] when an invalidator was
    invoked and [false] for static credentials or refreshable sources without
    an invalidator. *)
val invalidate_credential : t -> bool
