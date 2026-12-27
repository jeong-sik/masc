(** Dynamic Model Catalog TOML loader.

    Integrates per-model capability and pricing overrides from TOML configurations,
    replacing hardcoded code-level registries. *)

type suggested_client = Claude_code | Codex
(** Presentation-only official-client suggestions. This is not provider
    ownership, capability admission or account entitlement. *)

type long_context_pricing =
  { threshold_tokens : int
  ; input_per_million : float
  ; output_per_million : float
  }

type model_entry =
  { model_id : Model_identifiers.Model_id.t
  ; suggested_clients : suggested_client list
  ; suggested_client_efforts : Reasoning_effort.t list
    (** Optional effort rungs offered as distinct selectable profiles for
        official clients in [suggested_clients]. Empty means offer the bare
        model unparameterized. *)
  ; base_label : Capability_preset.t option
    (** Explicit model capability preset. Absence retains the existing
        provider-scoped or bare-row inheritance rules; unknown labels cannot
        enter this typed view. *)
  ; provider_name : string option
    (** Registry provider identity for OpenAI-compatible model families whose
        wire kind alone would otherwise collapse to [openai_compat]. This is
        not a capability preset; [base_label] remains the capability base. *)
  ; max_context_tokens : int option
  ; serving_constraint : Serving_constraint.t option
    (** Evidence-backed input-token admission interval for this exact catalog
        row. It remains distinct from the declared model context window. *)
  ; max_output_tokens : int option
  ; supports_tools : bool option
  ; supports_tool_choice : bool option
  ; supports_required_tool_choice : bool option
  ; supports_named_tool_choice : bool option
  ; supports_parallel_tool_calls : bool option
  ; supports_function_response_parts : bool option
    (** Explicit Gemini function-response media support. [None] inherits the
        selected capability base, whose generic Gemini value is false. *)
  ; assistant_tool_content_format : Capability_vocab.assistant_tool_content_format option
  ; chat_output_budget_field : Capability_vocab.chat_output_budget_field option
  ; responses_system_prompt_carrier : Capability_vocab.responses_system_prompt_carrier option
  ; tool_schema_conformance : Capability_vocab.tool_schema_conformance option
  ; supports_reasoning : bool option
  ; emits_usage_tokens : bool option
  ; accepted_reasoning_efforts : Reasoning_effort.t list option
  ; supports_response_format_json : bool option
  ; supports_structured_output : bool option
  ; json_schema_dialect : Capability_vocab.json_schema_dialect option
  ; supports_multimodal_inputs : bool option
  ; supports_image_input : bool option
  ; supports_audio_input : bool option
  ; supports_video_input : bool option
  ; supports_document_input : bool option
  ; modality_priority : Modality.priority option
  ; image_output : Capability_vocab.image_output_contract option
    (** Closed image generation output contract declared by this catalog entry.
        Parsed fail-closed against {!Capability_vocab.image_output_contract_values}. *)
  ; task : Capability_vocab.task option
    (** Catalog-declared inference task for non-chat models (transcription,
        speech, image/video generation). Parsed fail-closed against
        {!Capability_vocab.task_values}; [None] means the entry declares no
        task — it is never inferred from the model id. *)
  ; supported_models : string list option
    (** Explicit exact model identities supported by this catalog row. A
        declaration must be a non-empty array of non-empty, exactly trimmed,
        unique strings. *)
  ; supports_native_streaming : bool option
  ; supports_system_prompt : bool option
  ; supports_assistant_prefill : bool option
    (** Whether Anthropic Messages accepts a final assistant continuation.
        Model-catalog declarations override the provider default. *)
  ; supports_prompt_caching : bool option
  ; prompt_cache_wire : Capability_vocab.prompt_cache_wire option
  ; supports_explicit_cache_opt_out : bool option
  ; supports_deferred_tool_loading : bool option
  ; supports_top_k : bool option
  ; supports_min_p : bool option
  ; supports_seed : bool option
  ; ignored_sampling_parameters : Capability_vocab.sampling_parameter list option
    (** Request sampling parameters that this catalog row declares must not be
        serialized. Parsed fail-closed against
        {!Capability_vocab.sampling_parameter_values}. *)
  ; recommended_temperature : float option
    (** What the model card says to sample the model with. No request takes it
        from here: it is for a caller that has no temperature of its own. *)
  ; thinking_control_format : Capability_vocab.thinking_control_format option
    (** Joined from the TOML [thinking_control_format] and [thinking_control_token]
        keys at parse time: [chat_template_token] carries its token in the
        [Chat_template_token] constructor, so a tokenless row (or a token without
        that format) fails closed during {!load_file}. *)
  ; anthropic_thinking_control : Capability_vocab.anthropic_thinking_control option
    (** Anthropic Messages API thinking-control policy. This is explicit
        catalog data; request builders must not infer it from model-id text. *)
  ; preserve_thinking_control_format : Capability_vocab.preserve_thinking_control_format option
  ; content_inline_reasoning : Capability_vocab.content_inline_reasoning option
  ; reasoning_output_format : Capability_vocab.reasoning_output_format option
  ; reasoning_streaming_format : Capability_vocab.reasoning_streaming_format option
  ; reasoning_replay : Capability_vocab.reasoning_replay_override option
  ; input_per_million : float option
  ; output_per_million : float option
  ; long_context : long_context_pricing option
      (** Inclusive input above [threshold_tokens] uses these input/output
          rates for the whole request. Cache multipliers apply to the selected
          input rate, so cached input and writes scale with it too. *)
  ; cache_write_multiplier : float option
  ; cache_write_1h_multiplier : float option
      (** Price of a one-hour cache write, as a multiple of the base input
          price. [cache_write_multiplier] prices a write that names no
          lifetime (five minutes on Anthropic). [None] leaves a one-hour
          write unpriced. *)
  ; cache_write_12h_multiplier : float option
      (** Price of a 12-hour OpenAI Responses cache write, as a multiple of
          the base input price. [None] leaves that write unpriced. *)
  ; cache_read_multiplier : float option
  }

type provider_entry = Model_provider_catalog.entry =
  { id : string
  ; aliases : string list
  ; kind : Provider_kind.t
  ; identity_kinds : Provider_kind.t list
  ; base_url : string
  ; request_path : string
  ; requires_api_key : bool
  ; default_model : string option
  ; capability_policy : Model_provider_catalog.capability_policy
  ; supports_parallel_tool_suppression : bool
  ; supports_extended_cache_ttl : bool
  ; supports_prompt_cache_retention : bool
  ; cache_session_wire : Capability_vocab.cache_session_wire
  ; cache_session_header : string option
  ; supports_provider_routing_filter : bool
  ; default_cache_ttl_s : float option
  ; default_cache_retention : Capability_vocab.cache_retention option
  ; serves_bare_models : Model_identifiers.Model_id.t list
  }

type t

val empty : t
val model_entries : t -> model_entry list
val provider_entries : t -> provider_entry list

val without_providers : t -> t
(** Retain every model row while removing provider declarations, aliases,
    defaults and bare-row permissions. Exact scoped model rows still answer
    for explicitly named custom providers. No global catalog is consulted. *)

val with_provider_entry : t -> provider_entry -> t
(** Retain all exact model rows with only the supplied provider declaration as
    lookup authority. Its aliases and bare-row permissions replace the seeds.
    This pure view neither admits nor publishes a process configuration. *)

type provider_reference =
  | Declared_provider of string
  | Anonymous_wire of Provider_kind.t
(** Whether the caller has an explicit provider identity or only a wire kind.
    A declared id may equal a wire-kind label. Anonymous wires never resolve
    a provider entry or its aliases. *)

val provider_entry_for_reference :
  t -> provider_reference -> provider_entry option
(** Resolve a declared provider id or alias in declaration order. *)

(** Parse and validate a model catalog from an in-memory TOML value. [source]
    is included in syntax-error diagnostics. This is the typed boundary for
    callers that already own the catalog contents; no global state is changed. *)
val of_toml_string : source:string -> string -> (t, string) result

val load_file : string -> (t, string) result

(** Load the build-time embedded default [models.toml].

    The embedded value is generated directly from the AGENT_CORE-owned root
    [models.toml], so linked consumers do not depend on a working directory,
    installation prefix, or host filesystem layout. Returns [Error] when the
    embedded TOML cannot be parsed; callers that require catalog-backed
    capability decisions should propagate that error rather than falling back
    silently. *)
val load_default : unit -> (t, string) result

(** Exact ASCII-case-insensitive lookup across provider-independent rows.
    Provider-scoped rows are excluded. [None] means the exact valid model ID
    is undeclared; no family, suffix or qualified-name reconstruction occurs. *)
val lookup : t -> Model_identifiers.Model_id.t -> model_entry option

(** Exact lookup across provider-scoped rows with the caller's provider
    authority. The provider label is trimmed and ASCII case-folded, and the
    parsed [model_id] equals the row's declared one after case-folding. There
    is no family or prefix match, and AGENT_CORE never synthesizes slash, colon
    or dot-qualified model ids.

    When no row names a declared provider verbatim, its label is canonicalized
    once through the catalog's own [[providers]] ids and aliases, in
    declaration order, and the lookup is retried with that entry's id. A
    verbatim row always wins over an alias-resolved one. An anonymous wire
    tries only its verbatim wire label and never resolves a catalog provider or
    its aliases, so an alias cannot capture every anonymous config of a wire.

    Provider-independent lookup is {!lookup}. *)
val lookup_for_provider_reference
  :  t
  -> provider:provider_reference
  -> model_id:Model_identifiers.Model_id.t
  -> model_entry option

val serves_bare_row : t -> provider_reference -> model_entry -> bool
(** Whether this original bare catalog row describes the provider. A declared
    provider must list the row's exact [model_id]. Anonymous native wires permit bare rows;
    anonymous OpenAI-compatible endpoints do not. Scoped rows return [false]. *)

val lookup_model_for_provider
  :  t
  -> provider:provider_reference
  -> model_id:Model_identifiers.Model_id.t
  -> model_entry option
(** Exact scoped rows first, then the exact provider-independent row only
    when {!serves_bare_row} permits it. No prefix or shorter-row fallback occurs. A scoped row shadows the entire bare row, including fields
    that it leaves undeclared. *)

val lookup_model_for_provider_entry :
  t -> provider:provider_entry -> model_id:Model_identifiers.Model_id.t -> model_entry option
(** Resolve against the explicitly selected provider declaration. Its exact id,
    aliases and bare-model permissions replace the catalog provider entry;
    a replaced seed cannot grant authority to its replacement. *)

val model_entries_for_provider
  :  t
  -> provider:provider_reference
  -> model_entry list
(** Visible rows owned by this validated immutable catalog. Verbatim scoped
    rows precede canonical scoped rows, then permitted bare rows; a row with
    the same whole id in an earlier scope shadows the later row. Model ids
    remain verbatim. Enumeration preserves declared exact identities. *)
